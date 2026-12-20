import Foundation
import CryptoKit
import CollieCore

/// W0.1 measurement (context-layer contract, plan M1 T4): one JSONL line per injection/output event in
/// `<root>/metrics/context.jsonl`. Counts and bytes only, never text. Always written; `budgetOn` says whether the engine ran (false only under `COLLIE_CONTEXT=off`).
enum ContextMetrics {
    struct Entry: Codable, Equatable {
        var at: Double
        var channel: String      // a `ContextChannel.rawValue` or "session"
        var `where`: String      // start | compact | checklist | focus | rules | output
        var source: String       // the command
        var agent: String        // claude | codex | cursor | other
        var model: String?       // e.g. "composer-2.5"; nil: unknown
        var paddock: String      // short hash, never the name
        var bytesIn: Int, bytesOut: Int, tokensIn: Int, tokensOut: Int
        var wrapped: Bool, budgetOn: Bool
        var ref: String?
    }

    /// An `Entry` measured from the texts (`textIn` before any budget, `textOut` what reaches the agent).
    static func entry(channel: String, where w: String, source: String, agent: String, model: String?, paddock: String?,
                      textIn: String, textOut: String, wrapped: Bool, budgetOn: Bool, ref: String? = nil, at: Date = Date()) -> Entry {
        Entry(at: at.timeIntervalSince1970.rounded(), channel: channel, where: w, source: source, agent: agent, model: model,
              paddock: hash(paddock), bytesIn: textIn.utf8.count, bytesOut: textOut.utf8.count,
              tokensIn: ContextBudget.tokens(textIn), tokensOut: ContextBudget.tokens(textOut),
              wrapped: wrapped, budgetOn: budgetOn, ref: ref)
    }

