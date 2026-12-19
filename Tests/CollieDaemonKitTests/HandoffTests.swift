import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func work(tasks: Int) -> Work {
    var w = Work(title: "Onda 10: contexto", terminalId: UUID(), paddockId: UUID())
    w.tasks = (0..<tasks).map { i in
        var t = WorkTask(id: "t\(i)", title: "Tarefa \(i)")
        if i % 2 == 0 {
            t.state = .done
            t.evidence = TaskEvidence(commits: ["abc\(i)def assunto"], shortstat: "1 file changed", checkTail: "", seconds: 3, attempt: 1)
        } else { t.state = .deferred; t.reason = "falhou o check" }
        return t
    }
    w.loop = WorkLoopState(state: .finished, tasks: w.tasks.map(\.id), startedAt: t0)
    w.loop?.endedAt = t0
    return w
}

/// Module 2, task 5: `Handoff.text` renders the work's `AgentState` (C4); without it, the text of today.
@Suite struct HandoffTests {
    @Test func withoutStateTheTextIsTodays() {
        let w = work(tasks: 3), m = [Handoff.Memory(id: UUID(), kind: .decision, title: "d")]
        // today's text, pinned: the header, commits, tasks and memory lines
        let today = Handoff.text(w, memories: m, nextWave: "Onda 11", now: t0)
        #expect(Handoff.text(w, memories: m, nextWave: "Onda 11", state: nil, now: t0) == today)
        let lines = today.split(separator: "\n").map(String.init)
        #expect(lines[0] == "# Passagem de turno")
        #expect(lines[2] == "Próxima onda prevista: Onda 11")
        #expect(lines[3] == "Commits: abc0def abc2def")
        #expect(lines[4] == "## Tarefas")
        #expect(!today.contains("Estado do trabalho"))
    }

    @Test func stateComesAfterTasksAndMemoryWithoutDone() throws {
        // review S1: the state goes last, without `Done:` (the task list has it)
        let s = AgentState(goal: "ship", decisions: ["use X"], done: ["a"], failed: [.init(what: "b, tentativa 1/3", why: "check failed")],
                           next: "c", refs: [.memory("abcd1234")], updatedAt: t0)
        let m = [Handoff.Memory(id: UUID(), kind: .pitfall, title: "armadilha nova")]
        let text = Handoff.text(work(tasks: 3), memories: m, nextWave: nil, state: s, now: t0)
        let state = try #require(text.range(of: "## Estado do trabalho")), tasks = try #require(text.range(of: "## Tarefas"))
        let mem = try #require(text.range(of: "## Memória nova"))
        #expect(tasks.lowerBound < state.lowerBound && mem.lowerBound < state.lowerBound)
        for k in ["Objetivo: ship", "Decisões:", "Falhou:", "Próximo: c", "Referências:"] { #expect(text.contains(k), "lacks \(k)") }
        #expect(!text.contains("Feito:"))
    }

    @Test func bigStateNeverHidesDeferredOrNewMemory() throws {
        let big = AgentState(goal: String(repeating: "g", count: 300), decisions: Array(repeating: String(repeating: "d", count: 160), count: 8),
                             done: Array(repeating: String(repeating: "x", count: 120), count: 12),
                             failed: Array(repeating: .init(what: String(repeating: "w", count: 120), why: String(repeating: "y", count: 200)), count: 6),
                             updatedAt: t0).clamped(clean: StateStore.clean)
        let m = [Handoff.Memory(id: UUID(), kind: .pitfall, title: "armadilha nova")]
        let w = work(tasks: 20)
        let text = Handoff.text(w, memories: m, nextWave: "Onda 11", state: big, now: t0)
        #expect(text.utf8.count <= Handoff.maxBytes)
        let without = Handoff.text(w, memories: m, nextWave: "Onda 11", now: t0)
        #expect(text.hasPrefix(without))                                     // every line of the switch-off text survives
        let state = try #require(text.range(of: "## Estado do trabalho"))
        #expect(text[state.lowerBound...].utf8.count <= Handoff.stateMaxBytes + 1)
        #expect(Handoff.text(work(tasks: 200), memories: [], nextWave: "Onda 11", state: big, now: t0).utf8.count <= Handoff.maxBytes)
    }
}
