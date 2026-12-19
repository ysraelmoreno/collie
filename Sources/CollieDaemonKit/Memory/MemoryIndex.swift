import Foundation
import SQLite3
import Accelerate
import CollieCore
import CollieProtocol

struct MemoryHit: Sendable { var record: MemoryRecord; var score: Double }
struct MemoryStats: Sendable, Equatable { var reads: Int; var lastReadAt: Date?; var missingSince: Date? }

/// Derived SQLite FTS5 index over a `MemoryStore`. The markdown files are the source of truth;
/// only `stats` is index-owned (it survives `refresh(force: true)`).
/// Not Sendable: used only from the repo's serial queue.
final class MemoryIndex {
    private let db: OpaquePointer
    private let store: MemoryStore
    private let repoRoot: URL?
    private let embedder: (any MemoryEmbedder)?
    static let maxTerms = 32, maxTermLength = 64, halfLife: Double = 30 * 86400

    init(dbFile: URL, store: MemoryStore, repoRoot: URL?, embedder: (any MemoryEmbedder)? = nil) throws {
        self.store = store; self.repoRoot = repoRoot; self.embedder = embedder
        try? FileManager.default.createDirectory(at: dbFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        var h: OpaquePointer?
        let rc = sqlite3_open_v2(dbFile.path, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil)
        guard rc == SQLITE_OK, let h else {
            let msg = h.map { String(cString: sqlite3_errmsg($0)) } ?? "rc \(rc)"
            sqlite3_close(h)
            throw ProtocolError(code: .internal, message: "memory index: cannot open \(dbFile.path): \(msg)")
        }
        db = h
        // Half-life decay on age in seconds (future dates clamp to 1).
        let fn = sqlite3_create_function_v2(db, "collie_recency", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { ctx, _, argv in
            let age = max(sqlite3_value_double(argv![0]!), 0)
            sqlite3_result_double(ctx, pow(0.5, age / MemoryIndex.halfLife))
        }, nil, nil, nil)
        guard fn == SQLITE_OK else { throw fail("create function") }
        // v1: docs rows say `paddock` (an index from before the herding vocabulary said `floor`); v2: `vecs`; v3: fts `aliases`.
        // Older indexes are rebuilt from the files; `stats` (index-owned) is kept.
        var version = 0
        try query("PRAGMA user_version", []) { version = Int(sqlite3_column_int64($0, 0)) }
        if version < 3 { try exec("DROP TABLE IF EXISTS docs; DROP TABLE IF EXISTS fts; DROP TABLE IF EXISTS vecs; PRAGMA user_version = 3;") }
        try exec("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS docs(id TEXT PRIMARY KEY, file TEXT NOT NULL, mtime REAL NOT NULL, size INTEGER NOT NULL,
              kind TEXT NOT NULL, scope TEXT NOT NULL, paddock TEXT, subject TEXT NOT NULL, status TEXT NOT NULL,
              pinned INTEGER NOT NULL, updatedAt REAL NOT NULL, path TEXT, json TEXT NOT NULL);
            CREATE INDEX IF NOT EXISTS docs_file ON docs(file);
            CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5(title, subject, body, path, aliases, tokenize='unicode61 remove_diacritics 2');
            CREATE TABLE IF NOT EXISTS stats(id TEXT PRIMARY KEY, reads INTEGER NOT NULL DEFAULT 0, lastReadAt REAL, missingSince REAL);
            CREATE TABLE IF NOT EXISTS vecs(id TEXT PRIMARY KEY, lang TEXT NOT NULL, v BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS chunks(rowid INTEGER PRIMARY KEY, source TEXT NOT NULL, paddock TEXT, heading TEXT NOT NULL, body TEXT NOT NULL);
            CREATE INDEX IF NOT EXISTS chunks_source ON chunks(source);
            CREATE VIRTUAL TABLE IF NOT EXISTS chunk_terms_fts USING fts5(terms, tokenize='unicode61 remove_diacritics 2');
            CREATE TABLE IF NOT EXISTS chunk_vecs(id INTEGER PRIMARY KEY, lang TEXT NOT NULL, v BLOB NOT NULL);
            CREATE VIRTUAL TABLE IF NOT EXISTS chunks_fts USING fts5(heading, body, source, tokenize='unicode61 remove_diacritics 2');
            CREATE TABLE IF NOT EXISTS chunk_stamps(source TEXT PRIMARY KEY, stamp TEXT NOT NULL);
            """)
        // v4 is the `readsMigrated` marker (mg3): the reads counted while injection called noteRead (before ma1) gave
        // old memories a frozen ×2; they start over once. lastReadAt and missingSince stay; the markdown files are not touched.
        // mg4 (m8): all or nothing. A failed UPDATE rolls back (user_version stays 3) and the index opens anyway: the
        // reset is retried on the next open. ponytail: a cache with stale reads beats no memory search.
        if version < 4, (try? exec("BEGIN IMMEDIATE")) != nil {
            do { try exec("UPDATE stats SET reads = 0; PRAGMA user_version = 4;"); try exec("COMMIT") } catch { try? exec("ROLLBACK") }
        }
    }

    deinit { sqlite3_close_v2(db) }

    // MARK: refresh

    @discardableResult
    func refresh(force: Bool = false) throws -> [(file: String, error: String)] {
        var problems: [(file: String, error: String)] = []
        try exec("BEGIN IMMEDIATE")
        do {
            if force { try exec("DELETE FROM docs; DELETE FROM fts; DELETE FROM vecs;") }
            var known: [String: (mtime: Double, size: Int)] = [:]
            try query("SELECT file, mtime, size FROM docs", []) { known[text($0, 0)] = (sqlite3_column_double($0, 1), Int(sqlite3_column_int64($0, 2))) }
            let onDisk = files()
            for (file, meta) in onDisk {
                if let k = known[file], k.mtime == meta.mtime, k.size == meta.size { continue }
                let url = store.dir.appendingPathComponent(file)
                do {
                    guard let t = try? String(contentsOf: url, encoding: .utf8) else { throw ProtocolError(code: .invalidArgs, message: "unreadable") }
                    try put(try MemoryFile.parse(t), file: file, mtime: meta.mtime, size: meta.size)
                } catch {
                    try removeFile(file)
                    problems.append((file, (error as? ProtocolError)?.message ?? "\(error)"))
                }
            }
            for file in known.keys where onDisk[file] == nil { try removeFile(file) }
            try resolveConflicts()
            try markMissingMaps()
            try exec("COMMIT")
        } catch { try? exec("ROLLBACK"); throw error }
        return problems
    }

    /// 2+ active with the same kind+subject+scope/paddock: newest `updatedAt` stays (a pitfall class over its instances),
    /// the rest are written as superseded.
    private func resolveConflicts() throws {
        var keys: [[String]] = []
        try query("""
            SELECT kind, subject, scope, coalesce(paddock, '') FROM docs WHERE status = 'active'
            GROUP BY 1, 2, 3, 4 HAVING count(*) > 1
            """, []) { keys.append([text($0, 0), text($0, 1), text($0, 2), text($0, 3)]) }
        for k in keys {
            var recs: [MemoryRecord] = []
            try query("""
                SELECT json FROM docs WHERE status = 'active' AND kind = ? AND subject = ? AND scope = ? AND coalesce(paddock, '') = ?
                ORDER BY updatedAt DESC, id
                """, k) { if let r = decode(text($0, 0)) { recs.append(r) } }
            // ponytail: an instance resolved here before `enqueuePitfall` saw it loses its bump (a window of one store call)
            guard let keep = recs.first(where: { $0.hits != nil }) ?? recs.first else { continue }
            for var r in recs where r.id != keep.id {
                r.status = .superseded; r.supersededBy = keep.id
                try store.write(r)
                let file = MemoryFile.fileName(r)
                guard let meta = stat(store.dir.appendingPathComponent(file)) else { continue }
                try put(r, file: file, mtime: meta.mtime, size: meta.size)
            }
        }
    }

    private func markMissingMaps() throws {
        guard let repoRoot else { return }
        var maps: [(String, String)] = []
        try query("SELECT id, path FROM docs WHERE kind = 'map' AND path IS NOT NULL", []) { maps.append((text($0, 0), text($0, 1))) }
        let now = Date().timeIntervalSince1970
        for (id, path) in maps {
            if repoPathExists(path, root: repoRoot) {
                try query("UPDATE stats SET missingSince = NULL WHERE id = ?", [id]) { _ in }
            } else {
                try query("""
                    INSERT INTO stats(id, missingSince) VALUES(?, ?)
                    ON CONFLICT(id) DO UPDATE SET missingSince = coalesce(missingSince, excluded.missingSince)
                    """, [id, now]) { _ in }
            }
        }
    }

    private func put(_ r: MemoryRecord, file: String, mtime: Double, size: Int) throws {
        try query("DELETE FROM fts WHERE rowid IN (SELECT rowid FROM docs WHERE id = ? OR file = ?)", [key(r.id), file]) { _ in }
        try query("DELETE FROM vecs WHERE id IN (SELECT id FROM docs WHERE id = ? OR file = ?)", [key(r.id), file]) { _ in }
        try query("DELETE FROM docs WHERE id = ? OR file = ?", [key(r.id), file]) { _ in }
        let json = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        try query("""
            INSERT INTO docs(id, file, mtime, size, kind, scope, paddock, subject, status, pinned, updatedAt, path, json)
            VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [key(r.id), file, mtime, size, r.kind.rawValue, r.scope.rawValue, r.paddock, r.subject, r.status.rawValue,
                  r.pinned, r.updatedAt.timeIntervalSince1970, r.path, json]) { _ in }
        try query("INSERT INTO fts(rowid, title, subject, body, path, aliases) VALUES(?, ?, ?, ?, ?, ?)",
                  [Int(sqlite3_last_insert_rowid(db)), r.title, r.subject, r.body, r.path ?? "", r.aliases.joined(separator: " ")]) { _ in }
    }

    // MARK: vectors (filled after the words: search works at once, a record's vector arrives later)

    struct VectorJob: Sendable { let id: String; let mtime: Double; let text: String }

    /// Records with no `vecs` row yet (a text no model embeds gets a `-` row, so it is asked once).
    /// ponytail: a model that appears later (asset downloaded) reaches those only on a rebuild
    func missingVectors(limit: Int) -> [VectorJob] {
        var out: [VectorJob] = []
        try? query("SELECT d.id, d.mtime, d.json FROM docs d LEFT JOIN vecs v ON v.id = d.id WHERE v.id IS NULL LIMIT ?", [limit]) { row in
            if let r = decode(text(row, 2)) { out.append(VectorJob(id: text(row, 0), mtime: sqlite3_column_double(row, 1), text: Self.vectorText(r))) }
        }
        return out
    }

    /// Stores what was embedded, only for records unchanged since `missingVectors` (same mtime). Returns how many.
    @discardableResult
    func storeVectors(_ done: [(job: VectorJob, vector: (lang: String, vector: [Float])?)]) -> Int {
        var n = 0
        guard (try? exec("BEGIN IMMEDIATE")) != nil else { return 0 }
        for (job, v) in done {
            let blob = v.map { e in e.vector.withUnsafeBufferPointer { Data(buffer: $0) } } ?? Data()
            try? query("INSERT OR REPLACE INTO vecs(id, lang, v) SELECT ?, ?, ? WHERE EXISTS (SELECT 1 FROM docs WHERE id = ? AND mtime = ?)",
                       [job.id, v?.lang ?? "-", blob, job.id, job.mtime]) { _ in }
            n += Int(sqlite3_changes(db))
        }
        if (try? exec("COMMIT")) == nil { try? exec("ROLLBACK"); return 0 }
        return n
    }

    /// Fills every missing vector with this index's embedder, inline (tests; the daemon embeds off the queue: `RepoMemory`).
    func fillVectors() {
        guard let embedder else { return }
        while case let jobs = missingVectors(limit: 32), !jobs.isEmpty {
            if storeVectors(jobs.map { ($0, embedder.embed($0.text)) }) == 0 { return }
        }
    }

    /// The stored vectors of `ids` (M10.4: near-duplicates at injection); a `-` row (nothing embedded) is left out.
    func vectors(_ ids: [UUID]) -> [UUID: (lang: String, vector: [Float])] {
        guard !ids.isEmpty else { return [:] }
        var out: [UUID: (lang: String, vector: [Float])] = [:]
        try? query("SELECT id, lang, v FROM vecs WHERE lang != '-' AND id IN (\(ids.map { _ in "?" }.joined(separator: ", ")))",
                   ids.map { key($0) as Any? }) { row in
            guard let id = UUID(uuidString: text(row, 0)), let p = sqlite3_column_blob(row, 2) else { return }
            let n = Int(sqlite3_column_bytes(row, 2)) / MemoryLayout<Float>.size
            out[id] = (text(row, 1), Array(UnsafeBufferPointer(start: p.assumingMemoryBound(to: Float.self), count: n)))
        }
        return out
    }

    /// What a record's vector embeds: title + the first 500 characters of the body.
    static func vectorText(_ r: MemoryRecord) -> String { r.title + "\n" + r.body.prefix(500) }

    private func removeFile(_ file: String) throws {
        try query("DELETE FROM vecs WHERE id IN (SELECT id FROM docs WHERE file = ?)", [file]) { _ in }
        try query("DELETE FROM fts WHERE rowid IN (SELECT rowid FROM docs WHERE file = ?)", [file]) { _ in }
        try query("DELETE FROM docs WHERE file = ?", [file]) { _ in }
    }

    /// Relative path -> (mtime, size) of every .md under the store dir.
    private func files() -> [String: (mtime: Double, size: Int)] {
        let base = store.dir.resolvingSymlinksInPath().path + "/"
        var out: [String: (mtime: Double, size: Int)] = [:]
        let urls = FileManager.default.enumerator(at: store.dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])?
            .compactMap { $0 as? URL } ?? []
        for u in urls where u.pathExtension == "md" {
            let p = u.resolvingSymlinksInPath().path
            guard p.hasPrefix(base), let m = stat(u) else { continue }
            out[String(p.dropFirst(base.count))] = m
        }
        return out
    }

