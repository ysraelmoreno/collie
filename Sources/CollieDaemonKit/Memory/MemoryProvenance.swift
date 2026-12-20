import Foundation
import CryptoKit
import os
import CollieCore

/// The provenance ledger (spec 2026-11-17 cursor memory, P1): for every memory the daemon wrote, the sha256 of the text it
/// wrote and the `origin`/`curatedBy` it wrote with it. It lives in Collie's data (`<root>/learning/provenance.json`, 0600
/// in a 0700 dir), which no terminal can write; a memory's `.md` and the store's index live in the repo, which an agent
/// can. A record is *verified* when its text, as Collie reads it, is the text the daemon wrote: a hand edit, a planted
/// file, a clone's or an edited index row is not. The file's `origin`/`curatedBy` stay as readable history; a decision
/// that trusts them reads `entry(id)` of a verified record.
/// Not tied to a store: the same id lives in a pasture and its paddock worktrees, with the text of either side until a
/// land, so an id keeps the last `versionsMax` texts the daemon wrote for it (each with its own origin/curatedBy).
/// ponytail: a reverted file matching an older version the daemon itself wrote counts as verified (bounded by the cap).
/// ponytail: one JSON file rewritten on each write (like `lifecycle.json`); a store with tens of thousands of writes a day
/// would want an append log.
final class MemoryProvenance: @unchecked Sendable {   // `state` is touched only under `lock`
    struct Entry: Codable, Sendable, Equatable {
        var sha256: String
        var origin: String
        var curatedBy: CuratedBy?
        var at: Date
        /// The text written (`MemoryFile.render`), on the newest version only: what "Confiar" shows the difference from.
        var text: String?
    }
    private struct State: Codable {
        /// When this ledger was born: a store's first read adopts the files older than this (C3), once.
        var createdAt: Date
        /// Store dirs already adopted (their first read happened).
        var adopted: Set<String> = []
        /// Set when an existing ledger couldn't be read and this one started over: from then on nothing is adopted (the
        /// owner's call on limitation 3); what the old one knew stays unverified until "Confiar" (`memory.trust`).
        var restartedAt: Date?
        /// Files taken as the daemon's by C3's one-time adoption (the app's note).
        var adoptedCount: Int?
        /// Newest first, at most `versionsMax`.
        var entries: [UUID: [Entry]] = [:]
    }

    static let versionsMax = 8
    let file: URL
    private let lock = NSLock()
    private var state: State

    /// `now`: when a missing ledger is born (tests move it).
    init(file: URL, now: Date = Date()) {
        self.file = file
        if let data = try? Data(contentsOf: file), let s = try? Self.decoder.decode(State.self, from: data) {
            state = s
        } else if FileManager.default.fileExists(atPath: file.path) {
            // unreadable or corrupt: kept aside for a look, and a ledger that never adopts (a file planted before the
            // damage would otherwise be taken as the daemon's)
            let aside = file.deletingLastPathComponent().appendingPathComponent("provenance.json.corrupt-\(Int(now.timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: file, to: aside)
            memoryLog("provenance: \(file.path) unreadable; moved to \(aside.lastPathComponent), started over without adoption (Confiar restores)")
            state = State(createdAt: now, restartedAt: now)
            lock.withLock { save() }
        } else {
            state = State(createdAt: now)
        }
    }

    /// When this ledger started over from an unreadable one (nil: never). For the app's status (task 9).
    var restartedAt: Date? { lock.withLock { state.restartedAt } }
    var adoptedCount: Int { lock.withLock { state.adoptedCount ?? 0 } }

    static func digest(_ r: MemoryRecord) -> String {
        if let hit = digests.withLock({ $0[r.id] }), hit.record == r { return hit.digest }
        let d = SHA256.hash(data: Data(MemoryFile.render(r).utf8)).map { String(format: "%02x", $0) }.joined()
        digests.withLock { $0[r.id] = (r, d) }
        return d
    }
    /// The last digest of each record, reused while the record is exactly the same (a recall checks every memory).
    /// ponytail: never trimmed; one record per id.
    private static let digests = OSAllocatedUnfairLock<[UUID: (record: MemoryRecord, digest: String)]>(initialState: [:])

    /// The daemon wrote `r` (every `MemoryStore.write`), or the user trusted it as it is ("Confiar").
    func record(_ r: MemoryRecord, now: Date = Date()) {
        let text = MemoryFile.render(r)
        let e = Entry(sha256: Self.digest(r), origin: r.origin, curatedBy: r.curatedBy, at: now, text: text)
        lock.withLock {
            var vs = (state.entries[r.id] ?? []).map { var v = $0; v.text = nil; return v }   // older versions: the hash only
            vs.removeAll { $0.sha256 == e.sha256 }
            state.entries[r.id] = Array(([e] + vs).prefix(Self.versionsMax))
            save()
        }
    }

    func forget(_ id: UUID) {
        lock.withLock { if state.entries.removeValue(forKey: id) != nil { save() } }
    }

    /// The latest text the daemon wrote for `id`.
    func entry(_ id: UUID) -> Entry? { lock.withLock { state.entries[id]?.first } }

    /// `r` (from its file or from the index) is the text the daemon last wrote for its id.
    func isVerified(_ r: MemoryRecord) -> Bool { trustedEntry(r) != nil }

    /// The daemon's own copy of `r`'s origin and curation, when `r` is verified; nil otherwise (callers treat an
    /// unverified record as the least trusted: never the user's, curated with limited trust).
    func trustedEntry(_ r: MemoryRecord) -> Entry? {
        let d = Self.digest(r)
        return lock.withLock { state.entries[r.id]?.first { $0.sha256 == d } }
    }

    func hasAdopted(_ store: String) -> Bool { lock.withLock { state.adopted.contains(store) } }

    /// A store's first read: the records whose file is older than the ledger are taken as the daemon's (C3); later
    /// files, and every file after this, are not. Returns how many were adopted.
    @discardableResult
    func adoptOnce(store: String, _ files: [(record: MemoryRecord, mtime: Date)], now: Date = Date()) -> Int {
        lock.withLock {
            guard state.adopted.insert(store).inserted else { return 0 }
            guard state.restartedAt == nil else { save(); return 0 }   // limitation 3: a restarted ledger adopts nothing
            var n = 0
            for f in files where f.mtime < state.createdAt && state.entries[f.record.id] == nil {
                state.entries[f.record.id] = [Entry(sha256: Self.digest(f.record), origin: f.record.origin, curatedBy: f.record.curatedBy, at: now,
                                                    text: MemoryFile.render(f.record))]
                n += 1
            }
            if n > 0 { state.adoptedCount = (state.adoptedCount ?? 0) + n }
            save()
            return n
        }
    }

    /// Under `lock`. Atomic, 0600 in a 0700 dir. A failed write is a log line (the next write retries).
    private func save() {
        do {
            let dir = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            chmod(dir.path, 0o700)
            let tmp = dir.appendingPathComponent(".provenance-\(UUID().uuidString).tmp")
            guard FileManager.default.createFile(atPath: tmp.path, contents: try Self.encoder.encode(state), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            if rename(tmp.path, file.path) != 0 { try? FileManager.default.removeItem(at: tmp); throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch { memoryLog("provenance: \(error)") }
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
