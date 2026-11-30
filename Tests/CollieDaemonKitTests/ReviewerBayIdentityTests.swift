import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func rbAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func rbRecord(_ id: UUID) -> TerminalRecord? { ws.terminals.first { $0.id == id } }
    func rbBay(_ name: String) -> Bay? { ws.bays.first { $0.name == name } }
    func rbIsReviewer(_ id: UUID) -> Bool { loopReviewers.contains(id) }
    func rbReviewers() -> Set<UUID> { loopReviewers }
    func rbSummoning(_ bay: UUID) -> Int { baySummoning[bay] ?? 0 }
    func rbTerminals() -> [TerminalRecord] { ws.terminals }
}

/// lf-1: a sandboxed daemon over a fake home with a real repository, the paddock `p` on record, its Shepherd S
/// (launched for real, as the loop's starter) and the hosts of the paddock's loop (`base`) and of a bay's loop.
private final class Rig {
    let f: FakeHome, d: Daemon, paddock: Paddock, starter = UUID()
    var scratches: [URL] = []

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        var c = testConfig(Paths(root: f.collie)); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        await d.router.rbAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        _ = try await d.router.launch(TerminalRecord(id: starter, name: "S", preset: .shell, command: nil, cwd: path,
                                                     isShepherd: true, paddockId: paddock.id, projectRoot: path))
    }
    deinit { for s in scratches { WorkLoop.dropScratch(s) } }

    /// The bay `name`, made by S's own `bay.new` (a real worktree, so `bay drop` can take it).
    func newBay(_ name: String) async throws -> Bay {
        _ = try await d.router.shepherd(Request(id: "b", terminalId: starter.uuidString, command: "bay.new", args: ["name": .string(name)]), from: starter)
        return try #require(await d.router.rbBay(name))
    }
    func host(_ bay: Bay?) -> RouterLoopHost {
        var h = RouterLoopHost(router: d.router, starter: starter, root: f.collie, work: UUID(), paddock: paddock.id,
                               dir: URL(fileURLWithPath: bay?.path ?? f.paddock.path), sandbox: (f.home, "/bin/zsh"))
        h.bay = bay
        return h
    }
    /// The loop's real `summonReviewer` on `host`, in a fresh scratch folder.
    func reviewer(_ name: String, _ host: RouterLoopHost) async throws -> (id: UUID, scratch: URL) {
        let scratch = try #require(WorkLoop.reviewScratch(name, in: host.reviewRoot))
        scratches.append(scratch)
        var loop = WorkLoopState(); loop.preset = "shell"
        let id = try await host.summonReviewer(name: name, for: Work(title: "W", terminalId: starter), loop: loop, cwd: scratch)
        return (id, scratch)
    }
    func call(_ cmd: String, _ args: [String: JSONValue]) async -> Response {
        do { return Response(id: "m", ok: true, result: try await d.router.shepherd(Request(id: "m", terminalId: starter.uuidString, command: cmd, args: args), from: starter)) }
        catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
}

@Suite(.serialized) struct ReviewerBayIdentityTests {
    /// A bay loop's reviewer stands in the bay (its `bayId`, the bay's paddock) and nothing else changes: its folder is
    /// the scratch (never the bay's worktree), it is a marked reviewer, sandboxed strict.
    @Test func bayLoopReviewerIsBornInTheBay() async throws {
        let r = try await Rig()
        let bay = try await r.newBay("gen")
        let (id, scratch) = try await r.reviewer("w-gen-t1-testes-rev", r.host(bay))
        let rec = try #require(await r.d.router.rbRecord(id))
        #expect(rec.bayId == bay.id)
        #expect(rec.paddockId == bay.paddockId && rec.paddockId == r.paddock.id)
        #expect(rec.cwd == SignedAppCheck.realPath(scratch))
        #expect(rec.cwd != SignedAppCheck.realPath(URL(fileURLWithPath: bay.path)))
        #expect(await r.d.router.rbIsReviewer(id))
        #expect(await r.d.router.loopAgentSandboxed(id, strict: true))
        #expect(await r.d.router.contextId(of: rec) == bay.id)
        await r.d.router.loopDismiss(id)
    }

    /// The paddock's own loop (no bay): its reviewer stays without `bayId`, in the paddock's context.
    @Test func baseLoopReviewerHasNoBay() async throws {
        let r = try await Rig()
        let (id, _) = try await r.reviewer("w-base-t1-testes-rev", r.host(nil))
        let rec = try #require(await r.d.router.rbRecord(id))
        #expect(rec.bayId == nil)
        #expect(await r.d.router.contextId(of: rec) == r.paddock.id)
        #expect(await r.d.router.rbIsReviewer(id))
        await r.d.router.loopDismiss(id)
    }

