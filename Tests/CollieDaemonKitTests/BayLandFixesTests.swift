import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// bl-5 (docs/superpowers/specs/bay-land-ux/bl-5.md): `.contained` is the first land block, its text names the base branch
/// the detection used; `factory bait run` from a bay's worktree copies its paddock's HEAD.

@discardableResult
private func git(_ dir: URL, _ args: String...) async throws -> String {
    let r = try await GitRunner.run(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args, in: dir)
    #expect(r.status == 0, "git \(args): \(r.stderr)")
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func gitOf(_ dir: URL) -> BayContained.Git {
    { args in
        guard let r = try? await GitRunner.run(args, in: dir), r.status == 0 else { return nil }
        return r.stdout
    }
}

/// A repo with `main`, a paddock worktree `collie/p` (a strict `collie-work.json` committed) and a bay worktree cut from it.
private struct Tree {
    let top: URL, root: URL, pd: URL, bd: URL
    init() async throws {
        top = FileManager.default.temporaryDirectory.appendingPathComponent("blf-\(UUID().uuidString)").resolvingSymlinksInPath()
        root = top.appendingPathComponent("repo")
        pd = root.appendingPathComponent(".collie/paddocks/p"); bd = root.appendingPathComponent(".collie/paddocks/bay-a")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(root, "add", "."); try await git(root, "commit", "-qm", "init")
        try await git(root, "worktree", "add", "-q", "-b", "collie/p", pd.path)
        try #"{ "version": 1, "gate": "exit 1" }"#.write(to: pd.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
        try await git(pd, "add", "."); try await git(pd, "commit", "-qm", "strict")
        try await git(pd, "worktree", "add", "-q", "-b", "collie/bay/a", bd.path)
    }
    func remove() { try? FileManager.default.removeItem(at: top) }
}

@Suite struct BayLandFixesTests {
    private func blockedContained() -> BayLandBlock? {
        BayLandBlock.reason(state: .bloqueado, hasRule: false, failed: "testes: test_x", commits: 2, contained: true, base: "feat/trust")
    }

    @Test func aContainedBlockedBayIsContainedInPortuguese() {
        let b = blockedContained()
        #expect(b == .contained("feat/trust") && b?.kind == "contained")
        L10n.$override.withValue(.pt) {
            #expect(b?.short == "o trabalho dessa baia já está em feat/trust")
            #expect(b?.message(paddockPath: "/r/p", branch: "main") == b?.short)
        }
    }

    @Test func aContainedBlockedBayIsContainedInEnglish() {
        L10n.$override.withValue(.en) {
            #expect(blockedContained()?.short == "this bay's work is already in feat/trust")
        }
    }

    @Test func containedWinsInEveryNonFinalState() {
        for s in [Bay.State.ativo, .pronto, .verificando, .bloqueado] {
            #expect(BayLandBlock.reason(state: s, hasRule: false, checking: true, failed: "x", commits: 0, contained: true) == .contained("HEAD"), "\(s)")
        }
    }

    @Test func aBayNotContainedKeepsTheOtherOrder() {
        #expect(BayLandBlock.reason(state: .ativo, hasRule: false, commits: 0) == .notReady)
        #expect(BayLandBlock.reason(state: .pronto, hasRule: false, checking: true, commits: 0) == .noLandRule)
        #expect(BayLandBlock.reason(state: .bloqueado, hasRule: true, checking: true, failed: "x") == .precheckPending)
        #expect(BayLandBlock.reason(state: .bloqueado, hasRule: true, failed: "x", commits: 0) == .precheckFailed("x"))
        #expect(BayLandBlock.reason(state: .pronto, hasRule: true, commits: 0) == .empty)
        #expect(BayLandBlock.reason(state: .pronto, hasRule: true, commits: 1) == nil)
    }

    @Test func theBaseNameIsThePaddockHeadsBranchOrHEADWhenDetached() async throws {
        let t = try await Tree()
        defer { t.remove() }
        #expect(await BayContained.branch(git: gitOf(t.pd)) == "collie/p")
        try await git(t.pd, "checkout", "-q", "--detach")
        #expect(await BayContained.branch(git: gitOf(t.pd)) == "HEAD")
    }

    @Test func theBaitRunFromABayCopiesThePaddocksHead() async throws {
        let t = try await Tree()
        defer { t.remove() }
        try #"{ "version": 1, "gate": "exit 0" }"#.write(to: t.bd.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
        try await git(t.bd, "add", "."); try await git(t.bd, "commit", "-qm", "frouxo")
        let paddock = Paddock(id: UUID(), name: "p", repoRoot: t.root.path, path: t.pd.path, branch: "collie/p", baseBranch: "main")
        let bay = Bay(name: "a", paddockId: paddock.id, branch: "collie/bay/a", base: try await git(t.pd, "rev-parse", "HEAD"),
                      path: t.bd.path, createdAt: Date())
        let paddockHead = try await git(t.pd, "rev-parse", "HEAD"), bayHead = try await git(t.bd, "rev-parse", "HEAD")
        #expect(paddockHead != bayHead)
        #expect(await FactoryBaitRun.baitBase(root: t.bd, bays: [bay], paddocks: [paddock]) == paddockHead)
        // outside a bay: the root's own HEAD, as before
        #expect(await FactoryBaitRun.baitBase(root: t.pd, bays: [bay], paddocks: [paddock]) == paddockHead)
        #expect(await FactoryBaitRun.baitBase(root: t.bd) == bayHead)
    }
}
