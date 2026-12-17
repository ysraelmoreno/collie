import Testing
import Foundation
@testable import CollieCore

@Suite struct FlowDocWriterTests {
    private func doc() -> FlowDoc {
        FlowDoc(
            name: "a: \"b\" #c",
            budget: FlowBudget(attempts: 2, tokens: "3M"),
            lanes: [FlowLane(id: "dev", herd: "time", wip: 2, steps: ["a", "b"], enter: "x: y")],
            steps: [
                FlowStep(id: "a", kind: .task(agent: "claude", spec: "linha 1\nlinha 2: \"q\" # não é comentário", scope: ["src/**"],
                                              check: nil, produces: nil, delegate: FlowDelegate(workers: .unlimited, agents: []))),
                FlowStep(id: "b", needs: ["a"], kind: .expand(from: "p.json", agent: "claude", max: .unlimited, delegate: nil),
                         onFail: FlowFail(goto: "a", max: .unlimited, then: .stop, reset: true)),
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

    @Test func textoComDoisPontosEAspasEscapado() {
        let y = doc().yaml()
        #expect(y.contains("name: \"a: \\\"b\\\" #c\""))
        #expect(y.contains("spec: \"linha 1\\nlinha 2: \\\"q\\\" # não é comentário\""))
        #expect(y.contains("enter: \"x: y\""))
        #expect(!FlowDoc.hasComment(y))
    }

    @Test func unlimitedEscritoComoPalavra() {
        let y = doc().yaml()
        #expect(y.contains("max: unlimited"))
        #expect(y.contains("workers: unlimited"))
        #expect(y.contains("budget: { attempts: 2, tokens: \"3M\" }"))
        #expect(FlowDoc(name: "x").yaml().contains("budget: unlimited"))
    }

    @Test func comentarioDetectado() {
        #expect(FlowDoc.hasComment("name: x # nota"))
        #expect(FlowDoc.hasComment("# topo\nname: x"))
        #expect(!FlowDoc.hasComment("name: \"a # b\""))
        #expect(!FlowDoc.hasComment(doc().yaml()))
    }
}
