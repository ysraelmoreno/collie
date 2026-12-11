import Foundation
import CollieCore
import CollieProtocol

/// Per-terminal Rules.md (design 2026-12-11): the files, the composed text of a launch, `rules.get`/`rules.set` (the app's alone)
/// and what `summon --rules` hands a child.
extension CommandRouter {
    /// What one `rules.set`, `summon --rules` or the app's field may hold (the composed text is cut at `RulesComposer.limit`).
    static let rulesInputLimit = 64 * 1024

    /// `rulesInheritProject` as a bool or "true"/"false"; nil when absent.
    func rulesInherit(_ r: Request) -> Bool? {
        switch r.args["rulesInheritProject"] { case .bool(let b)?: b; case .string("true")?: true; case .string("false")?: false; default: nil }
    }

    var rulesStore: RulesStore { RulesStore(collieRoot: config.paths.root) }

    /// The text `rec` is launched with (its paddock's, the repo's, its own: `RulesComposer`), nil when there is none. A loop
    /// reviewer gets none (its text could come from the agent it judges). Known secrets are scrubbed.
    func composedRules(_ rec: TerminalRecord) async -> String? {
        guard !reviewerHooksBare(rec) else { return nil }
        let secrets = await auth.secrets()
        let root = Self.rulesRepoRoot(rec.projectRoot ?? sandboxProject(rec).path)   // the main checkout: a worktree has no such file
        let res = RulesComposer(store: rulesStore).detailed(terminal: rec, paddock: rec.paddockId, projectRoot: root,
                                                            scrub: { LotBoards.scrub($0, secrets: secrets) })
        if res.truncated {
            FileHandle.standardError.write(Data("collied: rules: \(rec.name): over \(RulesComposer.limit) bytes, the end of the rules was cut\n".utf8))
        }
        if rec.rulesInheritProject ?? true, FileManager.default.fileExists(atPath: rulesStore.repoFile(projectRoot: root).path) {
            excludeRepoRules(projectRoot: root)
        }
        return res.text
    }

    /// Where `.collie/rules.md` lives for a terminal whose project is `projectRoot`: the main checkout (the parent of the git common
    /// dir) when it is a worktree of one, else `projectRoot` itself (no git, a submodule, a bare layout).
    static func rulesRepoRoot(_ projectRoot: String) -> String {
        guard let common = SandboxInput.gitDirs(of: URL(fileURLWithPath: projectRoot)).common, common.lastPathComponent == ".git" else { return projectRoot }
        return common.deletingLastPathComponent().path
    }

    /// `.collie/rules.md` goes in the repository's local `info/exclude` (never its `.gitignore`): the file is the user's, not the repo's.
    func excludeRepoRules(projectRoot: String) {
        guard let common = SandboxInput.gitDirs(of: URL(fileURLWithPath: projectRoot)).common else { return }   // `projectRoot`: the main checkout
        do { try GitRunner.exclude(RulesStore.repoRelativePath, commonDir: common) } catch {
            FileHandle.standardError.write(Data("collied: rules: \(error.message)\n".utf8))
        }
    }

    /// The target of `rules.get`/`rules.set`: a terminal or a paddock by name or id; the pasture is `paddock` with no target or `pasture`.
    private func rulesFile(_ r: Request) throws(ProtocolError) -> URL {
        let target = str(r, "target") ?? ""
        switch str(r, "scope") {
        case "terminal"?:
            guard !target.isEmpty else { throw ProtocolError(code: .invalidArgs, message: "Missing argument 'target'") }
            if let id = UUID(uuidString: target), ws.terminals.contains(where: { $0.id == id }) { return rulesStore.terminalFile(id) }
            return rulesStore.terminalFile(try find(target).id)
        case "paddock"?:
            if target.isEmpty || target.lowercased() == "pasture" { return rulesStore.paddockFile(nil) }
            if let id = UUID(uuidString: target), ws.paddocks.contains(where: { $0.id == id }) { return rulesStore.paddockFile(id) }
            return rulesStore.paddockFile(try findPaddock(target).id)
        default: throw ProtocolError(code: .invalidArgs, message: "scope must be terminal or paddock")
        }
    }

    /// Cursor's sessionStart: the launch's composed rules, whole lines only, in what the 10 000-character `additional_context`
    /// leaves after `used` bytes (and the Shepherd's brief the hook client adds). "" when there are none or no room.
    func cursorRulesContext(_ me: TerminalRecord, used: Int) -> String {
        guard let rules = try? String(contentsOf: AgentLaunch.rulesFile(me.id, in: hooksDir), encoding: .utf8), !rules.isEmpty else { return "" }
        var room = 10_000 - used - 2 - (me.isShepherd ? AgentLaunch.delegateBrief.utf8.count + 2 : 0)
        var out: [Substring] = []
        for l in rules.split(separator: "\n", omittingEmptySubsequences: false) {
            room -= l.utf8.count + 1
            if room < 0 { break }
            out.append(l)
        }
        let text = out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "" : "\n\n" + text
    }

    /// `rules.get` / `rules.set` (admin only; routed before the terminal commands). Rules apply at the next launch.
    func rulesCommand(_ r: Request) async throws -> JSONValue {
        let file = try rulesFile(r)
        if r.command == "rules.get" { return .object(["text": .string(rulesStore.read(file))]) }
        let text = str(r, "text") ?? ""
        guard text.utf8.count <= Self.rulesInputLimit else {
            throw ProtocolError(code: .invalidArgs, message: "rules over \(Self.rulesInputLimit / 1024) KiB")
        }
        do { try rulesStore.write(text, to: file) } catch {
            throw ProtocolError(code: .internal, message: "cannot write the rules: \(error)")
        }
        return .object([:])
    }

    /// `summon --rules <text> --rules-file <path> --no-project-rules`: the child's own layer (what the Shepherd passes, never its
    /// own file) and whether it also gets the project's. `rules-file` is read only from inside the caller's project.
    func summonRulesInput(_ r: Request, allowed: URL) throws(ProtocolError) -> (text: String, inheritProject: Bool) {
        var parts: [String] = []
        if let t = str(r, "rules"), !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(t) }
        if let p = str(r, "rules-file"), !p.isEmpty {
            let base = URL(fileURLWithPath: r.cwd ?? allowed.path)
            let url = URL(fileURLWithPath: p, relativeTo: base).standardizedFileURL
            let real = SignedAppCheck.realPath(url)
            guard ProjectRoot.contains(real, root: allowed) else {
                throw ProtocolError(code: .invalidArgs, message: "--rules-file \(p) is outside your project \(allowed.path)")
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: real, isDirectory: &isDir), !isDir.boolValue,
                  let h = try? FileHandle(forReadingFrom: URL(fileURLWithPath: real)) else {
                throw ProtocolError(code: .notFound, message: "--rules-file \(p) is not a readable file")
            }
            defer { try? h.close() }
            let data = (try? h.read(upToCount: Self.rulesInputLimit + 1)) ?? Data()
            guard data.count <= Self.rulesInputLimit else {
                throw ProtocolError(code: .invalidArgs, message: "--rules-file \(p) is over \(Self.rulesInputLimit / 1024) KiB")
            }
            let text = String(decoding: data, as: UTF8.self)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(text) }
        }
        let text = parts.joined(separator: "\n\n")
        guard text.utf8.count <= Self.rulesInputLimit else {
            throw ProtocolError(code: .invalidArgs, message: "rules over \(Self.rulesInputLimit / 1024) KiB")
        }
        return (text, !flag(r, "no-project-rules"))
    }
}
