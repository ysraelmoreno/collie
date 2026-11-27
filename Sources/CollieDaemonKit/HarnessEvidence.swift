import Foundation
import CryptoKit
import CollieCore

/// hb5 (docs/superpowers/specs/harness2/hb5.md). M8: `requireBefore` passes only on a `harness.check` that passed in this
/// terminal on the tree as it is now (`treeHash`); any edit after it is a new tree, so the check is owed again. M9: the
/// files of a turn come from the tree's state (`git status` plus a hash per file) at its start and end, not from the write
/// tools' list, so a turn that edits only through the shell (`sed -i`, codegen, `mv`) still runs `turnEnd`.
public enum HarnessEvidence {
    /// Above this many files a turn is "many": `turnEnd` `"areas"` runs `smoke` instead of picking areas.
    public static let maxTurnFiles = 500

    /// hc8: `head` is the commit (sha) the check ran on; a push must send exactly it.
    public struct Record: Sendable, Equatable {
        public var name: String, passed: Bool, treeHash: String, head: String
        public init(name: String, passed: Bool, treeHash: String, head: String = "") {
            self.name = name; self.passed = passed; self.treeHash = treeHash; self.head = head
        }
    }

    /// The last result of each check, per terminal: another terminal never inherits one. In the daemon's memory.
    public struct Store: Sendable {
        private var byTerminal: [UUID: [String: Record]] = [:]
        public init() {}
        public mutating func record(_ r: Record, for t: UUID) { byTerminal[t, default: [:]][r.name] = r }
        /// A record of `name` that passed on `tree` (nil: no tree to compare, nothing passes). hc8: with `heads` of a push,
        /// every commit it sends is the record's `head` too (`PushHeads.pushes(only:)`: fail-closed on what does not resolve).
        public func passed(_ name: String, for t: UUID, tree: String?, heads: PushHeads? = nil) -> Bool {
            guard let tree, let r = byTerminal[t]?[name], r.passed, r.treeHash == tree else { return false }
            guard let heads, heads.isPush else { return true }
            return heads.pushes(only: r.head)
        }
        public mutating func drop(_ t: UUID) { byTerminal[t] = nil }
    }

    /// Each path `git status` lists (tracked changes and untracked files, not ignored ones) → its status and content hash;
    /// hc6: plus every `skip-worktree`/`assume-unchanged` file and the untracked ones only `info/exclude` hides.
    public typealias Snapshot = [String: String]

