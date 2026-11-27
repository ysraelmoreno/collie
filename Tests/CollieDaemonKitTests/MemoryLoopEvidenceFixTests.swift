import Testing
import Foundation
import SQLite3
import CollieCore
@testable import CollieDaemonKit

/// mg4: a citation before the loop's nudge survives to the verdict (M-b), a session change without `endSession` resets
/// the user prompt and the `--useful` cap, a repeat spends no slot (m6), the reads migration is all or nothing (m8).
@Suite(.serialized) struct MemoryLoopEvidenceFixTests {
    private let t = UUID(), prompt = "postgres pool sizing"
    private let d1 = Date(timeIntervalSince1970: 1_800_000_000)

    private func setup(_ r: MemoryRecord) async throws -> (MemoryService, URL) {
        let repo = try await makeRepo(), root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let mem = MemoryService(globalDir: root.appendingPathComponent("memory"))
        _ = try await mem.repo(for: repo.path).run { try $0.store.save(r) }
        await mem.noteSession(t, transcript: "/x/\(t).jsonl")
        return (mem, repo)
    }
    private func x(_ n: Int = 0) -> MemoryRecord {
        MemoryRecord(kind: .decision, subject: "db\(n)", title: "Use Postgres pool \(n)", body: "postgres pool sizing \(n)")
    }
    private func cite(_ r: MemoryRecord) -> String { "Usei a [\(String(r.id.uuidString.lowercased().prefix(8)))]." }
    private func used(_ mem: MemoryService) -> [MemoryEvent] {
        mem.events.flush()
        return mem.events.read(since: Date.distantPast).filter { $0.type == .used }
    }
    /// The real order of a loop attempt: prompt 1 injects X, the turn cites it, the nudge (a machine prompt: resolve,
    /// then its own search), the loop dismisses the agent. No pending is recreated by hand.
    private func nudgedAttempt(_ mem: MemoryService, _ r: MemoryRecord, _ repo: URL, loop: Bool = true) async {
        if loop { await mem.noteLoopTerminal(t) }
        _ = await mem.relevant(for: t, cwd: repo.path, prompt: prompt)
        await mem.noteTurnCitations(t, message: cite(r))
        await mem.resolvePending(for: t, correction: false, user: false)
        _ = await mem.relevant(for: t, cwd: repo.path, prompt: "continue a tarefa")
        await mem.endSession(t)
    }
    private func flagUseful(_ mem: MemoryService, _ r: MemoryRecord, _ s: String) async throws {
        _ = try await mem.applyFlag(session: s, id: r.id, record: r, verdict: .useful, reason: "", terminal: t, now: d1)
    }

    @Test func citedBeforeTheNudgeEarnsUseAndEvidenceOnFirstTryPass() async throws {
        let r = x()
        let (mem, repo) = try await setup(r)
        await nudgedAttempt(mem, r, repo)
        await mem.settleParked(t, firstTryPassed: true)
        let e = try #require(await mem.lifecycle.entry(r.id))
        #expect(e.usefulUses.count == 1 && e.evidencedUses?.count == 1)
        let ev = used(mem)
        #expect(ev.count == 1 && ev[0].ids == [r.id] && ev[0].evidenced == [r.id] && ev[0].evidence == ["cite"], "\(ev)")
    }

    @Test func readBeforeTheNudgeEarnsEvidenceToo() async throws {
        let r = x()
        let (mem, repo) = try await setup(r)
        await mem.noteLoopTerminal(t)
        _ = await mem.relevant(for: t, cwd: repo.path, prompt: prompt)
        await mem.noteGet(t, record: r)
        await mem.resolvePending(for: t, correction: false, user: false)
        await mem.endSession(t)
        await mem.settleParked(t, firstTryPassed: true)
        #expect(await mem.lifecycle.entry(r.id)?.evidencedUses?.count == 1)
        #expect(used(mem).first?.evidence == ["get"])
    }

