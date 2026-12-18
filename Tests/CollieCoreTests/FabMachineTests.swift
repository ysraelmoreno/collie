import Testing
import Foundation
@testable import CollieCore

private func task(_ id: String, needs: [String] = [], check: String? = nil, fail: FabFail? = nil) -> FabStep {
    FabStep(id: id, needs: needs, kind: .task(agent: "x", spec: "", scope: [], check: check, produces: nil, delegate: nil), onFail: fail)
}

private func land(_ id: String, needs: [String]) -> FabStep {
    FabStep(id: id, needs: needs, kind: .land(.merge))
}

private func machine(_ steps: [FabStep], lanes: [FabLane] = [], budget: FabBudget = FabBudget()) -> FabMachine {
    FabMachine(doc: FabDoc(name: "t", budget: budget, lanes: lanes, steps: steps))
}

private let input = FabItemInput(id: "i1")

@Suite struct FabMachineTests {
    @Test func sequenciaSimples() {
        let m = machine([task("a"), task("b", needs: ["a"]), land("c", needs: ["b"])])
        var (c, fx) = m.start(item: input)
        #expect(fx == [.setStatus(.started), .runTask("a")])
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.runTask("b")])
        (c, fx) = m.step(c, .passed("b"))
        #expect(fx == [.land("c")])
        (c, fx) = m.step(c, .passed("c"))
        #expect(fx == [.setStatus(.done), .finish(.done)])
        #expect(c.phase == .done)
        (c, fx) = m.step(c, .passed("c"))
        #expect(fx.isEmpty)
    }

    @Test func voltaMantemTrabalho() {
        let fail = FabFail(goto: "a", max: .count(3), then: .human)
        let m = machine([task("a"), task("b", needs: ["a"], fail: fail)])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        (c, fx) = m.step(c, .failed("b", "x"))
        #expect(fx == [.runTask("a")])
        #expect(c.passed.isEmpty)
        #expect(c.loops["b>a"] == 1)
    }

    @Test func voltaComResetRecomeca() {
        let fail = FabFail(goto: "a", max: .count(3), then: .human, reset: true)
        let m = machine([task("a"), task("b", needs: ["a"], fail: fail)])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        (c, fx) = m.step(c, .failed("b", "x"))
        #expect(fx == [.resetWork("a"), .runTask("a")])
    }

    @Test func maxEsgotadoSegueThenHuman() {
        let m = machine([task("a"), task("b", needs: ["a"], fail: FabFail(goto: "a", max: .count(1), then: .human))])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        (c, fx) = m.step(c, .failed("b", "x"))
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.runTask("b")])
        (c, fx) = m.step(c, .failed("b", "x"))
        #expect(fx == [.setStatus(.needsHuman), .askHuman("b")])
        #expect(c.phase == .running)
        (c, fx) = m.step(c, .humanAllowed("b"))
        #expect(fx == [.setStatus(.inProgress), .setStatus(.done), .finish(.done)])
    }

    @Test func maxEsgotadoSegueThenDefer() {
        let m = machine([task("a"), task("b", needs: ["a"], fail: FabFail(goto: "a", max: .count(1), then: .defer))])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        (c, fx) = m.step(c, .failed("b", "x"))
        (c, fx) = m.step(c, .passed("a"))
        (c, fx) = m.step(c, .failed("b", "x"))
        #expect(fx == [.defer("loops")])
        #expect(c.phase == .deferred)
    }

    @Test func maxEsgotadoSegueThenStop() {
        let m = machine([task("a"), task("b", needs: ["a"], fail: FabFail(goto: "a", max: .count(1), then: .stop))])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        (c, fx) = m.step(c, .failed("b", "x"))
        (c, fx) = m.step(c, .passed("a"))
        (c, fx) = m.step(c, .failed("b", "x"))
        #expect(fx == [.setStatus(.failed), .finish(.failed)])
        #expect(c.phase == .failed)
    }

    @Test func semMaxNaoParaPorContagem() {
        let m = machine([task("a"), task("b", needs: ["a"], fail: FabFail(goto: "a"))])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        for _ in 0..<1000 {
            (c, fx) = m.step(c, .failed("b", "x"))
            (c, fx) = m.step(c, .passed("a"))
        }
        #expect(fx == [.runTask("b")])
        #expect(c.loops["b>a"] == 1000)
        #expect(c.phase == .running)
    }

    @Test func failAusenteChamaHumano() {
        let m = machine([task("a"), task("b", needs: ["a"])])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        (c, fx) = m.step(c, .failed("b", "x"))
        #expect(fx == [.setStatus(.needsHuman), .askHuman("b")])
        (c, fx) = m.step(c, .humanDenied)
        #expect(fx == [.cancel("b"), .setStatus(.failed), .finish(.failed)])
        #expect(c.phase == .failed)
    }

    @Test func orcamentoSoQuandoDefinido() {
        let fail = FabFail(goto: "a")
        let free = machine([task("a"), task("b", needs: ["a"], fail: fail)])
        var (c, fx) = free.start(item: input)
        (c, fx) = free.step(c, .passed("a"))
        for _ in 0..<50 {
            (c, fx) = free.step(c, .failed("b", "x"))
            (c, fx) = free.step(c, .passed("a"))
        }
        (c, fx) = free.step(c, .elapsed(100_000))
        #expect(fx.isEmpty)
        #expect(c.phase == .running)

        let capped = machine([task("a"), task("b", needs: ["a"], fail: fail)], budget: FabBudget(attempts: 2, minutes: 10))
        (c, fx) = capped.start(item: input)
        (c, fx) = capped.step(c, .passed("a"))
        (c, fx) = capped.step(c, .failed("b", "x"))
        #expect(fx == [.runTask("a")])
        (c, fx) = capped.step(c, .passed("a"))
        (c, fx) = capped.step(c, .failed("b", "x"))
        #expect(fx == [.defer("attempts")])
        #expect(c.phase == .deferred)

        (c, fx) = capped.start(item: input)
        (c, fx) = capped.step(c, .elapsed(9))
        #expect(fx.isEmpty)
        (c, fx) = capped.step(c, .elapsed(10))
        #expect(fx == [.cancel("a"), .defer("minutes")])
    }

    @Test func paralelismoDeIrmaos() {
        let m = machine([task("a"), task("b", needs: ["a"]), task("c", needs: ["a"]), task("d", needs: ["b", "c"])])
        var (c, fx) = m.start(item: input)
        #expect(fx == [.setStatus(.started), .runTask("a")])
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.runTask("b"), .runTask("c")])
        (c, fx) = m.step(c, .passed("b"))
        #expect(fx.isEmpty)
        (c, fx) = m.step(c, .passed("c"))
        #expect(fx == [.runTask("d")])
    }

    @Test func eventoDeStatusPorEtapa() {
        let lanes = [
            FabLane(id: "intake", steps: ["s"], enter: "claimed"),
            FabLane(id: "dev", steps: ["a"], enter: "in-progress", done: "in-review", fail: "rework"),
            FabLane(id: "qa", steps: ["b"], enter: "in-review", done: "done", fail: "rework"),
        ]
        let source = FabStep(id: "s", kind: .source(FabSourceSpec(provider: "command", server: nil, discover: nil, query: "", authors: [], unverified: true)))
        let m = machine([source, task("a", needs: ["s"]), task("b", needs: ["a"], fail: FabFail(goto: "a", max: .count(3)))], lanes: lanes)
        var (c, fx) = m.start(item: input)
        #expect(fx == [.setStatus(.started), .setStatus(.inProgress), .runTask("a")])
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.setStatus(.inProgress), .runTask("b")])
        (c, fx) = m.step(c, .failed("b", "x"))
        #expect(fx == [.setStatus(.failed), .runTask("a")])
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.setStatus(.inProgress), .runTask("b")])
        (c, fx) = m.step(c, .passed("b"))
        #expect(fx == [.setStatus(.done), .finish(.done)])
    }

    @Test func stopEncerraTudo() {
        let m = machine([task("a"), task("b")])
        var (c, fx) = m.start(item: input)
        #expect(fx == [.setStatus(.started), .runTask("a"), .runTask("b")])
        (c, fx) = m.step(c, .stopped)
        #expect(fx == [.cancel("a"), .cancel("b"), .defer("stopped")])
        #expect(c.phase == .deferred)
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx.isEmpty)
    }

    @Test func decideComCheckECriterio() {
        let decide = FabStep(id: "d", needs: ["a"], kind: .decide(check: "scripts/x.sh", criterion: "ok", judge: nil))
        let m = machine([task("a"), decide])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.check("d")])
        (c, fx) = m.step(c, .passed("d"))
        #expect(fx == [.judge("d")])
        (c, fx) = m.step(c, .passed("d"))
        #expect(fx == [.setStatus(.done), .finish(.done)])
    }

    @Test func taskComCheckConfereAntesDePassar() {
        let m = machine([task("a", check: "make test"), task("b", needs: ["a"])])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.check("a")])
        (c, fx) = m.step(c, .failed("a", "red"))
        #expect(fx == [.setStatus(.needsHuman), .askHuman("a")])
    }

    @Test func revisaoContaRodadas() {
        let review = FabStep(id: "r", needs: ["a"], kind: .review(persona: "p", rounds: 3, until: "no-major"),
                             onFail: FabFail(goto: "a", max: .count(3), then: .human))
        let m = machine([task("a"), review])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.review("r", 1)])
        (c, fx) = m.step(c, .failed("r", "major"))
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.review("r", 2)])
    }

    @Test func envRepeteSemContar() {
        let m = machine([task("a", fail: FabFail(goto: "", env: FabRetry(retry: 2)))])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .failed("a", "x", .env))
        #expect(fx == [.runTask("a")])
        #expect(c.failures == 0 && c.retries?["a"] == 1)
        (c, fx) = m.step(c, .failed("a", "x", .env))
        #expect(fx == [.runTask("a")])
        (c, fx) = m.step(c, .failed("a", "x", .env))
        #expect(fx == [.setStatus(.needsHuman), .askHuman("a")])
        #expect(c.failures == 0)
    }

    @Test func envSemConfigValeComoDev() {
        let m = machine([task("a"), task("b", needs: ["a"], fail: FabFail(goto: "a", max: .count(2)))])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("a"))
        (c, fx) = m.step(c, .failed("b", "x", .env))
        #expect(fx == [.runTask("a")])
        #expect(c.failures == 1)
    }

    private func build() -> FabMachine {
        let fail = FabFail(goto: "self", max: .count(2), then: .human, escalate: FabEscalate(goto: "plan", max: .count(1)))
        return machine([task("plan"), task("build.a", needs: ["plan"], fail: fail), task("build.b", needs: ["plan"], fail: fail),
                        task("decide", needs: ["build.a", "build.b"])])
    }

    @Test func devGotoSelfRefazSoAFilha() {
        let m = build()
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("plan"))
        (c, fx) = m.step(c, .passed("build.b"))
        (c, fx) = m.step(c, .failed("build.a", "x"))
        #expect(fx == [.runTask("build.a")])
        #expect(c.passed.contains("build.b"))
    }

    @Test func devEstouraEEscala() {
        let m = build()
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("plan"))
        (c, fx) = m.step(c, .passed("build.b"))
        (c, fx) = m.step(c, .failed("build.a", "x"))
        (c, fx) = m.step(c, .failed("build.a", "x"))
        (c, fx) = m.step(c, .failed("build.a", "x"))
        #expect(fx.contains(.runTask("plan")))
        #expect(!c.passed.contains("build.b"))
        (c, fx) = m.step(c, .passed("plan"))
        for _ in 0..<2 { (c, fx) = m.step(c, .failed("build.a", "x")) }
        #expect(fx == [.runTask("build.a")] || fx.contains(.runTask("build.a")))
        (c, fx) = m.step(c, .failed("build.a", "x"))
        #expect(fx == [.setStatus(.needsHuman), .askHuman("build.a")])
    }

    @Test func voltaLimpaRetries() {
        let fail = FabFail(goto: "self", max: .count(1), env: FabRetry(retry: 3), escalate: FabEscalate(goto: "plan"))
        let m = machine([task("plan"), task("build.a", needs: ["plan"], fail: fail)])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("plan"))
        (c, fx) = m.step(c, .failed("build.a", "x", .env))
        #expect(c.retries?["build.a"] == 1)
        (c, fx) = m.step(c, .failed("build.a", "x"))
        (c, fx) = m.step(c, .failed("build.a", "x"))
        #expect(fx.contains(.runTask("plan")))
        #expect(c.retries?["build.a"] == nil)
        #expect(c.loops["build.a>build.a"] == nil)
    }

    @Test func tarefaComVerifyChecaEJulga() {
        var t = task("t")
        t.verify = FabVerify(check: "t", judge: "claude", spec: "s")
        let m = machine([t])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .passed("t"))
        #expect(fx == [.check("t")])
        (c, fx) = m.step(c, .passed("t"))
        #expect(fx == [.judge("t")])
        (c, fx) = m.step(c, .passed("t"))
        #expect(fx == [.setStatus(.done), .finish(.done)])
    }

    @Test func cursorAntigoSemRetries() throws {
        let m = machine([task("a")])
        let (c, _) = m.start(item: input)
        let data = try JSONEncoder().encode(c)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["retries"] = nil
        let old = try JSONDecoder().decode(FabItemCursor.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.retries == nil)
    }

    @Test func humanoEBloqueio() {
        let human = FabStep(id: "h", needs: ["a"], kind: .human)
        let m = machine([task("a"), human])
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .blocked("need help"))
        #expect(fx == [.setStatus(.needsHuman), .askHuman("a")])
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx.isEmpty)
        (c, fx) = m.step(c, .humanAllowed("a"))
        #expect(fx == [.setStatus(.inProgress), .runTask("a")])
        (c, fx) = m.step(c, .passed("a"))
        #expect(fx == [.setStatus(.needsHuman), .askHuman("h")])
        (c, fx) = m.step(c, .humanAllowed("h"))
        #expect(fx == [.setStatus(.inProgress), .setStatus(.done), .finish(.done)])
    }
}
