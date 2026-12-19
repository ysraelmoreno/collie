import Testing
import Foundation
@testable import CollieCore

private func failure(_ body: () throws -> FabDoc) -> FabEditError? {
    do {
        _ = try body()
        return nil
    } catch {
        return error as? FabEditError
    }
}

private func step(_ d: FabDoc, _ id: String) -> FabStep? { d.steps.first { $0.id == id } }

@Suite struct FabEditingTests {
    @Test func addActionDepoisDoLandMantemLandPorUltimo() throws {
        let d = FabDoc.template("feature")
        let newId = d.nextId(for: .task)
        #expect(newId == "step")
        let a = try d.addStep(kind: .task, in: "qa")
        let order = try #require(a.chain())
        #expect(order.last == "ship")
        #expect(order.firstIndex(of: newId) == order.count - 2)
        #expect(a.lanes[2].steps == ["review", newId, "ship"])

        let b = try d.addStep(kind: .human, after: "ship", in: "qa")
        #expect(b.chain()?.last == "ship")
        #expect(b.chain()?.contains("approve") == true)
        #expect(b.lanes[2].steps.last == "ship")
    }

    @Test func addEmLaneDoMeioEntraNoFimDaLane() throws {
        let d = FabDoc.template("feature")
        let a = try d.addStep(kind: .task, in: "dev")
        #expect(a.chain() == ["intake", "plan", "build", "decide", "step", "review", "ship"])
        #expect(a.lanes[1].steps == ["plan", "build", "decide", "step"])
        #expect(step(a, "review")?.needs == ["step"])
        let b = try d.addStep(kind: .task, after: "plan", in: "dev")
        #expect(b.chain() == ["intake", "plan", "step", "build", "decide", "review", "ship"])
        #expect(failure { try d.addStep(kind: .task, in: "nada") } == .unknownLane("nada"))
        #expect(failure { try d.addStep(kind: .source, in: "dev") } == .sourceExists)
        #expect(failure { try d.addStep(kind: .task, after: "nada", in: "dev") } == .unknownStep("nada"))
    }

    @Test func removeReligaVizinhos() throws {
        let d = FabDoc.template("feature")
        let r = try d.removeStep("build")
        #expect(r.chain() == ["intake", "plan", "decide", "review", "ship"])
        #expect(step(r, "decide")?.needs == ["plan"])
        #expect(step(r, "decide")?.onFail?.goto == "plan")
        #expect(step(r, "review")?.onFail == nil)
        #expect(r.lanes[1].steps == ["plan", "decide"])
        #expect(failure { try d.removeStep("intake") } == .cannotRemoveSource)
        #expect(failure { try d.removeStep("nada") } == .unknownStep("nada"))
    }

    @Test func renomearAtualizaGotoENeeds() throws {
        let d = FabDoc.template("feature")
        let r = try d.rename(step: "plan", to: "design")
        #expect(step(r, "build")?.needs == ["design"])
        #expect(step(r, "decide")?.onFail?.goto == "design")
        #expect(r.lanes[1].steps == ["design", "build", "decide"])
        #expect(step(r, "plan") == nil)
        #expect(failure { try d.rename(step: "plan", to: "Bad Name") } == .invalidName("Bad Name"))
        #expect(failure { try d.rename(step: "plan", to: "build") } == .duplicate("build"))
        #expect(failure { try d.rename(step: "nada", to: "x") } == .unknownStep("nada"))
        #expect(FabValidator.validate(r).filter { $0.level == .error }.isEmpty)
    }

    @Test func renomearEtapa() throws {
        let d = FabDoc.template("feature")
        let r = try d.rename(lane: "dev", to: "desenv")
        #expect(r.lanes.map(\.id) == ["intake", "desenv", "qa"])
        #expect(r.lanes[1].steps == ["plan", "build", "decide"])
        #expect(failure { try d.rename(lane: "dev", to: "qa") } == .duplicate("qa"))
        #expect(failure { try d.rename(lane: "dev", to: "A B") } == .invalidName("A B"))
        #expect(failure { try d.rename(lane: "nada", to: "x") } == .unknownLane("nada"))
    }