    @Test func otherVerdictCountsNothing() async throws {
        let r = x()
        let (mem, repo) = try await setup(r)
        await nudgedAttempt(mem, r, repo)
        await mem.settleParked(t, firstTryPassed: false)
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.isEmpty ?? true)
        #expect(await mem.lifecycle.entry(r.id)?.evidencedUses == nil)
        let ev = used(mem)
        #expect(ev.count == 1 && ev[0].reason == "loop" && ev[0].ids == [], "\(ev)")
    }

    @Test func outsideALoopTheMachinePromptStillDrops() async throws {
        let r = x()
        let (mem, repo) = try await setup(r)
        await nudgedAttempt(mem, r, repo, loop: false)
        await mem.settleParked(t, firstTryPassed: true)
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.isEmpty ?? true)
        let ev = used(mem)
        #expect(ev.count == 1 && ev[0].reason == "machine" && ev[0].ids == [] && ev[0].hits == 1, "\(ev)")
    }

    @Test func sessionChangeWithoutEndForgetsTheUserPrompt() async throws {
        let (mem, _) = try await setup(x()), r = x(1)
        await mem.noteSession(t, transcript: "/x/s1.jsonl")
        await mem.resolvePending(for: t, correction: false, user: true, now: d1)
        await mem.noteSession(t, transcript: "/x/s2.jsonl")   // a new process, no `endSession` in between
        try await flagUseful(mem, r, "s2")
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.isEmpty ?? true)
        #expect(used(mem).filter { $0.where == "flag" }.map(\.reason) == ["machine"])
    }

    @Test func sessionChangeWithoutEndResetsTheCap() async throws {
        let (mem, _) = try await setup(x()), rs = (1...4).map(x)
        await mem.noteSession(t, transcript: "/x/s1.jsonl")
        await mem.resolvePending(for: t, correction: false, user: true, now: d1)
        for r in rs.prefix(3) { try await flagUseful(mem, r, "s1") }
        await mem.noteSession(t, transcript: "/x/s2.jsonl")
        await mem.resolvePending(for: t, correction: false, user: true, now: d1)
        try await flagUseful(mem, rs[3], "s2")
        #expect(await mem.lifecycle.entry(rs[3].id)?.usefulUses.count == 1)
        #expect(used(mem).filter { $0.where == "flag" }.map(\.reason) == [nil, nil, nil, nil])
    }

    @Test func repeatedUsefulOnOneUseKeySpendsOneSlot() async throws {
        let (mem, _) = try await setup(x()), r = x(1), others = [x(2), x(3)]
        await mem.noteSession(t, transcript: "/x/s1.jsonl")
        await mem.resolvePending(for: t, correction: false, user: true, now: d1)
        for _ in 0..<3 { try await flagUseful(mem, r, "s1") }
        for o in others { try await flagUseful(mem, o, "s1") }
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.count == 1)
        for o in others { #expect(await mem.lifecycle.entry(o.id)?.usefulUses.count == 1) }
        #expect(!used(mem).contains { $0.reason == "cap" })
    }

    // MARK: m8

    private func sql(_ file: URL, _ text: String) throws {
        var h: OpaquePointer?
        guard sqlite3_open(file.path, &h) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(h) }
        guard sqlite3_exec(h, text, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }
    private func userVersion(_ file: URL) -> Int {
        var h: OpaquePointer?, st: OpaquePointer?, v = -1
        guard sqlite3_open(file.path, &h) == SQLITE_OK else { return v }
        defer { sqlite3_finalize(st); sqlite3_close(h) }
        if sqlite3_prepare_v2(h, "PRAGMA user_version", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW { v = Int(sqlite3_column_int64(st, 0)) }
        return v
    }

    @Test func failedMigrationRollsBackAndOpensNextTime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("collie-mg4-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = MemoryStore(dir: root.appendingPathComponent("memory")), db = root.appendingPathComponent("index.sqlite")
        let a = MemoryRecord(kind: .decision, subject: "s", title: "alpha", body: "", createdAt: d1)
        try store.write(a)
        do {
            let idx = try MemoryIndex(dbFile: db, store: store, repoRoot: root)
            _ = try idx.refresh()
            for _ in 0..<10 { idx.noteRead([a.id], at: d1) }
        }
        // an index from before the marker whose UPDATE fails (the injected fault)
        try sql(db, "PRAGMA user_version = 3; CREATE TRIGGER fault BEFORE UPDATE ON stats BEGIN SELECT RAISE(ABORT, 'fault'); END;")
        do {
            let idx = try MemoryIndex(dbFile: db, store: store, repoRoot: root)   // opens anyway
            #expect(idx.stats(a.id)?.reads == 10)   // rolled back
            #expect(idx.search("alpha", limit: 5, now: d1).map(\.record.id) == [a.id])
        }
        #expect(userVersion(db) == 3)
        try sql(db, "DROP TRIGGER fault;")
        let again = try MemoryIndex(dbFile: db, store: store, repoRoot: root)
        #expect(again.stats(a.id)?.reads == 0)
        #expect(userVersion(db) >= 4)
    }
}
