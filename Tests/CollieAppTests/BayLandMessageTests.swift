import Foundation
import Testing
import CollieClient
import CollieCore
import CollieProtocol
@testable import CollieApp

private let paddock = Paddock(id: UUID(), name: "p", repoRoot: "/r", path: "/r/.collie/paddocks/p", branch: "collie/p", baseBranch: "main")

private func bay(_ state: Bay.State) -> Bay {
    Bay(name: "x", paddockId: paddock.id, branch: "collie/bay/x", base: "abc", path: "/r/bay-x",
        createdAt: Date(timeIntervalSince1970: 0), state: state)
}

private func ruleMessage(_ lang: Lang) -> String {
    L10n.$override.withValue(lang) { BayLandBlock.noLandRuleMessage(paddockPath: paddock.path, branch: "feat/trust-roadmap") }
}

/// The parts the owner needs, in both languages: the file, the branch, the commit, the rule's shape, the guardrails note.
private func checkRuleMessage(_ m: String, commit: String) {
    #expect(m.contains("/r/.collie/paddocks/p/collie-work.json"), "\(m)")
    #expect(m.contains("feat/trust-roadmap"))
    #expect(m.contains(commit))
    #expect(m.contains(#""land": {"#) && m.contains(#""tests""#) && m.contains(#""mode""#))
    #expect(m.contains("factory.guardrails.land") && m.contains("manual") && m.contains("factory-paddock"))
}

/// bl-2: actionable land messages (missing rule, why the button is off).
@Suite struct BayLandMessageTests {
    @Test func missingRuleMessageInPortuguese() {
        let m = ruleMessage(.pt)
        checkRuleMessage(m, commit: "commitada")
        #expect(m.contains("worktree da baia não conta"))
    }

    @Test func missingRuleMessageInEnglish() {
        let m = ruleMessage(.en)
        checkRuleMessage(m, commit: "committed")
        #expect(m.contains("worktree does not count"))
    }

    /// The minimal rule is valid for the parser: its values are `LandTests`/`LandMode`'s.
    @Test func minimalRuleParses() throws {
        let json = "{\"smoke\":\"echo ok\",\(BayLandBlock.minimalRule.replacingOccurrences(of: #"{ "land""#, with: #"{ "version": 1, "land""#))}"
        let c = try ProjectWorkConfig.parse(Data(json.utf8)).get().config
        #expect(c.factory?.landing == LandRules(tests: .smoke, mode: .merge))
    }

    @Test func reasonTableAndPrecedence() {
        typealias R = (Bay.State, Bool, Bool, String?, Int?, Bool, BayLandBlock?)
        let rows: [R] = [
            (.ativo, false, false, nil, 0, true, .contained("HEAD")),    // bl-5: contained wins over every other cause
            (.ativo, false, false, nil, 0, false, .notReady),            // then active
            (.ativo, true, false, nil, 2, false, .notReady),
            (.pronto, false, false, nil, 2, false, .noLandRule),
            (.pronto, false, true, nil, 0, false, .noLandRule),          // no rule before a check or empty
            (.verificando, true, false, nil, 2, false, .precheckPending),
            (.pronto, true, true, nil, 2, false, .precheckPending),       // a flow running
            (.bloqueado, true, false, "testes: test_x", 2, false, .precheckFailed("testes: test_x")),
            (.bloqueado, true, false, "x", 2, true, .contained("HEAD")),  // bl-5: merged by hand, not "the pre-check failed"
            (.pronto, true, false, nil, 0, false, .empty),
            (.pronto, true, false, nil, nil, true, .contained("HEAD")),  // commits unknown: not empty
            (.pronto, true, false, nil, 3, false, nil),
            (.pronto, true, false, nil, nil, false, nil),
        ]
        for (s, rule, checking, failed, commits, contained, want) in rows {
            #expect(BayLandBlock.reason(state: s, hasRule: rule, checking: checking, failed: failed, commits: commits,
                                        contained: contained) == want, "\(s) rule=\(rule) checking=\(checking)")
        }
    }

    @Test func shortTextsPerCause() {
        L10n.$override.withValue(.pt) {
            #expect(BayLandBlock.notReady.short.contains("collie bay ready"))
            #expect(BayLandBlock.precheckPending.short == "pré-verificação em andamento")
            #expect(BayLandBlock.precheckFailed("conflito em a.txt").short == "a pré-verificação falhou: conflito em a.txt")
            #expect(BayLandBlock.empty.short == "nenhum commit da baia sobre a base")
            #expect(BayLandBlock.noLandRule.short.contains("factory.land"))
            #expect(BayLandBlock.noLandRule.message(paddockPath: paddock.path, branch: "main").contains("collie-work.json"))
            #expect(BayLandBlock.empty.message(paddockPath: paddock.path, branch: "main") == BayLandBlock.empty.short)
        }
    }

    /// The app reads `landBlock` from the list row; a row without it is free.
    @Test func bayInfoReadsLandBlock() {
        let row: JSONValue = .object(["name": .string("x"), "state": .string("ativo"),
                                      "landBlock": .object(["kind": .string("notReady"), "short": .string("s"), "message": .string("m")])])
        #expect(BayInfo(row)?.landBlock?.short == "s" && BayInfo(row)?.landBlock?.message == "m")
        #expect(BayInfo(.object(["name": .string("x")]))?.landBlock == nil)
    }

    /// The view-model: the bar exposes the reason for an active bay and for one with no rule; free gives nil.
    @Test func barExposesLandReason() {
        L10n.$override.withValue(.pt) {
            func bar(_ state: Bay.State, _ b: BayLandBlock?) -> BayBar.Bar {
                var info = BayInfo(name: "x", branch: "collie/bay/x", state: state, commits: 1, terminals: [], missing: false)
                info.landBlock = b.map { ($0.short, $0.message(paddockPath: paddock.path, branch: "main")) }
                return BayBar.model(bay: bay(state), info: info, terminals: [], badges: [:], pending: [:])
            }
            let active = bar(.ativo, BayLandBlock.reason(state: .ativo, hasRule: false))
            #expect(active.landReason == BayLandBlock.notReady.short)
            let noRule = bar(.pronto, BayLandBlock.reason(state: .pronto, hasRule: false))
            #expect(noRule.landReason == BayLandBlock.noLandRule.short)
            #expect(noRule.landHelp?.contains("/r/.collie/paddocks/p/collie-work.json") == true)
            let free = bar(.pronto, BayLandBlock.reason(state: .pronto, hasRule: true, commits: 1))
            #expect(free.landReason == nil && free.landHelp == nil)
        }
    }
}
