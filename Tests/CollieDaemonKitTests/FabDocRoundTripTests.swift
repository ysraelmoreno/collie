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

    @Test func verifyEDividoIdaEVolta() throws {
        let doc = try FabYAML.parse(fabVerifyYAML)
        #expect(doc.steps[2].verify != nil && doc.steps[2].onFail?.env != nil && doc.steps[2].onFail?.escalate != nil)
        #expect(try FabYAML.parse(doc.yaml()) == doc)
        #expect(try FabYAML.parse(doc.json()) == doc)

        var onlyEnv = doc
        onlyEnv.steps[2].onFail = FabFail(goto: "", env: FabRetry(retry: 3, then: .defer))
        #expect(try FabYAML.parse(onlyEnv.yaml()) == onlyEnv)
        #expect(try FabYAML.parse(onlyEnv.json()) == onlyEnv)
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
                FabStep(id: "l", needs: ["h"], kind: .land(.merge)),
            ])
        #expect(try FabYAML.parse(doc.yaml()) == doc)
        #expect(try FabYAML.parse(doc.json()) == doc)
    }

    @Test func fonteComTodosOsCampos() throws {
        let doc = FabDoc(name: "f", steps: [
            FabStep(id: "in", kind: .source(FabSourceSpec(provider: "mcp", server: "linear", discover: "cmd d", query: "q: 1", authors: ["a", "b"], unverified: true))),
            FabStep(id: "ex", needs: ["in"], kind: .expand(from: "p/*.json", agent: "x", max: .count(3),
                                                           delegate: FabDelegate(workers: .unlimited, agents: []))),
        ])
        #expect(try FabYAML.parse(doc.yaml()) == doc)
        #expect(try FabYAML.parse(doc.json()) == doc)
    }

    @Test func fonteDeCadaProvedorIdaEVolta() throws {
        let specs = [
            FabSourceSpec(provider: "command", discover: "./d.sh --json", query: "status: open", authors: ["a"], poll: 90,
                          command: "sh \"tasks\".sh", commands: FabSourceOps(list: "./l.sh", claim: "./c.sh", report: "./r.sh", close: "./x.sh")),
            FabSourceSpec(provider: "mcp", server: "tracker", authors: ["@b"], tools: FabSourceOps(list: "list_issues", close: "close_issue")),
            FabSourceSpec(provider: "github", query: "label:ready", authors: ["a", "b"], repo: "owner/name"),
            FabSourceSpec(provider: "folder", unverified: true, folder: "tasks/inbox"),
        ]
        for spec in specs {
            let doc = FabDoc(name: "f", steps: [
                FabStep(id: "in", kind: .source(spec)),
                FabStep(id: "a", needs: ["in"], kind: .task(agent: "x", spec: "docs/do.md", scope: [], check: nil, produces: nil, delegate: nil)),
            ])
            let yaml = try FabYAML.parse(doc.yaml())
            #expect(yaml == doc, "\(doc.yaml())")
            let json = try FabYAML.parse(doc.json())
            #expect(json == doc, "\(doc.json())")
        }
    }
}
