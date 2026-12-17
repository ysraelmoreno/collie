import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func fabLandAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func fabLandInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func fabLandBay(_ name: String) -> Bay? { ws.bays.first { $0.name == name } }
    func fabLandRunner(_ r: any BayCheckRunner) { bayCheckRunner = r }
}

private final class CountingRunner: BayCheckRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    let status: Int32
    init(status: Int32) { self.status = status }
    var calls: Int { lock.withLock { n } }
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        lock.withLock { n += 1 }
        return ProcessResult(status: status, stdout: status == 0 ? "ok" : "FAIL", stderr: "", truncated: false)
    }
}

private let landConfig = #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"}}}"#

private final class LandRig: @unchecked Sendable {
    let f: FakeHome, paddock: Paddock, d: Daemon
    var bay: BayRef!

    init(base config: String, runner: CountingRunner) async throws {
        f = try FakeHome(git: true, socket: false)
        d = try Daemon(config: testConfig(Paths(root: f.collie), UUID()))
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.fabLandAdd(paddock)
        await d.router.fabLandRunner(runner)
        let path = SignedAppCheck.realPath(f.paddock)
        let s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.fabLandInsert(s)
        try commit("collie-work.json", config, in: f.paddock)
        _ = try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: "bay.new", args: ["name": .string("x")]), from: s.id)
        let made = try #require(await d.router.fabLandBay("x"))
        var starter = TerminalRecord(id: UUID(), name: "p-x", preset: .shell, command: nil, cwd: made.path, isShepherd: true, paddockId: paddock.id,
                                     projectRoot: made.path)
        starter.bayId = made.id
        await d.router.fabLandInsert(starter)
        bay = BayRef(id: made.id, name: made.name, path: made.path, starter: starter.id)
    }

    var bayDir: URL { URL(fileURLWithPath: bay.path) }
    func status(_ s: FabRunState.Status) async { await d.router.fabState.update("f") { $0.status = s } }
    func land() async -> LandOutcome { await d.router.fabLand(bay, flow: "f") }
    func head() async throws -> String {
        try await GitRunner.run(["rev-parse", "HEAD"], in: f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func stop() async { await d.stop() }
}

private func withLandRig(base: String = landConfig, runner: CountingRunner, _ body: (LandRig) async throws -> Void) async throws {
    let r = try await LandRig(base: base, runner: runner)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private func blocked(_ o: LandOutcome) -> Bool { if case .blocked = o { true } else { false } }

private func task(_ id: String, needs: [String] = [], check: String? = nil) -> FabStep {
    FabStep(id: id, needs: needs, kind: .task(agent: "claude", spec: "\(id).md", scope: [], check: check, produces: nil, delegate: nil))
}

private struct RunRig {
    let dir: URL, state: FabState, host: FabFakeHost, runner: FabRunner
    init() async {
        dir = URL(fileURLWithPath: "/tmp/collie-fabland-\(UUID().uuidString.prefix(8))")
        state = FabState(dir: dir, now: { Date() })
        await state.load()
        host = FabFakeHost()
        runner = FabRunner(state: state, host: host, clock: ManualClock())
    }
    func run(_ steps: [FabStep]) async {
        await runner.start("f", doc: FabDoc(name: "F", steps: steps), cwd: "/p")
        await runner.add("f", FabItem(id: "i1"))
    }
    func ended() async -> FabRunState {
        while true {
            let v = await state.version("f")
            if let r = await state.get("f"), !r.items.isEmpty,
               r.items.allSatisfy({ [.done, .failed, .blocked, .human].contains($0.phase) }) { return r }
            _ = await state.changed("f", since: v)
        }
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

@Suite(.serialized) struct FabLandTests {
    @Test func humanEsperaOAllow() async throws {
        let r = await RunRig(); defer { r.cleanup() }
        await r.host.answering([true], hold: true)
        await r.run([task("build"), FabStep(id: "ok", needs: ["build"], kind: .human), FabStep(id: "ship", needs: ["ok"], kind: .land)])
        await r.host.humansAsked.wait(for: 1)
        #expect(await r.host.landed == 0)
        #expect(await r.state.get("f")?.items.first?.phase == .running)
        await r.host.releaseHuman()
        let s = await r.ended()
        #expect(s.items[0].phase == .done)
        #expect(await r.host.asked == ["ok"])
        #expect(await r.host.landed == 1)
        #expect(await r.host.summaries.first?.contains(tr("aprovação", "approval")) == true)
    }

    @Test func negarVoltaAoGotoOuParaItem() async throws {
        let back = await RunRig(); defer { back.cleanup() }
        await back.host.answering([false, true])
        await back.run([task("build"), FabStep(id: "ok", needs: ["build"], kind: .human, onFail: FabFail(goto: "build", max: .count(1), then: .stop)),
                        FabStep(id: "ship", needs: ["ok"], kind: .land)])
        let s = await back.ended()
        #expect(s.items[0].phase == .done)
        #expect(await back.host.tasks == ["i1/build", "i1/build"])
        #expect(await back.host.asked == ["ok", "ok"])
        #expect(s.items[0].loops["ok>build"] == 1)

        let end = await RunRig(); defer { end.cleanup() }
        await end.host.answering([false])
        await end.run([task("build"), FabStep(id: "ok", needs: ["build"], kind: .human), FabStep(id: "ship", needs: ["ok"], kind: .land)])
        let e = await end.ended()
        #expect(e.items[0].phase == .failed)
        #expect(await end.host.landed == 0)

        let m = FabMachine(doc: FabDoc(name: "F", steps: [task("a"), FabStep(id: "h", needs: ["a"], kind: .human, onFail: FabFail(goto: "a"))]))
        var (c, fx) = m.start(item: FabItemInput(id: "i"))
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.setStatus(.needsHuman), .askHuman("h")])
        (c, fx) = m.step(c, .humanDenied)
        #expect(fx == [.runTask("a"), .setStatus(.inProgress)])
        #expect(c.phase == .running && c.loops["h>a"] == 1)
    }

    @Test func landUsaRegrasDaBase() async throws {
        let runner = CountingRunner(status: 0)
        try await withLandRig(base: #"{"smoke":"echo smoke"}"#, runner: runner) { r in
            try r.commit("collie-work.json", landConfig, in: r.bayDir)
            try r.commit("x.txt", "x\n", in: r.bayDir)
            await r.status(.running)
            let before = try await r.head()
            let out = await r.land()
            #expect(blocked(out), "\(out)")
            #expect(try await r.head() == before)
            #expect(runner.calls == 0)
        }
    }

    @Test func landRefazSeABaseMexeu() async throws {
        let r = await RunRig(); defer { r.cleanup() }
        await r.host.landing([.redo, .landed(String(repeating: "b", count: 40))])
        await r.run([task("build"), FabStep(id: "ship", needs: ["build"], kind: .land)])
        let s = await r.ended()
        #expect(s.items[0].phase == .done)
        #expect(await r.host.landed == 2)

        let moving = await RunRig(); defer { moving.cleanup() }
        await moving.host.landing([.redo, .redo, .redo])
        await moving.run([task("build"), FabStep(id: "ship", needs: ["build"], kind: .land)])
        let m = await moving.ended()
        #expect(m.items[0].phase == .failed)
        #expect(await moving.host.landed == FabRunner.landRedo + 1)
        #expect(await moving.host.asked == ["ship"])
    }

    @Test func landBloqueadoPeloPreTeste() async throws {
        let runner = CountingRunner(status: 1)
        try await withLandRig(runner: runner) { r in
            try r.commit("x.txt", "x\n", in: r.bayDir)
            await r.status(.running)
            let before = try await r.head()
            let out = await r.land()
            #expect(blocked(out), "\(out)")
            #expect(try await r.head() == before)
            #expect(runner.calls >= 1)
        }

        let run = await RunRig(); defer { run.cleanup() }
        await run.host.landing([.blocked("tests red"), .blocked("tests red")])
        await run.run([task("build"), FabStep(id: "ship", needs: ["build"], kind: .land, onFail: FabFail(goto: "build", max: .count(1), then: .stop))])
        let s = await run.ended()
        #expect(s.items[0].phase == .failed)
        #expect(await run.host.landed == 2)
        #expect(await run.host.given[1]?.contains("tests red") == true)
    }

    @Test func landNuncaSemAllowDoFluxo() async throws {
        let runner = CountingRunner(status: 0)
        try await withLandRig(runner: runner) { r in
            try r.commit("x.txt", "x\n", in: r.bayDir)
            let before = try await r.head()
            await r.status(.awaitingAllow)
            #expect(blocked(await r.land()))
            #expect(try await r.head() == before)
            #expect(runner.calls == 0)
            await r.status(.running)
            let out = await r.land()
            guard case .landed(let sha) = out else {
                Issue.record("not landed: \(out)")
                return
            }
            let after = try await r.head()
            #expect(after != before && after == sha)
        }

        let run = await RunRig(); defer { run.cleanup() }
        await run.host.answering([true], hold: true)
        await run.run([task("build"), FabStep(id: "ok", needs: ["build"], kind: .human), FabStep(id: "ship", needs: ["ok"], kind: .land)])
        await run.host.humansAsked.wait(for: 1)
        await run.state.update("f") { $0.status = .awaitingAllow }
        await run.host.releaseHuman()
        let s = await run.ended()
        #expect(s.items[0].phase == .failed)
        #expect(await run.host.landed == 0)
        #expect(s.items[0].events.contains { $0.text == "land ship without allow" })
    }

    @Test func juizSozinhoLiberaLandMasFicaMarcado() async throws {
        let ok = FabStep(id: "ok", needs: ["build"], kind: .decide(check: nil, criterion: "cumpre", judge: nil))
        let ship = FabStep(id: "ship", needs: ["ok"], kind: .land)
        let r = await RunRig(); defer { r.cleanup() }
        await r.run([task("build"), ok, ship])
        let s = await r.ended()
        #expect(s.items[0].phase == .done)
        #expect(await r.host.judged == ["judge ok"])
        #expect(await r.host.landed == 1)
        #expect(s.items[0].events.contains { $0.text == "land ship judge-only" })

        let checked = FabDoc(name: "F", steps: [task("build", check: "make test"), ok, ship])
        #expect(!FabJudge.judgeOnly(checked, "ship"))
        #expect(FabJudge.judgeOnly(FabDoc(name: "F", steps: [task("build"), ok, ship]), "ship"))
        #expect(!FabJudge.judgeOnly(FabDoc(name: "F", steps: [task("build"), FabStep(id: "h", needs: ["build"], kind: .human), FabStep(id: "ship", needs: ["h"], kind: .land)]), "ship"))
    }

    @Test func cartaoHumanoSemSempre() async throws {
        let p = Paddock(id: UUID(), name: "p", repoRoot: "/r", path: "/r/p", branch: "collie/p", baseBranch: "main")
        let card = CommandRouter.fabHumanCard(flow: "f", step: "ok", summary: "\u{1b}[31mlinha\nnova", bay: "fab-x", paddock: p)
        #expect(card.kind == .confirm && card.app == CommandRouter.fabHumanApp)
        #expect(card.command == nil && card.by == nil)
        #expect(card.call?.contains("\u{1b}") == false && card.call?.contains("\n") == false)
        #expect(card.call?.contains("ok") == true)
    }
}
