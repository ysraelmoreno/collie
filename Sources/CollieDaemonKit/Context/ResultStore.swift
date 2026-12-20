import Foundation
import CryptoKit
import CollieCore

/// C1: stored command results, `<root>/results/<paddock id>/<ref id>.json` (dirs 0700, files 0600). Retention 7 days or
/// 200 results per paddock, whichever comes first; a removed result leaves a 0-byte `<id>.gone` so `get` can say
/// `expired` instead of `notFound` (tombstones themselves fade after 30 days). A ref is good only inside the paddock
/// that made it: another paddock gets `notFound`, same as a ref that never existed.
///
/// R4: polled reads (`check`, `events`) live in `<paddock>/poll/` with their own quota (`maxPolled`), so polling never
/// pushes the rest out; the same text from the same source (and creator) is one result (its id is a hash of them); a
/// ref named in a state or a report (`state/*.json`, `attempts/*/*.report.json`) survives the count cap.
/// R6: a gated read (`check`, a lot's reach) records its creator, and only the creator reads it back.
///
/// File age is the file's mtime, set to the injected clock at write, so the sweep never decodes a payload.
struct ResultStore: Sendable {
    enum Got: Sendable { case found(StoredResult), notFound, expired }

    static let maxAge: TimeInterval = 7 * 86_400
    static let maxCount = 200, maxPolled = 40
    static let tombstoneAge: TimeInterval = 30 * 86_400
    static let polledSources: Set<String> = ["check", "events"]
    static let sweepEvery: TimeInterval = 3_600

    let root: URL
    let now: @Sendable () -> Date
    init(root: URL, now: @escaping @Sendable () -> Date = { Date() }) { self.root = root; self.now = now }

    private var fm: FileManager { .default }
    private var base: URL { root.appendingPathComponent("results", isDirectory: true) }
    private func dir(_ paddock: UUID) -> URL { base.appendingPathComponent(paddock.uuidString, isDirectory: true) }
    private func pollDir(_ paddock: UUID) -> URL { dir(paddock).appendingPathComponent("poll", isDirectory: true) }

    /// What the file carries beside the `StoredResult` (same JSON object, so an old file still decodes).
    private struct Meta: Codable { var creator: UUID? }
    private struct Disk: Encodable {
        var r: StoredResult; var m: Meta
        func encode(to e: Encoder) throws { try r.encode(to: e); try m.encode(to: e) }
    }

