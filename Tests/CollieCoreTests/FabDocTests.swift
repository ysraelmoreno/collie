import Testing
import Foundation
@testable import CollieCore

@Suite struct FabDocTests {
    private func every() -> FabDoc {
        FabDoc(
            name: "tudo",
            budget: FabBudget(attempts: 4, tokens: "3M", minutes: 180, daily: "40M"),
            gate: "scripts/ci/lint.sh",
            lanes: [FabLane(id: "dev", herd: "backend-team", wip: 3, steps: ["plan"], enter: "claimed", done: "in-review", fail: "rework")],
            steps: [
                FabStep(id: "intake", kind: .source(FabSourceSpec(provider: "github", server: nil, discover: nil, query: "label:ready",
                                                     authors: ["maintainer-a"], unverified: false))),
                FabStep(id: "plan", needs: ["intake"],
                         kind: .task(agent: "shepherd", spec: "docs/plan.md", scope: ["services/**"], check: "make test",
                                     produces: "plan.json", delegate: FabDelegate(workers: .count(3), agents: ["sonnet"]))),
                FabStep(id: "build", needs: ["plan"],
                         kind: .expand(from: "plan.json", agent: "backend", max: .count(6), delegate: nil)),
                FabStep(id: "decide", needs: ["build"], kind: .decide(check: "make check", criterion: "ok", judge: "quick"),
                         onFail: FabFail(goto: "plan", max: .count(3), then: .defer, reset: true)),
                FabStep(id: "review", needs: ["decide"], kind: .review(persona: "security", rounds: 3, until: "no-major"),
                         onFail: FabFail(goto: "build", max: .unlimited, then: .stop)),
                FabStep(id: "ok", needs: ["review"], kind: .human),
                FabStep(id: "ship", needs: ["ok"], kind: .land(.merge)),
            ])
    }

    @Test func isContinuousComSource() {
        #expect(every().isContinuous)
        var doc = every()
        doc.steps.removeFirst()
        #expect(!doc.isContinuous)
        #expect(!FabDoc(name: "vazio").isContinuous)
    }

    @Test func nomeValido() {
        for ok in ["plan", "fix-1", "a_b", "1x", String(repeating: "a", count: 64)] { #expect(FabFormat.isName(ok), "\(ok)") }
        for bad in ["Plan", "a b", "", "-x", "_x", "a.b", "ação", String(repeating: "a", count: 65)] { #expect(!FabFormat.isName(bad), "\(bad)") }
    }

    @Test func codableIdaEVolta() throws {
        let doc = every()
        let back = try JSONDecoder().decode(FabDoc.self, from: JSONEncoder().encode(doc))
        #expect(back == doc)
        #expect(back.steps.count == 7)
    }

    @Test func limiteSemLimiteDiferenteDeCount() throws {
        #expect(FabLimit.unlimited != .count(1))
        #expect(FabLimit.count(2) == .count(2))
        let data = try JSONEncoder().encode([FabLimit.unlimited, .count(5)])
        #expect(try JSONDecoder().decode([FabLimit].self, from: data) == [.unlimited, .count(5)])
    }

    @Test func linhaNaoEntraNaIgualdade() {
        let a = FabStep(id: "x", kind: .land(.merge), line: 3)
        #expect(a == FabStep(id: "x", kind: .land(.merge), line: 9))
    }
}
