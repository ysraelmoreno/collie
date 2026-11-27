import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func aiAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func aiInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func aiRecord(_ name: String) -> TerminalRecord? { ws.terminals.first { $0.name == name } }
    func aiPlace(_ id: UUID, cwd: String, andar: UUID?) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].cwd = cwd; ws.terminals[i].andarId = andar
    }
}

private func git(_ dir: URL, _ args: String...) async throws -> String {
    let r = try await GitRunner.run(args, in: dir)
    #expect(r.status == 0, "git \(args): \(r.stderr)")
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}
/// The file `file` is in the tree of `ref`.
private func has(_ repo: URL, _ ref: String, _ file: String) async -> Bool {
    (try? await GitRunner.run(["cat-file", "-e", "\(ref):\(file)"], in: repo))?.status == 0
}
private func isWait(_ o: LaneIntegration.Outcome, naming who: String) -> Bool {
    if case .wait(let why) = o { why.contains(who) } else { false }
}

/// A daemon over a fake home with a real repository (`AndarLoopBusyTests`'s): the paddock `p` (worktree on
/// `collie/p`), its Shepherd S and the andares `a1`, `a2` (worktrees on `collie/andar/a1`, `collie/andar/a2`).
private final class Rig {
    let f: FakeHome, paths: Paths, paddock: Paddock, a1: Andar, a2: Andar
    let d: Daemon
    var s: TerminalRecord!

    init(factory: Bool = false) async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        d = try Daemon(config: testConfig(paths, UUID()))
        var p = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: SignedAppCheck.realPath(f.paddock), branch: "collie/p", baseBranch: "main")
        p.factory = factory
        paddock = p
        for dir in [f.repo, f.paddock] {
            _ = try await git(dir, "config", "user.name", "T"); _ = try await git(dir, "config", "user.email", "t@t")
        }
        let head = try await git(f.repo, "rev-parse", "HEAD")
        let repo = f.repo
        func andar(_ n: String) async throws -> Andar {
            let tree = repo.appendingPathComponent(".collie/paddocks/andar-\(n)")
            _ = try await git(repo, "worktree", "add", "-q", "-b", "collie/andar/\(n)", tree.path, head)
            return Andar(name: n, paddockId: p.id, branch: "collie/andar/\(n)", base: head, path: SignedAppCheck.realPath(tree), createdAt: Date())
        }
        a1 = try await andar("a1"); a2 = try await andar("a2")
        try await d.start()
        await d.router.aiAdd(paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: paddock.path, isShepherd: true, paddockId: paddock.id, projectRoot: paddock.path)
        await d.router.aiInsert(s)
    }
    func stop() async { await d.stop() }

    /// The loop host of the paddock (`andar` nil) or of an andar, as `runEngine` makes it.
    func host(_ andar: Andar? = nil, work: UUID = UUID()) -> RouterLoopHost {
        RouterLoopHost(router: d.router, starter: s.id, root: paths.root, work: work, paddock: paddock.id,
                       dir: URL(fileURLWithPath: andar?.path ?? paddock.path), sandbox: nil, andar: andar)
    }
    /// A lane of `work` from `tree`'s HEAD, with one commit of `file`.
    func lane(from tree: String, _ file: String, work: UUID = UUID()) async throws -> Lane {
        let dir = URL(fileURLWithPath: tree), base = try await git(dir, "rev-parse", "HEAD")
        let l = try await LaneWorktree.create(repoRoot: f.repo, base: base, work: work, task: file, host: LoopFakeHost(dir: dir))
        try await commit(file, "\(file)\n", in: l.path)
        return l
    }
    func integrate(_ i: LaneIntegrator, _ l: Lane) async throws -> LaneIntegrator.Result {
        try await i.integrate(l, title: "t", attempt: 1, tries: 3, gate: nil, gateTimeout: .seconds(60))
    }
    /// An agent summoned by S (`/bin/cat`), settled idle; `andar`: then put in that andar's worktree.
    func agent(_ name: String, in andar: Andar? = nil) async throws -> TerminalRecord {
        let a: [String: JSONValue] = ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat")]
        _ = try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: "summon", args: a), from: s.id)
        let rec = try #require(await d.router.aiRecord(name))
        let d = d
        let idle = await waitFor(10) { await d.badge(rec.id) == .idle }
        #expect(idle, "\(name) settles idle")
        if let andar { await d.router.aiPlace(rec.id, cwd: andar.path, andar: andar.id) }
        return rec
    }
    func turn(_ t: TerminalRecord) async { await d.router.asks.promptSubmitted(t.id) }
}

