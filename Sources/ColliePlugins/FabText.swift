import Foundation

public enum FabText {
    public static func shown(_ s: String, max: Int = 200) -> String {
        let limit = Swift.max(max, 1)
        var out = String.UnicodeScalarView()
        var count = 0
        for u in s.unicodeScalars {
            if count == limit {
                var cut = out
                cut.removeLast()
                cut.append("…")
                return String(cut)
            }
            out.append(blocked(u) ? " " : u)
            count += 1
        }
        return String(out)
    }

    public static func block(_ s: String, lines: Int = 400, width: Int = 300) -> String {
        let cap = Swift.max(lines, 1)
        let parts = s.split(maxSplits: cap, omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        var shownLines = parts.prefix(cap).map { shown(String($0), max: width) }
        if parts.count > cap { shownLines.append("…") }
        return shownLines.joined(separator: "\n")
    }

    private static func blocked(_ u: Unicode.Scalar) -> Bool {
        switch u.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: return true
        default: return (0x202A...0x202E).contains(u.value) || (0x2066...0x2069).contains(u.value)
        }
    }
}
