import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

let flowExampleYAML = """
name: Feature com revisão
mode: continuous
budget: { attempts: 4, tokens: 3M, minutes: 180, daily: 40M }
lanes:
  intake: { herd: triage, wip: 1, steps: [intake], status: { enter: claimed } }
  dev: { herd: backend-team, wip: 3, steps: [plan, build, decide], status: { enter: in-progress, done: in-review, fail: rework } }
  qa: { herd: qa-team, wip: 1, steps: [review, ship], status: { enter: in-review, done: done, fail: rework } }
steps:
  intake:
    source: { provider: github, query: "label:ready-for-dev", accept: { authors: [maintainer-a, maintainer-b] } }
  plan:
    needs: [intake]
    agent: shepherd
    spec: docs/plan-prompt.md
    produces: plan.json
    delegate: { workers: 3, agents: [sonnet] }
  build:
    needs: [plan]
    expand: { from: plan.json, agent: backend, max: 6 }
    delegate: { workers: 2, agents: [sonnet, haiku] }
  decide:
    needs: [build]
    check: scripts/ci/check-architecture.sh
    criterion: "The diff does not touch authentication and every new function has a test"
    on:
      fail: { goto: plan, max: 3, then: human }
  review:
    needs: [decide]
    review: { persona: security, rounds: 3, until: no-major }
    on:
      fail: { goto: build, max: 2, then: human }
  ship:
    needs: [review]
    land: true
"""

private func failure(_ text: String) -> String? {
    do { _ = try FlowYAML.parse(text); return nil } catch { return error.message }
}

