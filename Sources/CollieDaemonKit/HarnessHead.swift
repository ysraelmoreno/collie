import Foundation
import CollieCore
import CollieProtocol

/// ha-2/ha-3 (docs/superpowers/specs/harness-adopt/): the harness in force is the `collie-work.json` committed at the HEAD
/// of the terminal's worktree. There is no base outside the worktree and no adoption: a commit is what changes it. Old
/// files left in the daemon's folder by hb1 are ignored (never read, never deleted).
extension CommandRouter {
    /// HEAD's `collie-work.json` (the committed one): its read, the commit and the file's bytes. No repository or no
    /// HEAD is no file.
    static func harnessHead(root: URL) async -> (loaded: HarnessHook.Loaded, sha: String?, data: Data?) {
        guard let h = try? await GitRunner.run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: root, timeout: .seconds(10)),
              h.status == 0 else { return (.file(nil), nil, nil) }
        let sha = h.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let file = await WorkConfigFile.read(base: sha, dir: root)
        let data: Data? = if case .loaded(let d) = file { d } else { nil }
        switch WorkConfigFile.parsed(file) {
        case .success(let c): return (.file(c), sha, data)
        case .failure(let e): return (.unreadable(e.message), sha, nil)
        }
    }

    /// ha-2: the harness `t` applies (the hooks, `harness explain`, `work config`): the `collie-work.json` committed at the
    /// HEAD of the terminal's worktree (`root`: the bay's for a bay's terminal, the paddock's otherwise), read at every
    /// check. No pin is read, seeded or written; a HEAD with no harness is no harness.
    func harnessLoaded(_ t: TerminalRecord, root: URL) async -> (loaded: HarnessHook.Loaded, sha: String?) {
        let head = await Self.harnessHead(root: root)
        return (head.loaded, head.sha)
    }
}
