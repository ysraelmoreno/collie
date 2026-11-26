import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// mg2: in a loop the agent's citation and `memory get` become evidence on a 1st-try pass (`settleParked`); a machine
/// prompt keeps the marks; only a loop's terminal parks at `endSession`.
@Suite(.serialized) struct MemoryLoopEvidenceTests {
    private let t = UUID(), prompt = "postgres pool sizing"

    private func setup(_ r: MemoryRecord, terminals: [UUID]) async throws -> (MemoryService, URL) {
        let repo = try await makeRepo(), root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let mem = MemoryService(globalDir: root.appendingPathComponent("memory"))
        _ = try await mem.repo(for: repo.path).run { try $0.store.save(r) }
        for u in terminals { await mem.noteSession(u, transcript: "/x/\(u).jsonl") }
        return (mem, repo)
    }
    private func x() -> MemoryRecord { MemoryRecord(kind: .decision, subject: "db", title: "Use Postgres pool", body: "postgres pool sizing") }
    private func cite(_ r: MemoryRecord) -> String { "Usei a [\(String(r.id.uuidString.lowercased().prefix(8)))]." }
    private func used(_ mem: MemoryService) -> [MemoryEvent] {
        mem.events.flush()
        return mem.events.read(since: Date().addingTimeInterval(-60)).filter { $0.type == .used }
    }
    /// One loop attempt in `u`: injected, marked by `mark`, the session ended (the loop dismisses before its verdict).
    private func attempt(_ mem: MemoryService, _ u: UUID, _ repo: URL, mark: (UUID) async -> Void) async {
        await mem.noteLoopTerminal(u)
        _ = await mem.relevant(for: u, cwd: repo.path, prompt: prompt)
        await mark(u)
        await mem.endSession(u)
    }

    @Test func firstTryPassCountsCitationAsEvidence() async throws {
        let r = x()
        let (mem, repo) = try await setup(r, terminals: [t])
        await attempt(mem, t, repo) { await mem.noteTurnCitations($0, message: cite(r)) }
        await mem.settleParked(t, firstTryPassed: true)
        let e = try #require(await mem.lifecycle.entry(r.id))
        #expect(e.usefulUses.count == 1 && e.evidencedUses?.count == 1)
        let ev = used(mem)
        #expect(ev.count == 1 && ev[0].evidenced == [r.id] && ev[0].evidence == ["cite"])
    }

    @Test func firstTryPassCountsGetAsEvidence() async throws {
        let r = x()
        let (mem, repo) = try await setup(r, terminals: [t])
        await attempt(mem, t, repo) { await mem.noteGet($0, record: r) }
        await mem.settleParked(t, firstTryPassed: true)
        let e = try #require(await mem.lifecycle.entry(r.id))
        #expect(e.usefulUses.count == 1 && e.evidencedUses?.count == 1)
        #expect(used(mem).first?.evidence == ["get"])
    }

    @Test func failedOrSecondTryCountsNothing() async throws {
        let r = x()
        let (mem, repo) = try await setup(r, terminals: [t])
        await attempt(mem, t, repo) { await mem.noteTurnCitations($0, message: cite(r)) }
        await mem.settleParked(t, firstTryPassed: false)
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.isEmpty ?? true)
        #expect(await mem.lifecycle.entry(r.id)?.evidencedUses == nil)
        let ev = used(mem)
        #expect(ev.count == 1 && ev[0].reason == "loop" && ev[0].evidenced == nil)
    }

    @Test func machinePromptKeepsTheCitation() async throws {
        let r = x()
        let (mem, repo) = try await setup(r, terminals: [t])
        await mem.noteLoopTerminal(t)
        _ = await mem.relevant(for: t, cwd: repo.path, prompt: prompt)
        await mem.noteTurnCitations(t, message: cite(r))
        await mem.resolvePending(for: t, correction: false, user: false)   // the loop's nudge mid-session
        await mem.lifecycle.setPending(session: t.uuidString, ids: [r.id])   // injected again before the attempt ends
        await mem.endSession(t)
        await mem.settleParked(t, firstTryPassed: true)
        #expect(await mem.lifecycle.entry(r.id)?.evidencedUses?.count == 1)
    }

    @Test func notALoopTerminalNeverParks() async throws {
        let r = x()
        let (mem, repo) = try await setup(r, terminals: [t])
        _ = await mem.relevant(for: t, cwd: repo.path, prompt: prompt)   // a reviewer's or a human's: never noted
        await mem.noteTurnCitations(t, message: cite(r))
        await mem.endSession(t)
        await mem.settleParked(t, firstTryPassed: true)
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.isEmpty ?? true)
        #expect(used(mem).isEmpty)   // nothing was parked
    }

    @Test func parallelLanesAreKeptApart() async throws {
        let r = x(), a = UUID(), b = UUID()
        let (mem, repo) = try await setup(r, terminals: [a, b])
        await attempt(mem, a, repo) { await mem.noteTurnCitations($0, message: cite(r)) }
        await attempt(mem, b, repo) { await mem.noteGet($0, record: r) }
        await mem.settleParked(a, firstTryPassed: false)   // lane a failed: b still waits its own verdict
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.isEmpty ?? true)
        await mem.settleParked(b, firstTryPassed: true)
        let e = try #require(await mem.lifecycle.entry(r.id))
        #expect(e.usefulUses.count == 1 && e.evidencedUses?.count == 1)
        #expect(used(mem).map(\.session) == [a.uuidString, b.uuidString])
        #expect(used(mem).last?.evidence == ["get"])
    }

    @Test func settledTerminalIsNoLongerALoops() async throws {
        let r = x()
        let (mem, repo) = try await setup(r, terminals: [t])
        await attempt(mem, t, repo) { _ in }
        await mem.settleParked(t, firstTryPassed: true)
        await mem.noteSession(t, transcript: "/x/again.jsonl")   // the same terminal, now outside the loop
        _ = await mem.relevant(for: t, cwd: repo.path, prompt: "postgres pool sizing again")
        await mem.lifecycle.setPending(session: "again", ids: [r.id])
        await mem.endSession(t)
        await mem.settleParked(t, firstTryPassed: true)
        #expect(used(mem).count == 1)   // only the loop's verdict
    }
}
