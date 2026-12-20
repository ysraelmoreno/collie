import Foundation

/// One line of `<root>/metrics/tokens.jsonl`: one API call of one session, counts only. `session` and `paddock` are
/// short hashes (`ContextMetrics.hash`), never the raw id or name. `turn`: the user turn the call answers. `window`: what
/// that call put in the context (input + cache read + cache write). `src`: `transcript` (the agent's real usage).
/// `terminal`: the terminal's short hash (`TokenLedger.terminalKey`), "" in lines from before the field.
struct LedgerEntry: Codable, Equatable, Sendable {
    var at: Double
    var session: String
    var agent: String
    var model: String?
    var paddock: String
    var turn: Int
    var input: Int, output: Int, cacheRead: Int, cacheWrite: Int, window: Int, toolOut: Int
    var src: String
    var sidechain: Bool
    var terminal: String = ""
}

extension LedgerEntry {
    /// A transcript call of `session` (raw id, hashed here) in `paddock` (name, hashed here) on `terminal`.
    init(_ t: TokenTurn, session: String, agent: String, paddock: String?, terminal: UUID? = nil) {
        self.init(at: t.at, session: TokenLedger.sessionKey(raw: session), agent: agent, model: t.model, paddock: ContextMetrics.hash(paddock),
                  turn: t.userTurn, input: t.input, output: t.output, cacheRead: t.cacheRead, cacheWrite: t.cacheWrite,
                  window: t.input + t.cacheRead + t.cacheWrite, toolOut: t.toolOut, src: "transcript", sidechain: t.sidechain,
                  terminal: terminal.map(TokenLedger.terminalKey) ?? "")
    }

    /// Old lines have no `terminal`: decoded as "".
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(at: try c.decode(Double.self, forKey: .at), session: try c.decode(String.self, forKey: .session),
                  agent: try c.decode(String.self, forKey: .agent), model: try c.decodeIfPresent(String.self, forKey: .model),
                  paddock: try c.decode(String.self, forKey: .paddock), turn: try c.decode(Int.self, forKey: .turn),
                  input: try c.decode(Int.self, forKey: .input), output: try c.decode(Int.self, forKey: .output),
                  cacheRead: try c.decode(Int.self, forKey: .cacheRead), cacheWrite: try c.decode(Int.self, forKey: .cacheWrite),
                  window: try c.decode(Int.self, forKey: .window), toolOut: try c.decode(Int.self, forKey: .toolOut),
                  src: try c.decode(String.self, forKey: .src), sidechain: try c.decode(Bool.self, forKey: .sidechain),
                  terminal: try c.decodeIfPresent(String.self, forKey: .terminal) ?? "")
    }
}

/// Token cost visualizer: the token ledger. Appends go through `ContextMetrics.appendLine` (0600, `O_NOFOLLOW`, rotation
/// into one `tokens.jsonl.1` at `maxBytes`); at rotation the entries older than `retention` are dropped from the moved
/// file. Per-session read marks in `tokens-offsets.json`, keyed by the session's hash. `paused` (the user's switch) is
/// the file `tokens.paused`, so it survives a restart and a `clear`. Every method takes the raw session id.
actor TokenLedger {
    static let retention: TimeInterval = 90 * 86_400
    /// The ledger's key of a raw agent session id (what `LedgerEntry.session` holds): callers with a raw id use this.
    static func sessionKey(raw: String) -> String { ContextMetrics.hash(raw) }
    /// The ledger's key of a terminal (`LedgerEntry.terminal`), never the raw id.
    static func terminalKey(_ id: UUID) -> String { ContextMetrics.hash(id.uuidString) }
    struct Mark: Codable { var offset: UInt64; var userTurn: Int }

    private let root: URL, now: @Sendable () -> Date, maxBytes: Int
    private var marks: [String: Mark]?
    private var dir: URL { root.appendingPathComponent("metrics", isDirectory: true) }
    private var file: URL { dir.appendingPathComponent("tokens.jsonl") }
    private var marksFile: URL { dir.appendingPathComponent("tokens-offsets.json") }
    private var pausedFile: URL { dir.appendingPathComponent("tokens.paused") }

    init(root: URL, now: @escaping @Sendable () -> Date = Date.init, maxBytes: Int = ContextMetrics.maxBytes) {
        self.root = root; self.now = now; self.maxBytes = maxBytes
    }

    var paused: Bool { FileManager.default.fileExists(atPath: pausedFile.path) }

    func setPaused(_ on: Bool) {
        if on {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            FileManager.default.createFile(atPath: pausedFile.path, contents: nil, attributes: [.posixPermissions: 0o600])
        } else { try? FileManager.default.removeItem(at: pausedFile) }
    }

    func append(_ entries: [LedgerEntry]) {
        guard !paused else { return }
        let cutoff = now().timeIntervalSince1970 - Self.retention
        for e in entries {
            guard let data = try? ContextMetrics.encoder.encode(e) else { continue }
            ContextMetrics.appendLine(data, root: root, name: "tokens.jsonl", maxBytes: maxBytes) { path in
                // the moved file keeps only what is inside the retention
                let kept = Self.decode(path).filter { $0.at >= cutoff }.compactMap { try? ContextMetrics.encoder.encode($0) }
                let body = kept.reduce(into: Data()) { $0.append($1); $0.append(0x0A) }
                let old = path + ".1"
                if FileManager.default.createFile(atPath: old + ".tmp", contents: body, attributes: [.posixPermissions: 0o600]) {
                    _ = rename(old + ".tmp", old)
                }
                unlink(path)
            }
        }
    }

    /// Both files' entries (the old one first), from `since` when given.
    func entries(since: Date?) -> [LedgerEntry] {
        let all = Self.decode(file.path + ".1") + Self.decode(file.path)
        guard let t = since?.timeIntervalSince1970 else { return all }
        return all.filter { $0.at >= t }
    }

    func offset(session: String) -> (offset: UInt64, userTurn: Int)? {
        loadMarks()[Self.sessionKey(raw: session)].map { ($0.offset, $0.userTurn) }
    }

    func setOffset(session: String, offset: UInt64, userTurn: Int) {
        var m = loadMarks()
        m[Self.sessionKey(raw: session)] = Mark(offset: offset, userTurn: userTurn)
        marks = m
        guard let data = try? ContextMetrics.encoder.encode(m) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = marksFile.path + ".tmp"
        if FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]) { _ = rename(tmp, marksFile.path) }
    }

    /// The ledger's lines removed. The read marks stay, so a re-read or a restart never brings the cleared history back
    /// (the pause switch stays as it is too).
    func clear() {
        for p in [file.path, file.path + ".1"] { unlink(p) }
    }

    private func loadMarks() -> [String: Mark] {
        if let marks { return marks }
        let m = (try? Data(contentsOf: marksFile)).flatMap { try? JSONDecoder().decode([String: Mark].self, from: $0) } ?? [:]
        marks = m
        return m
    }

    /// ponytail: reads the whole file (8 MiB at most, the rotation cap); a streamed read if the report gets slow.
    private static func decode(_ path: String) -> [LedgerEntry] {
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        let dec = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? dec.decode(LedgerEntry.self, from: $0) }
    }
}
