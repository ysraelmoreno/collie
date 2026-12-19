import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func work(_ id: String, needs: [String] = [], check: String? = nil, fail: FabFail? = nil) -> FabStep {
    FabStep(id: id, needs: needs, kind: .task(agent: "claude", spec: "\(id).md", scope: [], check: check, produces: nil, delegate: nil), onFail: fail)
}
private func decide(_ id: String, needs: [String], check: String) -> FabStep {
    FabStep(id: id, needs: needs, kind: .decide(check: check, criterion: nil, judge: nil))
}

private struct Rig {
    let dir: URL, state: FabState, host: FabFakeHost, runner: FabRunner
    init(dir given: URL? = nil) async {
        dir = given ?? URL(fileURLWithPath: "/tmp/collie-fabrun-\(UUID().uuidString.prefix(8))")
        state = FabState(dir: dir, now: { Date() })
        await state.load()
        host = FabFakeHost()
        runner = FabRunner(state: state, host: host, clock: ManualClock())
    }
    func settled(_ flow: String, _ ok: (FabRunState) -> Bool) async -> FabRunState {
        while true {
            let v = await state.version(flow)
            if let r = await state.get(flow), ok(r) { return r }
            _ = await state.changed(flow, since: v)
        }
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

private func ended(_ r: FabRunState) -> Bool {
    !r.items.isEmpty && r.items.allSatisfy { [.done, .failed, .blocked, .human].contains($0.phase) }
}

@Suite struct FabRunnerTests {
    @Test func itemPercorreGrafoAteODone() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", steps: [work("plan"), work("build", needs: ["plan"], check: "make test"), decide("decide", needs: ["build"], check: "lint")])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1", title: "T"))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .done)
        #expect(s.items[0].cursor?.phase == .done)
        #expect(await r.host.tasks == ["i1/plan", "i1/build"])
        #expect(await r.host.checks == ["make test", "lint"])
        #expect(await r.host.opened == ["i1"])
        #expect(s.items[0].events.contains { $0.text == "status done" })
    }

    @Test func falhaDeConferirVoltaAoGotoComMotivo() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", steps: [work("plan"), work("build", needs: ["plan"], check: "make test", fail: FabFail(goto: "plan", max: .count(3)))])
        await r.host.checking("make test", [CheckOutcome(passed: false, output: "boom")])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .done)
        #expect(await r.host.tasks == ["i1/plan", "i1/build", "i1/plan", "i1/build"])
        let given = await r.host.given
        #expect(given.count == 4 && given[0] == nil && given[1] == nil && given[3] == nil)
        #expect(given[2]?.contains("boom") == true)
        #expect(s.items[0].loops["build>plan"] == 1)
        #expect(s.items[0].failure == nil)
    }

    @Test func motivoDaFalhaEntregueComoArquivo() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", steps: [work("plan"), work("build", needs: ["plan"], fail: FabFail(goto: "plan"))])
        await r.host.script("build", [.failed("compile error")])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .done)
        let given = await r.host.given
        #expect(given == [nil, nil, "compile error", nil])
    }

    private func verified(_ verify: FabVerify, env: Int = 2) -> FabDoc {
        let t = FabStep(id: "t", kind: .task(agent: "claude", spec: "t.md", scope: [], check: nil, produces: nil, delegate: nil),
                        onFail: FabFail(goto: "self", max: .count(2), then: .human, env: FabRetry(retry: env)), verify: verify)
        return FabDoc(name: "F", steps: [t])
    }

    private func writeSpec(_ text: String, item: String) throws {
        let dir = URL(fileURLWithPath: "/tmp/fab-fake-\(item)/docs")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dir.appendingPathComponent("v.md"))
    }

    @Test func julgamentoDaTarefaUsaSpecDoVerify() async throws {
        try writeSpec("CRITERIO-DO-VERIFY", item: "iv1")
        defer { try? FileManager.default.removeItem(atPath: "/tmp/fab-fake-iv1") }
        let doc = verified(FabVerify(judge: "claude", spec: "docs/v.md"))
        let envFail = FabVerdict(pass: false, reason: "carga", evidence: [], cause: .env)
        let r = await Rig(); defer { r.cleanup() }
        await r.host.verdict("t", [envFail, FabVerdict(pass: false, reason: "bug", evidence: []), FabVerdict(pass: true, reason: "ok", evidence: [])])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "iv1"))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .done)
        #expect(await r.host.criteria.count == 3)
        #expect(await r.host.criteria.allSatisfy { $0.contains("CRITERIO-DO-VERIFY") })
        let c = try #require(s.items[0].cursor)
        #expect(c.retries?["t"] == nil && c.failures == 1, "retries \(String(describing: c.retries)) failures \(c.failures)")
        #expect(await r.host.tasks == ["iv1/t", "iv1/t", "iv1/t"])
    }

    @Test func checkFalhoPedeCausaAoJuiz() async throws {
        try writeSpec("SPEC", item: "iv2")
        defer { try? FileManager.default.removeItem(atPath: "/tmp/fab-fake-iv2") }
        let doc = verified(FabVerify(check: "chk", judge: "claude", spec: "docs/v.md"))
        let r = await Rig(); defer { r.cleanup() }
        await r.host.checking("chk", [CheckOutcome(passed: false, output: "SAIDA-VERMELHA")])
        await r.host.verdict("t", [FabVerdict(pass: false, reason: "flaky", evidence: [], cause: .env)])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "iv2"))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .done)
        let criteria = await r.host.criteria
        #expect(criteria.count == 2 && criteria[0].contains("SAIDA-VERMELHA") && criteria[0].contains("SPEC"), "\(criteria)")
        let c = try #require(s.items[0].cursor)
        #expect(c.failures == 0 && c.retries?["t"] == 1)
    }

    @Test func checkEstouradoEEnvSemJuiz() async throws {
        try writeSpec("SPEC", item: "iv3")
        defer { try? FileManager.default.removeItem(atPath: "/tmp/fab-fake-iv3") }
        let doc = verified(FabVerify(check: "chk", judge: nil, spec: "docs/v.md"))
        let r = await Rig(); defer { r.cleanup() }
        await r.host.checking("chk", [CheckOutcome(passed: false, output: "morto", timedOut: true)])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "iv3"))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .done)
        #expect(await r.host.judged.isEmpty)
        let c = try #require(s.items[0].cursor)
        #expect(c.failures == 0 && c.retries?["t"] == 1)

        let withJudge = verified(FabVerify(check: "chk", judge: "claude", spec: "docs/v.md"))
        let r2 = await Rig(); defer { r2.cleanup() }
        await r2.host.checking("chk", [CheckOutcome(passed: false, output: "morto", timedOut: true)])
        await r2.runner.start("g", doc: withJudge, cwd: "/p")
        await r2.runner.add("g", FabItem(id: "iv4"))
        _ = await r2.settled("g", ended)
        #expect(await r2.host.judged == ["judge t"], "the judge runs only for the passing check's verdict")
    }

    @Test func itemsEmParaleloRespeitamWip() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", lanes: [FabLane(id: "dev", wip: 2, steps: ["plan"])], steps: [work("plan")])
        await r.host.hold(["plan"])
        await r.runner.start("f", doc: doc, cwd: "/p")
        for id in ["i1", "i2", "i3"] { await r.runner.add("f", FabItem(id: id)) }
        await r.host.started.wait(for: 2)
        #expect(await r.runner.live("f") == 2)
        #expect(await r.host.running == 2)
        await r.host.releaseAll()
        let s = await r.settled("f") { $0.items.count == 3 && $0.items.allSatisfy { $0.phase == .done } }
        #expect(s.items.map(\.id) == ["i1", "i2", "i3"])
        #expect(await r.host.most == 2)
        #expect(await r.host.tasks.count == 3)
    }

    @Test func maxTerminalsSegura() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", maxTerminals: 2, steps: [work("plan")])
        await r.host.hold(["plan"])
        await r.runner.start("f", doc: doc, cwd: "/p")
        for id in ["i1", "i2", "i3"] { await r.runner.add("f", FabItem(id: id)) }
        await r.host.started.wait(for: 2)
        let live = await r.runner.live("f")
        #expect(live == 2, "\(live)")
        let held = await r.state.get("f")?.items.first { $0.id == "i3" }?.phase
        #expect(held == .waiting, "\(String(describing: held))")
        await r.host.releaseAll()
        let s = await r.settled("f") { $0.items.count == 3 && $0.items.allSatisfy { $0.phase == .done } }
        let most = await r.host.most
        #expect(most <= 2 && s.items.count == 3, "\(most)")
    }

    @Test func maxTerminalsContaOsOperariosVivos() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", maxTerminals: 3, steps: [work("plan")])
        await r.host.counting(3)
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        let idle = await r.runner.live("f")
        let tasks = await r.host.tasks
        #expect(idle == 0 && tasks.isEmpty, "\(idle) \(tasks)")
        await r.host.counting(0)
        await r.runner.add("f", FabItem(id: "i2"))
        let s = await r.settled("f") { $0.items.count == 2 && $0.items.allSatisfy { $0.phase == .done } }
        #expect(s.items.map(\.id) == ["i1", "i2"])
        let open = await r.host.opened
        #expect(Set(open) == ["i1", "i2"] && open.count == 2, "\(open)")
    }

    @Test func stopCancelaTarefasEmVoo() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", steps: [work("plan")])
        await r.host.hold(["plan"])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        await r.host.started.wait(for: 1)
        await r.runner.stop("f")
        await r.host.cancels.wait(for: 1)
        let s = await r.settled("f") { $0.items.first?.phase == .waiting }
        #expect(s.status == .off)
        #expect(await r.host.cancelled == ["i1/plan"])
        let closed = await r.host.closed
        #expect(closed == ["i1"], "\(closed)")
        #expect(s.items[0].bay != nil)
        #expect(await r.runner.live("f") == 0)
    }

    @Test func stopFechaBaiaDeItemBloqueadoEGuardaNoLog() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", steps: [work("plan")])
        await r.host.hold(["plan"])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        await r.host.started.wait(for: 1)
        await r.runner.block("f", "i1", "sem acesso")
        await r.host.cancels.wait(for: 1)
        let blocked = await r.settled("f") { $0.items.first?.phase == .blocked }
        #expect(blocked.items[0].bay != nil)
        let before = await r.host.closed
        #expect(before.isEmpty, "\(before)")
        await r.runner.stop("f")
        let after = await r.host.closed
        #expect(after == ["i1"], "\(after)")
        let s = try #require(await r.state.get("f"))
        #expect(s.items[0].phase == .blocked && s.items[0].bay != nil, "\(s.items[0])")
        #expect(s.items[0].events.contains { $0.text == "stop: bay i1 kept" }, "\(s.items[0].events.map(\.text))")
    }

    @Test func blockDuranteOPassoNaoViraHumano() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", steps: [work("plan"), FabStep(id: "ok", needs: ["plan"], kind: .human)])
        await r.host.answering([true], hold: true)
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        await r.host.humansAsked.wait(for: 1)
        await r.runner.block("f", "i1", "sem acesso")
        let s = await r.settled("f") { run in
            run.items.first.map { i in i.phase == .human || i.events.contains { $0.text.hasPrefix("finish kept") } } ?? false
        }
        let it = s.items[0]
        #expect(it.phase == .blocked && it.note == "sem acesso", "\(it.phase) \(it.note ?? "nil") \(it.events.map { $0.text })")
        #expect(it.events.contains { $0.text == "finish kept blocked" }, "\(it.events.map { $0.text })")
    }

    @Test func stopEStartRapidoNaoApagaOHandleNovo() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", steps: [work("plan")])
        await r.host.holdDeaf(1)
        await r.host.hold(["plan"])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        await r.host.started.wait(for: 1)
        await r.runner.stop("f")
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.host.started.wait(for: 2)
        await r.host.releaseDeaf()
        await r.host.cancels.wait(for: 1)
        _ = await r.settled("f") { $0.items.first?.phase == .waiting }
        let live = await r.runner.live("f")
        #expect(live == 1, "\(live)")
        await r.host.releaseAll()
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .done, "\(s.items[0].phase)")
        let tasks = await r.host.tasks
        #expect(tasks == ["i1/plan", "i1/plan"], "\(tasks)")
        #expect(await r.host.cancelled == ["i1/plan"])
    }

    @Test func mesmoFluxoEmDoisProjetosRodaSeparado() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let a = FabState.key("/a", "f"), b = FabState.key("/b", "f")
        await r.runner.start(a, doc: FabDoc(name: "A", steps: [work("plan")]), cwd: "/a")
        await r.runner.start(b, doc: FabDoc(name: "B", steps: [work("build")]), cwd: "/b")
        await r.runner.add(a, FabItem(id: "i1"))
        await r.runner.add(b, FabItem(id: "i1"))
        let sa = await r.settled(a, ended), sb = await r.settled(b, ended)
        #expect(sa.cwd == "/a" && sb.cwd == "/b", "\(sa.cwd) \(sb.cwd)")
        #expect(sa.items.map(\.phase) == [.done] && sb.items.map(\.phase) == [.done])
        #expect(sa.items[0].flow == "f" && sa.flow == "f" && sb.flow == "f")
        let tasks = await r.host.tasks
        #expect(tasks.sorted() == ["i1/build", "i1/plan"], "\(tasks)")
        let da = await r.runner.doc(a), db = await r.runner.doc(b)
        #expect(da?.name == "A" && db?.name == "B", "\(String(describing: da?.name)) \(String(describing: db?.name))")
    }

    @Test func itemJaArquivadoNaoVolta() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.runner.start("f", doc: FabDoc(name: "F", steps: [work("plan")]), cwd: "/p")
        await r.state.update("f") { $0.closed = ["velho"] }
        await r.runner.add("f", FabItem(id: "velho"))
        let s = try #require(await r.state.get("f"))
        #expect(s.items.isEmpty, "\(s.items.map(\.id))")
    }

    @Test func restartRetomaDoPassoSemDuplicarBaia() async throws {
        let first = await Rig(); defer { first.cleanup() }
        let doc = FabDoc(name: "F", steps: [work("plan"), work("build", needs: ["plan"])])
        await first.host.hold(["build"])
        await first.runner.start("f", doc: doc, cwd: "/p")
        await first.runner.add("f", FabItem(id: "i1", title: "T", body: "B"))
        await first.host.started.wait(for: 2)
        await first.runner.stop("f")
        await first.host.cancels.wait(for: 1)
        let before = await first.settled("f") { $0.items.first?.phase == .waiting }
        let bay = try #require(before.items[0].bay)

        let again = await Rig(dir: first.dir)
        await again.state.reconcile()
        await again.runner.start("f", doc: doc, cwd: "/p")
        let s = await again.settled("f", ended)
        #expect(s.items[0].phase == .done && s.items[0].bay == bay)
        #expect(await again.host.opened.isEmpty)
        #expect(await again.host.reopened == ["i1"])
        #expect(await again.host.tasks == ["i1/build"])
        #expect(s.items[0].item?.body == "B")
    }

    @Test func baiaFechadaNoFim() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", steps: [work("plan"), work("build", needs: ["plan"], check: "make test", fail: FabFail(goto: "plan", max: .count(1), then: .stop))])
        let red = CheckOutcome(passed: false, output: "red")
        await r.host.checking("make test", [red, red])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .failed)
        #expect(await r.host.closed == ["i1"])
        #expect(await r.host.tasks == ["i1/plan", "i1/build", "i1/plan", "i1/build"])

        let ok = await Rig(); defer { ok.cleanup() }
        await ok.runner.start("g", doc: FabDoc(name: "G", steps: [work("plan")]), cwd: "/p")
        await ok.runner.add("g", FabItem(id: "i2"))
        _ = await ok.settled("g", ended)
        #expect(await ok.host.closed == ["i2"])
    }

    @Test func retomarSemCursorNemBloqueio() {
        let doc = FabDoc(name: "F", steps: [work("plan"), work("build", needs: ["plan"], check: "x")])
        var c = FabItemCursor(item: "i1")
        c.stage = ["build": .check]
        #expect(FabRunner.resume(c, doc) == [.check("build")])
        c.blocked = "build"
        #expect(FabRunner.resume(c, doc) == [.askHuman("build")])
        c.phase = .done
        #expect(FabRunner.resume(c, doc).isEmpty)
        #expect(FabRunner.wip(doc, lane: "a") == Int.max)
        #expect(FabRunner.wip(FabDoc(name: "F", lanes: [FabLane(id: "a", wip: 3, steps: ["plan"])], steps: [work("plan")]), lane: "a") == 3)
    }
}