    private func stat(_ u: URL) -> (mtime: Double, size: Int)? {
        guard let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let d = v.contentModificationDate, let s = v.fileSize else { return nil }
        return (d.timeIntervalSince1970, s)
    }

    // MARK: search & stats

    /// Up to 32 terms of `[\p{L}\p{N}_./-]{2,}` containing a letter or digit; the rest of the text is ignored.
    static func ftsTerms(_ text: String) -> [String] {
        var terms: [String] = [], cur = ""
        func flush() {
            if cur.count >= 2, cur.contains(where: { $0.isLetter || $0.isNumber }) {
                terms.append(String(cur.prefix(maxTermLength)))   // ponytail: long tokens truncated, they'd never match anyway
            }
            cur = ""
        }
        for ch in text {
            if ch.isLetter || ch.isNumber || "_./-".contains(ch) { cur.append(ch) } else { flush() }
            if terms.count == maxTerms { return terms }
        }
        flush()
        return Array(terms.prefix(maxTerms))
    }

    /// Each term quoted (no `"` can survive `ftsTerms`), OR-joined; path-like terms also prefix-match `path`.
    static func ftsQuery(_ text: String) -> String? {
        let terms = ftsTerms(text)
        guard !terms.isEmpty else { return nil }
        return terms.map { t in
            let pathLike = t.contains("/") || (t.dropFirst().contains(".") && !t.hasSuffix("."))
            return pathLike ? "\"\(t)\" OR path:\"\(t)\"*" : "\"\(t)\""
        }.joined(separator: " OR ")
    }

