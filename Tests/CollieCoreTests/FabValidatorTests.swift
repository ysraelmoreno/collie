import Testing
import Foundation
@testable import CollieCore

private func task(_ id: String, needs: [String] = [], agent: String = "a", produces: String? = nil, check: String? = nil,
                  delegate: FabDelegate? = nil, fail: FabFail? = nil) -> FabStep {
    FabStep(id: id, needs: needs, kind: .task(agent: agent, spec: "s", scope: [], check: check, produces: produces, delegate: delegate), onFail: fail)
}

private func doc(_ steps: [FabStep], lanes: [FabLane] = [], budget: FabBudget = FabBudget(attempts: 1)) -> FabDoc {
    FabDoc(name: "t", budget: budget, lanes: lanes, steps: steps)
}

private func has(_ d: FabDoc, _ level: FabIssue.Level, _ token: String, step: String? = nil) -> Bool {
    FabValidator.validate(d).contains { $0.level == level && $0.message.contains(token) && (step == nil || $0.step == step) }
}

private func example() -> FabDoc {
    FabDoc(
        name: "Feature",
        budget: FabBudget(attempts: 4, tokens: "3M", minutes: 180, daily: "40M"),
        lanes: [
            FabLane(id: "intake", herd: "triage", wip: 1, steps: ["intake"], enter: "claimed"),
            FabLane(id: "dev", herd: "backend-team", wip: 3, steps: ["plan", "build", "decide"], enter: "in-progress", done: "in-review", fail: "rework"),
            FabLane(id: "qa", herd: "qa-team", wip: 1, steps: ["review", "ship"], enter: "in-review", done: "done", fail: "rework"),
        ],
        steps: [
            FabStep(id: "intake", kind: .source(FabSourceSpec(provider: "github", server: nil, discover: nil, query: "label:ready-for-dev",
                                                 authors: ["maintainer-a"], unverified: false))),
            task("plan", needs: ["intake"], agent: "shepherd", produces: "plan.json", delegate: FabDelegate(workers: .count(3), agents: ["sonnet"])),
            FabStep(id: "build", needs: ["plan"],
                     kind: .expand(from: "plan.json", agent: "backend", max: .count(6), delegate: FabDelegate(workers: .count(2), agents: ["sonnet"]))),
            FabStep(id: "decide", needs: ["build"], kind: .decide(check: "scripts/ci/check-architecture.sh", criterion: "ok", judge: nil),
                     onFail: FabFail(goto: "plan", max: .count(3), then: .human)),
            FabStep(id: "review", needs: ["decide"], kind: .review(persona: "security", rounds: 3, until: "no-major"),
                     onFail: FabFail(goto: "build", max: .count(2), then: .human)),
            FabStep(id: "ship", needs: ["review"], kind: .land(.merge)),
        ])
}

@Suite struct FabValidatorTests {
    private func verifyDoc(verify: FabVerify? = FabVerify(check: "t", judge: "claude", spec: "s"), fail: FabFail? = nil,
                           kind: FabStepKind? = nil) -> FabDoc {
        let build = FabStep(id: "build", needs: ["plan"],
                            kind: kind ?? .expand(from: "plan.json", agent: "b", max: .count(3), delegate: nil), onFail: fail, verify: verify)
        return doc([task("plan", produces: "plan.json"), build])
    }

    @Test func gotoSelfValido() {
        let ok = FabFail(goto: "self", max: .count(2), env: FabRetry(retry: 2), escalate: FabEscalate(goto: "plan", max: .count(1)))
        #expect(!FabValidator.validate(verifyDoc(fail: ok)).contains { $0.level == .error })
        #expect(!FabValidator.validate(verifyDoc(fail: FabFail(goto: "", env: FabRetry(retry: 1)))).contains { $0.level == .error })

        let notAncestor = FabFail(goto: "self", max: .count(2), escalate: FabEscalate(goto: "other"))
        var d = verifyDoc(fail: notAncestor)
        d.steps.append(task("other"))
        #expect(has(d, .error, "escalate 'other'", step: "build"))

        for n in [0, 6] {
            #expect(has(verifyDoc(fail: FabFail(goto: "self", max: .count(2), env: FabRetry(retry: n))), .error, "env.retry", step: "build"))
        }
    }

