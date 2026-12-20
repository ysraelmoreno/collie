import Foundation

/// One line of the memory event log: what was injected, searched, learned, maintained and spent. Never memory or
/// transcript text — ids, kinds, counts and tokens only. Fields a type doesn't use are left out of the line.
/// `project` is the repo root path, `lot` the lot id: what `memory.stats` filters (and scopes an agent) by.
struct MemoryEvent: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case injected, searched, noHit, created, merged, superseded, retracted, archived, undone, asked, curatorRun, correction
        case sessionUsage, workClosed
        /// Lifecycle: a flag, a promotion to longTerm, a longTerm contested, a verify result, a provisional archived for no use.
        case flagged, promoted, demoted, verified, archivedUnused
        /// An ask written to a terminal, and its end (reply, idle, timeout, failure): `ask` is its id (spec 2026-11-17
        /// cursor memory §6: did the Cursor pull its memory between the two?).
        case askDelivered, askDone
        /// M2.0: a written prompt was not submitted and its Enter was sent again, once (`AskCoordinator.confirmSubmit`):
        /// `terminal` and `ask`, as `askDelivered`.
        case submitRetried
        /// The next prompt resolved the last prompt injection's pending ids (Leva 1 precision): `ids` counted as a useful
        /// use (`addUse` took them), `hits` how many were pending, `reason` `correction` when the prompt dropped them all.
        case used
        /// `memory enforce`: `ids` is the memory, `mode` set|clear, `reason` the check's path (set only). Mode `gone` (source
        /// `lifecycle`): the pass cleared it because the check's path is no longer in HEAD; `reason` is that path.
        case enforced
        /// M10.1: a Shepherd's Stop measured its context (`ContextAdvice.lastContext`): `tokens`, `session`, `terminal`.
        case pastorContext
        /// S6: the count advice of a Cursor/Codex Shepherd (`rotationAdvice`): `reason` (`RotationReason`), `messages` turns,
        /// `hits` tool calls, `bytes` PTY output (Codex), `ok` executed (always false: advice only).
        case contextRotation
        /// mb1: a loop summoned `terminal` for a task's attempt (`noteLoopTerminal`): `memory stats` counts its active
        /// searches (`searched`, a `pull`) as the task's.
        case loopTask
        /// `memory.engine` in `shadow`: `ids` are what it would have delivered, `where` the moment (start|edit|failure),
        /// `bytes` what those lines would take and `ms` the recall's duration (lines from before have neither: `memory engine report`).
        case engine
        /// The session sweep (spec 2026-12-20 active recall §4.1) proposed `ids` (`hits` of them, `kinds`): no text.
        case sweep
    }
    var at = Date.distantPast   // stamped by the log
    var type: Kind
    var terminal: UUID? = nil, session: String? = nil, work: UUID? = nil, lot: UUID? = nil, project: String? = nil
    /// The terminal's agent (claude|cursor|codex|other), stamped by the log once told (`noteAgent`). `askDelivered|askDone`: the ask.
    var agent: String? = nil, ask: UUID? = nil
    var ids: [UUID]? = nil, kinds: [String]? = nil, scopes: [String]? = nil
    /// `injected`: the text's UTF-8 bytes and its estimate (`bytes / 4` rounded up); start|prompt|rule|compact|checklist|retraction.
    var bytes: Int? = nil, tokens: Int? = nil, `where`: String? = nil
    /// `injected` at `prompt` with a session: how many of `ids` can earn a useful use (`LifecycleRules.eligible`). Absent in
    /// lines from before Leva 1: such an injection counts as injected, never as a precision candidate.
    var eligible: Int? = nil
    /// `searched`: results returned (and their ids, in `ids`).
    var hits: Int? = nil
    /// Lifecycle events: correction|conversation|proposal|review|consolidation|agent|user.
    var source: String? = nil
    /// `curatorRun`: job kind, outcome, the failure's reason, usage from `claude -p`, how long the call took.
    var job: String? = nil, ok: Bool? = nil, reason: String? = nil
    var inputTokens: Int? = nil, outputTokens: Int? = nil, cacheRead: Int? = nil, cacheCreation: Int? = nil
    var costUSD: Double? = nil, durationMs: Int? = nil
    /// `curatorRun`: which curator answered (`CuratorProvider`); its model is `model`.
    var provider: String? = nil
    /// `curatorRun`: a "Testar com uma chamada" call (ma4 2d), out of the stats' runs and failures (its cost still counts).
    var test: Bool? = nil
    /// `sessionUsage`: the model and how many assistant messages the totals cover.
    var model: String? = nil, messages: Int? = nil
    /// `correction`: active|proposed and the subject key repeats are matched on. `workClosed`: merged.
    var mode: String? = nil, subject: String? = nil, merged: Bool? = nil
    /// `flagged`: useful|wrong|outdated. `verified`: valid|invalid|deferred (a job that can't run now: no model and no failed claim check).
    var verdict: String? = nil
    /// `used` (item 2 phase 1): the ids of `ids` that also had evidence, and parallel to it the kind (cite|get|flag).
    var evidenced: [UUID]? = nil, evidence: [String]? = nil
    /// `injected` (M10.4): near-duplicates of `ids` the block left out (`InjectionDedup`): seen by the session, not injected.
    var collapsed: [UUID]? = nil
    /// Delivery stamp (spec 2026-12-20 active recall §4.5), on `injected` and `noHit` (and `searched`, a `query`): who
    /// delivered (`old` | `new`), the moment (start|edit|failure|query|prompt|compact) and how long the delivery took.
    /// Absent in lines from before the stamp: such a line is the old engine's.
    var engine: String? = nil, moment: String? = nil, ms: Double? = nil

    /// The stamp's moment of an injection `where`: a rule is pushed at an edit, a pull is a query, a retraction rides a prompt.
    static func moment(forPlace place: String) -> String {
        switch place {
        case "checklist", "focus", "start": "start"
        case "rule": "edit"
        case "pull": "query"
        case "retraction": "prompt"
        default: place   // compact|prompt|edit|failure|query
        }
    }

    static func estimate(bytes: Int) -> Int { (bytes + 3) / 4 }

    /// A store key (`RepoMemory.key`) as the event's lot or project.
    mutating func place(store key: String) {
        if key.hasPrefix("lot:") { lot = UUID(uuidString: String(key.dropFirst(4))) } else if key.hasPrefix("/") { project = key }
    }
}