    /// Reads (up to ×2, only while the last read is within `readsWindow`) × recency, or ×1.5 pinned (pinned memories
    /// don't decay). Its two `?` are now.
    /// Known limit (mg4): the window looks at `lastReadAt` of the last read, not 30 days of each read: one fresh read
    /// keeps every older read counting. Upgrade path: per-read timestamps (a reads table) if that bonus is gamed.
    private static let multiplier = """
        (1 + 0.1 * (CASE WHEN s.lastReadAt >= ? - \(readsWindow) THEN min(coalesce(s.reads, 0), 10) ELSE 0 END)) \
        * (CASE WHEN d.pinned THEN 1.5 ELSE collie_recency(? - d.updatedAt) END)
        """
    /// Reads older than this no longer lift a memory (mg3).
    static let readsWindow: Double = 30 * 86400
    static let vectorMin = 0.55
    /// Languages whose model may bring hits no word matched. pt is not one: its sentence model scores related and
    /// unrelated text alike (0.66–0.76), so its vectors only re-rank word hits (R3; meaning in pt comes from aliases).
    static let vectorOnlyLangs: Set<String> = ["en"]

    /// A re-rank-only language's cosine moves a word hit by at most this share of its word score (R8).
    static let rerankMax = 0.15

    /// A word or meaning hit before ranking: raw bm25 `b` (0: meaning only), multiplier `m` (callers may multiply in their
    /// store's boost and outcome score), cosine to the query (nil: no comparable vector).
    struct Candidate: Sendable { var record: MemoryRecord; var b: Double; var m: Double; var cos: Double? }

