import Foundation
import SQLite3
import CollieCore
import CollieProtocol

struct GraphEdge: Hashable, Sendable { var src: String; var type: String; var dst: String }

/// The memory graph of one store, in a SQLite file beside that store's index (so a lot's text stays in its private folder).
/// Derived from the memory files: deletable, rebuilt by `replace`. Not Sendable: used only on the store's queue.
final class MemoryGraph {
    static let fileName = "memory-graph.sqlite"
    /// The edge types `replace` rebuilds from the files (the text, `supersedes` and the declared links); `helped` and
    /// `hurt` are written by others and kept.
    private static let derived = "('about-file', 'cites', 'supersedes', 'contradicts', 'relacionada')"
    private let db: OpaquePointer

    /// Creates the file 0600; refuses a symlink.
    init(file: URL, privateDir: Bool = false) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: privateDir ? [.posixPermissions: 0o700] : nil)
        let fd = open(file.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ProtocolError(code: .unavailable, message: "memory graph: cannot open \(file.path): errno \(errno)") }
        fchmod(fd, 0o600)
        close(fd)
        var h: OpaquePointer?
        guard sqlite3_open_v2(file.path, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let h else {
            sqlite3_close(h)
            throw ProtocolError(code: .internal, message: "memory graph: cannot open \(file.path)")
        }
        db = h
        sqlite3_busy_timeout(db, 2000)
        // `repo`: the repo root an about-file edge or file node was resolved in ("" for the rest): the global and lot
        // graphs are shared by every repo.
        try exec("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS nodes(kind TEXT NOT NULL, id TEXT NOT NULL, repo TEXT NOT NULL DEFAULT '', PRIMARY KEY(kind, id, repo));
            CREATE TABLE IF NOT EXISTS edges(src TEXT NOT NULL, type TEXT NOT NULL, dst TEXT NOT NULL, repo TEXT NOT NULL DEFAULT '',
              PRIMARY KEY(src, type, dst, repo));
            CREATE INDEX IF NOT EXISTS edges_dst ON edges(dst, type);
            CREATE TABLE IF NOT EXISTS seen(id TEXT NOT NULL, repo TEXT NOT NULL, path TEXT NOT NULL,
              anchor TEXT NOT NULL DEFAULT '', hash TEXT NOT NULL DEFAULT '', PRIMARY KEY(id, repo, path));
            CREATE TABLE IF NOT EXISTS touched(src TEXT NOT NULL, dst TEXT NOT NULL, repo TEXT NOT NULL, PRIMARY KEY(src, dst, repo));
            CREATE TABLE IF NOT EXISTS states(id TEXT NOT NULL, repo TEXT NOT NULL, state TEXT NOT NULL, proposal TEXT NOT NULL,
              prev TEXT NOT NULL, reason TEXT NOT NULL, PRIMARY KEY(id, repo));
            CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5(id UNINDEXED, title, subject, body, aliases, tokenize='unicode61 remove_diacritics 2');
            """)
        // `quando` (§4.3): a property of the memory node, not a node; a graph from before it gets the column
        if try !rows("PRAGMA table_info(nodes)").contains(where: { $0[1] == "quando" }) {
            try exec("ALTER TABLE nodes ADD COLUMN quando TEXT NOT NULL DEFAULT ''")
        }
    }

    deinit { sqlite3_close_v2(db) }

    /// Rebuilds what the files say, in one transaction. `edges`: those of `records`, resolved in `repo`.
    func replace(records: [MemoryRecord], edges: Set<GraphEdge>, repo: String) throws {
        let ids = Set(records.map { $0.id.uuidString.lowercased() })
        try exec("BEGIN IMMEDIATE")
        do {
            for gone in try rows("SELECT id FROM nodes WHERE kind = 'memory'").map({ $0[0] }) where !ids.contains(gone) {
                try exec("DELETE FROM edges WHERE src = ? OR dst = ?", [gone, gone])
                try exec("DELETE FROM seen WHERE id = ?", [gone])
                try exec("DELETE FROM touched WHERE src = ?", [gone])
                try exec("DELETE FROM states WHERE id = ?", [gone])
            }
            try exec("DELETE FROM edges WHERE type IN \(Self.derived) AND repo IN ('', ?)", [repo])
            try exec("DELETE FROM nodes WHERE kind = 'memory' OR (kind = 'file' AND repo = ?)", [repo])
            try exec("DELETE FROM fts")
            for r in records {
                let id = r.id.uuidString.lowercased()
                try exec("INSERT OR IGNORE INTO nodes(kind, id, quando) VALUES ('memory', ?, ?)", [id, r.quando ?? ""])
                try exec("INSERT INTO fts(id, title, subject, body, aliases) VALUES (?, ?, ?, ?, ?)",
                         [id, r.title, r.subject, r.body, r.aliases.joined(separator: " ")])
            }
            for e in edges {
                // what resolves outside this store (a file, a memory of another store) depends on the repo: another repo's sync keeps it
                let scope = ids.contains(e.dst) ? "" : repo
                try exec("INSERT OR IGNORE INTO edges(src, type, dst, repo) VALUES (?, ?, ?, ?)", [e.src, e.type, e.dst, scope])
                if e.type == "about-file" {
                    try exec("INSERT OR IGNORE INTO nodes(kind, id, repo) VALUES ('file', ?, ?)", [e.dst, repo])
                    try see(e.src, e.dst, repo: repo)
                }
            }
            try exec("COMMIT")
        } catch { try? exec("ROLLBACK"); throw error }
    }

    /// The edges out of memory `id`, as seen from `repo`.
    func links(_ id: String, repo: String) throws -> [(type: String, to: String)] {
        try rows("""
            SELECT type, dst FROM edges WHERE src = ? AND repo IN ('', ?)
            UNION SELECT 'about-file', dst FROM touched WHERE src = ? AND repo = ? ORDER BY 1, 2
            """, [id, repo, id, repo]).map { ($0[0], $0[1]) }
    }

    /// The `about-file` edges of a memory saved in a session: the files edited there (§6). `replace` keeps them.
    func touch(_ id: String, _ paths: [String], repo: String) throws {
        for p in paths { try exec("INSERT OR IGNORE INTO touched(src, dst, repo) VALUES (?, ?, ?)", [id, p, repo]) }
    }

    /// `memoryEdges`: the edges between memories (every type but `about-file`), the ones recall can hop along.
    func counts(repo: String) throws -> (memories: Int, edges: Int, memoryEdges: Int) {
        let r = try rows("""
            SELECT (SELECT COUNT(*) FROM nodes WHERE kind = 'memory'), (SELECT COUNT(*) FROM (
              SELECT src, type, dst FROM edges WHERE repo IN ('', ?) UNION SELECT src, 'about-file', dst FROM touched WHERE repo = ?)),
              (SELECT COUNT(*) FROM edges WHERE type <> 'about-file' AND repo IN ('', ?))
            """, [repo, repo, repo])[0]
        return (Int(r[0]) ?? 0, Int(r[1]) ?? 0, Int(r[2]) ?? 0)
    }

    /// The memories with an `about-file` edge to one of `paths`, resolved in `repo`.
    func aboutFile(_ paths: [String], repo: String) throws -> [String] {
        guard !paths.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: paths.count).joined(separator: ",")
        return try rows("""
            SELECT src FROM edges WHERE type = 'about-file' AND repo = ? AND dst IN (\(marks))
            UNION SELECT src FROM touched WHERE repo = ? AND dst IN (\(marks)) ORDER BY 1
            """, [repo] + paths + [repo] + paths).map { $0[0] }
    }

    /// One hop: the memories joined to one of `ids` by an edge between memories (either direction), as seen from `repo`.
    func neighbors(_ ids: [String], repo: String) throws -> [String] {
        guard !ids.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let found = try rows("""
            SELECT src, dst FROM edges WHERE type <> 'about-file' AND repo IN ('', ?) AND (src IN (\(marks)) OR dst IN (\(marks)))
            ORDER BY src, dst
            """, [repo] + ids + ids)
        var out: [String] = []
        for row in found { for x in row where !ids.contains(x) && !out.contains(x) { out.append(x) } }
        return out
    }

    /// A file a memory was linked to. Outlives `replace`: the edge goes with the file, and that is what the lifecycle reads.
    struct Seen: Sendable { var path: String; var anchor = ""; var hash = "" }

    func see(_ id: String, _ path: String, repo: String) throws {
        try exec("INSERT OR IGNORE INTO seen(id, repo, path) VALUES (?, ?, ?)", [id, repo, path])
    }

    func seen(repo: String) throws -> [String: [Seen]] {
        var out: [String: [Seen]] = [:]
        for r in try rows("SELECT id, path, anchor, hash FROM seen WHERE repo = ? ORDER BY id, path", [repo]) {
            out[r[0], default: []].append(Seen(path: r[1], anchor: r[2], hash: r[3]))
        }
        return out
    }

    /// The commit and text the file was last known to match.
    func anchor(_ id: String, _ s: Seen, repo: String) throws {
        try exec("UPDATE seen SET anchor = ?, hash = ? WHERE id = ? AND repo = ? AND path = ?", [s.anchor, s.hash, id, repo, s.path])
    }

    /// The state of `id` as seen from `repo` (its own row wins over the repo-less one); no row: nil.
    func state(_ id: String, repo: String) throws -> EngineVerdict? {
        try rows("SELECT state, proposal, reason FROM states WHERE id = ? AND repo IN ('', ?) ORDER BY repo DESC LIMIT 1", [id, repo])
            .first.map { EngineVerdict(state: MemoryEngineState(rawValue: $0[0]) ?? .new, proposal: $0[1] == "1", reason: $0[2]) }
    }

    /// Stores `v` when it differs from what stands, keeping the previous state and the reason (so it can be undone).
    func setState(_ id: String, _ v: EngineVerdict, repo: String) throws -> Bool {
        let old = try state(id, repo: repo) ?? EngineVerdict()
        guard old.state != v.state || old.proposal != v.proposal else { return false }
        try exec("INSERT OR REPLACE INTO states(id, repo, state, proposal, prev, reason) VALUES (?, ?, ?, ?, ?, ?)",
                 [id, repo, v.state.rawValue, v.proposal ? "1" : "0", old.state.rawValue, v.reason])
        return true
    }

    func retired(repo: String) throws -> Set<String> {
        Set(try rows("SELECT id FROM states WHERE state = 'retired' AND repo IN ('', ?)", [repo]).map { $0[0] })
    }

    func exec(_ sql: String, _ args: [String] = []) throws {
        if args.isEmpty {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw fail() }
        } else {
            _ = try rows(sql, args)
        }
    }

    /// One statement; NULL columns read as "".
    func rows(_ sql: String, _ args: [String] = []) throws -> [[String]] {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { throw fail() }
        defer { sqlite3_finalize(st) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() { sqlite3_bind_text(st, Int32(i + 1), a, -1, transient) }
        var out: [[String]] = []
        while true {
            switch sqlite3_step(st) {
            case SQLITE_ROW: out.append((0..<sqlite3_column_count(st)).map { c in sqlite3_column_text(st, c).map { String(cString: $0) } ?? "" })
            case SQLITE_DONE: return out
            default: throw fail()
            }
        }
    }

    private func fail() -> ProtocolError { ProtocolError(code: .internal, message: "memory graph: \(String(cString: sqlite3_errmsg(db)))") }
}