    @Test func verifySoEmTaskOuExpand() {
        let v = FabVerify(check: "t")
        let plan = task("plan", produces: "plan.json")
        for kind in [FabStepKind.decide(check: "c", criterion: nil, judge: nil), .review(persona: "p", rounds: 1, until: "x"), .human, .land(.merge)] {
            let d = doc([plan, FabStep(id: "x", needs: ["plan"], kind: kind, verify: v)])
            #expect(has(d, .error, "verify", step: "x"))
        }
        let source = FabSourceSpec(provider: "github", query: "q")
        #expect(has(doc([FabStep(id: "x", kind: .source(source), verify: v)]), .error, "verify", step: "x"))
    }

    @Test func verifyJudgeSemSpecEErro() {
        #expect(has(verifyDoc(verify: FabVerify(check: "t", judge: "claude")), .error, "verify.judge", step: "build"))
        #expect(!has(verifyDoc(verify: FabVerify(check: "t", judge: nil)), .error, "verify.judge"))
    }

    @Test func testsEmTarefaSimplesAvisa() {
        let plain = FabStep(id: "t", needs: ["plan"], kind: .task(agent: "a", spec: "s", scope: [], check: nil, produces: nil, delegate: nil),
                            verify: FabVerify(check: "swift test --filter '{tests}'"))
        #expect(has(doc([task("plan"), plain]), .warning, "{tests}", step: "t"))
        #expect(!has(verifyDoc(verify: FabVerify(check: "swift test --filter '{tests}'")), .warning, "{tests}"))
    }

    @Test func exemploSemErros() {
        let issues = FabValidator.validate(example())
        #expect(!issues.contains { $0.level == .error })
        #expect(issues.isEmpty)
    }

    @Test func terminaisNoPiorCaso() {
        #expect(FabValidator.worstCaseTerminals(example()) == 59)
        var d = example()
        d.steps[1] = task("plan", needs: ["intake"], agent: "shepherd", produces: "plan.json", delegate: FabDelegate(workers: .unlimited))
        #expect(FabValidator.worstCaseTerminals(d) == nil)
        var e = example()
        e.steps[2] = FabStep(id: "build", needs: ["plan"], kind: .expand(from: "plan.json", agent: "b", max: .unlimited, delegate: nil))
        #expect(FabValidator.worstCaseTerminals(e) == nil)
        let empty = FabDoc(name: "x", lanes: [FabLane(id: "l", wip: 2)])
        #expect(FabValidator.worstCaseTerminals(empty) == 2)
    }

    @Test func nomeInvalidoERepetido() {
        #expect(has(doc([task("Bad")]), .error, "a-z0-9", step: "Bad"))
        #expect(has(doc([task("a"), task("a")]), .error, "(x2)", step: "a"))
        #expect(has(doc([task("a")], lanes: [FabLane(id: "Bad", herd: "h", steps: ["a"])]), .error, "lanes a-z0-9"))
        #expect(has(doc([task("a")], lanes: [FabLane(id: "l", herd: "h", steps: ["a"]), FabLane(id: "l", herd: "h")]), .error, "lanes x2"))
    }

    @Test func needsEGotoInexistentes() {
        #expect(has(doc([task("a", needs: ["zz"])]), .error, "needs", step: "a"))
        let g = doc([task("a"), task("b", needs: ["a"], fail: FabFail(goto: "zz"))])
        #expect(has(g, .error, "goto", step: "b"))
        #expect(!has(g, .error, "needs", step: "b"))
    }

