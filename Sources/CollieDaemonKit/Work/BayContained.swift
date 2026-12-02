import Foundation
import CollieCore
import CollieProtocol

/// bl-4: a bay whose work is already in the base (the owner merged it by hand, or the base fast-forwarded onto it). Computed
/// at each read, never stored (an old `Bay` record decodes as before): the bay's own commits (`base..branch`, its birth
/// sha) are not zero, and its branch tip is an ancestor of the base tip (`merge-base --is-ancestor`). A bay with no
/// commits of its own is not contained (it is the pre-check's `.empty`: a new bay is never hidden). A squash merge is
/// not contained either (the bay's commits are not ancestors of the base): the owner still sees the bay.
enum BayContained {
    /// stdout when git exits 0, nil otherwise (any failure: not contained).
    typealias Git = HarnessProtect.Git

    /// The base tip a bay lands on: the paddock's checked-out `HEAD` (`BayLandConfig` reads the rule from it and the
    /// landing lands there). A bay only lives in a worktree paddock, so no `@{upstream}` case.
    static let baseTip = "HEAD"

    static func check(bay a: Bay, baseTip: String = baseTip, git: Git) async -> Bool {
        guard !a.base.isEmpty, !a.branch.hasPrefix("-") else { return false }   // ponytail: a record without its birth sha cannot tell "had commits"
        let ref = "refs/heads/\(a.branch)"
        guard let n = await git(["rev-list", "--count", "\(a.base)..\(ref)"]).flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
              n > 0 else { return false }
        return await git(["merge-base", "--is-ancestor", ref, baseTip]) != nil
    }

    /// bl-5: the branch `check` compared against, as git names it: the paddock HEAD's branch, `HEAD` when detached or unreadable.
    static func branch(git: Git) async -> String {
        let b = await git(["rev-parse", "--abbrev-ref", baseTip])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return b.isEmpty ? baseTip : b
    }

    /// The paddock's base name for the message (`git rev-parse --abbrev-ref HEAD`), "a base" when unreadable.
    static func baseName(git: Git) async -> String {
        let b = await git(["rev-parse", "--abbrev-ref", baseTip])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return b.isEmpty || b == "HEAD" ? tr("a base", "the base") : b
    }

    /// The land refusal and the discard's reason.
    static func message(bay: String, base: String) -> String {
        tr("o trabalho da baia '\(bay)' já está em \(base): nada a aterrissar; descarte-a com `bay drop`",
           "the bay '\(bay)''s work is already in \(base): nothing to land; drop it with `bay drop`")
    }

    /// The daemon's git on the paddock's tree, short timeout: a slow git never holds the list (it reads as false).
    static func git(_ host: FieldLandHost) -> Git {
        { args in
            guard let r = try? await host.laneGit(args, stdin: nil, timeout: .seconds(5), cap: 64 * 1024, in: host.dir), r.status == 0 else { return nil }
            return r.stdout
        }
    }
}
