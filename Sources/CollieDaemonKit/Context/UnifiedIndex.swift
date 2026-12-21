import Foundation
import CollieCore

/// Module 3, tasks 7-8: the chunk table of `memory doc-ingest` with three more sources, tagged by the source's prefix:
/// `spec:<path>` (the repo's `docs/**/specs|plans/*.md`), `attempt:<work>/<task>/<n>` (a failed attempt's reason) and
/// `memory:<id>` (title + subject of an active memory, never its body). Lexical search only (no vectors). Everything
/// indexed is agent or repo text: data, so it is sanitised on the way in and again on the way out. Nothing here runs
/// unless the engine is on (`ContextEngine`, the caller decides); the dev's documents keep their own search, unchanged.
enum UnifiedIndex {
    enum Kind: String, CaseIterable, Sendable {
        case doc, spec, attempt, memory
        /// nil: `doc` has no tag (any source that is not one of the others).
        var prefix: String? { self == .doc ? nil : rawValue + ":" }
    }

    // ponytail: per-source ceilings; raise with a measurement, not a guess
    static let maxSpecFiles = 200, maxSpecBytes = 1 << 20, maxSpecChunks = 40
    static let maxAttempts = 300, maxMemories = 1000
    static let summaryChars = 240

    static func kind(of source: String) -> Kind {
        Kind.allCases.first { $0.prefix.map(source.hasPrefix) ?? false } ?? .doc
    }

    /// SQL for "only these kinds / this source" over `column`, to append after an existing `WHERE ... ` (leading space,
    /// values bound, never interpolated). nil kinds and nil source: nothing.
    static func filter(kinds: Set<Kind>?, source: String?, column: String) -> (sql: String, args: [Any?]) {
        var sql = "", args: [Any?] = []
        func tag(_ p: String) -> String { args.append(p); return "substr(\(column), 1, \(p.count)) = ?" }
        if let kinds, kinds.count < Kind.allCases.count, !kinds.isEmpty {
            var parts: [String] = []
            for k in Kind.allCases where kinds.contains(k) {
                if let p = k.prefix { parts.append(tag(p)) }
                else { parts.append("NOT (" + Kind.allCases.compactMap(\.prefix).map(tag).joined(separator: " OR ") + ")") }
            }
            sql += " AND (" + parts.joined(separator: " OR ") + ")"
        } else if let kinds, kinds.isEmpty { sql += " AND 0" }
        if let source { sql += " AND \(column) = ?"; args.append(source) }
        return (sql, args)
    }

    // MARK: inputs

    struct SpecFile: Sendable, Equatable {
        var path: String   // relative to the repo root
        var url: URL
        var stamp: String  // mtime (ms) and size: changed means reindex
    }