    /// The score of each (bm25, multiplier, cosine) by the rules of `rank`.
    static func blend(_ c: [(b: Double, m: Double, cos: Double?)], lang: String?) -> [Double] {
        guard let lang else { return c.map { $0.b * $0.m } }
        if vectorOnlyLangs.contains(lang) {
            let bTop = c.map(\.b).max() ?? 0
            return c.map { $0.m * (0.6 * (bTop > 0 ? $0.b / bTop : 0) + 0.4 * max($0.cos ?? 0, 0)) }
        }
        let coss = c.compactMap(\.cos), lo = coss.min() ?? 0, hi = coss.max() ?? 0
        return c.map { $0.b * $0.m * (1 + rerankMax * ($0.cos.map { hi > lo ? ($0 - lo) / (hi - lo) : 0 } ?? 0)) }
    }

    /// One scale for every store of a query (R10). No vector: `b × m`. A `vectorOnlyLangs` vector: blended,
    /// `m × (0.6 × b / bTop + 0.4 × max(cos, 0))`, bTop the strongest word hit of all `c`. Any other language only
    /// re-ranks: `b × m × (1 + rerankMax × ĉ)`, ĉ the cosine min-max normalized over all `c` with one (0 without).
    static func rank(_ c: [Candidate], lang: String?) -> [MemoryHit] {
        let scored = Array(zip(c, blend(c.map { ($0.b, $0.m, $0.cos) }, lang: lang)))
        return scored.sorted { ($0.1, $1.0.record.id.uuidString) > ($1.1, $0.0.record.id.uuidString) }
            .map { MemoryHit(record: $0.0.record, score: $0.1) }
    }

    /// `candidates` of this store alone, ranked.
    func search(_ query: String, vector: (lang: String, vector: [Float])? = nil, limit: Int, kinds: Set<MemoryKind>? = nil,
                includeInactive: Bool = false, now: Date = Date()) -> [MemoryHit] {
        Array(Self.rank(candidates(query, vector: vector, limit: limit, kinds: kinds, includeInactive: includeInactive, now: now),
                        lang: vector?.lang).prefix(limit))
    }

