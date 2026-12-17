import Testing
import Foundation
@testable import CollieCore

private func task(_ id: String, needs: [String] = [], agent: String = "a", produces: String? = nil, check: String? = nil,
                  delegate: FlowDelegate? = nil, fail: FlowFail? = nil) -> FlowStep {
    FlowStep(id: id, needs: needs, kind: .task(agent: agent, spec: "s", scope: [], check: check, produces: produces, delegate: delegate), onFail: fail)
}

private func doc(_ steps: [FlowStep], lanes: [FlowLane] = [], budget: FlowBudget = FlowBudget(attempts: 1)) -> FlowDoc {
    FlowDoc(name: "t", budget: budget, lanes: lanes, steps: steps)
}

private func has(_ d: FlowDoc, _ level: FlowIssue.Level, _ token: String, step: String? = nil) -> Bool {
    FlowValidator.validate(d).contains { $0.level == level && $0.message.contains(token) && (step == nil || $0.step == step) }
}

private func example() -> FlowDoc {
    FlowDoc(
        name: "Feature",
        budget: FlowBudget(attempts: 4, tokens: "3M", minutes: 180, daily: "40M"),
        lanes: [
            FlowLane(id: "intake", herd: "triage", wip: 1, steps: ["intake"], enter: "claimed"),
            FlowLane(id: "dev", herd: "backend-team", wip: 3, steps: ["plan", "build", "decide"], enter: "in-progress", done: "in-review", fail: "rework"),
            FlowLane(id: "qa", herd: "qa-team", wip: 1, steps: ["review", "ship"], enter: "in-review", done: "done", fail: "rework"),
        ],
        steps: [
            FlowStep(id: "intake", kind: .source(provider: "github", server: nil, discover: nil, query: "label:ready-for-dev",
                                                 authors: ["maintainer-a"], unverified: false)),
            task("plan", needs: ["intake"], agent: "shepherd", produces: "plan.json", delegate: FlowDelegate(workers: .count(3), agents: ["sonnet"])),
            FlowStep(id: "build", needs: ["plan"],
                     kind: .expand(from: "plan.json", agent: "backend", max: .count(6), delegate: FlowDelegate(workers: .count(2), agents: ["sonnet"]))),
            FlowStep(id: "decide", needs: ["build"], kind: .decide(check: "scripts/ci/check-architecture.sh", criterion: "ok", judge: nil),
                     onFail: FlowFail(goto: "plan", max: .count(3), then: .human)),
            FlowStep(id: "review", needs: ["decide"], kind: .review(persona: "security", rounds: 3, until: "no-major"),
                     onFail: FlowFail(goto: "build", max: .count(2), then: .human)),
            FlowStep(id: "ship", needs: ["review"], kind: .land),
        ])
}

@Suite struct FlowValidatorTests {
    @Test func exemploSemErros() {
        let issues = FlowValidator.validate(example())
        #expect(!issues.contains { $0.level == .error })
        #expect(issues.isEmpty)
    }

    @Test func terminaisNoPiorCaso() {
        #expect(FlowValidator.worstCaseTerminals(example()) == 59)
        var d = example()
        d.steps[1] = task("plan", needs: ["intake"], agent: "shepherd", produces: "plan.json", delegate: FlowDelegate(workers: .unlimited))
        #expect(FlowValidator.worstCaseTerminals(d) == nil)
        var e = example()
        e.steps[2] = FlowStep(id: "build", needs: ["plan"], kind: .expand(from: "plan.json", agent: "b", max: .unlimited, delegate: nil))
        #expect(FlowValidator.worstCaseTerminals(e) == nil)
        let empty = FlowDoc(name: "x", lanes: [FlowLane(id: "l", wip: 2)])
        #expect(FlowValidator.worstCaseTerminals(empty) == 2)
    }

    @Test func nomeInvalidoERepetido() {
        #expect(has(doc([task("Bad")]), .error, "a-z0-9", step: "Bad"))
        #expect(has(doc([task("a"), task("a")]), .error, "(x2)", step: "a"))
        #expect(has(doc([task("a")], lanes: [FlowLane(id: "Bad", herd: "h", steps: ["a"])]), .error, "lanes a-z0-9"))
        #expect(has(doc([task("a")], lanes: [FlowLane(id: "l", herd: "h", steps: ["a"]), FlowLane(id: "l", herd: "h")]), .error, "lanes x2"))
    }

    @Test func needsEGotoInexistentes() {
        #expect(has(doc([task("a", needs: ["zz"])]), .error, "needs", step: "a"))
        let g = doc([task("a"), task("b", needs: ["a"], fail: FlowFail(goto: "zz"))])
        #expect(has(g, .error, "goto", step: "b"))
        #expect(!has(g, .error, "needs", step: "b"))
    }

