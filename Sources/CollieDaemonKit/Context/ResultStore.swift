import Foundation
import CollieCore

/// C1: stored command results, `<root>/results/<paddock id>/<ref id>.json` (dirs 0700, files 0600). Retention 7 days or
/// 200 results per paddock, whichever comes first; a removed result leaves a 0-byte `<id>.gone` so `get` can say
/// `expired` instead of `notFound` (tombstones themselves fade after 30 days). A ref is good only inside the paddock
/// that made it: another paddock gets `notFound`, same as a ref that never existed.
///
/// File age is the file's mtime, set to the injected clock at write, so the sweep never decodes a payload.
struct ResultStore: Sendable {
    enum Got: Sendable { case found(StoredResult), notFound, expired }

    static let maxAge: TimeInterval = 7 * 86_400
    static let maxCount = 200
    static let tombstoneAge: TimeInterval = 30 * 86_400

    let root: URL
    let now: @Sendable () -> Date
    init(root: URL, now: @escaping @Sendable () -> Date = { Date() }) { self.root = root; self.now = now }

    private var fm: FileManager { .default }
    private func dir(_ paddock: UUID) -> URL { root.appendingPathComponent("results/\(paddock.uuidString)", isDirectory: true) }

    /// `text` is agent output: sanitised (lines kept) and capped by `OutputLayers.build` before anything is written.
    func put(text: String, source: String, paddock: UUID, summaryBytes: Int = ContextBudget.bytes(.commandOutput)) throws -> StoredResult {
        let d = dir(paddock)
        try makeDir(d)
        sweep(d)
        var ref = ResultRef()
        while fm.fileExists(atPath: d.appendingPathComponent("\(ref.id).json").path) || fm.fileExists(atPath: d.appendingPathComponent("\(ref.id).gone").path) { ref = ResultRef() }
        let layers = OutputLayers.build(text, summaryBytes: summaryBytes)
        let stamp = now()
        let r = StoredResult(ref: ref, paddock: paddock, source: RerailText.clean(source, max: 40), createdAt: stamp,
                             bytes: text.utf8.count, summary: layers.summary, index: layers.index, full: layers.full)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let file = d.appendingPathComponent("\(ref.id).json")
        try enc.encode(r).write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600, .modificationDate: stamp], ofItemAtPath: file.path)
        return r
    }

    func get(_ id: String, paddock: UUID) -> Got {
        guard ResultRef(id: id).isValid else { return .notFound }   // before any path is built
        let d = dir(paddock)
        let file = d.appendingPathComponent("\(id).json")
        if let m = mtime(file) {
            if now().timeIntervalSince(m) > Self.maxAge { retire(file, in: d, id: id); return .expired }
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            guard let data = try? Data(contentsOf: file), let r = try? dec.decode(StoredResult.self, from: data), r.paddock == paddock, r.ref.id == id else { return .notFound }
            return .found(r)
        }
        return fm.fileExists(atPath: d.appendingPathComponent("\(id).gone").path) ? .expired : .notFound
    }

    // MARK: retention

    private func sweep(_ d: URL) {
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
        // one slot is about to be taken by the put
        let over = live.count - (Self.maxCount - 1)
        if over > 0 { for o in live.sorted(by: { $0.at < $1.at }).prefix(over) { retire(d.appendingPathComponent("\(o.id).json"), in: d, id: o.id) } }
    }

    private func retire(_ file: URL, in d: URL, id: String) {
        try? fm.removeItem(at: file)
        let g = d.appendingPathComponent("\(id).gone")
        if fm.createFile(atPath: g.path, contents: Data(), attributes: [.posixPermissions: 0o600]) { try? fm.setAttributes([.modificationDate: now()], ofItemAtPath: g.path) }
    }

    private func mtime(_ u: URL) -> Date? { (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }

    private func makeDir(_ d: URL) throws {
        for u in [root.appendingPathComponent("results", isDirectory: true), d] {
            try fm.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: u.path)
        }
    }
}
