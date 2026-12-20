import Foundation

/// P3 (watch 2026-12-19): `check`'s text, read from a terminal's raw output. A TUI (Claude, Codex) draws its rows with
/// cursor moves, not `\n`, so the escapes are read, not just stripped: `\n` (and CR LF) ends a line, a move to another
/// row ends one too, and a lone CR followed by more text is a redraw (the last drawing wins). Then the noise goes, before
/// any budget: spinner frames, box-drawing borders, runs of blank lines and a line drawn again right after itself.
enum CheckText {
    /// The text's lines, oldest first, noise dropped.
    static func lines(_ raw: Data) -> [String] { clean(split(String(decoding: raw, as: UTF8.self))) }

    /// The lines as drawn: escapes read, noise kept.
    static func split(_ s: String) -> [String] {
        var out: [String] = [], cur = String.UnicodeScalarView(), redraw = false
        func end() { out.append(String(cur)); cur = String.UnicodeScalarView(); redraw = false }
        func rowMove() { if !cur.isEmpty { end() } }   // ponytail: a move within the same row also ends the line
        var it = s.unicodeScalars.makeIterator()
        while let c = it.next() {
            switch c.value {
            case 0x0A: end()
            case 0x0D: redraw = true
            case 0x08: if !cur.isEmpty { cur.removeLast() }
            case 0x1B:
                guard let n = it.next() else { break }
                if n == "[" {   // CSI: until its final byte
                    while let x = it.next() {
                        guard (0x40...0x7E).contains(x.value) else { continue }
                        if "ABEFHfd".unicodeScalars.contains(x) { rowMove() }
                        else if x == "C" || x == "G", let l = cur.last, !l.properties.isWhitespace { cur.append(" ") }
                        break
                    }
                } else if n == "]" {   // OSC: until BEL or ESC \
                    var prevEsc = false
                    while let x = it.next() {
                        if x.value == 0x07 || (prevEsc && x == "\\") { break }
                        prevEsc = x.value == 0x1B
                    }
                } else if (0x20...0x2F).contains(n.value) {
                    while let x = it.next(), !(0x30...0x7E).contains(x.value) {}
                }
            case 0x09: cur.append(c)
            case 0..<0x20, 0x7F: continue
            default:
                if redraw { cur = String.UnicodeScalarView(); redraw = false }   // CR then text: this row drawn again
                cur.append(c)
            }
        }
        if !cur.isEmpty { out.append(String(cur)) }
        return out
    }

    /// Spinner frames and box-drawing borders out, a repeated line and blank runs collapsed. The last spinner line
    /// stays when it ends the text: it is the agent's state now.
    static func clean(_ raw: [String]) -> [String] {
        var out: [String] = []
        for (i, l) in raw.enumerated() {
            let line = unboxed(l)
            if isSpinner(line), i != raw.count - 1 { continue }
            if !isSpinner(line), isDebris(line) { continue }
            if line.isEmpty, out.last?.isEmpty ?? true { continue }
            if line == out.last { continue }
            out.append(line)
        }
        if out.last?.isEmpty == true { out.removeLast() }
        return out
    }

    /// FIX-G (P23): the grid's lines, after the stream's older ones when the TUI is on the alternate screen (its grid keeps
    /// no history) and the grid has fewer than `n`. The stream's tail that draws the grid's rows again is cut: walking back from its
    /// end, every line the grid has, with at most `gap` other lines between two of them (rows the stream read broken).
    /// ponytail: a seam by equal lines; a screen with none of the stream's lines falls back to dropping as many lines
    static func withHistory(grid: [String], raw: Data, lines n: Int, gap: Int = 3) -> [String] {
        guard grid.count < n, onAlternateScreen(raw) else { return grid }
        let s = lines(raw), seen = Set(grid.filter { !$0.isEmpty })
        var cut: Int?, misses = 0, j = s.count
        while j > 0, misses <= gap {
            j -= 1
            if seen.contains(s[j]) { cut = j; misses = 0 } else if !s[j].isEmpty { misses += 1 }
        }
        let older = s.prefix(cut ?? max(0, s.count - grid.count))
        var out = Array(older.suffix(n - grid.count))
        if out.last?.isEmpty == true, grid.first?.isEmpty ?? true { out.removeLast() }
        return out + grid
    }

    /// The stream left the terminal on the alternate screen: its last `CSI ? 1049/1047/47 h` comes after its last `l`.
    static func onAlternateScreen(_ raw: Data) -> Bool {
        func last(_ c: Character) -> Int {
            ["1049", "1047", "47"].compactMap { raw.range(of: Data("\u{1B}[?\($0)\(c)".utf8), options: .backwards)?.lowerBound }.max() ?? -1
        }
        let on = last("h")
        return on >= 0 && on > last("l")
    }

    /// Box-drawing and block characters become spaces; a line that had any is trimmed both sides, else only at its end.
    static func unboxed(_ l: String) -> String {
        var boxed = false, v = String.UnicodeScalarView()
        for sc in l.unicodeScalars {
            if (0x2500...0x259F).contains(sc.value) { boxed = true; v.append(" ") } else { v.append(sc) }
        }
        let s = String(v)
        if boxed { return s.trimmingCharacters(in: .whitespaces) }
        var t = Substring(s); while t.last?.isWhitespace == true { t = t.dropLast() }
        return String(t)
    }

    private static let spinnerGlyphs: Set<Character> = ["✻", "✶", "✳", "✢", "✽", "·", "*", "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    /// FIX-F P10: what a spinner leaves on a line of its own: glyphs and single letters only (`✶`, `✢ C n`, `x`), one word
    /// ending in `…` (`Channeling…`), or its counter (`15s · ↓ 798 tokens)`).
    /// ponytail: a real one-character line (a lone `}`) goes too; `check` reads agents, not files
    static func isDebris(_ l: String) -> Bool {
        let words = l.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return false }
        let bare = words.filter { !($0.count == 1 && $0.first.map(spinnerGlyphs.contains) == true) }
        // single letters with a glyph (`✢ C n`) or alone (`x`); `a b` with no glyph is text
        if bare.allSatisfy({ $0.count == 1 }), bare.count < words.count || words.count == 1 { return true }
        if bare.count == 1, bare[0].hasSuffix("…") { return true }
        return l.wholeMatch(of: /\s*\(?\s*(\d+[hms]\s*)+·\s*[↑↓]\s*[\d.,]+k?\s*tokens?\s*\)?\s*/) != nil
    }

    /// `✻ Wandering… (20s · esc to interrupt)`: a spinner glyph, then a word ending in `…`.
    static func isSpinner(_ l: String) -> Bool {
        let t = l.drop { $0 == " " }
        guard let f = t.first, spinnerGlyphs.contains(f) else { return false }
        return t.contains("…")
    }
}