    @Test func moverEtapa() throws {
        let d = FabDoc.template("feature")
        let m = try d.move(step: "build", by: 1)
        #expect(m.chain() == ["intake", "plan", "decide", "build", "review", "ship"])
        #expect(step(m, "review")?.onFail?.goto == "build")
        #expect(step(m, "decide")?.onFail?.goto == "plan")
        #expect(failure { try d.move(step: "plan", by: -1) } == .cannotMove)
        #expect(failure { try d.move(step: "decide", by: 1) } == .cannotMove)

        let n = try d.move(step: "build", toLane: "qa")
        #expect(n.chain() == ["intake", "plan", "decide", "build", "review", "ship"])
        #expect(n.lanes[1].steps == ["plan", "decide"])
        #expect(n.lanes[2].steps == ["build", "review", "ship"])
    }

    @Test func moverMantemSelfEnvSozinhoEEscalateValido() throws {
        func moved(_ fail: FabFail?) throws -> FabFail? {
            var d = FabDoc.template("feature")
            let i = try #require(d.steps.firstIndex { $0.id == "build" })
            d.steps[i].onFail = fail
            // plan passes behind build: a goto "plan" no longer points to an earlier step
            return step(try d.move(step: "plan", by: 1), "build")?.onFail
        }
        let env = FabRetry(retry: 2, then: .stop)

        // goto self stays valid; an escalate to a step that is no longer earlier falls alone
        let selfFail = FabFail(goto: "self", max: .count(2), env: env, escalate: FabEscalate(goto: "plan"))
        #expect(try moved(selfFail) == FabFail(goto: "self", max: .count(2), env: env))
        // an escalate that still points earlier stays
        let kept = FabFail(goto: "self", max: .count(2), escalate: FabEscalate(goto: "intake"))
        #expect(try moved(kept) == kept)
        // env alone (empty goto) stays untouched
        let envOnly = FabFail(goto: "", env: env)
        #expect(try moved(envOnly) == envOnly)
        // the dev route falls, env stays, escalate goes with the dev route
        let dev = FabFail(goto: "plan", max: .count(3), then: .stop, env: env, escalate: FabEscalate(goto: "intake"))
        #expect(try moved(dev) == FabFail(goto: "", max: .count(3), then: .stop, env: env))
        // nothing left: no onFail (the old case: a plain goto that stops being earlier)
        #expect(try moved(FabFail(goto: "plan", max: .count(3))) == nil)
        #expect(try moved(FabFail(goto: "plan", escalate: FabEscalate(goto: "intake"))) == nil)
        // a plain goto that is still earlier stays
        let plain = FabFail(goto: "intake", max: .count(3))
        #expect(try moved(plain) == plain)
    }

    @Test func connectRecusaCiclo() throws {
        let d = FabDoc.template("feature")
        #expect(failure { try d.connect(from: "decide", to: "plan") } == .cycle)
        #expect(failure { try d.connect(from: "plan", to: "plan") } == .cycle)
        #expect(failure { try d.connect(from: "ship", to: "plan") } == .noOutput)
        #expect(failure { try d.connect(from: "plan", to: "intake") } == .sourceTakesNoNeeds)
        #expect(failure { try d.connect(from: "nada", to: "plan") } == .unknownStep("nada"))
        let c = try d.connect(from: "intake", to: "decide")
        #expect(step(c, "decide")?.needs == ["build", "intake"])
        let again = try c.connect(from: "intake", to: "decide")
        #expect(again == c)
    }

    @Test func chainNuloComRamificacao() throws {
        let d = FabDoc.template("feature")
        #expect(d.chain() == ["intake", "plan", "build", "decide", "review", "ship"])
        let c = try d.connect(from: "intake", to: "decide")
        #expect(c.chain() == nil)
        #expect(failure { try c.addStep(kind: .task, in: "dev") } == .notLinear)
        let back = try c.disconnect(from: "intake", to: "decide")
        #expect(back.chain() == d.chain())
        #expect(FabDoc(name: "x").chain() == [])
    }

