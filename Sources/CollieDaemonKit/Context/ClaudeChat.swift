import Foundation
import CollieCore
import CollieProtocol

/// The conversation of a Claude terminal as structured entries (design 2026-12-28-terminal-chat-panel, slice 1): the same
/// transcript lines `check` renders as text, kept apart as messages, tool calls and notices. Same rules as `check`:
/// thinking and tool output are never shown, sub-agent lines are only counted, every string is scrubbed, unknown line
/// types are ignored.
extension ClaudeCheck {
    /// A message longer than this is cut (a pasted file, a long answer): the panel is not a log viewer.
    static let entryTextMax = 64 << 10

    struct Chat: Equatable, Sendable {
        var entries: [ChatEntry]
        var open: [Open]
        var sidechain: Int
        /// Tool call id (an entry's id is `tool:<it>`) → how it ended, for every result in the window, also those whose
        /// call an earlier read already returned: the panel settles the row it has.
        var settled: [String: ChatEntry.ToolState]
    }

    /// The entries of `lines` (oldest first). `ordinal0` numbers the lines that carry no `uuid`.
    static func chat(_ lines: [Data], secrets: Set<String>, ordinal0: Int = 0) -> Chat {
        var out: [ChatEntry] = [], results: [String: Bool] = [:], started: [String: Date] = [:], side = 0
        var toolAt: [Int] = []   // index in `out` of each tool entry, to settle its state once every result is known
        for (n, raw) in lines.enumerated() {
            guard let e = try? JSONSerialization.jsonObject(with: raw) as? [String: Any], let type = e["type"] as? String else {
                continue
            }
            if e["isSidechain"] as? Bool == true { side += 1; continue }
            let at = (e["timestamp"] as? String).flatMap(stamp)
            let base = (e["uuid"] as? String) ?? "L\(ordinal0 + n)"
            func add(_ b: Int, _ kind: ChatEntry.Kind, _ text: String) {
                out.append(ChatEntry(id: "\(base)#\(b)", kind: kind, text: String(text.prefix(entryTextMax)), at: at))
            }
            switch type {
            case "derived-from": add(0, .notice, "resumed")
            case "system" where e["subtype"] as? String == "compact_boundary": add(0, .notice, "compacted")
            case "call-started":
                if let id = e["toolUseId"] as? String, let at { started[id] = at }
            case "user":
                guard e["isMeta"] as? Bool != true, e["isCompactSummary"] as? Bool != true,
                      let msg = e["message"] as? [String: Any] else { continue }
                var b = 0
                if let s = msg["content"] as? String, let t = userBody(s, secrets: secrets) { add(b, .user, t) }
                for blk in msg["content"] as? [[String: Any]] ?? [] {
                    if blk["type"] as? String == "tool_result", let id = blk["tool_use_id"] as? String {
                        results[id] = blk["is_error"] as? Bool == true
                    } else if blk["type"] as? String == "text", let s = blk["text"] as? String {
                        if let t = userBody(s, secrets: secrets) { add(b, .user, t) }
                    }
                    b += 1
                }
            case "assistant":
                for (b, blk) in ((e["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []).enumerated() {
                    switch blk["type"] as? String {
                    case "text":
                        let t = LotBoards.scrub(blk["text"] as? String ?? "", secrets: secrets)
                        if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { add(b, .assistant, t) }
                    case "tool_use":
                        guard let id = blk["id"] as? String, let name = blk["name"] as? String else { continue }
                        let shown = cut(LotBoards.scrub(label(name, blk["input"] as? [String: Any]), secrets: secrets))
                        // the entry id is the tool call's own: a result seen in a later read finds it again
                        out.append(ChatEntry(id: "tool:\(id)", kind: .tool, tool: short(name), label: shown, state: .running, at: at))
                        toolAt.append(out.count - 1)
                    default: continue   // thinking is never shown
                    }
                }
            default: continue   // bookkeeping and unknown types
            }
        }
        var open: [Open] = []
        for i in toolAt {
            let id = String(out[i].id.dropFirst("tool:".count))
            if let failed = results[id] { out[i].state = failed ? .error : .ok } else {
                open.append(Open(name: out[i].tool ?? "", since: started[id] ?? out[i].at))
            }
            if let s = started[id] { out[i].at = s }
        }
        return Chat(entries: out, open: open, sidechain: side,
                    settled: results.mapValues { $0 ? .error : .ok })
    }

    /// The newest `maxLines` conversation lines of `url` after `since`, as entries; nil when refused or unreadable.
    /// Same window rules as `read`.
    static func readChat(_ url: URL, projects: URL, since: Cursor? = nil, maxLines: Int, secrets: Set<String>)
        -> (chat: Chat, cursor: Cursor, reset: Bool)? {
        var raw: [Data] = [], kept = 0
        guard let r = tail(url, projects: projects, since: since, { line in
            raw.append(line)
            if relevant(line) { kept += 1 }
            return kept < maxLines
        }) else { return nil }
        var c = chat(raw.reversed(), secrets: secrets)
        if c.entries.count > maxLines { c.entries.removeFirst(c.entries.count - maxLines) }
        return (c, r.cursor, r.reset)
    }
}
