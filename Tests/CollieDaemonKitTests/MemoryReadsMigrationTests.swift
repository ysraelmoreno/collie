import Testing
import Foundation
import SQLite3
import CollieCore
@testable import CollieDaemonKit

/// mg3: reads counted before ma1 (injection called noteRead) are zeroed once, and reads only lift a memory while the
/// last read is within 30 days.
@Suite struct MemoryReadsMigrationTests {
    struct Env {
        let root: URL, store: MemoryStore
        var dbFile: URL { root.appendingPathComponent("index.sqlite") }
        func open() throws -> MemoryIndex { try MemoryIndex(dbFile: dbFile, store: store, repoRoot: root) }
    }
    func env() throws -> Env {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("collie-reads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return Env(root: root, store: MemoryStore(dir: root.appendingPathComponent("memory")))
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func rec(_ title: String, body: String = "") -> MemoryRecord {
        MemoryRecord(kind: .decision, subject: "s-\(title)", title: title, body: body, createdAt: now)
    }
    /// Raw SQL on the index file, as an index from before the marker would look.
    func sql(_ file: URL, _ text: String) throws {
        var h: OpaquePointer?
        guard sqlite3_open(file.path, &h) == SQLITE_OK else { throw ProtocolError(code: .internal, message: "open") }
        defer { sqlite3_close(h) }
        guard sqlite3_exec(h, text, nil, nil, nil) == SQLITE_OK else { throw ProtocolError(code: .internal, message: String(cString: sqlite3_errmsg(h))) }
    }
    func userVersion(_ file: URL) -> Int {
        var h: OpaquePointer?, st: OpaquePointer?, v = -1
        guard sqlite3_open(file.path, &h) == SQLITE_OK else { return v }
        defer { sqlite3_finalize(st); sqlite3_close(h) }
        if sqlite3_prepare_v2(h, "PRAGMA user_version", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW { v = Int(sqlite3_column_int64(st, 0)) }
        return v
    }
    /// An index whose `id` has `reads` 10 and no marker (user_version 3, as before mg3).
    func legacy(_ e: Env, _ ids: [UUID], readAt: Date) throws {
        do {
            let idx = try e.open()
            _ = try idx.refresh()
            for _ in 0..<10 { idx.noteRead(ids, at: readAt) }
        }
        try sql(e.dbFile, "PRAGMA user_version = 3;")
    }

    @Test func openingZeroesReadsAndWritesTheMarker() throws {
        let e = try env(); defer { try? FileManager.default.removeItem(at: e.root) }
        let a = rec("alpha"); try e.store.write(a)
        let readAt = now.addingTimeInterval(-86400)
        try legacy(e, [a.id], readAt: readAt)
        #expect(userVersion(e.dbFile) == 3)
        let idx = try e.open()
        let st = try #require(idx.stats(a.id))
        #expect(st.reads == 0)
        #expect(st.lastReadAt == readAt)
        #expect(userVersion(e.dbFile) >= 4)
        #expect(FileManager.default.fileExists(atPath: e.store.dir.path))
        #expect(idx.search("alpha", limit: 5, now: now).map(\.record.id) == [a.id])   // the file is still indexed
    }

    @Test func reopeningKeepsReadsEarnedAfterTheMigration() throws {
        let e = try env(); defer { try? FileManager.default.removeItem(at: e.root) }
        let a = rec("alpha"); try e.store.write(a)
        try legacy(e, [a.id], readAt: now)
        do { let idx = try e.open(); for _ in 0..<3 { idx.noteRead([a.id], at: now) } }
        let again = try e.open()
        #expect(again.stats(a.id)?.reads == 3)
    }

    @Test func newRelevantMemoryBeatsTheOldOneThatOnlyHadTheBonus() throws {
        let e = try env(); defer { try? FileManager.default.removeItem(at: e.root) }
        let old = rec("zebra notes", body: "unrelated filler text about many other things")
        let new = rec("zebra", body: "zebra zebra")
        try e.store.write(old)
        try legacy(e, [old.id], readAt: now)
        // Before the migration the old memory's ×2 decides; the new one is written afterwards with reads 0.
        try e.store.write(new)
        let idx = try e.open()
        _ = try idx.refresh()
        let hits = idx.search("zebra", limit: 5, now: now)
        #expect(hits.map(\.record.id) == [new.id, old.id])
    }

    @Test func readsOlderThanThirtyDaysStopCounting() throws {
        let e = try env(); defer { try? FileManager.default.removeItem(at: e.root) }
        let a = rec("alpha"); try e.store.write(a)
        let idx = try e.open(); _ = try idx.refresh()
        let base = try #require(idx.search("alpha", limit: 1, now: now).first).score
        for _ in 0..<10 { idx.noteRead([a.id], at: now.addingTimeInterval(-31 * 86400)) }
        let stale = try #require(idx.search("alpha", limit: 1, now: now).first).score
        #expect(abs(stale - base) < 1e-9)
    }

    @Test func readsWithinThirtyDaysStillCount() throws {
        let e = try env(); defer { try? FileManager.default.removeItem(at: e.root) }
        let a = rec("alpha"); try e.store.write(a)
        let idx = try e.open(); _ = try idx.refresh()
        let base = try #require(idx.search("alpha", limit: 1, now: now).first).score
        for _ in 0..<10 { idx.noteRead([a.id], at: now.addingTimeInterval(-29 * 86400)) }
        let fresh = try #require(idx.search("alpha", limit: 1, now: now).first).score
        #expect(abs(fresh - 2 * base) < 1e-9)
    }

    @Test func freshIndexGetsTheMarkerWithoutError() throws {
        let e = try env(); defer { try? FileManager.default.removeItem(at: e.root) }
        let idx = try e.open()
        #expect(userVersion(e.dbFile) >= 4)
        #expect(idx.search("anything", limit: 5, now: now).isEmpty)
        _ = try e.open()
        #expect(userVersion(e.dbFile) >= 4)
    }
}
