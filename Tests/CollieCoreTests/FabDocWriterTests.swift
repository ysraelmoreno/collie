import Testing
import Foundation
@testable import CollieCore

@Suite struct FabDocWriterTests {
    private func doc() -> FabDoc {
        FabDoc(
            name: "a: \"b\" #c",
            budget: FabBudget(attempts: 2, tokens: "3M"),
            lanes: [FabLane(id: "dev", herd: "time", wip: 2, steps: ["a", "b"], enter: "x: y")],
            steps: [
                FabStep(id: "a", kind: .task(agent: "claude", spec: "linha 1\nlinha 2: \"q\" # não é comentário", scope: ["src/**"],
                                              check: nil, produces: nil, delegate: FabDelegate(workers: .unlimited, agents: []))),
                FabStep(id: "b", needs: ["a"], kind: .expand(from: "p.json", agent: "claude", max: .unlimited, delegate: nil),
                         onFail: FabFail(goto: "a", max: .unlimited, then: .stop, reset: true)),
            ])
    }

    @Test func jsonLeDeVoltaIgual() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(doc().json().utf8)) as? [String: Any])
        #expect(object["name"] as? String == "a: \"b\" #c")
        #expect((object["budget"] as? [String: Any])?["attempts"] as? Int == 2)
        let steps = try #require(object["steps"] as? [String: Any])
        let a = try #require(steps["a"] as? [String: Any])
        #expect(a["spec"] as? String == "linha 1\nlinha 2: \"q\" # não é comentário")
        #expect((a["delegate"] as? [String: Any])?["workers"] as? String == "unlimited")
        let b = try #require(steps["b"] as? [String: Any])
        #expect(b["needs"] as? [String] == ["a"])
        let fail = try #require((b["on"] as? [String: Any])?["fail"] as? [String: Any])
        #expect(fail["goto"] as? String == "a" && fail["then"] as? String == "stop" && fail["reset"] as? Bool == true)
    }

    @Test func escreveVerifyEDividido() throws {
        var d = doc()
        d.steps[1].verify = FabVerify(check: "swift test --filter '{tests}'", judge: "claude", spec: "docs/v.md")
        d.steps[1].onFail = FabFail(goto: "self", max: .count(2), then: .human,
                                    env: FabRetry(retry: 2, then: .stop), escalate: FabEscalate(goto: "a", max: .count(1)))
        let y = d.yaml()
        #expect(y.contains("verify: { check: \"swift test --filter '{tests}'\", judge: \"claude\", spec: \"docs/v.md\" }"))
        #expect(y.contains("dev: { goto: \"self\", max: 2, then: human, escalate: { goto: \"a\", max: 1 } }"))
        #expect(y.contains("env: { retry: 2, then: stop }"))

        let object = try #require(try JSONSerialization.jsonObject(with: Data(d.json().utf8)) as? [String: Any])
        let b = try #require((object["steps"] as? [String: Any])?["b"] as? [String: Any])
        let fail = try #require((b["on"] as? [String: Any])?["fail"] as? [String: Any])
        #expect((fail["env"] as? [String: Any])?["retry"] as? Int == 2)
        #expect((fail["dev"] as? [String: Any])?["goto"] as? String == "self")
    }

    @Test func textoComDoisPontosEAspasEscapado() {
        let y = doc().yaml()
        #expect(y.contains("name: \"a: \\\"b\\\" #c\""))
        #expect(y.contains("spec: \"linha 1\\nlinha 2: \\\"q\\\" # não é comentário\""))
        #expect(y.contains("enter: \"x: y\""))
        #expect(!FabDoc.hasComment(y))
    }

    @Test func unlimitedEscritoComoPalavra() {
        let y = doc().yaml()
        #expect(y.contains("max: unlimited"))
        #expect(y.contains("workers: unlimited"))
        #expect(y.contains("budget: { attempts: 2, tokens: \"3M\" }"))
        #expect(FabDoc(name: "x").yaml().contains("budget: unlimited"))
    }

    @Test func comentarioDetectado() {
        #expect(FabDoc.hasComment("name: x # nota"))
        #expect(FabDoc.hasComment("# topo\nname: x"))
        #expect(!FabDoc.hasComment("name: \"a # b\""))
        #expect(!FabDoc.hasComment(doc().yaml()))
    }

    @Test func maxTerminalsEscrito() throws {
        var d = doc()
        #expect(!d.yaml().contains("max-terminals"))
        d.maxTerminals = 5
        let y = d.yaml()
        #expect(y.contains("max-terminals: 5"), "\(y)")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(d.json().utf8)) as? [String: Any])
        #expect(object["max-terminals"] as? Int == 5, "\(object)")
    }
}