    /// Two loops at once (the paddock's and a bay's): each reviewer in its own loop's context; the paddock's tab lists
    /// no reviewer of the bay, and the bay's none of the paddock.
    @Test func twoLoopsKeepEachReviewerInItsContext() async throws {
        let r = try await Rig()
        let bay = try await r.newBay("gen")
        let (base, _) = try await r.reviewer("w-base-t1-seguranca-rev", r.host(nil))
        let (inBay, _) = try await r.reviewer("w-gen-t1-seguranca-rev", r.host(bay))
        let all = await r.d.router.rbTerminals()
        var ctx: [UUID: Set<UUID>] = [:]
        for t in all { if let c = await r.d.router.contextId(of: t) { ctx[c, default: []].insert(t.id) } }
        #expect(ctx[r.paddock.id]?.contains(base) == true)
        #expect(ctx[r.paddock.id]?.contains(inBay) == false)
        #expect(ctx[bay.id] == [inBay])
        await r.d.router.loopDismiss(base); await r.d.router.loopDismiss(inBay)
    }

    /// `bay drop` with a live reviewer of the bay's loop: the reviewer goes with it, no error, the paddock's stays.
    @Test func bayDropTakesItsReviewerAndLeavesTheBase() async throws {
        let r = try await Rig()
        let bay = try await r.newBay("gen")
        let (base, _) = try await r.reviewer("w-base-t1-testes-rev", r.host(nil))
        let (inBay, _) = try await r.reviewer("w-gen-t1-testes-rev", r.host(bay))
        let out = await r.call("bay.drop", ["name": .string("gen")])
        #expect(out.ok, "\(out)")
        #expect(await r.d.router.rbRecord(inBay) == nil)
        #expect(await r.d.router.rbRecord(base) != nil)
        #expect(await r.d.router.rbTerminals().allSatisfy { $0.bayId != bay.id })
        await r.d.router.loopDismiss(base)
    }

    /// A bay's reviewer is never "a terminal of the bay in a turn": `bayBusy` and the bay loop's `loopReaching` leave it
    /// out, and the paddock's `fieldPaddockBusy` never sees it either.
    @Test func reviewerNeverMakesTheBayBusy() async throws {
        let r = try await Rig()
        let bay = try await r.newBay("gen")
        let (id, _) = try await r.reviewer("w-gen-t1-testes-rev", r.host(bay))
        let all = await r.d.router.rbTerminals()
        let reviewers = await r.d.router.rbReviewers()
        #expect(!CommandRouter.loopReaching(all, paddock: r.paddock.id, starter: r.starter, dir: URL(fileURLWithPath: bay.path), bay: bay.id, reviewers: reviewers).contains { $0.id == id })
        #expect(!CommandRouter.loopReaching(all, paddock: r.paddock.id, starter: r.starter, dir: r.f.paddock, reviewers: reviewers).contains { $0.id == id })
        #expect(await r.d.router.bayBusy(bayId: bay.id, shepherd: nil) == nil)
        #expect(await r.d.router.fieldPaddockBusy(paddock: r.paddock.id, dir: r.f.paddock, shepherd: nil) == nil)
        await r.d.router.loopDismiss(id)
    }

    /// The reviewer never claims the bay as the agent does (`claimForSummon`): nothing left marked summoning, and a bay
    /// whose worktree is no longer intact (`bayIntact` false: a symlink now) still gets its reviewer, which never
    /// enters it. A bay no longer on record refuses it at the launch (x4), so no reviewer is left orphaned.
    @Test func reviewerNeverClaimsTheBay() async throws {
        let r = try await Rig()
        let bay = try await r.newBay("gen")
        // the worktree swapped for a symlink (to a folder outside it): the bay still on record, no longer intact
        try FileManager.default.removeItem(atPath: bay.path)
        try FileManager.default.createSymbolicLink(atPath: bay.path, withDestinationPath: r.f.other.path)
        #expect(!LaneWorktree.bayIntact(bay, head: true))
        let (id, scratch) = try await r.reviewer("w-gen-t1-testes-rev", r.host(bay))
        let rec = try #require(await r.d.router.rbRecord(id))
        #expect(rec.bayId == bay.id)
        #expect(rec.cwd == SignedAppCheck.realPath(scratch))
        #expect(await r.d.router.rbSummoning(bay.id) == 0)
        await r.d.router.loopDismiss(id)
        let gone = Bay(name: "gone", paddockId: r.paddock.id, branch: "collie/bay/gone", base: "main",
                       path: r.f.repo.appendingPathComponent(".collie/paddocks/bay-gone").path, createdAt: Date())
        await #expect(throws: ProtocolError.self) { _ = try await r.reviewer("w-gone-t1-testes-rev", r.host(gone)) }
        #expect(await r.d.router.rbTerminals().allSatisfy { $0.bayId != gone.id })
    }
}
