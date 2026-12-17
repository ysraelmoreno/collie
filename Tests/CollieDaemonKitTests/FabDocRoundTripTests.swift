import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

@Suite struct FabDocRoundTripTests {
    @Test func yamlLeDeVoltaIgual() throws {
        let doc = try FabYAML.parse(fabExampleYAML)
        #expect(try FabYAML.parse(doc.yaml()) == doc)
    }

    @Test func jsonLeDeVoltaIgual() throws {
        let doc = try FabYAML.parse(fabExampleYAML)
        #expect(try FabYAML.parse(doc.json()) == doc)
    }

    @Test func textoDificilSobrevive() throws {
        let doc = FabDoc(
            name: "Ação \"nova\" 🐑: # x",
            budget: FabBudget(attempts: 1, tokens: "3000000", minutes: 5, daily: "1.5M"),
            gate: "make: all",
            maxTerminals: 7,
            lanes: [FabLane(id: "a_1", herd: "", wip: 2, steps: ["s_1"], enter: "em: curso", done: nil, fail: "rework")],
            steps: [
                FabStep(id: "s_1", kind: .task(agent: "", spec: "l1\n\nl2 \"q\"\n  indentada", scope: ["a/**", "b c"], check: "echo 'x' | cat",
                                                produces: "plan.json", delegate: FabDelegate(workers: .count(2), agents: ["x", "y"]))),
                FabStep(id: "2nd", needs: ["s_1"], kind: .decide(check: nil, criterion: "ok\ttab", judge: "quick"),
                         onFail: FabFail(goto: "s_1", max: .count(2), then: .defer, reset: true)),
                FabStep(id: "true", needs: ["2nd"], kind: .review(persona: "sec", rounds: 4, until: "no-major")),
                FabStep(id: "h", needs: ["true"], kind: .human),
                FabStep(id: "l", needs: ["h"], kind: .land),
            ])
        #expect(try FabYAML.parse(doc.yaml()) == doc)
        #expect(try FabYAML.parse(doc.json()) == doc)
    }

    @Test func fonteComTodosOsCampos() throws {
        let doc = FabDoc(name: "f", steps: [
            FabStep(id: "in", kind: .source(provider: "mcp", server: "linear", discover: "cmd d", query: "q: 1", authors: ["a", "b"], unverified: true)),
            FabStep(id: "ex", needs: ["in"], kind: .expand(from: "p/*.json", agent: "x", max: .count(3),
                                                           delegate: FabDelegate(workers: .unlimited, agents: []))),
        ])
        #expect(try FabYAML.parse(doc.yaml()) == doc)
        #expect(try FabYAML.parse(doc.json()) == doc)
    }
}
