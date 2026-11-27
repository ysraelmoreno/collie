import Foundation

/// hc8 (docs/superpowers/specs/harness3/hc8.md): the local commits a push sends, so `requireBefore` compares what goes out
/// with the `head` a `harness.check` recorded (not the worktree). One function for the PreToolUse (`resolve(command:)`,
/// from the shell line) and the pre-push hook (`resolve(prePush:)`, from git's stdin); the router and `HarnessMatcher` use
/// it, the tests never rebuild it. Fail-closed: a revision that does not resolve to a commit is `unresolved`, never a match.
public struct PushHeads: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// The local commit (already `^{commit}`: an annotated tag is its commit).
        case commit(String)
        /// What could not be resolved to one commit (a bad revision, `--all`/`--mirror`/`--tags`, `git -C`, a dynamic word).
        case unresolved(String)
        /// A remote branch or tag removed (`--delete`, `-d`, `:ref`, the zero sha): no local source.
        case delete
    }
    public var sources: [Source]
    public init(sources: [Source] = []) { self.sources = sources }

    /// The line (or stdin) pushes something.
    public var isPush: Bool { !sources.isEmpty }
    /// Only removals: nothing local goes out, no check is owed.
    public var onlyDeletes: Bool { isPush && sources.allSatisfy { $0 == .delete } }
    /// Every commit that goes out is `head` (a non-empty sha); removals aside.
    public func pushes(only head: String) -> Bool {
        !head.isEmpty && sources.allSatisfy { if case .commit(let s) = $0 { s == head } else { $0 == .delete } }
    }

    /// Resolves a revision to a sha (nil: it does not); the caller's git, in the project.
    public typealias Resolver = @Sendable (String) async -> String?

    /// The git subcommands that move HEAD: one before a push in the same line makes the check's `head` stale.
    public static let movesHead: Set<String> = ["commit", "merge", "rebase", "reset", "cherry-pick", "revert", "am", "pull", "checkout", "switch"]

    /// The pushes of a shell line. An unparsable line is one `unresolved` source (the matcher already fails it closed).
    public static func resolve(command: String, resolveRev: Resolver) async -> PushHeads {
        guard let cs = try? HarnessMatcher.analyze(command, depth: 0) else { return PushHeads(sources: [.unresolved("comando ilegível")]) }
        var out: [Source] = []
        for c in cs { for r in refs(c) ?? [] { out.append(await source(r, resolveRev)) } }
        return PushHeads(sources: out)
    }

    /// git's pre-push stdin: `<local ref> <local sha> <remote ref> <remote sha>` per line; the zero sha is a removal.
    public static func resolve(prePush stdin: String, resolveRev: Resolver) async -> PushHeads {
        var out: [Source] = []
        for line in stdin.split(separator: "\n") {
            let f = line.split(separator: " ")
            guard f.count >= 2 else { continue }
            // hc14: a ref the remote already has at this sha (an old annotated tag `--follow-tags` lists) sends nothing new
            if f.count >= 4, f[1] == f[3] { continue }
            let sha = String(f[1])
            out.append(sha.allSatisfy { $0 == "0" } ? .delete : await source(.rev(sha), resolveRev))
        }
        return PushHeads(sources: out)
    }

    // MARK: - The line

    enum Ref: Equatable { case rev(String), delete, unresolved(String) }

    static func source(_ r: Ref, _ resolveRev: Resolver) async -> Source {
        switch r {
        case .delete: return .delete
        case .unresolved(let why): return .unresolved(why)
        case .rev(let rev):
            guard !rev.hasPrefix("-"), let sha = await resolveRev(rev + "^{commit}"), !sha.isEmpty else { return .unresolved(rev) }
            return .commit(sha)
        }
    }

    /// What a `git push` segment pushes (nil: not a push). No refspec: `HEAD` (push.default's current/upstream branch).
    static func refs(_ c: HarnessMatcher.Command) -> [Ref]? {
        guard let g = c.git, g.sub == "push" else { return nil }
        if !c.chdirs.isEmpty || g.dirOptions { return [.unresolved("git -C")] }   // ponytail: another repository is not resolved here
        let valued: Set<String> = ["--push-option", "--repo", "--receive-pack", "--exec"]
        var delete = false, all: String?, repo = false, endOpts = false, positional: [String] = [], i = 0
        while i < g.args.count {
            let w = g.args[i], t = w.text
            i += 1
            if w.dynamic || w.pattern { return [.unresolved("argumento dinâmico")] }
            if endOpts || !t.hasPrefix("-") || t == "-" { positional.append(t); continue }
            if t == "--" { endOpts = true; continue }
            if t.hasPrefix("--") {
                let flag = String(t.prefix { $0 != "=" })
                if valued.contains(t) { if t == "--repo" { repo = true }; i += 1; continue }
                if flag == "--repo" { repo = true }
                if flag == "--delete" { delete = true }
                if ["--all", "--branches", "--mirror", "--tags"].contains(flag) { all = flag }
                continue
            }
            var rest = Substring(t.dropFirst())
            while let ch = rest.popFirst() {
                if ch == "d" { delete = true }
                if ch == "o" { if rest.isEmpty { i += 1 }; break }   // `-o <option>`
            }
        }
        // ponytail: --all/--mirror/--tags push many refs: refused here (fail-closed); the pre-push hook sees each one
        if let all { return [.unresolved(all)] }
        let specs = repo ? positional : Array(positional.dropFirst())
        if specs.isEmpty { return [delete ? .delete : .rev("HEAD")] }
        return specs.map { spec in
            let s = spec.hasPrefix("+") ? String(spec.dropFirst()) : spec
            if s == ":" { return .unresolved(":") }   // the matching branches
            if delete || s.hasPrefix(":") { return .delete }
            return .rev(String(s.prefix { $0 != ":" }))
        }
    }
}