    /// Word hits (top `limit` by b × m) plus, for a `vectorOnlyLangs` vector, the records whose cosine is ≥ `vectorMin`;
    /// cut to this store's best `limit` before the bodies are read.
    /// ponytail: the cut ranks with this store's own bTop/cosine range; a merge across stores re-ranks on one scale.
    func candidates(_ query: String, vector: (lang: String, vector: [Float])? = nil, limit: Int, kinds: Set<MemoryKind>? = nil,
                    includeInactive: Bool = false, now: Date = Date()) -> [Candidate] {
        let match = MemoryIndex.ftsQuery(query)
        guard limit > 0, match != nil || vector != nil else { return [] }
        if let kinds, kinds.isEmpty { return [] }
        let kindList = kinds.map { $0.map(\.rawValue).sorted() } ?? []
        let kindFilter = kindList.isEmpty ? "" : "AND d.kind IN (\(kindList.map { _ in "?" }.joined(separator: ", ")))"
        let kindArgs = kindList.map { $0 as Any? }
        let now = now.timeIntervalSince1970
        var cand: [String: (b: Double, m: Double, cos: Double?)] = [:]
        if let match {
            let sql = """
                SELECT d.id, -bm25(fts) AS b, \(Self.multiplier) AS m
                FROM fts JOIN docs d ON d.rowid = fts.rowid LEFT JOIN stats s ON s.id = d.id
                WHERE fts MATCH ? AND (? OR d.status = 'active') \(kindFilter)
                ORDER BY b * m DESC LIMIT ?
                """
            try? self.query(sql, [now, now, match, includeInactive] + kindArgs + [limit]) { row in
                cand[text(row, 0)] = (sqlite3_column_double(row, 1), sqlite3_column_double(row, 2), nil)
            }
        }
        guard let vector else { return records(cand, limit: limit, lang: nil) }
        let vectorOnly = Self.vectorOnlyLangs.contains(vector.lang)
        if !vectorOnly, cand.isEmpty { return [] }
        // ponytail: brute-force cosine over the store's vecs; an ANN index if a store passes ~20 000
        let q = vector.vector.map(Double.init)
        let qn = q.reduce(0) { $0 + $1 * $1 }.squareRoot()
        let only = vectorOnly ? [] : Array(cand.keys)   // re-rank only: just the word hits' vectors
        let idFilter = only.isEmpty ? "" : "AND v.id IN (\(only.map { _ in "?" }.joined(separator: ", ")))"
        let sql = """
            SELECT d.id, v.v, \(Self.multiplier) AS m
            FROM vecs v JOIN docs d ON d.id = v.id LEFT JOIN stats s ON s.id = d.id
            WHERE v.lang = ? AND (? OR d.status = 'active') \(kindFilter) \(idFilter)
            """
        var x = [Double](repeating: 0, count: q.count)
        try? self.query(sql, [now, now, vector.lang, includeInactive] + kindArgs + only.map { $0 as Any? }) { row in
            guard qn > 0, let p = sqlite3_column_blob(row, 1) else { return }
            let n = Int(sqlite3_column_bytes(row, 1)) / MemoryLayout<Float>.size
            guard n == q.count else { return }   // another model's dimension
            vDSP_vspdp(p.assumingMemoryBound(to: Float.self), 1, &x, 1, vDSP_Length(n))
            var dot = 0.0, vn = 0.0
            vDSP_dotprD(q, 1, x, 1, &dot, vDSP_Length(n))
            vDSP_svesqD(x, 1, &vn, vDSP_Length(n))
            guard vn > 0 else { return }
            let cos = dot / (qn * vn.squareRoot()), id = text(row, 0)
            if cand[id] != nil { cand[id]!.cos = cos } else if vectorOnly, cos >= Self.vectorMin { cand[id] = (0, sqlite3_column_double(row, 2), cos) }
        }
        return records(cand, limit: limit, lang: vector.lang)
    }

    /// This store's best `limit` of `cand` (ranked alone), with their records read in one query.
    private func records(_ cand: [String: (b: Double, m: Double, cos: Double?)], limit: Int, lang: String?) -> [Candidate] {
        guard !cand.isEmpty else { return [] }
        let stub = cand.map { id, c in Candidate(record: MemoryRecord(id: UUID(uuidString: id) ?? UUID(), kind: .decision, subject: "", title: ""),
                                                 b: c.b, m: c.m, cos: c.cos) }
        let best = Self.rank(stub, lang: lang).prefix(limit).map { key($0.record.id) }
        var recs: [String: MemoryRecord] = [:]
        try? self.query("SELECT id, json FROM docs WHERE id IN (\(best.map { _ in "?" }.joined(separator: ", ")))", best) { row in
            recs[text(row, 0)] = decode(text(row, 1))
        }
        return best.compactMap { id in recs[id].map { r in Candidate(record: r, b: cand[id]!.b, m: cand[id]!.m, cos: cand[id]!.cos) } }
    }