/// `<root>/metrics/memory-YYYY-MM-DD.jsonl` (local day, 0600 in a 0700 dir), one event per line, the last `keepDays` days
/// kept. `emit` only enqueues: the append runs on the log's own serial queue, never in the caller (a hook) — the caller
/// pays one `async` dispatch. A failed write is a log line; the event is lost (metrics never fail a command).
final class MemoryEventLog: @unchecked Sendable {   // `lastDay` is touched only on `queue`
    static let keepDays = 90
    /// The lifecycle source of digest rows written by the current task (a curator job, the consolidation); nil: the user's.
    @TaskLocal static var source: String?

    let dir: URL
    private let now: @Sendable () -> Date
    private let queue: DispatchQueue
    private var lastDay: String?

    /// `queue`: tests pass one they suspend (the append must not run in `emit`).
    init(dir: URL, now: @escaping @Sendable () -> Date = Date.init,
         queue: DispatchQueue = DispatchQueue(label: "collie.memory.events", qos: .utility)) {
        self.dir = dir; self.now = now; self.queue = queue
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .sortedKeys; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    static func day(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    func emit(_ e: MemoryEvent) {
        var e = e
        e.at = now()
        queue.async {
            if e.agent == nil, let t = e.terminal { e.agent = self.agents[t] }
            self.append(e)
        }
    }

    /// Each terminal's agent, told by the router when it serves the terminal (`queue` only). ponytail: in memory; a
    /// restarted daemon learns it again at the terminal's next memory command (its hooks call one at once).
    private var agents: [UUID: String] = [:]
    func noteAgent(_ terminal: UUID, _ agent: String) { queue.async { self.agents[terminal] = agent } }

    /// Waits for every event emitted so far to be on disk (tests, and `read`).
    func flush() { queue.sync {} }

    /// Events at or after `since`, oldest first (a damaged line is skipped).
    /// P5: a day file is decoded again only when its size or mtime changed (past days never do: `memory stats` over 30
    /// days decodes today's file, not the month). ponytail: the cache holds the files of the last read, in memory; a
    /// window wider than the last one decodes the extra days once.
    func read(since: Date) -> [MemoryEvent] {
        queue.sync {
            let first = "memory-\(Self.day(since)).jsonl"
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0.hasPrefix("memory-") && $0.hasSuffix(".jsonl") && $0 >= first }.sorted()
            var kept: [String: Decoded] = [:]
            let out = names.flatMap { n -> [MemoryEvent] in
                let url = dir.appendingPathComponent(n)
                let a = try? FileManager.default.attributesOfItem(atPath: url.path)
                let size = a?[.size] as? Int ?? -1, mtime = a?[.modificationDate] as? Date ?? .distantPast
                if let c = decoded[n], c.size == size, c.mtime == mtime { kept[n] = c; return c.events }
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
                decodes += 1
                let es = text.split(separator: "\n").compactMap { try? Self.decoder.decode(MemoryEvent.self, from: Data($0.utf8)) }
                kept[n] = Decoded(size: size, mtime: mtime, events: es)
                return es
            }.filter { $0.at >= since }
            decoded = kept
            return out
        }
    }

    private struct Decoded { var size: Int; var mtime: Date; var events: [MemoryEvent] }
    private var decoded: [String: Decoded] = [:]   // queue only
    /// Day files decoded since this log was made (tests: a second read of unchanged days decodes none).
    private(set) var decodes = 0

    /// Queue only.
    private func append(_ e: MemoryEvent) {
        let day = Self.day(e.at)
        do {
            if lastDay != day {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                chmod(dir.path, 0o700)
                prune(before: e.at)
                lastDay = day
            }
            var line = try Self.encoder.encode(e)
            line.append(10)
            let fd = open(dir.appendingPathComponent("memory-\(day).jsonl").path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            // ponytail: one write(2) per line with O_APPEND; lines stay whole (one writer: this queue)
            guard line.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == line.count else { throw POSIXError(.EIO) }
        } catch {
            memoryLog("events: \(error)")
        }
    }

    /// Queue only: files of days older than `keepDays` before `now` go.
    private func prune(before now: Date) {
        let oldest = "memory-\(Self.day(now.addingTimeInterval(-Double(Self.keepDays) * 86_400))).jsonl"
        for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where n.hasPrefix("memory-") && n.hasSuffix(".jsonl") && n < oldest {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(n))
        }
    }
}
