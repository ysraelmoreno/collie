import Foundation
import CollieCore

/// `check` for Claude from its transcript (design 2026-12-20-check-from-transcript, slice 2): a reverse tail reader over
/// the vetted `.jsonl` and a pure renderer of its lines. No screen, no spinner, no frames: what Claude wrote, as text.
/// The content is untrusted: every string taken from it is scrubbed (`LotBoards.scrub`) before it is cut or printed;
/// thinking and tool output are never shown; unknown line types are ignored.
enum ClaudeCheck {
    /// Where a later `check --since` resumes: the file's identity and the byte after the last complete line read.
    struct Cursor: Equatable, Sendable {
        var dev: UInt64, ino: UInt64, offset: UInt64
    }

    /// A tool call in the rendered window with no result yet (for `now: running <tool>`).
    struct Open: Equatable, Sendable {
        var name: String
        var since: Date?
    }

    struct View: Equatable, Sendable {
        var lines: [String]
        var open: [Open]
        /// Sub-agent lines seen in the main file (hidden, counted; design §6.8).
        var sidechain: Int
    }

    static let block = 256 << 10
    static let maxLineBytes = 1 << 20
    static let labelMax = 80

    // MARK: reader

    /// The complete lines of `url` after `since` (all of them when nil), newest first, handed to `each` until it returns
    /// false. The file is opened without following a link, its descriptor must sit under `projects`, and its identity and
    /// size are taken once: bytes appended during the read are the next call's, a partial last line too. A line longer
    /// than `maxLine` is passed as its head and tail only (`oversize`). `reset`: `since` named another file or a shorter one
    /// (truncated or replaced), so the read started over. nil: refused or unreadable.
    static func tail(_ url: URL, projects: URL, since: Cursor? = nil, block: Int = block, maxLine: Int = maxLineBytes,
                     _ each: (Data) -> Bool) -> (cursor: Cursor, reset: Bool)? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, let real = ConfinedDir.path(of: fd),
              let root = realpath(projects.path, nil) else { return nil }
        let base = String(cString: root)
        free(root)
        guard real.hasPrefix(base + "/") else { return nil }
        let dev = UInt64(st.st_dev), ino = UInt64(st.st_ino), size = UInt64(st.st_size)
        var floor: UInt64 = 0, reset = false
        if let since {
            if since.dev == dev, since.ino == ino, since.offset <= size { floor = since.offset } else { reset = true }
        }
        // The byte after the last newline below `size`: the end of the complete lines.
        var pos = size, end: UInt64? = nil
        var line = Data(), tailPart = Data(), lineBytes = 0, over = false, failed = false
        var chunk = [UInt8](repeating: 0, count: block)
        func flush() -> Bool {
            defer { line = Data(); tailPart = Data(); lineBytes = 0; over = false; failed = false }
            guard lineBytes > 0 else { return true }
            return each(over ? oversize(line + Data([0]) + tailPart, failed: failed) : line)
        }
        // Past the cap only the first and last 4 KiB are kept (tool_use_id is in the head); `"is_error":true` is looked
        // for in every byte that streams past, a pattern cut by a block boundary included.
        let errMark = Data(#""is_error":true"#.utf8)
        func prepend(_ s: ArraySlice<UInt8>) {
            guard !s.isEmpty else { return }
            lineBytes += s.count
            if over {
                let joined = Data(s) + line
                if !failed, joined.prefix(s.count + errMark.count).range(of: errMark) != nil { failed = true }
                line = Data(joined.prefix(4096)); return
            }
            line.insert(contentsOf: s, at: 0)
            if lineBytes > maxLine {
                over = true; failed = line.range(of: errMark) != nil
                tailPart = Data(line.suffix(4096)); line = Data(line.prefix(4096))
            }
        }
        while pos > floor {
            let n = Int(min(UInt64(block), pos - floor))
            pos -= UInt64(n)
            guard pread(fd, &chunk, n, off_t(pos)) == n else { return nil }
            var stop = n   // chunk[..<stop]: not handed out yet (the stdlib's search, not a byte loop: debug builds too)
            while let nl = chunk[..<stop].lastIndex(of: 10) {
                if end == nil { end = pos + UInt64(nl) + 1 }   // what follows the last newline is a partial line
                else {
                    prepend(chunk[(nl + 1)..<stop])
                    guard flush() else { return (Cursor(dev: dev, ino: ino, offset: end!), reset) }
                }
                stop = nl
            }
            if end != nil { prepend(chunk[0..<stop]) }
        }
        if end != nil, !flush() { return (Cursor(dev: dev, ino: ino, offset: end!), reset) }
        return (Cursor(dev: dev, ino: ino, offset: end ?? floor), reset)
    }

