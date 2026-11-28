import Foundation
import CollieCore
import CollieProtocol

/// l4-3: an andar's landing applied by `mode` in a worktree sitting clean at `base` (the pre-check's temporary one; l4-4
/// reuses it in the paddock). The same git sequence `PaddockManager.land` runs per mode, through the daemon's git
/// (`laneGit`). A conflict is never resolved: no `-X ours/theirs`, no `rerere`, no file edited; the operation is aborted.
/// Decision: the commit's author/committer are the daemon's fixed identity (`-c user.name/-c user.email`), but its
/// dates are git's own: `laneGit` takes no environment for `GIT_*_DATE`, and the tree hash (what l4-4 compares) does
/// not depend on them.
enum AndarMergeSim {
    enum Applied: Sendable, Equatable {
        case applied(tree: String, commit: String)
        /// `rev-list --count base..andarHead` is 0: nothing to land.
        case nothing
        /// The unmerged files, sorted, at most `maxFiles` plus "and N more". The worktree is back clean.
        case conflict(files: [String])
        /// git failed without a conflict (a bad sha, a commit refused).
        case failed(String)
    }

    static let maxFiles = 50
    static let identity = ["-c", "user.name=Collie", "-c", "user.email=collie@localhost", "-c", "commit.gpgsign=false"]

    static func apply(mode: LandMode, in dir: URL, base: String, andarHead: String, message: String, host: some LoopHost) async -> Applied {
        func git(_ args: [String]) async -> ProcessResult? { try? await host.laneGit(identity + args, in: dir) }
        func out(_ r: ProcessResult?) -> String? { r?.status == 0 ? r?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
        func why(_ r: ProcessResult?) -> String {
            HarnessHook.clean(((r?.stderr.isEmpty ?? true) ? r?.stdout : r?.stderr)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "git did not run", 300)
        }
        let count = await git(["rev-list", "--count", "\(base)..\(andarHead)"])
        guard let n = out(count) else { return .failed(why(count)) }
        if n == "0" { return .nothing }
        let steps: [[String]], abort: [String]
        switch mode {
        case .merge: steps = [["merge", "--no-ff", "--no-edit", "-m", message, andarHead]]; abort = ["merge", "--abort"]
        // a squash leaves no MERGE_HEAD; reset restores the clean tree
        case .squash: steps = [["merge", "--squash", andarHead], ["commit", "-q", "-m", message]]; abort = ["reset", "-q", "--hard", "HEAD"]
        case .rebase: steps = [["checkout", "-q", "--detach", andarHead], ["rebase", "-q", "--no-autostash", base]]; abort = ["rebase", "--abort"]
        case .pr: return .failed("mode pr is not simulated")
        }
        let before = out(await git(["rev-parse", "HEAD"]))
        for step in steps {
            let r = await git(step)
            guard r?.status != 0 else { continue }
            let files = (out(await git(["diff", "--name-only", "--diff-filter=U"])) ?? "").split(separator: "\n").map(String.init).sorted()
            _ = await git(abort)
            // l4-8: a step that failed after making its commit (a hook's refusal) is undone here, only when HEAD is that
            // commit: its parents exactly `before` (and `andarHead` for a merge), the daemon's identity and this apply's
            // message. A commit of anyone else (the owner's, in the paddock meanwhile) does not match and is never reset.
            if mode != .rebase, let before, let now = out(await git(["rev-parse", "HEAD"])), now != before,
               let made = out(await git(["log", "-1", "--format=%P%n%ae%n%B", now])) {
                let parents = mode == .merge ? "\(before) \(andarHead)" : before
                if made == [parents, "collie@localhost", message.trimmingCharacters(in: .whitespacesAndNewlines)].joined(separator: "\n") {
                    _ = await git(["reset", "-q", "--hard", before])
                }
            }
            if files.isEmpty { return .failed(why(r)) }
            let more = files.count - maxFiles
            return .conflict(files: more > 0 ? Array(files.prefix(maxFiles)) + [tr("e mais \(more)", "and \(more) more")] : files)
        }
        let tree = await git(["rev-parse", "HEAD^{tree}"]), commit = await git(["rev-parse", "HEAD"])
        guard let t = out(tree), let c = out(commit) else { return .failed(why(tree)) }
        return .applied(tree: t, commit: c)
    }
}
