import Testing
import Foundation
@testable import CollieCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let ident: ContextBudget.Cleaner = { s, _ in s }
private func big(_ n: Int, _ c: Character = "a") -> String { String(repeating: c, count: n) }
private func full() -> AgentState {
    AgentState(goal: big(300), decisions: Array(repeating: big(160), count: 8), done: Array(repeating: big(120), count: 12),
               failed: Array(repeating: .init(what: big(120), why: big(200)), count: 6), next: big(200),
               refs: Array(repeating: .path(big(150)), count: 10), updatedAt: t0).clamped(clean: ident)
}

/// Task 1: `AgentState.render(lang:)` (C4).
extension AgentStateTests {
    @Test func rendersEverySectionInBothLanguages() {
        let s = AgentState(goal: "ship it", decisions: ["use X"], done: ["task a"], failed: [.init(what: "task b, attempt 1", why: "tests red")],
                           next: "task c", refs: [.result(ResultRef(id: "r-1a2b3c4d")), .memory("abcd1234"), .path("a/b.swift")], updatedAt: t0)
        let pt = s.render(lang: .pt), en = s.render(lang: .en)
        for k in ["Objetivo: ship it", "Decisões:", "- use X", "Feito:", "- task a", "Falhou:", "- task b, attempt 1: tests red",
                  "Próximo: task c", "Referências:", "collie result get r-1a2b3c4d", "collie memory get abcd1234", "- a/b.swift"] {
            #expect(pt.contains(k), "pt lacks \(k)")
        }
        for k in ["Goal: ship it", "Decisions:", "Done:", "Failed:", "Next: task c", "References:"] { #expect(en.contains(k), "en lacks \(k)") }
        #expect(pt != en)
    }

    @Test func emptySectionsAreLeftOut() {
        let r = AgentState(goal: "g", updatedAt: t0).render(lang: .en)
        #expect(r.contains("Goal: g"))
        for k in ["Decisions:", "Done:", "Failed:", "Next:", "References:"] { #expect(!r.contains(k)) }
    }

    @Test func fullStateFitsTheStateBudget() {
        for l in Lang.allCases {
            #expect(ContextBudget.tokens(full().render(lang: l)) <= ContextBudget.limit(.state))
        }
    }

    @Test func renderIsDeterministic() {
        #expect(full().render(lang: .pt) == full().render(lang: .pt))
    }
}
