import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func task(_ id: String) -> FabStep {
    FabStep(id: id, kind: .task(agent: "claude", spec: "\(id).md", scope: [], check: nil, produces: nil, delegate: nil))
}

private struct Rig {
    let dir: URL, state: FabState, host: FabFakeHost, runner: FabRunner, clock: ManualClock, source: FabFakeSource
    init(dir given: URL? = nil, clock: ManualClock = ManualClock(), source: FabFakeSource = FabFakeSource()) async {
        dir = given ?? URL(fileURLWithPath: "/tmp/collie-fabcont-\(UUID().uuidString.prefix(8))")
        state = FabState(dir: dir, now: { Date() })
        await state.load()
        host = FabFakeHost()
        self.clock = clock
        self.source = source
        runner = FabRunner(state: state, host: host, clock: clock)
    }
    var feed: FabFeed { FabFeed(source: source, accept: FabAccept(unverified: true), query: "q", poll: .seconds(45)) }
    func settled(_ flow: String, _ ok: (FabRunState) -> Bool) async -> FabRunState {
        while true {
            let v = await state.version(flow)
            if let r = await state.get(flow), ok(r) { return r }
            _ = await state.changed(flow, since: v)
        }
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

private func doc(daily: String? = nil) -> FabDoc {
    FabDoc(name: "F", budget: FabBudget(daily: daily), steps: [task("plan")])
}

private func noon(_ offsetDays: Int = 0) -> Date {
    let base = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_800_000_000)) ?? Date()
    return Calendar.current.date(byAdding: .day, value: offsetDays, to: base) ?? base
}

private func done(_ ids: [String]) -> (FabRunState) -> Bool {
    { r in ids.allSatisfy { id in r.items.first { $0.id == id }?.phase == .done } }
}

