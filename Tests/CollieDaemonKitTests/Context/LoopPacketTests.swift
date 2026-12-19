import Testing
import Foundation
import Synchronization
import CollieCore
@testable import CollieDaemonKit

/// The fakes' attempt log: on for the hosts whose root is registered here (the real host always has one). Every other
/// `LoopFakeHost` keeps none, so `WorkLoopTests` write nothing new.
let attemptLogRoots = Mutex<Set<String>>([])
extension LoopFakeHost {
    func attemptLog() async -> AttemptLog? { attemptLogRoots.withLock { $0.contains(root.path) } ? AttemptLog(root: root) : nil }
    func memoryStoreKey() async -> String? { attemptLogRoots.withLock { $0.contains(root.path) } ? "store-key" : nil }
    /// `context.packet`: on for the roots registered in `packetOnRoots`, with one fixed memory.
    func packetEnabled() async -> Bool { packetOnRoots.withLock { $0.contains(root.path) } }
    func packetMemories(_ task: WorkTask, header: String?) async -> [MemoryRef] {
        packetOnRoots.withLock { $0.contains(root.path) } ? [MemoryRef(id8: "abcd1234", kind: .pitfall, title: "run the check first", line: "body line")] : []
    }
}
let packetOnRoots = Mutex<Set<String>>([])

private func task(_ id: String, _ check: String) -> WorkTask { WorkTask(id: id, title: "Task \(id)", check: check) }
private func logged(_ r: LoopRig, packet: Bool = false) -> () -> Void {
    attemptLogRoots.withLock { _ = $0.insert(r.host.root.path) }
    if packet { packetOnRoots.withLock { _ = $0.insert(r.host.root.path) } }
    return {
        attemptLogRoots.withLock { _ = $0.remove(r.host.root.path) }
        packetOnRoots.withLock { _ = $0.remove(r.host.root.path) }
    }
}

/// Module 3, tasks 6 and 11: the loop's attempt records and its packet.
@Suite struct LoopPacketTests {
    @Test func twoAttemptsLeaveTwoRecords() async throws {
        let r = try await LoopRig([task("a", "test -f done.txt")], tries: 2); defer { r.cleanup() }
        let off = logged(r); defer { off() }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("wrong.txt", "bad\n", in: $0) }))
        await r.host.set("w-task-a-t2", LoopScript(act: { try await commit("done.txt", "ok\n", in: $0) }))
        #expect(await r.run() == .finished)
        let all = AttemptLog(root: r.host.root).all(work: r.work)
        #expect(all.map(\.attempt) == [1, 2] && all.map(\.outcome) == ["failed", "done"])
        #expect(all.allSatisfy { $0.task == "a" && $0.work == r.work && $0.store == "store-key" && $0.packet == nil && $0.stateRef == nil })
        #expect(all[0].failure?.contains("check failed") == true && all[1].failure == nil)
        #expect(all.allSatisfy { $0.endedAt >= $0.startedAt })
    }

    @Test func lastTryIsDeferred() async throws {
        let r = try await LoopRig([task("a", "false")], tries: 1); defer { r.cleanup() }
        let off = logged(r); defer { off() }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("x.txt", "x\n", in: $0) }))
        _ = await r.run()
        #expect(AttemptLog(root: r.host.root).all(work: r.work).map(\.outcome) == ["deferred"])
    }

    @Test func noLogWritesNothing() async throws {
        let r = try await LoopRig([task("a", "true")], tries: 1); defer { r.cleanup() }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("x.txt", "x\n", in: $0) }))
        #expect(await r.run() == .finished)
        #expect(!FileManager.default.fileExists(atPath: r.host.root.appendingPathComponent("attempts").path))
    }

    // task 11 (a): off, the prompt sent is today's, byte for byte
    @Test func switchOffSendsTodaysPrompt() async throws {
        let t = task("a", "test -f done.txt")
        let r = try await LoopRig([t], tries: 2); defer { r.cleanup() }
        let off = logged(r); defer { off() }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("done.txt", "ok\n", in: $0) }))
        #expect(await r.run() == .finished)
        let sent = try #require(await r.host.prompts["w-task-a-t1"])
        #expect(sent == WorkLoop.prompt(task: t, spec: nil, attempt: 1, tries: 2, dir: r.repo, notes: []))
        #expect(AttemptLog(root: r.host.root).all(work: r.work).first?.packet == nil)
        #expect(try await r.get().notes.allSatisfy { !$0.text.contains("context: packet") })
    }

    // task 11 (b) and (d): on, the packet carries the check, fits, is recorded, and attempt 2 carries attempt 1's failure
    @Test func switchOnSendsThePacket() async throws {
        let r = try await LoopRig([task("a", "test -f done.txt")], tries: 2); defer { r.cleanup() }
        let off = logged(r, packet: true); defer { off() }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("wrong.txt", "bad\n", in: $0) }))
        await r.host.set("w-task-a-t2", LoopScript(act: { try await commit("done.txt", "ok\n", in: $0) }))
        #expect(await r.run() == .finished)
        let p1 = try #require(await r.host.prompts["w-task-a-t1"]), p2 = try #require(await r.host.prompts["w-task-a-t2"])
        for p in [p1, p2] {
            #expect(p.contains("test -f done.txt") && ContextBudget.tokens(p) <= ContextBudget.limit(.packet))
            #expect(p.contains("[abcd1234] pitfall: run the check first — body line") && p.contains("collie report"))
        }
        #expect(!p1.contains("check failed") && p2.contains("check failed"))
        let all = AttemptLog(root: r.host.root).all(work: r.work)
        #expect(all.map(\.packet) == [TaskPacket.marker(p1), TaskPacket.marker(p2)])
        #expect(all.allSatisfy { $0.injected == ["abcd1234"] && ($0.packetTokens ?? 0) > 0 })
        // L7: the size goes on the journal, never in a note (notes are capped and feed the next prompt)
        let w = try await r.get()
        #expect(w.notes.allSatisfy { !$0.text.contains("context: packet") })
        #expect((w.loop?.events ?? []).filter { $0.kind == .contextPacket && $0.detail?.hasPrefix("context: packet ") == true }.map(\.attempt) == [1, 2])
    }

    // task 11 (c): a packet over its budget falls back to today's prompt, with a note
    @Test func overBudgetFallsBack() async throws {
        let t = task("a", "true # " + String(repeating: "x", count: 13_000))
        let r = try await LoopRig([t], tries: 1); defer { r.cleanup() }
        let off = logged(r, packet: true); defer { off() }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("x.txt", "x\n", in: $0) }))
        #expect(await r.run() == .finished)
        #expect(await r.host.prompts["w-task-a-t1"] == WorkLoop.prompt(task: t, spec: nil, attempt: 1, tries: 1, dir: r.repo, notes: []))
        let w = try await r.get()
        #expect(w.notes.allSatisfy { !$0.text.contains("context: packet") })
        #expect((w.loop?.events ?? []).contains { $0.kind == .contextPacket && ($0.detail?.contains("fell back") == true || $0.detail?.contains("recuado") == true) })
        #expect(AttemptLog(root: r.host.root).all(work: r.work).first?.packet == nil)
    }
}