    /// The indexed records among `ids`, any status (a hand-edited or deleted file shows here after `refresh`).
    func records(_ ids: [UUID]) -> [UUID: MemoryRecord] {
        guard !ids.isEmpty else { return [:] }
        var out: [UUID: MemoryRecord] = [:]
        try? query("SELECT json FROM docs WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ", ")))", ids.map { key($0) as Any? }) { row in
            if let r = decode(text(row, 0)) { out[r.id] = r }
        }
        return out
    }

    func noteRead(_ ids: [UUID], at date: Date = Date()) {
        let now = date.timeIntervalSince1970
        for id in ids {
            try? query("""
                INSERT INTO stats(id, reads, lastReadAt) VALUES(?, 1, ?)
                ON CONFLICT(id) DO UPDATE SET reads = reads + 1, lastReadAt = excluded.lastReadAt
                """, [key(id), now]) { _ in }
        }
    }

    /// Counts as a fresh read and clears `missingSince` (used when a cleanup is restored, so the next plan doesn't undo it).
    func touch(_ id: UUID) {
        try? query("""
            INSERT INTO stats(id, reads, lastReadAt, missingSince) VALUES(?, 0, ?, NULL)
            ON CONFLICT(id) DO UPDATE SET lastReadAt = excluded.lastReadAt, missingSince = NULL
            """, [key(id), Date().timeIntervalSince1970]) { _ in }
    }