    static func hash(_ paddock: String?) -> String {
        SHA256.hash(data: Data((paddock ?? "").utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    static let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }()

    /// S9: past this the file moves to `context.jsonl.1` (the one old file, replaced) and a new one starts.
    static let maxBytes = 8 * 1024 * 1024

    /// P1: the `context` block of `memory stats`. Counts only. `injectedTokens`: tokens out, keyed
    /// `channel·agent·model` (model `?` when unknown). `readBack`: of the period's wrapped refs, those a `result.get`
    /// read within `readWindow` of the wrap; `gets`: those reads per ref (at most 20 refs, the most read). `budgetDrops`:
    /// texts the budget cut without a wrap, and the tokens they lost. `rotations`: `contextRotation` events by reason.
    /// `partial`: the file was longer than the read and its oldest lines were not seen.
    struct Stats: Codable, Equatable, Sendable {
        var entries = 0
        var wraps = 0, wrapsBySource: [String: Int] = [:]
        var bytesIn = 0, bytesOut = 0
        var readBack = 0, gets: [String: Int] = [:]
        var injectedTokens: [String: Int] = [:]
        var budgetDrops = 0, budgetDroppedTokens = 0
        var rotations: [String: Int] = [:]
        var partial = false
    }
    static let readWindow: TimeInterval = 600
    /// The most of `context.jsonl` one stats call reads (its newest end).
    static let statsReadBytes = 4 * 1024 * 1024

    /// The newest `maxBytes` of `context.jsonl` summed from `since` (`paddock`: only that paddock's, by name).
    static func stats(root: URL, since: Date, paddock: String? = nil, maxBytes: Int = statsReadBytes) -> Stats {
        var s = Stats()
        guard let (lines, partial) = tail(root: root, maxBytes: maxBytes) else { return s }
        s.partial = partial
        let dec = JSONDecoder(), t0 = since.timeIntervalSince1970, mine = paddock.map { hash($0) }
        var wrappedAt: [String: Double] = [:], reads: [(ref: String, at: Double)] = []
        for l in lines {
            guard let e = try? dec.decode(Entry.self, from: l), e.at >= t0, mine == nil || e.paddock == mine else { continue }
            s.entries += 1
            if e.source == "result.get" { if let r = e.ref { reads.append((r, e.at)) }; continue }
            s.bytesIn += e.bytesIn; s.bytesOut += e.bytesOut
            s.injectedTokens["\(e.channel)·\(e.agent)·\(e.model ?? "?")", default: 0] += e.tokensOut
            if e.wrapped {
                s.wraps += 1; s.wrapsBySource[e.source, default: 0] += 1
                if let r = e.ref, wrappedAt[r] == nil { wrappedAt[r] = e.at }
            } else if e.budgetOn, e.tokensOut < e.tokensIn {
                s.budgetDrops += 1; s.budgetDroppedTokens += e.tokensIn - e.tokensOut
            }
        }
        var gets: [String: Int] = [:]
        for r in reads { if let w = wrappedAt[r.ref], r.at >= w, r.at - w <= readWindow { gets[r.ref, default: 0] += 1 } }
        s.readBack = gets.count
        s.gets = Dictionary(uniqueKeysWithValues: gets.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(20).map { ($0.key, $0.value) })
        return s
    }

    /// The entries of the newest `maxBytes` of `context.jsonl` from `since` (the token report's Collie lines).
    static func entries(root: URL, since: Date, maxBytes: Int = statsReadBytes) -> [Entry] {
        let dec = JSONDecoder(), t0 = since.timeIntervalSince1970
        return (tail(root: root, maxBytes: maxBytes)?.lines ?? []).compactMap { l in
            (try? dec.decode(Entry.self, from: l)).flatMap { e in e.at >= t0 ? e : nil }
        }
    }

    /// The lines of the newest `maxBytes` of `context.jsonl` (`partial`: the file was longer); nil when there is none.
    private static func tail(root: URL, maxBytes: Int) -> (lines: [Data.SubSequence], partial: Bool)? {
        let path = root.appendingPathComponent("metrics/context.jsonl").path
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? h.seek(toOffset: start)
        var lines = ((try? h.readToEnd()) ?? Data()).split(separator: 0x0A)
        if start > 0, !lines.isEmpty { lines.removeFirst() }   // cut mid-line
        return (lines, start > 0)
    }

    /// Appends one line (0600, dir 0700, `O_APPEND|O_NOFOLLOW`, same mould as `Sandbox.record`). Never fails the caller.
    static func record(_ e: Entry, root: URL, maxBytes: Int = maxBytes) {
        guard let data = try? encoder.encode(e) else { return }
        appendLine(data, root: root, name: "context.jsonl", maxBytes: maxBytes)
    }

    /// `line` and a newline appended to `<root>/metrics/<name>`; past `maxBytes` the file first goes through `rotate`
    /// (default: moved to `<name>.1`, the one old file, replaced). Also the token ledger's (`TokenLedger`).
    static func appendLine(_ line: Data, root: URL, name: String, maxBytes: Int, rotate: (String) -> Void = { _ = rename($0, $0 + ".1") }) {
        var data = line
        data.append(0x0A)
        let dir = root.appendingPathComponent("metrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = dir.appendingPathComponent(name).path
        var st = stat()
        // ponytail: two writers racing here may both rename; one old file lost at worst, it is a measurement
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, Int(st.st_size) + data.count > maxBytes { rotate(path) }
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }
}

extension CommandRouter {
    /// P1: `memory stats`' `context` block: `context.jsonl` (an agent: its own paddock's lines) and the period's
    /// `contextRotation` events (already in the caller's scope) by reason.
    static func contextStats(root: URL, events: [MemoryEvent], since: Date, now: Date, paddock: String?) -> ContextMetrics.Stats {
        var s = ContextMetrics.stats(root: root, since: since, paddock: paddock)
        for e in events where e.type == .contextRotation && e.at >= since && e.at <= now { s.rotations[e.reason ?? "unknown", default: 0] += 1 }
        return s
    }
}
