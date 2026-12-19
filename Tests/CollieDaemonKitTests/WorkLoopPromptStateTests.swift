import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

private let dir = URL(fileURLWithPath: "/tmp/repo")
private let task = WorkTask(id: "a", title: "Task a", check: "swift test --filter X")
private func notes(_ n: Int) -> [WorkNote] {
    (1...n).map { i in WorkNote(at: Date(timeIntervalSince1970: Double(i)),
                                text: "[loop a] Task a, tentativa \(i)/4: check failed (exit 1) (agente w-task-a-t\(i))\n" + String(repeating: "e", count: 330)) }
}
private func state(_ n: Int) -> AgentState {
    AgentState(goal: "W — Task a", failed: (1...n).map { StateRecorder.failure(task, attempt: $0, tries: 4, reason: "check failed (exit 1)") },
               updatedAt: Date(timeIntervalSince1970: 0)).clamped(clean: StateStore.clean)
}

/// Module 2, task 6: the attempt's prompt with the work's state in place of the previous attempts' notes.
@Suite struct WorkLoopPromptStateTests {
    @Test func withoutStateThePromptIsTodays() {
        let ns = notes(2)
        let today = WorkLoop.prompt(task: task, spec: nil, attempt: 3, tries: 4, dir: dir, notes: ns, gate: "g")
        #expect(WorkLoop.prompt(task: task, spec: nil, attempt: 3, tries: 4, dir: dir, notes: ns, gate: "g", state: nil) == today)
        #expect(today.contains("O que falhou nas tentativas anteriores:\n[loop a] Task a, tentativa 1/4"))
    }

    @Test func stateReplacesTheNotesAndKeepsOnlyTheLastInFull() {
        let ns = notes(3)
        let p = WorkLoop.prompt(task: task, spec: nil, attempt: 4, tries: 4, dir: dir, notes: ns, state: state(3))
        #expect(p.contains("## Estado do trabalho") && p.contains("Falhou:") && p.contains("- Task a, tentativa 2/4: check failed (exit 1)"))
        #expect(!p.contains("O que falhou nas tentativas anteriores:"))
        #expect(p.contains("tentativa 3/4: check failed (exit 1) (agente w-task-a-t3)"))   // the newest note, whole
        #expect(!p.contains("(agente w-task-a-t1)"))
    }

    @Test func stateNeverGrowsThePromptFor3FailuresOf400Bytes() {
        let ns = notes(3)
        #expect(ns.allSatisfy { (390...410).contains($0.text.utf8.count) })
        let today = WorkLoop.prompt(task: task, spec: nil, attempt: 4, tries: 4, dir: dir, notes: ns)
        let with = WorkLoop.prompt(task: task, spec: nil, attempt: 4, tries: 4, dir: dir, notes: ns, state: state(3))
        #expect(with.utf8.count <= today.utf8.count, "with state \(with.utf8.count) B, today \(today.utf8.count) B")
    }
}