    func stats(_ id: UUID) -> MemoryStats? {
        var out: MemoryStats?
        try? query("SELECT reads, lastReadAt, missingSince FROM stats WHERE id = ?", [key(id)]) { row in
            func date(_ i: Int32) -> Date? {
                sqlite3_column_type(row, i) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, i))
            }
            out = MemoryStats(reads: Int(sqlite3_column_int64(row, 0)), lastReadAt: date(1), missingSince: date(2))
        }
        return out
    }

    // MARK: reference documents (chunks of files the dev ingested; no files behind them, so `refresh` never touches them)

    struct ChunkHit: Sendable { var id: Int; var source: String; var heading: String; var body: String; var score: Double; var cos: Double?; var matched: Int }

    /// Replaces every chunk of `source` (re-ingesting a file); returns their ids. Their vectors and search terms arrive later.
    @discardableResult
    func replaceChunks(source: String, paddock: String?, _ chunks: [(heading: String, body: String)]) throws -> [Int] {
        try exec("BEGIN IMMEDIATE")
        var ids: [Int] = []
        do {
            try query("DELETE FROM chunk_terms_fts WHERE rowid IN (SELECT rowid FROM chunks WHERE source = ?)", [source]) { _ in }
            try query("DELETE FROM chunk_vecs WHERE id IN (SELECT rowid FROM chunks WHERE source = ?)", [source]) { _ in }
            try query("DELETE FROM chunks_fts WHERE rowid IN (SELECT rowid FROM chunks WHERE source = ?)", [source]) { _ in }
            try query("DELETE FROM chunks WHERE source = ?", [source]) { _ in }
            for c in chunks {
                try query("INSERT INTO chunks(source, paddock, heading, body) VALUES(?, ?, ?, ?)", [source, paddock, c.heading, c.body]) { _ in }
                let id = Int(sqlite3_last_insert_rowid(db))
                try query("INSERT INTO chunks_fts(rowid, heading, body, source) VALUES(?, ?, ?, ?)", [id, c.heading, c.body, source]) { _ in }
                ids.append(id)
            }
            try exec("COMMIT")
        } catch { try? exec("ROLLBACK"); throw error }
        return ids
    }

    /// Search terms the curator wrote for chunks (questions, synonyms, the other language): words for the search only, never
    /// shown. A chunk is skipped when it is no longer the one the curator saw (re-ingested: ids can be reused), i.e. its
    /// text does not start with `prefix`. Returns how many were stored.
    @discardableResult
    func setChunkTerms(source: String, _ items: [(id: Int, prefix: String, terms: [String])]) -> Int {
        var n = 0
        guard (try? exec("BEGIN IMMEDIATE")) != nil else { return 0 }
        for it in items where !it.terms.isEmpty {
            var current: String?
            try? query("SELECT body FROM chunks WHERE rowid = ? AND source = ?", [it.id, source]) { current = text($0, 0) }
            guard current?.hasPrefix(it.prefix) == true else { continue }
            try? query("DELETE FROM chunk_terms_fts WHERE rowid = ?", [it.id]) { _ in }
            try? query("INSERT INTO chunk_terms_fts(rowid, terms) VALUES(?, ?)", [it.id, it.terms.joined(separator: "\n")]) { _ in }
            n += 1
        }
        if (try? exec("COMMIT")) == nil { try? exec("ROLLBACK"); return 0 }
        return n
    }

    /// `UnifiedIndex`: the stamp (what the source looked like when indexed) of every source starting with `prefix`.
    func chunkStamps(prefix: String) -> [String: String] {
        var out: [String: String] = [:]
        try? query("SELECT source, stamp FROM chunk_stamps WHERE substr(source, 1, ?) = ?", [prefix.count, prefix]) { out[text($0, 0)] = text($0, 1) }
        return out
    }

    func setChunkStamp(source: String, _ stamp: String) {
        try? query("INSERT OR REPLACE INTO chunk_stamps(source, stamp) VALUES(?, ?)", [source, stamp]) { _ in }
    }

    /// Every chunk and the stamp of `source` go.
    func dropChunks(source: String) throws {
        try replaceChunks(source: source, paddock: nil, [])
        try query("DELETE FROM chunk_stamps WHERE source = ?", [source]) { _ in }
    }

    /// Quoted words OR-joined; no column filter (the chunk tables have no `path`, unlike `ftsQuery`).
    static func ftsWords(_ text: String) -> String? {
        let t = ftsTerms(text)
        return t.isEmpty ? nil : t.map { "\"\($0)\"" }.joined(separator: " OR ")
    }

    /// The documents a paddock sees (untagged ones and its own), sorted. Only the dev's documents: `UnifiedIndex`'s sources are not listed.
    func chunkSources(paddock: String?) -> [String] {
        var out: [String] = []
        let f = UnifiedIndex.filter(kinds: [.doc], source: nil, column: "source")
        try? query("SELECT DISTINCT source FROM chunks WHERE (paddock IS NULL OR paddock = ?)\(f.sql) ORDER BY source", [paddock] + f.args) { out.append(text($0, 0)) }
        return out
    }

    /// What a chunk's vector embeds: heading + the first 500 characters.
    static func chunkVectorText(_ heading: String, _ body: String) -> String { heading + "\n" + body.prefix(500) }

    func missingChunkVectors(limit: Int) -> [(id: Int, text: String)] {
        var out: [(id: Int, text: String)] = []
        let f = UnifiedIndex.filter(kinds: [.doc], source: nil, column: "c.source")   // the lexical-only sources need no vector
        try? query("SELECT c.rowid, c.heading, c.body FROM chunks c LEFT JOIN chunk_vecs v ON v.id = c.rowid WHERE v.id IS NULL\(f.sql) LIMIT ?", f.args + [limit]) { row in
            out.append((Int(sqlite3_column_int64(row, 0)), Self.chunkVectorText(text(row, 1), text(row, 2))))
        }
        return out
    }

    @discardableResult
    func storeChunkVectors(_ done: [(id: Int, vector: (lang: String, vector: [Float])?)]) -> Int {
        var n = 0
        guard (try? exec("BEGIN IMMEDIATE")) != nil else { return 0 }
        for (id, v) in done {
            let blob = v.map { e in e.vector.withUnsafeBufferPointer { Data(buffer: $0) } } ?? Data()
            try? query("INSERT OR REPLACE INTO chunk_vecs(id, lang, v) SELECT ?, ?, ? WHERE EXISTS (SELECT 1 FROM chunks WHERE rowid = ?)",
                       [id, v?.lang ?? "-", blob, id]) { _ in }
            n += Int(sqlite3_changes(db))
        }
        if (try? exec("COMMIT")) == nil { try? exec("ROLLBACK"); return 0 }
        return n
    }

    /// Best `limit` chunks a paddock sees, by the same rules as `candidates`: words (bm25) first; a `vectorOnlyLangs` vector
    /// also brings chunks no word matched (cosine ≥ `vectorMin`), any other language only re-ranks the word hits.
    /// `matched`: how many of the query's words the chunk contains (callers gate on it).
    /// ponytail: brute-force cosine over the store's chunk vectors, like `candidates`.
    /// `kinds`: which sources (default: the dev's documents only, as before `UnifiedIndex`; nil: all); `only`: one source.
    func searchChunks(_ query: String, vector: (lang: String, vector: [Float])? = nil, paddock: String?, limit: Int,
                      kinds: Set<UnifiedIndex.Kind>? = [.doc], source only: String? = nil) -> [ChunkHit] {
        let match = Self.ftsWords(query), f = UnifiedIndex.filter(kinds: kinds, source: only, column: "c.source")
        guard limit > 0, match != nil || vector != nil else { return [] }
        var cand: [Int: (b: Double, cos: Double?)] = [:]
        if let match {
            try? self.query("""
                SELECT c.rowid, -bm25(chunks_fts) FROM chunks_fts JOIN chunks c ON c.rowid = chunks_fts.rowid
                WHERE chunks_fts MATCH ? AND (c.paddock IS NULL OR c.paddock = ?)\(f.sql) ORDER BY 2 DESC LIMIT 50
                """, [match, paddock] + f.args) { cand[Int(sqlite3_column_int64($0, 0))] = (sqlite3_column_double($0, 1), nil) }
            try? self.query("""
                SELECT c.rowid, -bm25(chunk_terms_fts) FROM chunk_terms_fts JOIN chunks c ON c.rowid = chunk_terms_fts.rowid
                WHERE chunk_terms_fts MATCH ? AND (c.paddock IS NULL OR c.paddock = ?)\(f.sql) ORDER BY 2 DESC LIMIT 50
                """, [match, paddock] + f.args) { row in
                let id = Int(sqlite3_column_int64(row, 0))
                cand[id] = ((cand[id]?.b ?? 0) + sqlite3_column_double(row, 1), nil)   // a hit in both counts more
            }
        }
        if let vector {
            let vectorOnly = Self.vectorOnlyLangs.contains(vector.lang)
            let q = vector.vector.map(Double.init), qn = q.reduce(0) { $0 + $1 * $1 }.squareRoot()
            var x = [Double](repeating: 0, count: q.count)
            try? self.query("""
                SELECT v.id, v.v FROM chunk_vecs v JOIN chunks c ON c.rowid = v.id
                WHERE v.lang = ? AND (c.paddock IS NULL OR c.paddock = ?)\(f.sql)
                """, [vector.lang, paddock] + f.args) { row in
                let id = Int(sqlite3_column_int64(row, 0))
                guard qn > 0, vectorOnly || cand[id] != nil, let p = sqlite3_column_blob(row, 1) else { return }
                let n = Int(sqlite3_column_bytes(row, 1)) / MemoryLayout<Float>.size
                guard n == q.count else { return }   // another model's dimension
                vDSP_vspdp(p.assumingMemoryBound(to: Float.self), 1, &x, 1, vDSP_Length(n))
                var dot = 0.0, vn = 0.0
                vDSP_dotprD(q, 1, x, 1, &dot, vDSP_Length(n))
                vDSP_svesqD(x, 1, &vn, vDSP_Length(n))
                guard vn > 0 else { return }
                let cos = dot / (qn * vn.squareRoot())
                if cand[id] != nil { cand[id]!.cos = cos } else if cos >= Self.vectorMin { cand[id] = (0, cos) }
            }
        }
        guard !cand.isEmpty else { return [] }
        let ids = Array(cand.keys), scores = Self.blend(ids.map { (cand[$0]!.b, 1, cand[$0]!.cos) }, lang: vector?.lang)
        let best = zip(ids, scores).sorted { ($0.1, $1.0) > ($1.1, $0.0) }.prefix(limit)
        let words = Self.ftsTerms(query).map { $0.lowercased() }
        var out: [ChunkHit] = []
        for (id, score) in best {
            try? self.query("SELECT source, heading, body FROM chunks WHERE rowid = ?", [id]) { row in
                var extra = ""
                try? self.query("SELECT terms FROM chunk_terms_fts WHERE rowid = ?", [id]) { extra = text($0, 0) }
                let source = text(row, 0), heading = text(row, 1), body = text(row, 2), hay = (heading + " " + body + " " + extra).lowercased()
                out.append(ChunkHit(id: id, source: source, heading: heading, body: body, score: score, cos: cand[id]!.cos,
                                    matched: words.filter { hay.contains($0) }.count))
            }
        }
        return out
    }

    // MARK: sqlite helpers

    private func key(_ id: UUID) -> String { id.uuidString.lowercased() }
    private func decode(_ json: String) -> MemoryRecord? { try? JSONDecoder().decode(MemoryRecord.self, from: Data(json.utf8)) }
    private func text(_ row: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(row, i).map { String(cString: $0) } ?? "" }
    private func fail(_ what: String) -> ProtocolError {
        ProtocolError(code: .internal, message: "memory index: \(what): \(String(cString: sqlite3_errmsg(db)))")
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw fail("exec") }
    }

    /// Prepares, binds (never interpolates values), steps every row through `row`, finalizes.
    private func query(_ sql: String, _ args: [Any?], _ row: (OpaquePointer) throws -> Void) throws {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { throw fail("prepare") }
        defer { sqlite3_finalize(st) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case nil: sqlite3_bind_null(st, n)
            case let v as String: sqlite3_bind_text(st, n, v, -1, transient)
            case let v as Bool: sqlite3_bind_int(st, n, v ? 1 : 0)
            case let v as Int: sqlite3_bind_int64(st, n, Int64(v))
            case let v as Double: sqlite3_bind_double(st, n, v)
            case let v as Data where v.isEmpty: sqlite3_bind_zeroblob(st, n, 0)   // a blob, not NULL
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(st, n, $0.baseAddress, Int32($0.count), transient) }
            default: throw ProtocolError(code: .internal, message: "memory index: unsupported bind \(type(of: a))")
            }
        }
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { return }
            guard rc == SQLITE_ROW else { throw fail("step") }
            try row(st)
        }
    }
}