    /// An oversized line's head and tail (`head \0 tail`), as the little JSON the renderer needs: the tool result it
    /// answers and whether it failed (`failed`: seen in the bytes between). Anything else in it is dropped.
    private static func oversize(_ raw: Data, failed: Bool) -> Data {
        let s = String(decoding: raw, as: UTF8.self)
        guard s.contains("\"tool_result\""), let id = s.firstMatch(of: /"tool_use_id"\s*:\s*"([A-Za-z0-9_-]{1,100})"/)?.1 else {
            return Data()
        }
        let err = failed || s.contains(/"is_error"\s*:\s*true/)
        return Data(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":\#(err)}]}}"#.utf8)
    }

    /// The newest `maxLines` output lines of `url` after `since`, rendered; nil when refused or unreadable.
    static func read(_ url: URL, projects: URL, since: Cursor? = nil, maxLines: Int, secrets: Set<String>,
                     now: Date = Date()) -> (view: View, cursor: Cursor, reset: Bool)? {
        var raw: [Data] = [], kept = 0
        guard let r = tail(url, projects: projects, since: since, { line in
            raw.append(line)
            if relevant(line) { kept += 1 }
            return kept < maxLines
        }) else { return nil }
        var v = render(raw.reversed(), secrets: secrets, now: now)
        if v.lines.count > maxLines { v.lines.removeFirst(v.lines.count - maxLines) }
        return (v, r.cursor, r.reset)
    }

    /// A line that renders an output line (cheap sniff, before parsing). ponytail: a meta or empty user line counts too,
    /// so a window can come out a few lines short; parse the line here if that matters.
    static func relevant(_ line: Data) -> Bool {
        let head = line.prefix(2048)
        guard !skip.contains(where: { head.range(of: $0) != nil }) else { return false }
        return shown.contains { head.range(of: $0) != nil }
    }
    private static let skip = [#""tool_result""#, #""type":"thinking""#].map { Data($0.utf8) }
    private static let shown = [#""type":"user""#, #""type":"assistant""#, #""compact_boundary""#, #""type":"derived-from""#]
        .map { Data($0.utf8) }

    // MARK: renderer

    /// The conversation in `lines` (oldest first), as `check` prints it: `› user text`, the assistant's text verbatim, one
    /// `⏺ Tool(label) ok|error|running Ns` marker per tool call, `— compacted —` / `— resumed —` markers.
    static func render(_ lines: [Data], secrets: Set<String>, now: Date = Date()) -> View {
        enum Item { case text(String), tool(id: String, name: String, label: String, at: Date?) }
        var items: [Item] = [], results: [String: Bool] = [:], started: [String: Date] = [:], side = 0
        for raw in lines {
            guard let e = try? JSONSerialization.jsonObject(with: raw) as? [String: Any], let type = e["type"] as? String else {
                continue
            }
            if e["isSidechain"] as? Bool == true { side += 1; continue }
            let at = (e["timestamp"] as? String).flatMap(stamp)
            switch type {
            case "derived-from": items.append(.text("— resumed —"))
            case "system" where e["subtype"] as? String == "compact_boundary": items.append(.text("— compacted —"))
            case "call-started":
                if let id = e["toolUseId"] as? String, let at { started[id] = at }
            case "user":
                guard e["isMeta"] as? Bool != true, e["isCompactSummary"] as? Bool != true,
                      let msg = e["message"] as? [String: Any] else { continue }
                if let s = msg["content"] as? String { user(s, &items) }
                for b in msg["content"] as? [[String: Any]] ?? [] {
                    if b["type"] as? String == "tool_result", let id = b["tool_use_id"] as? String {
                        results[id] = b["is_error"] as? Bool == true
                    } else if b["type"] as? String == "text", let s = b["text"] as? String { user(s, &items) }
                }
            case "assistant":
                for b in (e["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] {
                    switch b["type"] as? String {
                    case "text":
                        let t = LotBoards.scrub(b["text"] as? String ?? "", secrets: secrets)
                        if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items.append(.text(t)) }
                    case "tool_use":
                        guard let id = b["id"] as? String, let name = b["name"] as? String else { continue }
                        items.append(.tool(id: id, name: short(name), label: label(name, b["input"] as? [String: Any]), at: at))
                    default: continue   // thinking is never shown
                    }
                }
            default: continue   // bookkeeping and unknown types
            }
        }
        var out: [String] = [], open: [Open] = []
        for item in items {
            switch item {
            case .text(let t): out += t.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            case .tool(let id, let name, let label, let at):
                let since = started[id] ?? at
                let state: String
                if let failed = results[id] { state = failed ? "error" : "ok" } else {
                    open.append(Open(name: name, since: since))
                    state = since.map { "running \(max(0, Int(now.timeIntervalSince($0))))s" } ?? "running"
                }
                out.append("⏺ \(name)(\(cut(LotBoards.scrub(label, secrets: secrets)))) \(state)")
            }
        }
        return View(lines: out, open: open, sidechain: side)

        func user(_ s: String, _ items: inout [Item]) {
            guard let t = userBody(s, secrets: secrets) else { return }
            items.append(.text(t.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                .map { ($0.offset == 0 ? "› " : "  ") + $0.element }.joined(separator: "\n")))
        }
    }

    /// What a user line says, scrubbed and with no marker: a task notice as `[task <status>]`, a slash command by its
    /// name, any other text cleaned. nil when nothing is left. Shared by `check`'s renderer and the chat entries.
    static func userBody(_ s: String, secrets: Set<String>) -> String? {
        if let st = s.firstMatch(of: /<task-notification>(?s).*?<status>([^<]{1,40})<\/status>/)?.1 {
            return "[task \(LotBoards.scrub(String(st), secrets: secrets))]"
        }
        if let cmd = s.firstMatch(of: /<command-name>([^<]{1,200})<\/command-name>/)?.1 {
            return LotBoards.scrub(String(cmd), secrets: secrets)
        }
        let t = LotBoards.scrub(TranscriptChunk.clean(s), secrets: secrets).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// `mcp__server__tool` → `tool`.
    static func short(_ name: String) -> String {
        name.hasPrefix("mcp__") ? String(name.split(separator: "__", omittingEmptySubsequences: false).last ?? Substring(name)) : name
    }

    /// The input field a tool call is known by, on one line (scrubbed by the caller, then cut).
    static func label(_ name: String, _ input: [String: Any]?) -> String {
        guard let input else { return "" }
        let keys = name == "Bash" ? ["command", "description"] : ["description", "file_path", "path", "pattern", "url", "query", "command"]
        let v = keys.lazy.compactMap { input[$0] as? String }.first ?? ""
        return v.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    }

    static func cut(_ s: String) -> String { s.count > labelMax ? String(s.prefix(labelMax)) + "…" : s }

    static func stamp(_ s: String) -> Date? {
        try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}
