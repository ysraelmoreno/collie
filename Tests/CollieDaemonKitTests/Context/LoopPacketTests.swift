import Testing
import Foundation
import Synchronization
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// The fakes' attempt log: on for the hosts whose root is registered here (the real host always has one). Every other
/// `LoopFakeHost` keeps none, so `WorkLoopTests` write nothing new.
let attemptLogRoots = Mutex<Set<String>>([])
extension LoopFakeHost {
    func attemptLog() async -> AttemptLog? { attemptLogRoots.withLock { $0.contains(root.path) } ? AttemptLog(root: root) : nil }
    func memoryStoreKey() async -> String? { attemptLogRoots.withLock { $0.contains(root.path) } ? "store-key" : nil }
    /// One fixed memory for the roots registered in `packetMemoryRoots`; none for every other fake.
    func packetMemories(_ task: WorkTask, header: String?) async -> [MemoryRef] {
        packetMemoryRoots.withLock { $0.contains(root.path) } ? [MemoryRef(id8: "abcd1234", kind: .pitfall, title: "run the check first", line: "body line")] : []
    }
}
let packetMemoryRoots = Mutex<Set<String>>([])

private func task(_ id: String, _ check: String) -> WorkTask { WorkTask(id: id, title: "Task \(id)", check: check) }
private func logged(_ r: LoopRig, memories: Bool = false) -> () -> Void {
    attemptLogRoots.withLock { _ = $0.insert(r.host.root.path) }
    if memories { packetMemoryRoots.withLock { _ = $0.insert(r.host.root.path) } }
    return {
        attemptLogRoots.withLock { _ = $0.remove(r.host.root.path) }
        packetMemoryRoots.withLock { _ = $0.remove(r.host.root.path) }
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
        #expect(all.allSatisfy { $0.task == "a" && $0.work == r.work && $0.store == "store-key" && $0.packet != nil })
        #expect(all.allSatisfy { $0.stateRef == StateStore(root: r.host.root).file(work: r.work).path })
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

    // task 11 (b) and (d), D7: the packet is the prompt: it carries the check, fits, is recorded, and attempt 2 carries
    // attempt 1's failure
    @Test func everyAttemptSendsThePacket() async throws {
        let r = try await LoopRig([task("a", "test -f done.txt")], tries: 2); defer { r.cleanup() }
        let off = logged(r, memories: true); defer { off() }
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

    // P16: a failed attempt's patch is discarded, and the retry's packet says so (the first one says nothing)
    @Test func retrySaysThePatchWasDiscarded() async throws {
        let r = try await LoopRig([task("a", "test -f done.txt")], tries: 2); defer { r.cleanup() }
        let off = logged(r); defer { off() }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("wrong.txt", "bad\n", in: $0) }))
        await r.host.set("w-task-a-t2", LoopScript(act: { try await commit("done.txt", "ok\n", in: $0) }))
        #expect(await r.run() == .finished)
        let p1 = try #require(await r.host.prompts["w-task-a-t1"]), p2 = try #require(await r.host.prompts["w-task-a-t2"])
        let said = { (p: String) in p.contains("changes were discarded: the worktree is back at the base") || p.contains("foram descartadas: o worktree voltou à base") }
        #expect(!said(p1) && said(p2))
    }

    // task 11 (c), D7: a packet whose fixed sections pass the budget is sent anyway, in its minimal body (goal, check,
    // rules): no other prompt, the journal says so
    @Test func overBudgetSendsTheMinimalPacket() async throws {
        let t = task("a", "true # " + String(repeating: "x", count: 13_000))
        let r = try await LoopRig([t], tries: 1); defer { r.cleanup() }
        let off = logged(r, memories: true); defer { off() }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("x.txt", "x\n", in: $0) }))
        #expect(await r.run() == .finished)
        let p = try #require(await r.host.prompts["w-task-a-t1"])
        #expect(p.contains("Tarefa \"Task a\", tentativa 1 de 1") && p.contains(t.check ?? "-") && p.contains(WorkLoop.commitRule))
        #expect(!p.contains("abcd1234"), "an optional section does not fit")
        let w = try await r.get()
        #expect(w.notes.allSatisfy { !$0.text.contains("context: packet") })
        #expect((w.loop?.events ?? []).contains { $0.kind == .contextPacket && ($0.detail?.contains("minimal") == true || $0.detail?.contains("mínimo") == true) })
        #expect(AttemptLog(root: r.host.root).all(work: r.work).first?.packet == TaskPacket.marker(p))
    }
}

/// Context hardening, task 3: the packet's memories need trust (`MemoryRecall.pushes`, or pinned), not only a ledger entry.
@Suite(.serialized, .memoryPT) struct PacketMemoryTrustTests {
    private func put(_ d: Daemon, _ repo: URL, _ r: MemoryRecord) async throws {
        let s = await d.router.memory.repo(for: repo.path)
        try await s.run { m in try m.store.write(r) }
    }
    private func titles(_ d: Daemon, _ repo: URL) async -> [String] {
        await d.router.memory.packetMemories(cwd: repo.path, paddock: nil, focus: "quokka widget").map(\.title)
    }
    private func pitfall(_ title: String, origin: String, pinned: Bool = false) -> MemoryRecord {
        MemoryRecord(kind: .pitfall, subject: title, title: title, body: "quokka widget body", pinned: pinned, origin: origin)
    }