    @Test func removerEmFluxoRamificadoReligaPais() throws {
        let d = FabDoc.template("feature")
        let c = try d.connect(from: "intake", to: "decide")
        let r = try c.removeStep("build")
        #expect(step(r, "decide")?.needs == ["intake", "plan"])
        #expect(step(r, "review")?.onFail == nil)
        #expect(r.lanes[1].steps == ["plan", "decide"])
    }

    @Test func templatesValidamSemErro() {
        for name in ["feature", "bug", "blank"] {
            let doc = FabDoc.template(name)
            #expect(FabValidator.validate(doc).filter { $0.level == .error }.isEmpty)
            #expect(doc.chain() != nil)
        }
        #expect(FabDoc.template("blank").steps.count == 1)
        #expect(FabDoc.template("bug").chain() == ["intake", "repro", "fix", "decide", "review", "ship"])
        #expect(FabDoc.template("feature").steps.count == 6)
    }

    @Test func novoFailSugereMax3() throws {
        let d = FabDoc.template("feature")
        let a = try d.setFail("build", FabFail(goto: "plan"))
        #expect(step(a, "build")?.onFail?.max == .count(3))
        let b = try a.setFail("build", FabFail(goto: "plan", max: .unlimited))
        #expect(step(b, "build")?.onFail?.max == .unlimited)
        let c = try a.setFail("build", FabFail(goto: "plan", max: .count(5), then: .stop))
        #expect(step(c, "build")?.onFail == FabFail(goto: "plan", max: .count(5), then: .stop))
        let none = try a.setFail("build", nil)
        #expect(step(none, "build")?.onFail == nil)
        #expect(failure { try d.setFail("build", FabFail(goto: "nada")) } == .unknownStep("nada"))
        #expect(failure { try d.setFail("nada", FabFail(goto: "plan")) } == .unknownStep("nada"))
    }

    @Test func etapasAdicionarRemoverMover() throws {
        let d = FabDoc.template("feature")
        let a = try d.addLane("ops", herd: "ops-team", wip: 2)
        #expect(a.lanes.map(\.id) == ["intake", "dev", "qa", "ops"])
        #expect(a.lanes[3].wip == 2)
        #expect(failure { try d.addLane("qa") } == .duplicate("qa"))
        #expect(failure { try d.addLane("Bad Lane") } == .invalidName("Bad Lane"))

        let r = try d.removeLane("qa")
        #expect(r.lanes.map(\.id) == ["intake", "dev"])
        #expect(r.chain() == ["intake", "plan", "build", "decide"])
        #expect(failure { try d.removeLane("nada") } == .unknownLane("nada"))

        let m = try d.moveLane("qa", by: -1)
        #expect(m.lanes.map(\.id) == ["intake", "qa", "dev"])
        #expect(m.chain() == ["intake", "review", "plan", "build", "decide", "ship"])
        #expect(m.lanes[2].steps == ["plan", "build", "decide", "ship"])
        let clamped = try d.moveLane("intake", by: -5)
        #expect(clamped.lanes.map(\.id) == ["intake", "dev", "qa"])
    }

    @Test func trocaOModoDaEntrega() throws {
        let d = FabDoc.template("feature")
        #expect(d.landMode("ship") == .merge, "\(String(describing: d.landMode("ship")))")
        let pr = try d.setLandMode("ship", .pr)
        #expect(step(pr, "ship")?.kind == .land(.pr), "\(String(describing: step(pr, "ship")?.kind))")
        #expect(pr.landMode("ship") == .pr && pr.chain() == d.chain(), "\(pr.steps.map(\.id))")
        let back = try pr.setLandMode("ship", .merge)
        #expect(back == d, "\(back.steps.map(\.id))")
        let notLand = failure { try d.setLandMode("decide", .pr) }
        #expect(notLand == .notLand("decide"), "\(String(describing: notLand))")
        let missing = failure { try d.setLandMode("nada", .pr) }
        #expect(missing == .unknownStep("nada"), "\(String(describing: missing))")
        #expect(d.landMode("decide") == nil, "\(String(describing: d.landMode("decide")))")
    }
}