    /// The worktree's changes against HEAD now; nil outside a repository.
    /// ponytail: hashes every dirty file each call (O(dirty bytes)); a size+mtime cache if a huge dirty tree ever shows up
    public static func snapshot(_ root: URL) async -> Snapshot? {
        // hc10: with the repo's own filter drivers off (`loopGit`), so a planted `filter.*.clean` cannot make an edit read
        // as the committed content; under the request's sandbox as before
        // hc13: `stat` as strict as git has it, whatever the repo's config says (`core.checkStat minimal` plus `touch -r`)
        let strict = ["-c", "core.checkStat=default", "-c", "core.trustctime=true", "-c", "core.fsmonitor=false"]
        guard let r = try? await RouterLoopHost.loopGit(strict + ["status", "--porcelain=v1", "-z", "--untracked-files=all"], in: root,
                                                        profile: GitRunner.sandbox, timeout: .seconds(30), cap: 8 << 20),
              r.status == 0 else { return nil }
        var out = Snapshot()
        var fields = r.stdout.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
        while let f = fields.next() {
            guard f.count > 3 else { continue }
            let xy = String(f.prefix(2)), path = String(f.dropFirst(3))
            if xy.contains("R") || xy.contains("C") { _ = fields.next() }   // the rename's source follows
            out[path] = xy + ":" + contentHash(root.appendingPathComponent(path))
        }
        // hc6: `git status` does not see a `skip-worktree`/`assume-unchanged` file (`ls-files -v` tag `S` / lowercase), nor an
        // untracked one only `.git/info/exclude` (or the global excludes) hides; both enter by content.
        // ponytail: the clean unflagged tracked files stay out (status already compared them by content); every flagged
        // file is hashed each call, a cache if a repo ever flags thousands
        // hc13: and every tracked file by content up to `maxTurnFiles` (what `stat` would not tell apart); above, the strict
        // `stat` above is all (ponytail: a size+mtime cache if a big repo ever needs it hashed)
        if let v = try? await GitRunner.run(["ls-files", "-v", "-z"], in: root, timeout: .seconds(30), cap: 8 << 20), v.status == 0 {
            let entries = v.stdout.split(separator: "\0", omittingEmptySubsequences: true).filter { $0.count > 2 }
            let all = entries.count <= maxTurnFiles
            for e in entries {
                guard let tag = e.first, all || tag == "S" || tag.isLowercase else { continue }
                let path = String(e.dropFirst(2))
                if out[path] == nil { out[path] = String(tag) + ":" + contentHash(root.appendingPathComponent(path)) }
            }
        }
        // hc12: `--directory` lists a folder no `.gitignore` covers (`.venv/`, `node_modules/` only the global excludes hide) as
        // one entry, hashed as "-", instead of every file in it (which ran past the timeout). Decision: not `--exclude-standard`,
        // which would drop again the files hc6 brings in (only `info/exclude` hides them). Limit: an edit inside a folder only
        // `info/exclude`/the global excludes hide is not seen (the sandbox is the boundary)
        if let o = try? await GitRunner.run(["ls-files", "-o", "-z", "--directory", "--exclude-per-directory=.gitignore"], in: root,
                                            timeout: .seconds(30), cap: 8 << 20), o.status == 0 {
            let listed = Array(out.keys)
            for f in o.stdout.split(separator: "\0", omittingEmptySubsequences: true) {
                let path = String(f)
                // a folder `git status` already lists file by file (untracked, not ignored) adds nothing
                if path.hasSuffix("/"), listed.contains(where: { $0.hasPrefix(path) }) { continue }
                if out[path] == nil { out[path] = "??:" + contentHash(root.appendingPathComponent(path)) }
            }
        }
        // hc12: Finder's `.DS_Store` is never the agent's edit; it stays out of the turn and the `treeHash`
        return out.filter { $0.key.split(separator: "/").last != ".DS_Store" }
    }

    /// The paths whose status or content differ between two snapshots, sorted.
    public static func changed(_ before: Snapshot, _ after: Snapshot) -> [String] {
        Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
    }

    /// The turn's files: the state diff, with the write tools' files (`hint`) first (only an order hint: a hinted file the
    /// diff does not show is left out).
    public static func turnFiles(_ before: Snapshot, _ after: Snapshot, hint: [String]) -> [String] {
        let all = changed(before, after), set = Set(all)
        let first = hint.filter { set.contains($0) }
        return first + all.filter { !first.contains($0) }
    }

    /// HEAD plus the worktree's changes (every dirty and untracked file's status and content): the same tree, the same hash.
    /// nil outside a repository. Equivalent to hashing `git diff HEAD` and the untracked files, without a diff to cap.
    public static func treeHash(_ root: URL) async -> String? {
        guard let s = await snapshot(root) else { return nil }
        let head = await resolver(root)("HEAD^{commit}") ?? ""
        let text = ([head] + s.sorted { $0.key < $1.key }.map { $0.key + "\0" + $0.value }).joined(separator: "\n")
        return hex(SHA256.hash(data: Data(text.utf8)))
    }

    /// hc8: `PushHeads`' resolver in `root`: the sha `rev` names, nil when it does not resolve (or reads as an option).
    public static func resolver(_ root: URL) -> PushHeads.Resolver {
        { rev in
            guard !rev.hasPrefix("-"), let r = try? await GitRunner.run(["rev-parse", "--verify", "--quiet", rev], in: root, timeout: .seconds(10)),
                  r.status == 0 else { return nil }
            let sha = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return sha.isEmpty ? nil : sha
        }
    }

    /// A file's SHA-256 ("-" when it cannot be read: gone, or a folder). hc10: "-" for anything but a regular file too, so a
    /// FIFO or a device is never opened (it would block).
    static func contentHash(_ f: URL) -> String {
        guard HarnessProtect.plainFile(f.path), let d = try? Data(contentsOf: f, options: .mappedIfSafe) else { return "-" }
        return hex(SHA256.hash(data: d))
    }

    private static func hex(_ d: SHA256.Digest) -> String { d.map { String(format: "%02x", $0) }.joined() }
}
