import Foundation

/// cd1-1: the one cleaning of every text an agent puts in a card (hostile input: the agent may be under prompt
/// injection). Pure; the value that leaves it is drawn verbatim by the app (no link, markdown or HTML).
public enum AgentCardText {
    /// Cleans `s` and limits it to `lines` lines and `limit` `Character`s (no limit when left out); a cut ends in `…`.
    /// Blank-line runs collapse.
    public static func clean(_ s: String, limit: Int = .max, lines: Int) -> String {
        clean(s, limit: limit, lines: lines, collapseBlank: true)
    }

    static let ellipsis: Character = "…"

    static func isBidi(_ v: UInt32) -> Bool {
        (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) || v == 0x200E || v == 0x200F || v == 0x061C
    }

    static func isInvisible(_ v: UInt32) -> Bool {
        [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0x00AD].contains(v)
    }

    /// An emoji scalar that a ZWJ may join (a digit or `#` is `isEmoji` too, so ASCII never counts).
    static func joinsEmoji(_ u: Unicode.Scalar) -> Bool {
        (u.properties.isEmoji && u.value > 0x7F) || u.value == 0xFE0F
    }

    /// `collapseBlank: false` is `code` (its blank lines are content).
    static func clean(_ s: String, limit: Int = .max, lines: Int, collapseBlank: Bool) -> String {
        let multi = lines > 1
        let scalars = Array(s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").unicodeScalars)
        var out = String.UnicodeScalarView()
        for (i, u) in scalars.enumerated() {
            let v = u.value
            if v == 0x0A { if multi { out.append(u) }; continue }
            if v == 0x09 { out.append(" "); continue }
            if v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v) || isBidi(v) { continue }
            if v == 0x2028 || v == 0x2029 { out.append(multi ? "\n" : " "); continue }
            if v == 0x200D {
                // An emoji ZWJ sequence keeps its joiner (so 👨‍👩‍👧 stays one grapheme); any other ZWJ is removed.
                if let prev = out.last, joinsEmoji(prev), i + 1 < scalars.count, joinsEmoji(scalars[i + 1]) { out.append(u) }
                continue
            }
            if isInvisible(v) { continue }
            out.append(u)
        }
        var text = String(out).precomposedStringWithCanonicalMapping
        var rows = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if collapseBlank {
            var kept: [String] = []
            for r in rows {
                let blank = r.allSatisfy { $0 == " " }
                if blank, let last = kept.last, last.allSatisfy({ $0 == " " }) { continue }
                kept.append(r)
            }
            rows = kept
        }
        if rows.count > max(lines, 1) {
            rows = Array(rows.prefix(max(lines, 1)))
            rows[rows.count - 1].append(ellipsis)
        }
        text = rows.joined(separator: "\n")
        if text.count > limit { text = String(text.prefix(max(limit - 1, 0))) + String(ellipsis) }
        return text
    }

    /// The number of lines of an already cleaned text.
    static func lineCount(_ s: String) -> Int { s.split(separator: "\n", omittingEmptySubsequences: false).count }
}
