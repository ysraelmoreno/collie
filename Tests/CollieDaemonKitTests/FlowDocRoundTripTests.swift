import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

@Suite struct FlowDocRoundTripTests {
    @Test func yamlLeDeVoltaIgual() throws {
        let doc = try FlowYAML.parse(flowExampleYAML)
        #expect(try FlowYAML.parse(doc.yaml()) == doc)
    }

    @Test func jsonLeDeVoltaIgual() throws {
        let doc = try FlowYAML.parse(flowExampleYAML)
        #expect(try FlowYAML.parse(doc.json()) == doc)
    }

    @Test func textoDificilSobrevive() throws {
        let doc = FlowDoc(
            name: "Ação \"nova\" 🐑: # x",
            budget: FlowBudget(attempts: 1, tokens: "3000000", minutes: 5, daily: "1.5M"),
            gate: "make: all",
            lanes: [FlowLane(id: "a_1", herd: "", wip: 2, steps: ["s_1"], enter: "em: curso", done: nil, fail: "rework")],
            steps: [
                FlowStep(id: "s_1", kind: .task(agent: "", spec: "l1\n\nl2 \"q\"\n  indentada", scope: ["a/**", "b c"], check: "echo 'x' | cat",
                                                produces: "plan.json", delegate: FlowDelegate(workers: .count(2), agents: ["x", "y"]))),
                FlowStep(id: "2nd", needs: ["s_1"], kind: .decide(check: nil, criterion: "ok\ttab", judge: "quick"),
                         onFail: FlowFail(goto: "s_1", max: .count(2), then: .defer, reset: true)),
                FlowStep(id: "true", needs: ["2nd"], kind: .review(persona: "sec", rounds: 4, until: "no-major")),
                FlowStep(id: "h", needs: ["true"], kind: .human),
                FlowStep(id: "l", needs: ["h"], kind: .land),
            ])
        #expect(try FlowYAML.parse(doc.yaml()) == doc)
        #expect(try FlowYAML.parse(doc.json()) == doc)
    }

    @Test func fonteComTodosOsCampos() throws {
        let doc = FlowDoc(name: "f", steps: [
            FlowStep(id: "in", kind: .source(provider: "mcp", server: "linear", discover: "cmd d", query: "q: 1", authors: ["a", "b"], unverified: true)),
            FlowStep(id: "ex", needs: ["in"], kind: .expand(from: "p/*.json", agent: "x", max: .count(3),
                                                           delegate: FlowDelegate(workers: .unlimited, agents: []))),
        ])
        #expect(try FlowYAML.parse(doc.yaml()) == doc)
        #expect(try FlowYAML.parse(doc.json()) == doc)
    }
}
