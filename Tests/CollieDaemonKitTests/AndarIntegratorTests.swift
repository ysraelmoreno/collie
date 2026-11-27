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
        func andar(_ n: String) async throws -> Andar {
            let tree = f.repo.appendingPathComponent(".collie/paddocks/andar-\(n)")
            _ = try await git(f.repo, "worktree", "add", "-q", "-b", "collie/andar/\(n)", tree.path, head)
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
        #expect(await all.integrator(context: andar, make: make()) === a)
        #expect(await all.integrator(context: paddock, make: make()) === p)
        #expect(await all.integrator(paddock: paddock, make: make()) === p, "the paddock's, by its wrapper too")
    }

    @Test func theLandingIntegratorIsThePaddocksEvenWithAnAndarsAlready() async {
        let all = PaddockIntegrators(), paddock = UUID(), andar = UUID()
        let a = await all.integrator(context: andar, make: make())
        let landing = await all.landingIntegrator(paddock: paddock, make: make())
        #expect(landing !== a)
        #expect(await all.integrator(paddock: paddock, make: make()) === landing, "one queue for the landings")
        #expect(await all.landingIntegrator(paddock: paddock, make: make()) === landing)
    }

    @Test func anAndarLoopsIntegratorIsBornInTheAndarsWorktree() async throws {
        try await withRig { r in
            let h = r.host(r.a1)
            let i = await h.integrator(dir: URL(fileURLWithPath: r.paddock.path), work: h.work)
            #expect(i.dir.path == r.a1.path)
            #expect(await r.d.router.integrators.integrator(context: r.a1.id, make: make()) === i)
            #expect(await r.d.router.integrators.integrator(paddock: r.paddock.id, make: make()) !== i)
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
            #expect(await p.work == pw && a.work == aw)
            let aw2 = UUID(), pw2 = UUID()
            _ = await r.host(r.a1, work: aw2).integrator(dir: URL(fileURLWithPath: r.a1.path), work: aw2)
            #expect(await p.work == pw, "the andar's adopt leaves the paddock's")
            _ = await r.host(work: pw2).integrator(dir: URL(fileURLWithPath: r.paddock.path), work: pw2)
            #expect(await a.work == aw2, "the paddock's adopt leaves the andar's")
            // and the adopted host runs it: a lane merged by the andar's integrator lands on the andar's branch
            let l = try await r.lane(from: r.a1.path, "x.txt", work: aw2)
            #expect(try await r.integrate(a, l).outcome == .integrated)
            #expect(await has(r.f.repo, "collie/andar/a1", "x.txt") && !has(r.f.repo, "collie/p", "x.txt"))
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
            #expect(try await r.integrate(a, try await r.lane(from: r.a1.path, "a.txt")).outcome == .integrated)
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
            #expect(await bh.othersWorking() == nil && ph.othersWorking() == nil)
            let a = await ah.integrator(dir: URL(fileURLWithPath: r.a1.path), work: ah.work)
            let b = await bh.integrator(dir: URL(fileURLWithPath: r.a2.path), work: bh.work)
            let p = await ph.integrator(dir: URL(fileURLWithPath: r.paddock.path), work: ph.work)
            let ao = try await r.integrate(a, try await r.lane(from: r.a1.path, "a.txt"))
            #expect(isWait(ao.outcome, naming: "Y"), "\(ao.outcome)")
            #expect(try await r.integrate(b, try await r.lane(from: r.a2.path, "b.txt")).outcome == .integrated)
            #expect(try await r.integrate(p, try await r.lane(from: r.paddock.path, "p.txt")).outcome == .integrated)
            #expect(await !has(r.f.repo, "collie/andar/a1", "a.txt"))
        }
    }

    @Test func anAndarsHostIsNoFactoryPaddockAndItsLandThrows() async throws {
        try await withRig(factory: true) { r in
            #expect(await r.host().factoryPaddock(), "the paddock is a factory one")
            let h = r.host(r.a1)
            #expect(await !h.factoryPaddock())
            do {
                _ = try await h.land(mode: .merge, message: "m", base: nil)
                Issue.record("an andar's loop landed")
            } catch { #expect(error.code == .unavailable, "\(error)") }
        }
    }

    @Test func aPaddockLoopsLanesStillUseThePaddocksIntegrator() async throws {
        try await withRig { r in
            let h = r.host()
            let i = await h.integrator(dir: URL(fileURLWithPath: r.paddock.path), work: h.work)
            #expect(i.dir.path == r.paddock.path)
            #expect(await r.d.router.integrators.integrator(paddock: r.paddock.id, make: make()) === i)
            #expect(await r.d.router.integrators.landingIntegrator(paddock: r.paddock.id, make: make()) === i)
            let l = try await r.lane(from: r.paddock.path, "lane.txt", work: h.work)
            #expect(try await r.integrate(i, l).outcome == .integrated)
            #expect(await has(r.f.repo, "collie/p", "lane.txt") && !has(r.f.repo, "collie/andar/a1", "lane.txt"))
        }
    }
}