    /// `docs/**/specs/*.md` and `docs/**/plans/*.md` under `root`: regular files only (no symlink), ≤ `maxSpecBytes`, at
    /// most `maxSpecFiles`, sorted by path. Nothing outside `docs/`, links resolved: a `docs` (or a folder under it) that
    /// links elsewhere indexes nothing there (D8).
    static func specFiles(root: URL) -> [SpecFile] {
        let docs = root.appendingPathComponent("docs", isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: docs, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        let base = root.resolvingSymlinksInPath().path + "/"
        var out: [SpecFile] = []
        for case let url as URL in walk where url.pathExtension.lowercased() == "md" && ["specs", "plans"].contains(url.deletingLastPathComponent().lastPathComponent) {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, v.isSymbolicLink != true,
                  let size = v.fileSize, size <= maxSpecBytes else { continue }
            let full = url.resolvingSymlinksInPath().path
            guard full.hasPrefix(base + "docs/") else { continue }
            let ms = Int((v.contentModificationDate ?? .distantPast).timeIntervalSince1970 * 1000)
            out.append(SpecFile(path: String(full.dropFirst(base.count)), url: url, stamp: "\(ms)-\(size)"))
        }
        return Array(out.sorted { $0.path < $1.path }.prefix(maxSpecFiles))
    }

    /// The records of `<root>/attempts/*.jsonl`, newest file first, through the dream's capped reader (D9: a huge log is read
    /// from its newest end, never whole; links are not followed). ponytail: read on each sync; a per-file stamp if it shows.
    static func attempts(root: URL, maxBytes: Int = DreamLimits.readMaxBytes) -> [AttemptRecord] {
        DreamGather.readAttempts(dir: root.appendingPathComponent("attempts", isDirectory: true), maxBytes: maxBytes)
    }

    // MARK: sync

    struct SyncResult: Equatable, Sendable { var indexed = 0, removed = 0 }

    private struct Wanted { var stamp: String; var paddock: String?; var chunks: () -> [(heading: String, body: String)] }

    /// Brings the chunks of the requested extra `kinds` (`doc` is not one: that is `memory doc-add`'s) to what the inputs say:
    /// a source whose stamp is unchanged is left alone, a changed or new one is replaced, one no longer wanted is dropped.
    /// `storeKey`/`lot`: the store this index belongs to (an attempt of another repo, or a lot's memory of another lot, never enters).
    @discardableResult
    static func sync(_ ix: MemoryIndex, kinds: Set<Kind>, specs: [SpecFile] = [], attempts: [AttemptRecord] = [],
                     memories: [MemoryRecord] = [], storeKey: String, lot: UUID? = nil) throws -> SyncResult {
        var result = SyncResult()
        for kind in Kind.allCases where kinds.contains(kind) {
            guard let prefix = kind.prefix else { continue }
            let wanted: [String: Wanted]
            switch kind {
            case .spec: wanted = specsWanted(specs)
            case .attempt: wanted = attemptsWanted(attempts, storeKey: storeKey)
            case .memory: wanted = memoriesWanted(memories, lot: lot)
            case .doc: continue
            }
            let have = ix.chunkStamps(prefix: prefix)
            for (source, w) in wanted.sorted(by: { $0.key < $1.key }) where have[source] != w.stamp {
                try ix.replaceChunks(source: source, paddock: w.paddock, w.chunks())
                ix.setChunkStamp(source: source, w.stamp)
                result.indexed += 1
            }
            for source in have.keys.sorted() where wanted[source] == nil { try ix.dropChunks(source: source); result.removed += 1 }
        }
        return result
    }

    private static func specsWanted(_ specs: [SpecFile]) -> [String: Wanted] {
        Dictionary(specs.map { f in
            ("spec:" + f.path, Wanted(stamp: f.stamp, paddock: nil, chunks: {
                guard let text = try? String(contentsOf: f.url, encoding: .utf8) else { return [] }
                return Array(DocIngest.chunk(OutputLayers.sanitize(LotBoards.scrub(text))).prefix(maxSpecChunks))
            }))
        }, uniquingKeysWith: { a, _ in a })
    }

    /// Failed attempts of this store with a reason, the newest `maxAttempts`. The task id is cleaned (it goes into the source).
    private static func attemptsWanted(_ all: [AttemptRecord], storeKey: String) -> [String: Wanted] {
        let mine = all.filter { $0.store == storeKey && $0.outcome == AttemptRecord.Outcome.failed.rawValue && $0.failure?.isEmpty == false }
            .sorted { $0.endedAt > $1.endedAt }.prefix(maxAttempts)
        return Dictionary(mine.map { r in
            let task = RerailText.clean(r.task, max: 60).replacingOccurrences(of: "/", with: "_")
            return ("attempt:\(r.work.uuidString.lowercased())/\(task)/\(r.attempt)",
                    Wanted(stamp: "1", paddock: nil, chunks: { [("\(task) · \(tr("tentativa", "attempt")) \(r.attempt)", RerailText.clean(r.failure ?? "", max: AttemptRecord.failureMax))] }))
        }, uniquingKeysWith: { a, _ in a })
    }

    /// `hits` without the memory hits whose record the provenance ledger does not vouch for (an agent's view).
    static func vouched(_ hits: [Hit], records: [MemoryRecord], by prov: MemoryProvenance) -> [Hit] {
        let ok = Set(records.filter { prov.isVerified($0) }.map { "memory:" + $0.id.uuidString.lowercased() })
        return hits.filter { $0.kind != .memory || ok.contains($0.source) }
    }

    /// Active memories this store may show: title + subject only. A paddock memory carries its paddock (the search filters
    /// by it); a lot memory only enters its own lot's index; an unknown scope never.
    private static func memoriesWanted(_ all: [MemoryRecord], lot: UUID?) -> [String: Wanted] {
        let mine = all.filter { r in
            guard r.status == .active, r.unknownScope == nil else { return false }
            switch r.scope {
            case .paddock: return r.paddock != nil
            case .lot: return lot != nil && r.lotId == lot
            case .project, .global: return true
            }
        }.sorted { $0.updatedAt > $1.updatedAt }.prefix(maxMemories)
        return Dictionary(mine.map { r in
            let stamp = "\(Int(r.updatedAt.timeIntervalSince1970 * 1000))|\(r.paddock ?? "")"
            return ("memory:" + r.id.uuidString.lowercased(),
                    Wanted(stamp: stamp, paddock: r.scope == .paddock ? r.paddock : nil, chunks: {
                        [(RerailText.clean(r.title, max: MemoryRef.titleMax), "\(r.kind.rawValue) · " + RerailText.clean(r.subject, max: 160))]
                    }))
        }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: search

    struct Hit: Equatable, Sendable {
        var source: String; var kind: Kind; var heading: String
        /// The summary layer: the first `summaryChars` characters (all of it with `full`).
        var text: String
        /// `source#heading`: what to ask for to read the whole chunk (`doc-search --source X --full`).
        var ref: String
        var score: Double; var matched: Int
    }

    /// Best `limit` chunks of `kinds` (nil: all four) a paddock sees, lexical only. The text is data: sanitised again.
    static func search(_ ix: MemoryIndex, query: String, kinds: Set<Kind>?, source: String? = nil, paddock: String?, limit: Int,
                       full: Bool = false) -> [Hit] {
        ix.searchChunks(query, paddock: paddock, limit: limit, kinds: kinds, source: source).map { h in
            let body = OutputLayers.sanitize(h.body), heading = RerailText.clean(h.heading, max: 160)
            let text = full || body.count <= summaryChars ? body : String(body.prefix(summaryChars)) + "…"
            return Hit(source: h.source, kind: kind(of: h.source), heading: heading, text: text, ref: "\(h.source)#\(heading)",
                       score: h.score, matched: h.matched)
        }
    }
}