    @Test func gotoPrecisaSerAncestral() {
        let d = doc([task("a"), task("b", needs: ["a"]), task("c", needs: ["a"], fail: FabFail(goto: "b", max: .count(1)))])
        #expect(has(d, .error, "needs", step: "c"))
        let self_ = doc([task("a", fail: FabFail(goto: "a", max: .count(1)))])
        #expect(has(self_, .error, "goto", step: "a"))
        let ok = doc([task("a"), task("b", needs: ["a"], fail: FabFail(goto: "a", max: .count(1)))])
        #expect(!ok.steps.isEmpty && !has(ok, .error, "goto"))
    }

    @Test func cicloEmNeeds() {
        let d = doc([task("a"), task("b", needs: ["a", "c"]), task("c", needs: ["b"])])
        #expect(has(d, .error, "↺"))
        #expect(!has(doc([task("a"), task("b", needs: ["a"])]), .error, "↺"))
    }

    @Test func passoSemEntrada() {
        let d = FabDoc(name: "t", budget: FabBudget(attempts: 1), steps: [
            FabStep(id: "d", kind: .decide(check: "x", criterion: nil, judge: nil)),
            FabStep(id: "r", kind: .review(persona: "p", rounds: 1, until: "no-major")),
            FabStep(id: "h", kind: .human),
            FabStep(id: "l", kind: .land(.merge)),
            FabStep(id: "e", kind: .expand(from: "a.json", agent: "x", max: .count(1), delegate: nil)),
            task("t"),
        ])
        for id in ["d", "r", "h", "l", "e"] { #expect(has(d, .error, "needs=[]", step: id), "\(id)") }
        #expect(!has(d, .error, "needs=[]", step: "t"))
    }

    @Test func sourceRegras() {
        func source(_ provider: String, server: String? = nil, discover: String? = nil, authors: [String] = ["a"], unverified: Bool = false,
                    needs: [String] = []) -> FabDoc {
            doc([task("t"), FabStep(id: "s", needs: needs, kind: .source(FabSourceSpec(provider: provider, server: server, discover: discover, query: "q",
                                                                          authors: authors, unverified: unverified)))])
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

    @Test func sourceCamposPorProvedor() {
        func source(_ spec: FabSourceSpec) -> FabDoc { doc([FabStep(id: "s", kind: .source(spec))], budget: FabBudget(attempts: 1, daily: "1M")) }
        func errors(_ spec: FabSourceSpec) -> [FabIssue] { FabValidator.validate(source(spec)).filter { $0.level == .error } }
        let fine = [
            FabSourceSpec(provider: "github", authors: ["a"], repo: "owner/my.repo"),
            FabSourceSpec(provider: "command", authors: ["a"], command: "sh tasks.sh"),
            FabSourceSpec(provider: "mcp", server: "t", authors: ["a"], tools: FabSourceOps(list: "l")),
            FabSourceSpec(provider: "folder", unverified: true, folder: "tasks/inbox"),
        ]
        for spec in fine {
            let all = FabValidator.validate(source(spec))
            #expect(all.isEmpty, "\(spec.provider): \(all.map(\.message))")
        }
        let pombo = FabValidator.validate(source(FabSourceSpec(provider: "pombo", authors: ["a"])))
        #expect(pombo.contains { $0.level == .error && $0.message.contains("pombo") }, "\(pombo.map(\.message))")
        for repo in ["owner", "a/b/c", "-x/y", "../y", "o/..", "o/n ame", "o/"] {
            let found = errors(FabSourceSpec(provider: "github", authors: ["a"], repo: repo))
            #expect(found.contains { $0.message.contains("repo") }, "\(repo): \(found.map(\.message))")
        }
        #expect(has(source(FabSourceSpec(provider: "mcp", server: "t", authors: ["a"])), .warning, "tools.list", step: "s"))
        let noList = FabSourceSpec(provider: "command", discover: "./d.sh", authors: ["a"])
        #expect(has(source(noList), .warning, "list", step: "s") && errors(noList).isEmpty, "\(FabValidator.validate(source(noList)).map(\.message))")
        let perOp = FabSourceSpec(provider: "command", discover: "./d.sh", authors: ["a"], commands: FabSourceOps(list: "./l.sh"))
        #expect(FabValidator.validate(source(perOp)).isEmpty, "\(FabValidator.validate(source(perOp)).map(\.message))")
        let broken = FabSourceSpec(provider: "command", authors: ["a"], command: "sh x.sh\nrm -rf x")
        #expect(errors(broken).count == 1, "\(errors(broken).map(\.message))")
        #expect(has(source(FabSourceSpec(provider: "folder", unverified: true)), .warning, "folder", step: "s"))
        for path in ["/etc", "../fora", "a/../../b"] {
            let found = errors(FabSourceSpec(provider: "folder", unverified: true, folder: path))
            #expect(found.count == 1, "\(path): \(found.map(\.message))")
        }
        let stray = FabSourceSpec(provider: "github", server: "t", authors: ["a"], folder: "x", tools: FabSourceOps(list: "l"), command: "c")
        let strayAll = FabValidator.validate(source(stray))
        #expect(strayAll.filter { $0.level == .error }.isEmpty && strayAll.contains { $0.message.contains("server, tools, command") || $0.message.contains("folder, server, tools, command") },
                "\(strayAll.map(\.message))")
        #expect(has(source(FabSourceSpec(provider: "github", authors: ["a"], poll: 5)), .warning, "poll", step: "s"))
        #expect(!has(source(FabSourceSpec(provider: "github", authors: ["a"], poll: 30)), .warning, "poll"))
    }

    @Test func expandRegras() {
        func expand(_ from: String, produces: String? = "plan.json", max: FabLimit = .count(2)) -> FabDoc {
            doc([task("p", produces: produces), FabStep(id: "e", needs: ["p"], kind: .expand(from: from, agent: "x", max: max, delegate: nil))])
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
        func expand(_ from: String, produces: String) -> FabDoc {
            doc([task("p", produces: produces), FabStep(id: "e", needs: ["p"], kind: .expand(from: from, agent: "x", max: .count(2), delegate: nil))])
        }
        #expect(!has(expand("plan-*.json", produces: "plan-a.json"), .warning, "produces", step: "e"))
        #expect(!has(expand("plan-a.json", produces: "plan-*.json"), .warning, "produces", step: "e"))
        #expect(has(expand("plan-*.json", produces: "outro.json"), .warning, "produces", step: "e"))
        #expect(has(expand("a/*.json", produces: "a/b/c.json"), .warning, "produces", step: "e"))
        #expect(!has(expand("p?.json", produces: "p1.json"), .warning, "produces", step: "e"))
    }

    @Test func decideSemCheckNemCriterion() {
        let d = doc([task("a"), FabStep(id: "d", needs: ["a"], kind: .decide(check: nil, criterion: nil, judge: nil))])
        #expect(has(d, .error, "check", step: "d"))
        let ok = doc([task("a"), FabStep(id: "d", needs: ["a"], kind: .decide(check: nil, criterion: "c", judge: nil))])
        #expect(!has(ok, .error, "check"))
    }

    @Test func wipMenorQueUm() {
        #expect(has(doc([task("a")], lanes: [FabLane(id: "l", herd: "h", wip: 0, steps: ["a"])]), .error, "wip"))
    }

    @Test func passoEmDuasEtapasOuInexistente() {
        let two = doc([task("a")], lanes: [FabLane(id: "l1", herd: "h", steps: ["a"]), FabLane(id: "l2", herd: "h", steps: ["a"])])
        #expect(has(two, .error, "2 lanes", step: "a"))
        #expect(has(doc([task("a")], lanes: [FabLane(id: "l", herd: "h", steps: ["a", "zz"])]), .error, "steps"))
    }

    @Test func inalcancavel() {
        let d = doc([task("a", needs: ["b"]), task("b", needs: ["a"])])
        #expect(has(d, .error, "⊘", step: "a"))
        #expect(!has(doc([task("a"), task("b", needs: ["a"])]), .error, "⊘"))
    }

    @Test func orcamentoComFormatoErrado() {
        #expect(has(doc([task("a")], budget: FabBudget(tokens: "3 milhões")), .error, "budget.tokens"))
        #expect(has(doc([task("a")], budget: FabBudget(daily: "-1")), .error, "budget.daily"))
        #expect(!has(doc([task("a")], budget: FabBudget(tokens: "1.5M", daily: "40K")), .error, "budget"))
        #expect(!has(doc([task("a")], budget: FabBudget(tokens: "3000000")), .error, "budget"))
    }

    @Test func avisos() {
        let fail = doc([task("a"), task("b", needs: ["a"], fail: FabFail(goto: "a"))])
        #expect(has(fail, .warning, "on.fail", step: "b"))
        #expect(has(doc([task("a")], budget: FabBudget()), .warning, "budget"))
        #expect(!has(doc([task("a")]), .warning, "budget"))
        let continuous = doc([FabStep(id: "s", kind: .source(FabSourceSpec(provider: "github", server: nil, discover: nil, query: "q", authors: ["a"], unverified: false)))])
        #expect(has(continuous, .warning, "budget.daily"))
        var withDaily = continuous
        withDaily.budget.daily = "1M"
        #expect(!has(withDaily, .warning, "budget.daily"))
        #expect(has(doc([task("a", delegate: FabDelegate(workers: .unlimited))]), .warning, "delegate", step: "a"))
        #expect(!has(doc([task("a", delegate: FabDelegate(workers: .count(2)))]), .warning, "delegate"))
        #expect(has(doc([task("a")], lanes: [FabLane(id: "l", herd: "", steps: ["a"])]), .warning, "herd"))
        #expect(has(doc([task("a"), task("b")], lanes: [FabLane(id: "l", herd: "h", steps: ["a"])]), .warning, "[lanes]", step: "b"))
        #expect(has(doc([task("a", agent: "")]), .warning, "agent", step: "a"))
        let persona = doc([task("a"), FabStep(id: "r", needs: ["a"], kind: .review(persona: "", rounds: 3, until: "no-major"))])
        #expect(has(persona, .warning, "persona", step: "r"))
    }

    @Test func landSoJuizOuSemCriterio() {
        func land(_ middle: FabStep) -> FabDoc { doc([task("a"), middle, FabStep(id: "l", needs: [middle.id], kind: .land(.merge))]) }
        let judge = land(FabStep(id: "d", needs: ["a"], kind: .decide(check: nil, criterion: "ok", judge: nil)))
        #expect(has(judge, .warning, "⚖", step: "l"))
        let review = land(FabStep(id: "r", needs: ["a"], kind: .review(persona: "p", rounds: 1, until: "no-major")))
        #expect(has(review, .warning, "⚖", step: "l"))
        let nothing = doc([task("a"), FabStep(id: "l", needs: ["a"], kind: .land(.merge))])
        #expect(has(nothing, .warning, "∅", step: "l"))
        let check = land(FabStep(id: "d", needs: ["a"], kind: .decide(check: "make", criterion: "ok", judge: nil)))
        #expect(!has(check, .warning, "land"))
        let human = land(FabStep(id: "h", needs: ["a"], kind: .human))
        #expect(!has(human, .warning, "land"))
        let taskCheck = doc([task("a", check: "make"), FabStep(id: "l", needs: ["a"], kind: .land(.merge))])
        #expect(!has(taskCheck, .warning, "land"))
    }

    @Test func maxTerminalsValida() {
        var d = doc([task("a")])
        #expect(!has(d, .error, "max-terminals"))
        d.maxTerminals = 4
        #expect(!has(d, .error, "max-terminals"))
        d.maxTerminals = 0
        #expect(has(d, .error, "max-terminals"), "\(FabValidator.validate(d))")
    }
}