@Suite struct FabContinuousTests {
    @Test func consultaAcadaIntervalo() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.runner.start("f", doc: doc(), cwd: "/p", feed: r.feed)
        await r.source.lists.wait(for: 1)
        await r.clock.waitForSleepers(1)
        r.clock.advance(by: .seconds(44))
        #expect(await r.source.listed == 1)
        r.clock.advance(by: .seconds(1))
        await r.source.lists.wait(for: 2)
        await r.clock.waitForSleepers(1)
        r.clock.advance(by: .seconds(45))
        await r.source.lists.wait(for: 3)
        await r.runner.stop("f")
    }

    @Test func intervaloPadraoEMinimo() {
        #expect(FabRunner.interval(nil) == .seconds(300))
        #expect(FabRunner.interval(.seconds(5)) == .seconds(30))
        #expect(FabRunner.interval(.seconds(600)) == .seconds(600))
    }

    @Test func itemDaFonteChegaClamadoEVaiAteODone() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.source.serve([FabItem(id: "i1", title: "T", version: "v1")])
        await r.runner.start("f", doc: doc(), cwd: "/p", feed: r.feed)
        let s = await r.settled("f", done(["i1"]))
        #expect(await r.source.claims == ["i1"])
        #expect(s.seen == ["i1": "v1"])
        #expect(s.sourceError == nil)
        await r.source.closed.wait(for: 1)
        #expect(await r.source.closes == [FabFakeSource.Close(id: "i1", result: .done)])
        await r.runner.stop("f")
    }

    @Test func tetoDiarioPara() async throws {
        let r = await Rig(); defer { r.cleanup() }
        r.host.wall.set(noon())
        await r.host.hold(["plan"])
        await r.runner.start("f", doc: doc(daily: "2"), cwd: "/p")
        for id in ["i1", "i2", "i3"] { await r.runner.add("f", FabItem(id: id)) }
        await r.host.started.wait(for: 2)
        #expect(await r.runner.live("f") == 2)
        await r.host.releaseAll()
        let s = await r.settled("f") { r in
            r.items.count == 3 && r.items[0].phase == .done && r.items[1].phase == .done && r.daily.values.reduce(0, +) == 2
        }
        #expect(s.items[2].phase == .waiting && s.items[2].cursor == nil)
        #expect(await r.host.tasks.count == 2)
        #expect(s.daily[FabRunner.day(noon())] == 2)
    }

    @Test func semTetoNaoPara() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.runner.start("f", doc: doc(), cwd: "/p")
        let ids = (1...6).map { "i\($0)" }
        for id in ids { await r.runner.add("f", FabItem(id: id)) }
        let s = await r.settled("f", done(ids))
        #expect(await r.host.tasks.count == 6)
        #expect(FabRunner.cap(doc()) == nil)
        #expect(s.items.allSatisfy { $0.phase == .done })
    }

    @Test func tetoComSufixoDeEscala() {
        #expect(FabRunner.cap(doc(daily: "3")) == 3)
        #expect(FabRunner.cap(doc(daily: "2K")) == 2000)
        #expect(FabRunner.cap(doc(daily: "40M")) == 40_000_000)
        #expect(FabRunner.cap(doc(daily: "1.5K")) == 1500)
        #expect(FabRunner.cap(doc()) == nil)
        #expect(FabRunner.cap(doc(daily: "muito")) == nil)
    }

    @Test func viraODiaZeraContagem() async throws {
        let r = await Rig(); defer { r.cleanup() }
        r.host.wall.set(noon())
        await r.runner.start("f", doc: doc(daily: "1"), cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        await r.runner.add("f", FabItem(id: "i2"))
        _ = await r.settled("f", done(["i1"]))
        let held = await r.settled("f") { $0.items.count == 2 && $0.items[1].phase == .waiting }
        #expect(held.items[1].cursor == nil)
        r.host.wall.set(noon(1))
        await r.runner.add("f", FabItem(id: "i3"))
        let tomorrow = FabRunner.day(noon(1))
        let s = await r.settled("f") { $0.items.count == 3 && $0.items[1].phase == .done && $0.daily[tomorrow] == 1 }
        #expect(s.items[2].phase == .waiting)
        #expect(s.daily[FabRunner.day(noon())] == 1 && s.daily[FabRunner.day(noon(1))] == 1)
        #expect(await r.host.tasks == ["i1/plan", "i2/plan"])
    }

    @Test func pausaNaoPegaNovo() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.host.hold(["plan"])
        await r.runner.start("f", doc: doc(), cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        await r.host.started.wait(for: 1)
        let paused = await r.runner.pause("f")
        #expect(paused)
        await r.runner.add("f", FabItem(id: "i2"))
        await r.host.releaseAll()
        let s = await r.settled("f", done(["i1"]))
        #expect(s.status == .paused)
        #expect(s.items[1].phase == .waiting && s.items[1].cursor == nil)
        #expect(await r.host.tasks == ["i1/plan"])
        let again = await r.runner.pause("f")
        #expect(!again)
        let resumed = await r.runner.resume(flow: "f")
        #expect(resumed)
        let end = await r.settled("f", done(["i1", "i2"]))
        #expect(end.status == .running)
        let twice = await r.runner.resume(flow: "f")
        #expect(!twice)
    }

    @Test func pausaNaoAtivaUmFluxoParado() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.runner.start("f", doc: doc(), cwd: "/p")
        await r.runner.stop("f")
        let paused = await r.runner.pause("f")
        let resumed = await r.runner.resume(flow: "f")
        #expect(!paused && !resumed)
        let s = await r.state.get("f")
        #expect(s?.status == .off)
    }

    @Test func pausaNaoConsultaAFonte() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.runner.start("f", doc: doc(), cwd: "/p", feed: r.feed)
        await r.source.lists.wait(for: 1)
        await r.clock.waitForSleepers(1)
        let paused = await r.runner.pause("f")
        #expect(paused)
        r.clock.advance(by: .seconds(45))
        await r.clock.waitForSleepers(1)
        #expect(await r.source.listed == 1)
        let resumed = await r.runner.resume(flow: "f")
        #expect(resumed)
        await r.source.lists.wait(for: 2)
        await r.runner.stop("f")
    }

    @Test func erroDaFonteNaoDerrubaOTicker() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.source.failList(2)
        await r.source.serve([FabItem(id: "i1", version: "v1")])
        await r.runner.start("f", doc: doc(), cwd: "/p", feed: r.feed)
        await r.source.lists.wait(for: 1)
        await r.clock.waitForSleepers(1)
        let failed = await r.settled("f") { $0.sourceError != nil }
        #expect(failed.items.isEmpty)
        r.clock.advance(by: .seconds(90))
        await r.source.lists.wait(for: 2)
        await r.clock.waitForSleepers(1)
        r.clock.advance(by: .seconds(180))
        await r.source.lists.wait(for: 3)
        let s = await r.settled("f", done(["i1"]))
        #expect(s.sourceError == nil)
        await r.runner.stop("f")
    }

    @Test func backoffCresce() {
        let base = Duration.seconds(30)
        #expect(FabRunner.backoff(base, failures: 0) == .seconds(30))
        #expect(FabRunner.backoff(base, failures: 1) == .seconds(60))
        #expect(FabRunner.backoff(base, failures: 2) == .seconds(120))
        #expect(FabRunner.backoff(base, failures: 3) == .seconds(240))
        #expect(FabRunner.backoff(base, failures: 4) == .seconds(480))
        #expect(FabRunner.backoff(base, failures: 5) == .seconds(900))
        #expect(FabRunner.backoff(base, failures: 500) == .seconds(900))
        #expect(FabRunner.backoff(.seconds(3600), failures: 4) == .seconds(3600))
    }

    @Test func claimComErroNaoPerdeOItem() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.source.failClaim(1)
        await r.source.serve([FabItem(id: "i1", version: "v1")])
        await r.runner.start("f", doc: doc(), cwd: "/p", feed: r.feed)
        await r.source.lists.wait(for: 1)
        await r.clock.waitForSleepers(1)
        let first = await r.state.get("f")
        #expect(first?.items.isEmpty == true)
        #expect(first?.seen?["i1"] == nil)
        #expect(first?.sourceError != nil)
        r.clock.advance(by: .seconds(90))
        let s = await r.settled("f", done(["i1"]))
        #expect(s.seen == ["i1": "v1"] && s.sourceError == nil)
        #expect(await r.source.claims == ["i1"])
        await r.runner.stop("f")
    }

    @Test func versoesVistasSobrevivemAoReinicio() async throws {
        let first = await Rig(); defer { first.cleanup() }
        await first.source.serve([FabItem(id: "i1", version: "v1")])
        await first.runner.start("f", doc: doc(), cwd: "/p", feed: first.feed)
        _ = await first.settled("f", done(["i1"]))
        await first.runner.stop("f")

        let again = await Rig(dir: first.dir)
        await again.source.serve([FabItem(id: "i1", version: "v1")])
        await again.state.reconcile()
        await again.runner.start("f", doc: doc(), cwd: "/p", feed: again.feed)
        await again.source.lists.wait(for: 1)
        await again.clock.waitForSleepers(1)
        let s = await again.state.get("f")
        #expect(s?.seen == ["i1": "v1"])
        #expect(s?.items.count == 1)
        #expect(await again.source.claims.isEmpty)
        #expect(await again.host.tasks.isEmpty)
        await again.runner.stop("f")
    }

    @Test func stopAcabaNaHora() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.host.hold(["plan"])
        await r.source.serve([FabItem(id: "i1", version: "v1")])
        await r.runner.start("f", doc: doc(), cwd: "/p", feed: r.feed)
        await r.host.started.wait(for: 1)
        await r.clock.waitForSleepers(1)
        await r.runner.stop("f")
        await r.host.cancels.wait(for: 1)
        await spinBounded("ticker acabou", state: { "sleepers=\(r.clock.sleepers)" }) { r.clock.sleepers == 0 }
        r.clock.advance(by: .seconds(1000))
        #expect(await r.source.listed == 1)
        let s = await r.settled("f") { $0.items.first?.phase == .waiting }
        #expect(s.status == .off)
        #expect(await r.runner.live("f") == 0)
    }
}