@Suite struct FlowYAMLTests {
    @Test func lePassosDeTodosOsTipos() throws {
        let doc = try FlowYAML.parse(flowExampleYAML)
        #expect(doc.name == "Feature com revisão")
        #expect(doc.steps.map(\.id) == ["intake", "plan", "build", "decide", "review", "ship"])
        #expect(doc.lanes.map(\.id) == ["intake", "dev", "qa"])
        #expect(doc.isContinuous)
        #expect(doc.budget == FlowBudget(attempts: 4, tokens: "3M", minutes: 180, daily: "40M"))
        #expect(doc.lanes[1] == FlowLane(id: "dev", herd: "backend-team", wip: 3, steps: ["plan", "build", "decide"],
                                         enter: "in-progress", done: "in-review", fail: "rework"))
        #expect(doc.steps[0].kind == .source(provider: "github", server: nil, discover: nil, query: "label:ready-for-dev",
                                             authors: ["maintainer-a", "maintainer-b"], unverified: false))
        #expect(doc.steps[1].kind == .task(agent: "shepherd", spec: "docs/plan-prompt.md", scope: [], check: nil,
                                           produces: "plan.json", delegate: FlowDelegate(workers: .count(3), agents: ["sonnet"])))
        #expect(doc.steps[2].kind == .expand(from: "plan.json", agent: "backend", max: .count(6),
                                             delegate: FlowDelegate(workers: .count(2), agents: ["sonnet", "haiku"])))
        #expect(doc.steps[3].kind == .decide(check: "scripts/ci/check-architecture.sh",
                                             criterion: "The diff does not touch authentication and every new function has a test", judge: nil))
        #expect(doc.steps[3].onFail == FlowFail(goto: "plan", max: .count(3), then: .human, reset: false))
        #expect(doc.steps[4].kind == .review(persona: "security", rounds: 3, until: "no-major"))
        #expect(doc.steps[4].onFail?.goto == "build")
        #expect(doc.steps[5].kind == .land)
        #expect(doc.steps[5].needs == ["review"])
        #expect(doc.steps[1].line == 11)
    }

    @Test func maxUnlimitedEAusenteSaoSemLimite() throws {
        let doc = try FlowYAML.parse("""
        name: x
        steps:
          a: { agent: z, spec: s }
          b:
            needs: [a]
            expand: { from: p.json, agent: z }
          c:
            needs: [b]
            check: make
            on:
              fail: { goto: a, max: unlimited }
          d:
            needs: [b]
            expand: { from: p.json, agent: z, max: unlimited }
        """)
        #expect(doc.steps[1].kind == .expand(from: "p.json", agent: "z", max: .unlimited, delegate: nil))
        #expect(doc.steps[2].onFail == FlowFail(goto: "a", max: .unlimited, then: .human, reset: false))
        #expect(doc.steps[3].kind == .expand(from: "p.json", agent: "z", max: .unlimited, delegate: nil))
    }

    @Test func workersAsteriscoViraUnlimited() throws {
        let doc = try FlowYAML.parse("""
        name: x
        steps:
          a: { agent: z, spec: s, delegate: { workers: "*" } }
          b: { agent: z, spec: s, delegate: { workers: unlimited, agents: [x] } }
          c: { agent: z, spec: s, delegate: { agents: [x] } }
        """)
        guard case .task(_, _, _, _, _, let d0) = doc.steps[0].kind, case .task(_, _, _, _, _, let d1) = doc.steps[1].kind,
              case .task(_, _, _, _, _, let d2) = doc.steps[2].kind else { Issue.record("tipo"); return }
        #expect(d0 == FlowDelegate(workers: .unlimited, agents: []))
        #expect(d1 == FlowDelegate(workers: .unlimited, agents: ["x"]))
        #expect(d2 == FlowDelegate(workers: .unlimited, agents: ["x"]))
    }

    @Test func chaveDesconhecida() {
        let m = failure("""
        name: x
        steps:
          a:
            agent: z
            spec: s
            foo: 1
        """)
        #expect(m?.contains(" 6:") == true)
        #expect(m?.contains("foo") == true)
        #expect(failure("name: x\nzzz: 1")?.contains(" 2:") == true)
    }

    @Test func tipoTrocado() {
        #expect(failure("name: x\nlanes:\n  l: { wip: \"3\" }")?.contains(" 3:") == true)
        let max = failure("""
        name: x
        steps:
          a: { agent: z, spec: s }
          b:
            needs: [a]
            expand: { from: p.json, agent: z, max: no }
        """)
        #expect(max?.contains(" 6:") == true)
        let rounds = failure("""
        name: x
        steps:
          r:
            review: { persona: p, rounds: abc }
        """)
        #expect(rounds?.contains(" 4:") == true)
        let delegate = failure("""
        name: x
        steps:
          a:
            agent: z
            spec: s
            delegate: yes
        """)
        #expect(delegate?.contains(" 6:") == true)
        #expect(failure("name: x\nsteps:\n  a: { agent: z, spec: s, delegate: { workers: \"3\" } }") != nil)
        #expect(failure("name: x\nsteps:\n  a: { land: \"true\" }") != nil)
    }

    @Test func doisTiposNoMesmoPasso() {
        let m = failure("""
        name: x
        steps:
          a:
            agent: z
            spec: s
            land: true
        """)
        #expect(m?.contains(" 3:") == true)
        #expect(m?.contains("task") == true && m?.contains("land") == true)
        #expect(failure("name: x\nsteps:\n  a: { needs: [b] }")?.contains(" 3:") == true)
        #expect(failure("name: x\nsteps:\n  a: { agent: z, spec: s, criterion: c }") != nil)
    }

    @Test func semNome() {
        #expect(failure("steps: {}")?.contains("name") == true)
        #expect(failure("") != nil)
    }

    @Test func arquivoGrandeDemais() {
        let big = "name: x\n# " + String(repeating: "a", count: FlowFormat.maxBytes)
        #expect(failure(big) != nil)
    }

    @Test func passosDemais() {
        let steps = (0...FlowFormat.maxSteps).map { "  s\($0): { agent: z, spec: s }" }.joined(separator: "\n")
        #expect(failure("name: x\nsteps:\n" + steps) != nil)
        let ok = (0..<FlowFormat.maxSteps).map { "  s\($0): { agent: z, spec: s }" }.joined(separator: "\n")
        #expect(failure("name: x\nsteps:\n" + ok) == nil)
    }

    @Test func crlfEBomLeemIgual() throws {
        let plain = try FlowYAML.parse(flowExampleYAML)
        let crlf = "\u{FEFF}" + flowExampleYAML.replacingOccurrences(of: "\n", with: "\r\n")
        #expect(try FlowYAML.parse(crlf) == plain)
    }

    @Test func tabNaIndentacao() {
        #expect(failure("name: x\nsteps:\n\ta: { agent: z, spec: s }") != nil)
    }

    @Test func jsonEquivalenteAoYaml() throws {
        let json = """
        {"name": "x", "budget": "unlimited", "steps": {
          "a": {"agent": "z", "spec": "s"},
          "b": {"needs": ["a"], "check": "make", "on": {"fail": {"goto": "a", "max": 2, "then": "stop"}}}
        }}
        """
        let yaml = """
        name: x
        budget: unlimited
        steps:
          a: { agent: z, spec: s }
          b:
            needs: [a]
            check: make
            on:
              fail: { goto: a, max: 2, then: stop }
        """
        let doc = try FlowYAML.parse(json)
        let other = try FlowYAML.parse(yaml)
        #expect(doc == other)
        #expect(doc.steps[1].onFail == FlowFail(goto: "a", max: .count(2), then: .stop, reset: false))
    }

    @Test func failHumanSemObjeto() throws {
        let doc = try FlowYAML.parse("""
        name: x
        steps:
          a: { agent: z, spec: s }
          b:
            needs: [a]
            check: make
            on:
              fail: human
        """)
        #expect(doc.steps[1].onFail == nil)
        #expect(failure("name: x\nsteps:\n  b:\n    check: make\n    on:\n      fail: stop") != nil)
        #expect(failure("name: x\nsteps:\n  b:\n    check: make\n    on:\n      fail: { max: 2 }") != nil)
    }
}
