import Testing
import Foundation
@testable import CollieCore

private func task(_ id: String, needs: [String] = [], fail: FabFail? = nil) -> FabStep {
    FabStep(id: id, needs: needs, kind: .task(agent: "x", spec: "s.md", scope: [], check: nil, produces: nil, delegate: nil), onFail: fail)
}

private func intake(_ triage: FabTriage?, claim: FabLabelEdit? = nil, provider: String = "github") -> FabStep {
    FabStep(id: "intake", kind: .source(FabSourceSpec(provider: provider, authors: ["dono"], claimLabels: claim, triage: triage)))
}

private let may = FabMay(labels: ["bug"], lanes: ["bug", "feat"])

private func doc(_ triage: FabTriage? = FabTriage(agent: "claude", spec: "t.md", may: may), review: FabFail? = nil) -> FabDoc {
    FabDoc(name: "t", budget: FabBudget(attempts: 9),
           lanes: [FabLane(id: "in", herd: "h", steps: ["intake"]), FabLane(id: "bug", herd: "h", steps: ["fix"]),
                   FabLane(id: "feat", herd: "h", steps: ["build"]), FabLane(id: "qa", herd: "h", steps: ["review"])],
           steps: [intake(triage), task("fix", needs: ["intake"]), task("build", needs: ["intake"]),
                   task("review", needs: ["fix", "build"], fail: review)])
}

private let input = FabItemInput(id: "i1")

@Suite struct FabTriageMachineTests {
    @Test func semTriageAFonteContinuaPassandoDeCara() {
        let m = FabMachine(doc: doc(nil))
        let (c, fx) = m.start(item: input)
        #expect(c.passed.contains("intake"))
        #expect(fx.contains(.runTask("fix")) && fx.contains(.runTask("build")))
    }

    @Test func triageRodaAntesDeTudo() {
        let m = FabMachine(doc: doc())
        let (c, fx) = m.start(item: input)
        #expect(fx == [.setStatus(.started), .runTask("intake")])
        #expect(c.stage["intake"] == .run && !c.passed.contains("intake"))
    }

    @Test func rotaPulaAsOutrasEtapasDoMay() {
        let m = FabMachine(doc: doc())
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .routed("intake", lane: "bug"))
        #expect(fx.contains(.runTask("fix")) && !fx.contains(.runTask("build")))
        #expect(c.skipped == ["build"] && c.passed.contains("build"))
        (c, fx) = m.step(c, .passed("fix"))
        #expect(fx.contains(.runTask("review")))
        (c, fx) = m.step(c, .passed("review"))
        #expect(c.phase == .done)
    }

    @Test func voltaNaoRessuscitaEtapaPulada() {
        let m = FabMachine(doc: doc(review: FabFail(goto: "fix", max: .count(2))))
        var (c, fx) = m.start(item: input)
        (c, _) = m.step(c, .routed("intake", lane: "bug"))
        (c, _) = m.step(c, .passed("fix"))
        (c, fx) = m.step(c, .failed("review", "x"))
        #expect(fx.contains(.runTask("fix")) && !fx.contains(.runTask("build")))
        #expect(c.passed.contains("build"))
    }

    @Test func rotaForaDoMayOuSemLaneBloqueiaEChamaODono() {
        let m = FabMachine(doc: doc())
        for lane in ["qa", nil] as [String?] {
            var (c, fx) = m.start(item: input)
            (c, fx) = m.step(c, .routed("intake", lane: lane))
            #expect(c.blocked == "intake")
            #expect(fx == [.setStatus(.needsHuman), .askHuman("intake")])
            #expect(!c.passed.contains("fix") && !c.passed.contains("build"))
        }
    }

    @Test func falhaDaTriagemPedePermitirQueRodaDeNovoOuNegarQueEncerra() {
        let m = FabMachine(doc: doc())
        var (c, fx) = m.start(item: input)
        (c, fx) = m.step(c, .failed("intake", "malformado"))
        #expect(c.blocked == "intake" && fx.contains(.askHuman("intake")))
        let (again, rerun) = m.step(c, .humanAllowed("intake"))
        #expect(rerun.contains(.runTask("intake")) && again.blocked == nil)
        let (denied, end) = m.step(c, .humanDenied)
        #expect(denied.phase == .failed && end.contains(.finish(.failed)))
    }

    @Test func validadorDaTriage() {
        func errors(_ d: FabDoc) -> [String] { FabValidator.validate(d).filter { $0.level == .error }.map(\.message) }
        func warnings(_ d: FabDoc) -> [String] { FabValidator.validate(d).filter { $0.level == .warning }.map(\.message) }
        #expect(errors(doc()).isEmpty)
        #expect(!errors(doc(FabTriage(agent: "c", spec: "", may: may))).isEmpty)
        #expect(!errors(doc(FabTriage(agent: "c", spec: "../x.md", may: may))).isEmpty)
        #expect(!errors(doc(FabTriage(agent: "c", spec: "t.md", may: FabMay(lanes: ["nada"])))).isEmpty)
        #expect(!errors(doc(FabTriage(agent: "c", spec: "t.md", may: FabMay(lanes: ["in", "bug"])))).isEmpty)
        #expect(!errors(doc(FabTriage(agent: "c", spec: "t.md", may: FabMay(labels: ["a,b"])))).isEmpty)
        #expect(!warnings(doc(FabTriage(agent: "c", spec: "t.md"))).isEmpty)
        var d = doc(nil)
        d.steps[0] = intake(nil, claim: FabLabelEdit(add: ["x"], remove: ["x"]))
        #expect(!errors(d).isEmpty)
        d.steps[0] = intake(nil, claim: FabLabelEdit(add: ["x"]), provider: "folder")
        #expect(warnings(d).contains { $0.contains("github") })
    }

    @Test func renomearERemoverEtapaAtualizaOMay() throws {
        let renamed = try doc().rename(lane: "bug", to: "bugs")
        #expect(renamed.triage("intake")?.may.lanes == ["bugs", "feat"])
        let removed = try doc().removeLane("feat")
        #expect(removed.triage("intake")?.may.lanes == ["bug"])
    }
}
