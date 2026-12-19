import Testing
import Foundation
import Synchronization
import CollieCore
@testable import CollieDaemonKit

/// The fakes' `context.state`: on for the hosts whose root is registered here (the switch's store under that root).
/// Every other `LoopFakeHost` stays off, as the real host with no `context` key.
let stateOnRoots = Mutex<Set<String>>([])
extension LoopFakeHost {
    func stateStore() async -> StateStore? {
        stateOnRoots.withLock { $0.contains(root.path) } ? StateStore(root: root) : nil
    }
}

private func task(_ id: String, _ check: String) -> WorkTask { WorkTask(id: id, title: "Task \(id)", check: check) }
private func stateDir(_ r: LoopRig) -> URL { r.host.root.appendingPathComponent("state") }

/// Module 2, task 4: the loop writes the work's state by itself.
@Suite struct WorkLoopStateTests {
    @Test func failureThenPassRecordsFailedAndDone() async throws {
        let r = try await LoopRig([task("a", "test -f done.txt"), task("b", "true")], tries: 2); defer { r.cleanup() }
        stateOnRoots.withLock { _ = $0.insert(r.host.root.path) }
        defer { stateOnRoots.withLock { _ = $0.remove(r.host.root.path) } }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("wrong.txt", "bad\n", in: $0) }))
        await r.host.set("w-task-a-t2", LoopScript(act: { try await commit("done.txt", "ok\n", in: $0) }))
        await r.host.set("w-task-b-t1", LoopScript(act: { try await commit("b.txt", "ok\n", in: $0) }))
        #expect(await r.run() == .finished)
        let s = try #require(StateStore(root: r.host.root).load(work: r.work))
        #expect(s.failed.count == 1)
        #expect(s.failed[0].what.contains("Task a") && s.failed[0].what.contains("1/2") && s.failed[0].why.contains("check failed"))
        #expect(s.done.count == 2 && s.done.contains { $0.contains("Task a") } && s.done.contains { $0.contains("Task b") })
        #expect(s.goal.contains("W"))
        // the second attempt's prompt carries the state, rendered
        let p2 = try #require(await r.host.prompts["w-task-a-t2"])
        #expect(p2.contains("## Estado do trabalho") && p2.contains("Falhou:"))
        #expect(!p2.contains("O que falhou nas tentativas anteriores:"))
    }

    @Test func stateOffWritesNoFile() async throws {
        let r = try await LoopRig([task("a", "test -f done.txt")], tries: 2); defer { r.cleanup() }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("wrong.txt", "bad\n", in: $0) }))
        await r.host.set("w-task-a-t2", LoopScript(act: { try await commit("done.txt", "ok\n", in: $0) }))
        #expect(await r.run() == .finished)
        #expect(!FileManager.default.fileExists(atPath: stateDir(r).path))
        #expect(await r.host.prompts["w-task-a-t2"]?.contains("O que falhou nas tentativas anteriores:\n[loop a] Task a, tentativa 1/2") == true)
    }
}

/// Module 2, task 4: the pure part of `StateRecorder`.
@Suite struct StateRecorderTests {
    private func work() -> Work {
        var w = Work(title: "Onda X", terminalId: UUID(), paddockId: UUID())
        var a = WorkTask(id: "a", title: "first"); a.state = .done
        a.evidence = TaskEvidence(commits: ["abc1234 s"], shortstat: "1 file changed", checkTail: "", seconds: 3, attempt: 1)
        var b = WorkTask(id: "b", title: "second"); b.state = .inProgress
        let c = WorkTask(id: "c", title: "third")
        w.tasks = [a, b, c]
        w.notes = [WorkNote(at: Date(timeIntervalSince1970: 1), text: "use the store", decision: true), WorkNote(at: Date(timeIntervalSince1970: 2), text: "chatter")]
        return w
    }

    @Test func derivesEveryFieldFromTheWork() {
        let m = Handoff.Memory(id: UUID(), kind: .pitfall, title: "t")
        let s = StateRecorder.state(from: work(), taskId: "b", memories: [m], now: Date(timeIntervalSince1970: 9))
        #expect(s.goal == "Onda X — second")
        #expect(s.done.count == 1 && s.done[0].contains("first"))
        #expect(s.decisions == ["use the store"])
        #expect(s.next == "third")
        #expect(s.refs == [.memory(String(m.id.uuidString.prefix(8)).lowercased())])
    }

    @Test func mergeKeepsWhatOnlyTheOldStateHadAndAppendsTheFailure() {
        let old = AgentState(goal: "old", decisions: ["agent's", "use the store"], done: ["by hand"], failed: [.init(what: "x", why: "y")],
                             next: "old next", refs: [.path("a.md")], updatedAt: Date(timeIntervalSince1970: 1))
        let derived = StateRecorder.state(from: work(), taskId: "b", memories: [], now: Date(timeIntervalSince1970: 9))
        let f = StateRecorder.failure(WorkTask(id: "b", title: "second"), attempt: 1, tries: 3, reason: "check failed (exit 1)")
        let s = StateRecorder.merge(old, derived, failure: f)
        #expect(s.goal == "Onda X — second" && s.next == "third")
        #expect(s.decisions == ["agent's", "use the store"])
        #expect(s.done.first == "by hand" && s.done.count == 2)
        #expect(s.failed == [.init(what: "x", why: "y"), f])
        #expect(s.refs == [.path("a.md")])
        #expect(f.what == "second, tentativa 1/3" && f.why == "check failed (exit 1)")
    }
}
