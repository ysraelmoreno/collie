import Foundation
import CollieCore

/// One API call of a Claude session, as counts: the token usage of one assistant message (`message.id`), the user turn it
/// answers, the tokens of the tool outputs it read (`toolOut`, bytes ÷ 4) and whether a sub-agent made it. Never text.
struct TokenTurn: Codable, Equatable, Sendable {
    var messageId: String
    var at: Double
    var model: String?
    var input: Int, output: Int, cacheRead: Int, cacheWrite: Int
    var toolOut: Int
    var userTurn: Int
    var sidechain: Bool
}

/// Token cost visualizer: a Claude transcript's new part as `TokenTurn`s. The caller vets the path
/// (`TranscriptChunk.allowed`); lines come from `TranscriptChunk.lines` (no symlink, a partial last line waits, a file
/// shorter than `offset` restarts at 0). Claude writes one line per content block, each repeating its message's usage: an
/// id counts once, across reads too (`seen`). `userTurn`: the user prompts counted so far (a tool_result, a meta entry or a
/// sub-agent's prompt is not one), redone from 0 when the file was rewritten.
enum TokenUsageReader {
    /// The most one read takes; past it, no read (nil).
    static let maxBytes: UInt64 = 8 << 20

    /// nil: cannot be opened as a regular file, or more than `maxBytes` after `offset`.
    static func read(_ url: URL, from offset: UInt64, maxBytes: UInt64 = maxBytes, seen: inout Set<String>, userTurn: inout Int) -> (turns: [TokenTurn], end: UInt64)? {
        var st = stat()
        if stat(url.path, &st) == 0, UInt64(st.st_size) < offset { userTurn = 0 }   // rewritten: `lines` restarts at 0
        var turns: [TokenTurn] = [], ut = userTurn, s = seen
        // tool output not yet read by a call, per side (the main session, a sub-agent)
        var pendingToolOut: [Bool: Int] = [:]
        guard let end = TranscriptChunk.lines(url, from: offset, maxBytes: maxBytes, { raw in
            guard let e = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  let msg = e["message"] as? [String: Any] else { return }
            let side = e["isSidechain"] as? Bool == true
            switch e["type"] as? String {
            case "user":
                guard e["isMeta"] as? Bool != true else { return }
                let items = msg["content"] as? [[String: Any]] ?? []
                let results = items.filter { $0["type"] as? String == "tool_result" }
                if results.isEmpty {
                    if !side { ut += 1 }
                } else {
                    pendingToolOut[side, default: 0] += results.reduce(0) { $0 + tokens(of: $1["content"]) }
                }
            case "assistant":
                guard let u = msg["usage"] as? [String: Any], let id = msg["id"] as? String, !s.contains(id) else { return }
                func n(_ k: String) -> Int { max(0, (u[k] as? NSNumber)?.intValue ?? 0) }
                let t = TokenTurn(messageId: String(id.prefix(80)), at: time(e["timestamp"]), model: (msg["model"] as? String).map { String($0.prefix(80)) },
                                  input: n("input_tokens"), output: n("output_tokens"), cacheRead: n("cache_read_input_tokens"),
                                  cacheWrite: n("cache_creation_input_tokens"), toolOut: pendingToolOut[side] ?? 0, userTurn: ut, sidechain: side)
                guard t.input + t.output + t.cacheRead + t.cacheWrite > 0 else { return }   // a synthetic message
                s.insert(id); pendingToolOut[side] = 0
                turns.append(t)
            default: return
            }
        }) else { return nil }
        seen = s; userTurn = ut
        return (turns, end)
    }

    /// A tool_result's `content` (a string, or text blocks) as estimated tokens; the text itself is dropped here.
    private static func tokens(of content: Any?) -> Int {
        if let s = content as? String { return ContextBudget.tokens(s) }
        let items = content as? [[String: Any]] ?? []
        return items.reduce(0) { $0 + ((($1["text"] as? String).map(ContextBudget.tokens)) ?? 0) }
    }

    private static let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true), isoPlain = Date.ISO8601FormatStyle()

    /// A line's `timestamp` in whole seconds since 1970; 0 when missing or unreadable.
    private static func time(_ v: Any?) -> Double {
        guard let s = v as? String, let d = (try? iso.parse(s)) ?? (try? isoPlain.parse(s)) else { return 0 }
        return d.timeIntervalSince1970.rounded()
    }
}
