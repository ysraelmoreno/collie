import Foundation
import CollieProtocol

/// `ask --no-wait`: each asker's recent asks and their replies, readable only by the asker (`ask.result`).
/// Kept in `file` (DX backlog 14): a restart keeps the replies; an ask still pending then can't finish (failed).
// ponytail: the whole file rewritten on each change (≤ 20 entries per asker)
actor AskInbox {
    struct Entry: Sendable, Equatable, Codable {
        enum Status: String, Sendable, Codable { case pending, done, failed }
        var id: String, target: String
        var status: Status = .pending
        var output: String?, error: String?
        /// How it ended (hook/idle) and when: asked, prompt delivered (submitted), reply or failure.
        var source: AskResult.Source?
        var askedAt = Date(), deliveredAt: Date?, completedAt: Date?
        /// The target was in a turn when asked: the prompt waited in its queue (optional: older files lack it).
        var targetBusy: Bool?
        /// The asker read the reply with `ask result <id>` (optional: older files lack it); no `[collie] Reply from` after that.
        var readAt: Date?
        /// C1: how its check ended (`ask --check`; optional: older files lack it).
        var check: AskCheckReport?
        /// The ask had a typed envelope (`ask --objective`): its reply is framed and bounded (optional: older files lack it).
        var envelope: Bool?
    }
    static let keep = 20, inlineMax = 300, previewMax = 120
    private var byAsker: [UUID: [Entry]] = [:]   // oldest first
    private let file: URL?
    /// Told after every change (the coordinator's `changed`, so one subscription sees asks and replies).
    private let changed: ChangePulse?

    init(file: URL? = nil, changed: ChangePulse? = nil) {
        self.file = file; self.changed = changed
        guard let file, let d = try? Data(contentsOf: file) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard var all = try? dec.decode([UUID: [Entry]].self, from: d) else { return }
        for (k, list) in all {
            all[k] = list.map { e in
                guard e.status == .pending else { return e }
                var e = e; e.status = .failed; e.error = "the daemon restarted before the reply"; e.completedAt = Date(); return e
            }
        }
        byAsker = all
    }

    private func save() {
        changed?.fire()
        guard let file else { return }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard let d = try? enc.encode(byAsker) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? d.write(to: file, options: [.atomic])   // ponytail: a failed write loses only the persistence, never the reply
    }

    /// A new id (8 lowercase hex chars, unique in the inbox) for `from`'s ask to `target`.
    func open(from: UUID, target: String, targetBusy: Bool = false, envelope: Bool = false) -> String {
        var id: String
        repeat { id = String(UUID().uuidString.prefix(8)).lowercased() } while byAsker.values.contains { $0.contains { $0.id == id } }
        byAsker[from, default: []].append(Entry(id: id, target: target, targetBusy: targetBusy, envelope: envelope ? true : nil))
        if byAsker[from]!.count > Self.keep { byAsker[from]!.removeFirst() }
        save()
        return id
    }

    /// Records the reply; nil when the ask is gone (asker removed, or pushed out by newer asks).
    func delivered(id: String) {
        for (from, list) in byAsker { if let i = list.firstIndex(where: { $0.id == id && $0.completedAt == nil }) { byAsker[from]![i].deliveredAt = Date() } }
        save()
    }

    @discardableResult
    func close(id: String, _ r: Result<AskResult, ProtocolError>, check: AskCheckReport? = nil) -> Entry? {
        for (from, list) in byAsker {
            guard let i = list.firstIndex(where: { $0.id == id }) else { continue }
            byAsker[from]![i].completedAt = Date()
            byAsker[from]![i].check = check
            switch r {
            case .success(let a): byAsker[from]![i].status = .done; byAsker[from]![i].output = a.output; byAsker[from]![i].source = a.source
            case .failure(let e): byAsker[from]![i].status = .failed; byAsker[from]![i].error = e.message
            }
            save()
            return byAsker[from]![i]
        }
        return nil
    }

    /// `ask result <id>` of a finished ask: marks it read (the first time). Returns the entry as it stands, nil when gone.
    func markRead(id: String, from: UUID) -> Entry? {
        guard let i = byAsker[from]?.firstIndex(where: { $0.id == id }) else { return nil }
        if byAsker[from]![i].status != .pending, byAsker[from]![i].readAt == nil { byAsker[from]![i].readAt = Date(); save() }
        return byAsker[from]![i]
    }

    func get(id: String, from: UUID) -> Entry? { byAsker[from]?.first { $0.id == id } }
    /// Newest first.
    func recent(from: UUID) -> [Entry] { (byAsker[from] ?? []).reversed() }
    func drop(terminal: UUID) { byAsker[terminal] = nil; save() }

    /// The line typed into the asker's terminal: never a pasted block (Claude shows one as "[Pasted text]", easy to leave
    /// unsent). A short reply inline, whitespace folded; a long one as its first line and where to read it all.
    static func message(_ e: Entry) -> String {
        guard e.status == .done else {
            return "[collie] Ask \(e.id) to \(e.target) failed: \(e.error ?? "no reply")" + (e.check == nil ? "" : " — output's tail: collie ask result \(e.id)")
        }
        let out = e.output ?? ""
        let flat = out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let ask = "ask \(e.id)" + (e.targetBusy == true ? ", queued behind a turn" : "")
        if flat.count <= inlineMax { return "[collie] Reply from \(e.target) (\(ask)): \(flat)" }
        let lines = out.split(separator: "\n", omittingEmptySubsequences: true)
        let first = (lines.first ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let preview = first.count <= previewMax ? first : String(first.prefix(previewMax)) + "…"
        return "[collie] Reply from \(e.target) (\(ask), \(lines.count) lines): \(preview) — full reply: collie ask result \(e.id)"
    }

    static func json(_ e: Entry) -> JSONValue {
        var o: [String: JSONValue] = ["askId": .string(e.id), "target": .string(e.target), "status": .string(e.status.rawValue)]
        if let out = e.output { o["output"] = .string(out) }
        if let err = e.error { o["error"] = .string(err) }
        if let s = e.source { o["source"] = .string(s.rawValue) }
        o["targetBusy"] = .bool(e.targetBusy == true)
        if e.envelope == true { o["envelope"] = .bool(true) }
        if let c = e.check { o["check"] = c.json }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        o["askedAt"] = .string(f.string(from: e.askedAt))
        if let d = e.deliveredAt { o["deliveredAt"] = .string(f.string(from: d)) }
        if let d = e.completedAt { o["completedAt"] = .string(f.string(from: d)) }
        if let d = e.readAt { o["readAt"] = .string(f.string(from: d)) }
        return .object(o)
    }
}

extension AskResult.Source: Codable {}