    @Test func gotoPrecisaSerAncestral() {
        let d = doc([task("a"), task("b", needs: ["a"]), task("c", needs: ["a"], fail: FlowFail(goto: "b", max: .count(1)))])
        #expect(has(d, .error, "needs", step: "c"))
        let self_ = doc([task("a", fail: FlowFail(goto: "a", max: .count(1)))])
        #expect(has(self_, .error, "goto", step: "a"))
        let ok = doc([task("a"), task("b", needs: ["a"], fail: FlowFail(goto: "a", max: .count(1)))])
        #expect(!ok.steps.isEmpty && !has(ok, .error, "goto"))
    }

    @Test func cicloEmNeeds() {
        let d = doc([task("a"), task("b", needs: ["a", "c"]), task("c", needs: ["b"])])
        #expect(has(d, .error, "↺"))
        #expect(!has(doc([task("a"), task("b", needs: ["a"])]), .error, "↺"))
    }

    @Test func passoSemEntrada() {
        let d = FlowDoc(name: "t", budget: FlowBudget(attempts: 1), steps: [
            FlowStep(id: "d", kind: .decide(check: "x", criterion: nil, judge: nil)),
            FlowStep(id: "r", kind: .review(persona: "p", rounds: 1, until: "no-major")),
            FlowStep(id: "h", kind: .human),
            FlowStep(id: "l", kind: .land),
            FlowStep(id: "e", kind: .expand(from: "a.json", agent: "x", max: .count(1), delegate: nil)),
            task("t"),
        ])
        for id in ["d", "r", "h", "l", "e"] { #expect(has(d, .error, "needs=[]", step: id), "\(id)") }
        #expect(!has(d, .error, "needs=[]", step: "t"))
    }

    @Test func sourceRegras() {
        func source(_ provider: String, server: String? = nil, discover: String? = nil, authors: [String] = ["a"], unverified: Bool = false,
                    needs: [String] = []) -> FlowDoc {
            doc([task("t"), FlowStep(id: "s", needs: needs, kind: .source(provider: provider, server: server, discover: discover, query: "q",
                                                                          authors: authors, unverified: unverified))])
        }
        #expect(has(source("github", needs: ["t"]), .error, "source", step: "s"))
        #expect(has(source(""), .error, "provider", step: "s"))
        #expect(has(source("mcp"), .error, "server", step: "s"))
        #expect(!has(source("mcp", server: "linear"), .error, "server"))
        #expect(has(source("command"), .warning, "discover", step: "s"))
        #expect(!has(source("command", discover: "d"), .warning, "discover"))
        #expect(has(source("github", authors: []), .warning, "authors", step: "s"))
        #expect(!has(source("github", authors: [], unverified: true), .warning, "authors"))
    }

    @Test func expandRegras() {
        func expand(_ from: String, produces: String? = "plan.json", max: FlowLimit = .count(2)) -> FlowDoc {
            doc([task("p", produces: produces), FlowStep(id: "e", needs: ["p"], kind: .expand(from: from, agent: "x", max: max, delegate: nil))])
        }
        #expect(has(expand(""), .error, "from", step: "e"))
        #expect(has(expand("/etc/x.json"), .error, "from", step: "e"))
        #expect(has(expand("../x.json"), .error, "from", step: "e"))
        #expect(has(expand("**/x.json"), .error, "from", step: "e"))
        #expect(has(doc([task("p", produces: "../o.json")]), .error, "produces", step: "p"))
        #expect(has(doc([task("p", produces: "/o.json")]), .error, "produces", step: "p"))
        #expect(!has(expand("plan.json"), .error, "from"))
        #expect(has(expand("plan.json", max: .unlimited), .warning, "max", step: "e"))
        #expect(has(expand("plan.json", produces: nil), .warning, "produces", step: "e"))
    }

    @Test func curingaCombina() {
        func expand(_ from: String, produces: String) -> FlowDoc {
            doc([task("p", produces: produces), FlowStep(id: "e", needs: ["p"], kind: .expand(from: from, agent: "x", max: .count(2), delegate: nil))])
        }
        #expect(!has(expand("plan-*.json", produces: "plan-a.json"), .warning, "produces", step: "e"))
        #expect(!has(expand("plan-a.json", produces: "plan-*.json"), .warning, "produces", step: "e"))
        #expect(has(expand("plan-*.json", produces: "outro.json"), .warning, "produces", step: "e"))
        #expect(has(expand("a/*.json", produces: "a/b/c.json"), .warning, "produces", step: "e"))
        #expect(!has(expand("p?.json", produces: "p1.json"), .warning, "produces", step: "e"))
    }

    @Test func decideSemCheckNemCriterion() {
        let d = doc([task("a"), FlowStep(id: "d", needs: ["a"], kind: .decide(check: nil, criterion: nil, judge: nil))])
        #expect(has(d, .error, "check", step: "d"))
        let ok = doc([task("a"), FlowStep(id: "d", needs: ["a"], kind: .decide(check: nil, criterion: "c", judge: nil))])
        #expect(!has(ok, .error, "check"))
    }

    @Test func wipMenorQueUm() {
        #expect(has(doc([task("a")], lanes: [FlowLane(id: "l", herd: "h", wip: 0, steps: ["a"])]), .error, "wip"))
    }

    @Test func passoEmDuasEtapasOuInexistente() {
        let two = doc([task("a")], lanes: [FlowLane(id: "l1", herd: "h", steps: ["a"]), FlowLane(id: "l2", herd: "h", steps: ["a"])])
        #expect(has(two, .error, "2 lanes", step: "a"))
        #expect(has(doc([task("a")], lanes: [FlowLane(id: "l", herd: "h", steps: ["a", "zz"])]), .error, "steps"))
    }

    @Test func inalcancavel() {
        let d = doc([task("a", needs: ["b"]), task("b", needs: ["a"])])
        #expect(has(d, .error, "⊘", step: "a"))
        #expect(!has(doc([task("a"), task("b", needs: ["a"])]), .error, "⊘"))
    }

    @Test func orcamentoComFormatoErrado() {
        #expect(has(doc([task("a")], budget: FlowBudget(tokens: "3 milhões")), .error, "budget.tokens"))
        #expect(has(doc([task("a")], budget: FlowBudget(daily: "-1")), .error, "budget.daily"))
        #expect(!has(doc([task("a")], budget: FlowBudget(tokens: "1.5M", daily: "40K")), .error, "budget"))
        #expect(!has(doc([task("a")], budget: FlowBudget(tokens: "3000000")), .error, "budget"))
    }

    @Test func avisos() {
        let fail = doc([task("a"), task("b", needs: ["a"], fail: FlowFail(goto: "a"))])
        #expect(has(fail, .warning, "on.fail", step: "b"))
        #expect(has(doc([task("a")], budget: FlowBudget()), .warning, "budget"))
        #expect(!has(doc([task("a")]), .warning, "budget"))
        let continuous = doc([FlowStep(id: "s", kind: .source(provider: "github", server: nil, discover: nil, query: "q", authors: ["a"], unverified: false))])
        #expect(has(continuous, .warning, "budget.daily"))
        var withDaily = continuous
        withDaily.budget.daily = "1M"
        #expect(!has(withDaily, .warning, "budget.daily"))
        #expect(has(doc([task("a", delegate: FlowDelegate(workers: .unlimited))]), .warning, "delegate", step: "a"))
        #expect(!has(doc([task("a", delegate: FlowDelegate(workers: .count(2)))]), .warning, "delegate"))
        #expect(has(doc([task("a")], lanes: [FlowLane(id: "l", herd: "", steps: ["a"])]), .warning, "herd"))
        #expect(has(doc([task("a"), task("b")], lanes: [FlowLane(id: "l", herd: "h", steps: ["a"])]), .warning, "[lanes]", step: "b"))
        #expect(has(doc([task("a", agent: "")]), .warning, "agent", step: "a"))
        let persona = doc([task("a"), FlowStep(id: "r", needs: ["a"], kind: .review(persona: "", rounds: 3, until: "no-major"))])
        #expect(has(persona, .warning, "persona", step: "r"))
    }

    @Test func landSoJuizOuSemCriterio() {
        func land(_ middle: FlowStep) -> FlowDoc { doc([task("a"), middle, FlowStep(id: "l", needs: [middle.id], kind: .land)]) }
        let judge = land(FlowStep(id: "d", needs: ["a"], kind: .decide(check: nil, criterion: "ok", judge: nil)))
        #expect(has(judge, .warning, "⚖", step: "l"))
        let review = land(FlowStep(id: "r", needs: ["a"], kind: .review(persona: "p", rounds: 1, until: "no-major")))
        #expect(has(review, .warning, "⚖", step: "l"))
        let nothing = doc([task("a"), FlowStep(id: "l", needs: ["a"], kind: .land)])
        #expect(has(nothing, .warning, "∅", step: "l"))
        let check = land(FlowStep(id: "d", needs: ["a"], kind: .decide(check: "make", criterion: "ok", judge: nil)))
        #expect(!has(check, .warning, "land"))
        let human = land(FlowStep(id: "h", needs: ["a"], kind: .human))
        #expect(!has(human, .warning, "land"))
        let taskCheck = doc([task("a", check: "make"), FlowStep(id: "l", needs: ["a"], kind: .land)])
        #expect(!has(taskCheck, .warning, "land"))
    }
}