    /// `text` is agent output: sanitised (lines kept) and capped by `OutputLayers.build` before anything is written.
    /// `creator`: set for a gated read, only that terminal reads it back.
    func put(text: String, source: String, paddock: UUID, creator: UUID? = nil, tail: Bool = false,
             summaryBytes: Int = ContextBudget.bytes(.commandOutput)) throws -> StoredResult {
        let polled = Self.polledSources.contains(source)
        let d = polled ? pollDir(paddock) : dir(paddock)
        try makeDir(dir(paddock)); if polled { try makeDir(d) }
        sweep(d, max: polled ? Self.maxPolled : Self.maxCount)
        let layers = OutputLayers.build(text, summaryBytes: summaryBytes, tail: tail)
        let src = RerailText.clean(source, max: 40)
        let stamp = now()
        var ref = Self.digestRef(text: text, source: src, creator: creator)
        if case .found(let old) = read(d.appendingPathComponent("\(ref.id).json"), paddock: paddock, id: ref.id, caller: creator),
           old.full == layers.full, old.source == src {   // the same result: it lives on
            try? fm.setAttributes([.modificationDate: stamp], ofItemAtPath: d.appendingPathComponent("\(ref.id).json").path)
            return old
        }
        while taken(ref.id, paddock) { ref = ResultRef() }
        let r = StoredResult(ref: ref, paddock: paddock, source: src, createdAt: stamp,
                             bytes: text.utf8.count, summary: layers.summary, index: layers.index, full: layers.full)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let file = d.appendingPathComponent("\(ref.id).json")
        try enc.encode(Disk(r: r, m: Meta(creator: creator))).write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600, .modificationDate: stamp], ofItemAtPath: file.path)
        Debug.mark("ctx.result.put", ["source": src, "bytes": String(r.bytes), "polled": String(polled)])   // #27
        return r
    }

    /// `caller`: the terminal asking; a result with a creator answers anyone else `notFound`.
    func get(_ id: String, paddock: UUID, caller: UUID? = nil) -> Got {
        guard ResultRef(id: id).isValid else { return .notFound }   // before any path is built
        for d in [dir(paddock), pollDir(paddock)] {
            let file = d.appendingPathComponent("\(id).json")
            guard let m = mtime(file) else { continue }
            if now().timeIntervalSince(m) > Self.maxAge { retire(file, in: d, id: id); return .expired }
            return read(file, paddock: paddock, id: id, caller: caller)
        }
        return [dir(paddock), pollDir(paddock)].contains { fm.fileExists(atPath: $0.appendingPathComponent("\(id).gone").path) } ? .expired : .notFound
    }

    /// R5: at most once per `sweepEvery`, removes the folders of paddocks not in `known` (deleted) and ages the rest.
    /// A folder whose name is no UUID is no paddock's and stays.
    func sweepAll(known: Set<UUID>) {
        let mark = base.appendingPathComponent(".swept")
        if let m = mtime(mark), now().timeIntervalSince(m) < Self.sweepEvery { return }
        for n in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] {
            guard let id = UUID(uuidString: n) else { continue }
            if !known.contains(id) { try? fm.removeItem(at: dir(id)); continue }
            sweep(dir(id), max: Self.maxCount + 1); sweep(pollDir(id), max: Self.maxPolled + 1)   // +1: no put follows
        }
        guard fm.fileExists(atPath: base.path) else { return }
        if fm.createFile(atPath: mark.path, contents: Data(), attributes: [.posixPermissions: 0o600]) { try? fm.setAttributes([.modificationDate: now()], ofItemAtPath: mark.path) }
    }

    // MARK: retention

    /// `max` counts the slot the coming put takes.
    private func sweep(_ d: URL, max: Int) {
        let names = (try? fm.contentsOfDirectory(atPath: d.path)) ?? []
        let t = now()
        var live: [(id: String, at: Date)] = []
        for n in names {
            let file = d.appendingPathComponent(n)
            guard let m = mtime(file) else { continue }
            if n.hasSuffix(".gone") { if t.timeIntervalSince(m) > Self.tombstoneAge { try? fm.removeItem(at: file) }; continue }
            guard n.hasSuffix(".json") else { continue }
            let id = String(n.dropLast(5))
            if t.timeIntervalSince(m) > Self.maxAge { retire(file, in: d, id: id) } else { live.append((id, m)) }
        }
        var over = live.count - (max - 1)
        guard over > 0 else { return }
        let pinned = pinnedRefs()   // read only when something must go
        for o in live.sorted(by: { $0.at < $1.at }) where over > 0 && !pinned.contains(o.id) {
            retire(d.appendingPathComponent("\(o.id).json"), in: d, id: o.id); over -= 1
            Debug.mark("ctx.result.evict")   // #27
        }
    }

    /// Every `r-xxxxxxxx` named in a state or a report. ponytail: a regex over the raw files (each ≤ 8 KiB), no decoding.
    private func pinnedRefs() -> Set<String> {
        var files: [URL] = []
        let state = root.appendingPathComponent("state", isDirectory: true)
        files += ((try? fm.contentsOfDirectory(atPath: state.path)) ?? []).filter { $0.hasSuffix(".json") }.map { state.appendingPathComponent($0) }
        let attempts = root.appendingPathComponent("attempts", isDirectory: true)
        for w in (try? fm.contentsOfDirectory(atPath: attempts.path)) ?? [] {
            let wd = attempts.appendingPathComponent(w)
            files += ((try? fm.contentsOfDirectory(atPath: wd.path)) ?? []).filter { $0.hasSuffix(".report.json") }.map { wd.appendingPathComponent($0) }
        }
        var out = Set<String>()
        for f in files {
            guard let size = (try? fm.attributesOfItem(atPath: f.path))?[.size] as? Int, size <= 16 * 1024,
                  let s = try? String(contentsOf: f, encoding: .utf8) else { continue }
            out.formUnion(s.matches(of: #/r-[0-9a-f]{8}/#).map { String($0.output) })
        }
        return out
    }

    private func retire(_ file: URL, in d: URL, id: String) {
        try? fm.removeItem(at: file)
        let g = d.appendingPathComponent("\(id).gone")
        if fm.createFile(atPath: g.path, contents: Data(), attributes: [.posixPermissions: 0o600]) { try? fm.setAttributes([.modificationDate: now()], ofItemAtPath: g.path) }
    }

    // MARK: helpers

    private static func digestRef(text: String, source: String, creator: UUID?) -> ResultRef {
        let h = SHA256.hash(data: Data("\(source)\u{0}\(creator?.uuidString ?? "")\u{0}\(text)".utf8))
        return ResultRef(id: "r-" + h.prefix(4).map { String(format: "%02x", $0) }.joined())
    }

    private func taken(_ id: String, _ paddock: UUID) -> Bool {
        [dir(paddock), pollDir(paddock)].contains { d in
            fm.fileExists(atPath: d.appendingPathComponent("\(id).json").path) || fm.fileExists(atPath: d.appendingPathComponent("\(id).gone").path)
        }
    }

    private func read(_ file: URL, paddock: UUID, id: String, caller: UUID?) -> Got {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file), let r = try? dec.decode(StoredResult.self, from: data), r.paddock == paddock, r.ref.id == id,
              let m = try? dec.decode(Meta.self, from: data), m.creator == nil || m.creator == caller else { return .notFound }
        return .found(r)
    }

    private func mtime(_ u: URL) -> Date? { (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }

    private func makeDir(_ d: URL) throws {
        for u in [base, d] {
            try fm.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: u.path)
        }
    }
}