private func withRig(factory: Bool = false, _ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig(factory: factory)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// Andares w3-2: two integrators, two roles. An andar's loop integrates its lanes on the andar's branch, in its own
/// queue; the landing (wave 4) is the paddock's integrator, one per paddock.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarIntegratorTests {
    private func make(_ dir: URL = FileManager.default.temporaryDirectory) -> @Sendable () -> LaneIntegrator {
        { LaneIntegrator(host: LoopFakeHost(dir: dir), dir: dir) }
    }

    @Test func anAndarAndItsPaddockHaveDifferentIntegratorsEachCached() async {
        let all = PaddockIntegrators(), paddock = UUID(), andar = UUID()
        let a = await all.integrator(context: andar, make: make()), p = await all.integrator(context: paddock, make: make())
        #expect(a !== p)
        let a2 = await all.integrator(context: andar, make: make())
        #expect(a2 === a)
        let p2 = await all.integrator(context: paddock, make: make()), p3 = await all.integrator(paddock: paddock, make: make())
        #expect(p2 === p)
        #expect(p3 === p, "the paddock's, by its wrapper too")
    }

    @Test func theLandingIntegratorIsThePaddocksEvenWithAnAndarsAlready() async {
        let all = PaddockIntegrators(), paddock = UUID(), andar = UUID()
        let a = await all.integrator(context: andar, make: make())
        let landing = await all.landingIntegrator(paddock: paddock, make: make())
        #expect(landing !== a)
        let p = await all.integrator(paddock: paddock, make: make()), again = await all.landingIntegrator(paddock: paddock, make: make())
        #expect(p === landing, "one queue for the landings")
        #expect(again === landing)
    }

    @Test func anAndarLoopsIntegratorIsBornInTheAndarsWorktree() async throws {
        try await withRig { r in
            let h = r.host(r.a1)
            let i = await h.integrator(dir: URL(fileURLWithPath: r.paddock.path), work: h.work)
            #expect(i.dir.path == r.a1.path)
            let all = await r.d.router.integrators
            let ai = await all.integrator(context: r.a1.id, make: make()), pi = await all.integrator(paddock: r.paddock.id, make: make())
            #expect(ai === i)
            #expect(pi !== i)
        }
    }

    @Test func anAndarLanesMergeLandsOnTheAndarsBranchOnly() async throws {
        try await withRig { r in
            let h = r.host(r.a1)
            let i = await h.integrator(dir: URL(fileURLWithPath: r.a1.path), work: h.work)
            let l = try await r.lane(from: r.a1.path, "lane.txt", work: h.work)
            let out = try await r.integrate(i, l)
            #expect(out.outcome == .integrated, "\(out)")
            #expect(await has(r.f.repo, "collie/andar/a1", "lane.txt"))
            #expect(await !has(r.f.repo, "collie/p", "lane.txt"), "not the paddock's branch")
            #expect(await !has(r.f.repo, "collie/andar/a2", "lane.txt"), "not another andar's")
        }
    }

    @Test func adoptByAnAndarLoopNeverTouchesThePaddocksIntegratorNorTheInverse() async throws {
        try await withRig { r in
            let pw = UUID(), aw = UUID()
            let p = await r.host(work: pw).integrator(dir: URL(fileURLWithPath: r.paddock.path), work: pw)
            let a = await r.host(r.a1, work: aw).integrator(dir: URL(fileURLWithPath: r.a1.path), work: aw)
            let (w1, w2) = (await p.work, await a.work)
            #expect(w1 == pw && w2 == aw)
            let aw2 = UUID(), pw2 = UUID()
            _ = await r.host(r.a1, work: aw2).integrator(dir: URL(fileURLWithPath: r.a1.path), work: aw2)
            let w3 = await p.work
            #expect(w3 == pw, "the andar's adopt leaves the paddock's")
            _ = await r.host(work: pw2).integrator(dir: URL(fileURLWithPath: r.paddock.path), work: pw2)
            let w4 = await a.work
            #expect(w4 == aw2, "the paddock's adopt leaves the andar's")
            // and the adopted host runs it: a lane merged by the andar's integrator lands on the andar's branch
            let l = try await r.lane(from: r.a1.path, "x.txt", work: aw2)
            let lo = try await r.integrate(a, l)
            #expect(lo.outcome == .integrated, "\(lo)")
            #expect(await has(r.f.repo, "collie/andar/a1", "x.txt"))
            #expect(await !has(r.f.repo, "collie/p", "x.txt"))
        }
    }

    @Test func aPaddockTerminalInATurnDoesNotBlockTheAndarsIntegration() async throws {
        try await withRig { r in
            let x = try await r.agent("X")
            await r.turn(x)
            let ah = r.host(r.a1), ph = r.host()
            #expect(await ah.othersWorking() == nil)
            #expect(await ph.othersWorking() == "X")
            let a = await ah.integrator(dir: URL(fileURLWithPath: r.a1.path), work: ah.work)
            let p = await ph.integrator(dir: URL(fileURLWithPath: r.paddock.path), work: ph.work)
            let ao = try await r.integrate(a, try await r.lane(from: r.a1.path, "a.txt"))
            #expect(ao.outcome == .integrated, "\(ao)")
            let po = try await r.integrate(p, try await r.lane(from: r.paddock.path, "p.txt"))
            #expect(isWait(po.outcome, naming: "X"), "\(po.outcome)")
            #expect(await !has(r.f.repo, "collie/p", "p.txt"))
        }
    }

    @Test func anAndarTerminalInATurnBlocksOnlyThatAndarsIntegration() async throws {
        try await withRig { r in
            let y = try await r.agent("Y", in: r.a1)
            await r.turn(y)
            let ah = r.host(r.a1), bh = r.host(r.a2), ph = r.host()
            #expect(await ah.othersWorking() == "Y")
            #expect(await bh.othersWorking() == nil)
            #expect(await ph.othersWorking() == nil)
            let a = await ah.integrator(dir: URL(fileURLWithPath: r.a1.path), work: ah.work)
            let b = await bh.integrator(dir: URL(fileURLWithPath: r.a2.path), work: bh.work)
            let p = await ph.integrator(dir: URL(fileURLWithPath: r.paddock.path), work: ph.work)
            let ao = try await r.integrate(a, try await r.lane(from: r.a1.path, "a.txt"))
            #expect(isWait(ao.outcome, naming: "Y"), "\(ao.outcome)")
            let bo = try await r.integrate(b, try await r.lane(from: r.a2.path, "b.txt"))
            #expect(bo.outcome == .integrated, "\(bo)")
            let po = try await r.integrate(p, try await r.lane(from: r.paddock.path, "p.txt"))
            #expect(po.outcome == .integrated, "\(po)")
            #expect(await !has(r.f.repo, "collie/andar/a1", "a.txt"))
        }
    }

    @Test func anAndarsHostIsNoFactoryPaddockAndItsLandThrows() async throws {
        try await withRig(factory: true) { r in
            let pf = await r.host().factoryPaddock()
            #expect(pf, "the paddock is a factory one")
            let h = r.host(r.a1)
            let af = await h.factoryPaddock()
            #expect(!af)
            do {
                _ = try await h.land(mode: .merge, message: "m", base: nil)
                Issue.record("an andar's loop landed")
            } catch let e as ProtocolError { #expect(e.code == .unavailable, "\(e)") }
        }
    }

    @Test func aPaddockLoopsLanesStillUseThePaddocksIntegrator() async throws {
        try await withRig { r in
            let h = r.host()
            let i = await h.integrator(dir: URL(fileURLWithPath: r.paddock.path), work: h.work)
            #expect(i.dir.path == r.paddock.path)
            let all = await r.d.router.integrators
            let pi = await all.integrator(paddock: r.paddock.id, make: make()), li = await all.landingIntegrator(paddock: r.paddock.id, make: make())
            #expect(pi === i)
            #expect(li === i)
            let l = try await r.lane(from: r.paddock.path, "lane.txt", work: h.work)
            let io = try await r.integrate(i, l)
            #expect(io.outcome == .integrated, "\(io)")
            #expect(await has(r.f.repo, "collie/p", "lane.txt"))
            #expect(await !has(r.f.repo, "collie/andar/a1", "lane.txt"))
        }
    }
}