    @Test func freshAgentPitfallIsNotInPacket() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, _ in
            try await put(d, repo, pitfall("Quokka widget agent pitfall", origin: "T (claude)"))
            #expect(await titles(d, repo).isEmpty)
        }
    }

    @Test func pinnedPitfallIsInPacket() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, _ in
            try await put(d, repo, pitfall("Quokka widget pinned pitfall", origin: "T (claude)", pinned: true))
            #expect(await titles(d, repo) == ["Quokka widget pinned pitfall"])
        }
    }

    private func refs(_ d: Daemon, _ repo: URL) async -> [MemoryRef] {
        await d.router.memory.packetMemories(cwd: repo.path, paddock: nil, focus: "quokka widget")
    }
    /// `hits` is the class's recurrence count (the curator sets 1 on a new class): it says nothing about use.
    private func used(_ title: String, origin: String = "T (claude)", pinned: Bool = false, hits: Int = 3) -> MemoryRecord {
        var r = pitfall(title, origin: origin, pinned: pinned); r.hits = hits; return r
    }
    /// One recorded use, through the store every use path writes (user prompt, 1st-try loop pass, `flag --useful`).
    private func recordUse(_ d: Daemon, _ r: MemoryRecord) async {
        await d.router.memory.lifecycle.addUse([r.id], key: UseKey(day: "2026-12-20", session: "s1"), now: Date())
    }

    @Test func usedProvisionalPitfallIsInPacketWithMarker() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, _ in
            let r = used("Quokka widget used pitfall")
            try await put(d, repo, r); await recordUse(d, r)
            let got = await refs(d, repo)
            #expect(got.map(\.title) == ["Quokka widget used pitfall"] && got.first?.provisional == true)
        }
    }

    @Test func unusedProvisionalPitfallIsNot() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, _ in
            try await put(d, repo, used("Quokka widget unused pitfall", hits: 0))
            #expect(await titles(d, repo).isEmpty)
        }
    }

    @Test func curatorClassWithHits1ButNoUseIsNotInPacket() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, _ in
            try await put(d, repo, used("Quokka widget curator class", origin: "curator", hits: 1))
            #expect(await titles(d, repo).isEmpty)
        }
    }

    @Test func contestedProvisionalPitfallIsNot() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, _ in
            let r = used("Quokka widget contested pitfall")
            try await put(d, repo, r); await recordUse(d, r)
            await d.router.memory.lifecycle.update(r.id, now: Date()) { $0.contestedNow = true }
            #expect(await titles(d, repo).isEmpty)
        }
    }

    @Test func flaggedWrongProvisionalPitfallIsNot() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, _ in
            let r = used("Quokka widget flagged pitfall")
            try await put(d, repo, r); await recordUse(d, r)
            await d.router.memory.lifecycle.update(r.id, now: Date()) { $0.flags = [LifecycleFlag(verdict: .wrong, session: "s1", day: "2026-12-20", reason: "x")] }
            #expect(await titles(d, repo).isEmpty)
        }
    }

    @Test func pinnedAndEarnedUnchanged() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, _ in
            try await put(d, repo, used("Quokka widget pinned pitfall", pinned: true))
            let earned = used("Quokka widget earned pitfall")
            try await put(d, repo, earned)
            await d.router.memory.lifecycle.update(earned.id, now: Date()) { $0.tier = .earned; $0.textHash = LifecycleRules.textHash(earned) }
            let got = await refs(d, repo)
            #expect(Set(got.map(\.title)) == ["Quokka widget pinned pitfall", "Quokka widget earned pitfall"])
            #expect(got.allSatisfy { $0.provisional == nil }, "no mark on a trusted one")
        }
    }

    @Test func ownerPitfallIsInPacket() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, _ in
            try await put(d, repo, pitfall("Quokka widget owner pitfall", origin: "app"))
            #expect(await titles(d, repo) == ["Quokka widget owner pitfall"])
        }
    }
}

/// Context hardening, task 6: the prior-attempt report line never depends on the agent having sent one.
@Suite(.serialized, .daemonPt) struct PriorReportFallbackTests {
    private func host(_ d: Daemon, _ p: Paths) async throws -> (RouterLoopHost, UUID) {
        let repo = try await makeRepo()
        let w = try await d.router.work.start(title: "W", terminal: UUID(), paddockId: UUID(), branch: "main")
        return (RouterLoopHost(router: d.router, starter: UUID(), root: p.root, work: w.id, paddock: UUID(), dir: repo, sandbox: nil, engine: true), w.id)
    }

    @Test func priorAttemptWithoutReportStillCarriesOutcome() async throws {
        try await withDaemon { d, p in
            let (h, w) = try await host(d, p)
            let state = AgentState(failed: [.init(what: "build widget", why: "no linker")])
            let r = try #require(await h.priorReport(work: w, task: "a", attempt: 1, state: state, outcome: .failed, failure: "check failed: exit 1"))
            #expect(r.status == .failed && r.summary.contains("check failed: exit 1"))
            // no failure text: the state's last failed item stands in
            let s = try #require(await h.priorReport(work: w, task: "a", attempt: 1, state: state, outcome: .failed, failure: nil))
            #expect(s.summary.contains("build widget"))
        }
    }

    @Test func agentReportStillWins() async throws {
        try await withDaemon { d, p in
            let (h, w) = try await host(d, p)
            #expect(ReportStore(root: p.root).save(WorkerReport(status: .blocked, summary: "waiting on the quokka API", refs: [], next: nil),
                                                   work: w, task: "a", attempt: 1))
            let r = try #require(await h.priorReport(work: w, task: "a", attempt: 1, state: nil, outcome: .failed, failure: "check failed"))
            #expect(r.status == .blocked && r.summary == "waiting on the quokka API")
        }
    }
}
