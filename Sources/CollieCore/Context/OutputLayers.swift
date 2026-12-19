import Foundation

/// C2, the pure half: the three layers of a command's output (`index`, `summary`, `full`) and the fixed footer. No disk,
/// no clock; the store (`ResultStore`) and the wrap (`OutputWrap`) live in CollieDaemonKit.
public enum OutputLayers {
    public struct Layers: Equatable, Sendable {
        public var index: [String]; public var summary: String; public var full: String
    }
    public static let indexMaxLines = 40, indexMaxLineBytes = 120, indexFallbackLines = 10

    /// C2, the closed list of reads that may come back wrapped (Revision 1, item 5). Out on purpose: `work.wait`
    /// (structured, cancelled by hangup), `memory.hook*`/`memory.task` (the injection channel), `result.*` (no loop of
    /// refs) and every write. Lives here so the CLI can send `json: true` only for these (D3).
    public static let wrappableCommands: Set<String> = [
        "memory.search", "memory.list", "memory.doc-search", "check", "work.status", "work.history", "work.list",
        "events", "lot.board", "comment.list",
    ]

    /// Agent output is data: format characters (bidi overrides, zero-width) are dropped and control characters become
    /// spaces, so what the agent reads is what a human sees. Unlike `RerailText.plain` the lines survive (`--lines a:b`
    /// needs them); `\n` and `\t` stay, `\r` goes.
    public static func sanitize(_ x: String) -> String {
        var out = String.UnicodeScalarView()
        for sc in x.unicodeScalars {
            if sc.value == 0x0D || sc.properties.generalCategory == .format { continue }
            if sc != "\n", sc != "\t", CharacterSet.controlCharacters.contains(sc) || CharacterSet.newlines.contains(sc) { out.append(" ") }
            else { out.append(sc) }
        }
        return String(out)
    }

    /// The fixed footer an agent recognises (two languages through `tr`).
    public static func footer(ref: ResultRef) -> String {
        tr("… completo: collie result get \(ref.id)  (index | summary | full)", "… full: collie result get \(ref.id)  (index | summary | full)")
    }

    public static func build(_ text: String, summaryBytes: Int) -> Layers {
        var full = sanitize(text)
        if full.utf8.count > StoredResult.fullMaxBytes {
            full = ContextBudget.cut(full, maxBytes: StoredResult.fullMaxBytes - StoredResult.cutMarker.utf8.count) + StoredResult.cutMarker
        }
        let lines = full.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return Layers(index: index(lines), summary: summary(of: full, lines: lines, maxBytes: summaryBytes), full: full)
    }

    // MARK: summary

    private static func summary(of full: String, lines: [String], maxBytes: Int) -> String {
        guard full.utf8.count > maxBytes else { return full }
        // reserve room for the omission line, sized for the worst count (all lines)
        let reserve = omission(lines.count).utf8.count + 1
        let avail = max(0, maxBytes - reserve)
        var kept: [String] = []; var used = 0
        for l in lines {
            let b = l.utf8.count + (kept.isEmpty ? 0 : 1)
            if used + b > avail { break }
            kept.append(l); used += b
        }
        if kept.isEmpty, let first = lines.first {   // one huge line: a cut of it is better than nothing
            let cut = ContextBudget.cut(first, maxBytes: avail)
            kept = [cut]
            return finish(kept, omitted: lines.count - 1, maxBytes: maxBytes)
        }
        return finish(kept, omitted: lines.count - kept.count, maxBytes: maxBytes)
    }

    private static func omission(_ n: Int) -> String { tr("… \(n) linhas omitidas", "… \(n) lines omitted") }

    private static func finish(_ kept: [String], omitted: Int, maxBytes: Int) -> String {
        let mark = omitted > 0 ? omission(omitted) : tr("… cortado", "… cut")
        let s = (kept + [mark]).joined(separator: "\n")
        return s.utf8.count <= maxBytes ? s : ContextBudget.cut(s, maxBytes: maxBytes)
    }

    // MARK: index

    private static func index(_ lines: [String]) -> [String] {
        let picked = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && looksLikeAnchor($0) }
        let chosen = picked.isEmpty ? lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(indexFallbackLines)
                                    : picked.prefix(indexMaxLines)
        return chosen.map { ContextBudget.cut($0, maxBytes: indexMaxLineBytes) }
    }

    /// A title (`# x`, `x:` or ALL CAPS), a line with an 8-hex id, a path, or a `key: value`.
    private static func looksLikeAnchor(_ l: String) -> Bool {
        if l.hasPrefix("#") || (l.hasSuffix(":") && l.count <= 60) { return true }
        let words = l.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if words.contains(where: { isHex8($0) }) { return true }
        if words.contains(where: { isPath($0) }) { return true }
        if let colon = l.firstIndex(of: ":"), l.distance(from: l.startIndex, to: colon) <= 24, l.index(after: colon) < l.endIndex, l[l.index(after: colon)] == " " {
            return l[..<colon].allSatisfy { $0.isLetter || $0.isNumber || "_.-".contains($0) }
        }
        return false
    }
    private static func isHex8(_ w: Substring) -> Bool { w.count == 8 && w.allSatisfy { "0123456789abcdef".contains($0) } }
    private static func isPath(_ w: Substring) -> Bool {
        (w.hasPrefix("/") || w.hasPrefix("./") || w.hasPrefix("~/") || w.contains("/")) && w.count > 3 && !w.hasPrefix("//") && !w.contains("://")
    }
}
