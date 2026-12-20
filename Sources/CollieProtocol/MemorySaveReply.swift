import Foundation

/// `memory.save`'s reply as the CLI and the MCP tool show it: the daemon's one-line `line` ("guardei: <title>" /
/// "saved: <title>", in the language setting) first, then the record as JSON. nil: not a save reply (shown as before).
public enum MemorySaveReply {
    public static func text(_ result: JSONValue) -> String? {
        guard case .object(let o) = result, case .string(let line)? = o["line"] else { return nil }
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = (try? e.encode(result)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        return line + "\n" + json
    }
}
