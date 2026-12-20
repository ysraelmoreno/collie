import Foundation
import SwiftTerm

/// A terminal's output replayed into a headless emulator of its size: the screen as it is drawn now.
public enum ScreenRenderer {
    /// Rows right-trimmed, trailing blank rows dropped.
    public static func render(_ data: Data, cols: Int, rows: Int) -> String {
        var lines = feed(data, cols: cols, rows: rows, scrollback: 0) { t in (0..<t.rows).map { t.getLine(row: $0).map(text) ?? "" } }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// FIX-F (P13): `check`'s text. The scrolled-out lines then the screen, as the grid holds them after every redraw (a
    /// cursor move over kept cells keeps them), a row wrapped from the one above joined to it; trailing blank rows dropped.
    /// FIX-G (P23): `CSI 3J` (erase scrollback) is not honored here. Claude clears with `CSI 2J CSI 3J CSI H` and draws its
    /// frame again, so honoring it left one screen and no history; the rows that scrolled off stay.
    /// FIX-H (P29, P30): the alternate-screen switches are not honored either, so a fullscreen TUI draws on the one grid
    /// with scrollback, and the grid is read at every frame boundary (`CSI 2J`, `CSI H`, `CSI ?2026h`): a row the TUI
    /// scrolled off itself (its frame rewritten one row up) or replaced goes to the history with the text the grid had, so
    /// the history is rendered like the screen (words whole) and a row redrawn in many frames is there once.
    public static func transcript(_ data: Data, cols: Int, rows: Int) -> [String] {
        let (bytes, cuts) = forTranscript(data)
        let sink = Sink()
        let t = Terminal(delegate: sink, options: TerminalOptions(cols: max(cols, 2), rows: max(rows, 1), scrollback: 10_000))
        // live: the frame the next one is compared with; shown: the screen's rows as last read; held: rows that vanished
        // under a row still on the screen, keyed by its text, to follow it into the history (FIX-J P32)
        var history: [Row] = [], live: [Row] = [], liveTop = 0, shown: [Row] = [], shownTop = -1, at = 0, cleared = false
        var held: [String: [Row]] = [:], heldOrder: [String] = []
        func keep(_ r: Row) { history.append(r); held.removeValue(forKey: r.text)?.forEach(keep) }
        func read(_ r: Range<Int>) -> [Row] { r.compactMap { t.getScrollInvariantLine(row: $0).map { Row(text: text($0), wrapped: $0.isWrapped) } } }
        for cut in cuts + [bytes.count] where cut > at || cut == bytes.count {
            t.feed(buffer: bytes[at..<cut]); at = cut
            let trimmed = t.buffer.totalLinesTrimmed, top = t.buffer.yDisp + trimmed, dirty = t.getUpdateRange()
            t.clearUpdateRange()
            if top == shownTop, shown.count == t.rows {
                // the grid did not scroll: only its changed rows are read again (most frames move a spinner)
                if let d = dirty {
                    let lo = max(0, min(d.startY, t.rows - 1)), hi = max(lo, min(d.endY, t.rows - 1))
                    shown.replaceSubrange(lo...hi, with: read((top + lo)..<(top + hi + 1)))
                } else if cut < bytes.count { continue }
            } else { shown = read(top..<(top + t.rows)); shownTop = top }
            let frozen = read(min(max(liveTop, trimmed), top)..<top)
            // a screen cleared between two frames: the frame before stays the one to compare with
            if frozen.isEmpty, cut < bytes.count, shown.allSatisfy({ $0.text.isEmpty }) { cleared = true; continue }
            // FIX-J (P35): the view scrolled back (Claude shows `Jump to bottom`): old rows shown again, not history; the
            // frame at the bottom stays the one to compare with, and the screen part if the view ends scrolled back
            if frozen.isEmpty, shown.contains(where: { $0.text.contains(Self.scrolledBack) }) { continue }
            for (r, under) in gone(live, now: frozen + shown, afterClear: cleared) {
                if !r.text.isEmpty, history.suffix(t.rows).contains(where: { $0.text == r.text }) {
                    held.removeValue(forKey: r.text)?.forEach(keep)   // a redraw: what it held still follows it
                } else if let u = under { if held[u] == nil { heldOrder.append(u) }; held[u, default: []].append(r) } else { keep(r) }
            }
            for (r, c) in zip(frozen, chrome(frozen)) where !c { keep(r) }
            live = shown; liveTop = top; cleared = false
        }
        withExtendedLifetime(sink) {}
        // rows still held: after their row on the screen, or (that row changed) at the end of the history
        let tail = live.flatMap { [$0] + (held.removeValue(forKey: $0.text) ?? []) }
        var out: [String] = []
        for r in history + heldOrder.flatMap({ held.removeValue(forKey: $0) ?? [] }) + tail { if r.wrapped, !out.isEmpty { out[out.count - 1] += r.text } else { out.append(r.text) } }
        while out.last?.isEmpty == true { out.removeLast() }
        return out
    }

    struct Row: Equatable { var text: String, wrapped: Bool }
    /// Claude's fullscreen overlay while its view is scrolled back: `Jump to bottom (click) ↓`.
    static let scrolledBack = "Jump to bottom"

    /// FIX-J (P32, P34): a row of Claude's live region, never history (the screen part still shows it): a tool's status
    /// while it runs (`⏺ Running 1 shell command…`, `Calling collie…`), the queued-message hint, the key hints, the mode
    /// footer (`⏵⏵ auto mode on`, `⏸ plan mode on`, a label written over it included) and its `N shells`.
    /// ponytail: Claude Code's English strings; a reply row that is one capitalized `-ing` phrase ending in `…` goes too
    public static func isChrome(_ l: String) -> Bool {
        // plain string checks: a Regex per row per frame made the replay 6x slower
        let t = l.drop { $0 == " " || $0 == "⏺" }
        guard let f = t.first else { return false }
        if f == "⏵" || f == "⏸" { return true }
        if t.last == "…", t.firstIndex(of: "…") == t.index(before: t.endIndex), f.isUppercase,
           let w = t.split(separator: " ").first?.prefix { $0.isLetter }, w.hasSuffix("ing") { return true }
        if chromeHints.contains(where: { l.contains($0) }) { return true }
        if let r = l.range(of: "← "), l[r.upperBound...].drop(while: \.isNumber).hasPrefix(" agent") { return true }
        // `3 shells`, `· 2 background shells` at the end of the footer
        guard l.hasSuffix("shell") || l.hasSuffix("shells") else { return false }
        let n = l.split(separator: " ").reversed().drop { $0.hasPrefix("shell") || $0 == "background" }.first
        return n?.allSatisfy(\.isNumber) == true && (l.split(separator: " ").count <= 3 || l.contains("· "))
    }
    private static let chromeHints = ["esc to interrupt", "shift+tab to cycle", "ctrl+enter to send", "Press up to edit queued", "ctrl+b to run in background"]

    /// Which rows are chrome: `isChrome`, or a `⎿` line under a chrome row (the command of a tool still running).
    static func chrome(_ rows: [Row]) -> [Bool] {
        var last = false
        return rows.map { r in
            let t = r.text.drop { $0 == " " }
            let c = isChrome(r.text) || (last && t.hasPrefix("⎿"))
            if !t.isEmpty { last = c }
            return c
        }
    }

    /// The rows of the last frame `prev` that are not in `now` (the same grid rows read again, any that scrolled out
    /// first), chrome out, each with the text of the row still on the screen it goes after, if any: those above where
    /// `now` starts in `prev` when the TUI moved its frame up; else every non-empty row whose text `now` has nowhere and
    /// that did not grow on its own row (a line still being written). FIX-J (P32): there a row under one still on the
    /// screen that moved (not a pinned header) vanished in place, so it follows that row, which leaves later. P33: right
    /// after a clear, a row whose words are all in `now` is the same text wrapped again (a resume's reprint): dropped.
    /// ponytail: the frame's move found by its first 4 non-empty rows; a frame not moved whole falls back to text matching
    static func gone(_ prev: [Row], now: [Row], afterClear: Bool = false) -> [(row: Row, under: String?)] {
        guard !prev.isEmpty else { return [] }
        // the top `n` rows of `prev`, chrome out (classified only when they leave: most frames none do)
        func top(_ n: Int) -> [(row: Row, under: String?)] { zip(prev[..<n], chrome(Array(prev[..<n]))).filter { !$1 }.map { ($0.0, nil) } }
        guard let a = now.firstIndex(where: { !$0.text.isEmpty }) else { return top(prev.count) }
        for d in 0..<prev.count {
            let l = min(4, prev.count - d - a, now.count - a)
            guard l > 0 else { break }
            if (0..<l).allSatisfy({ prev[d + a + $0].text == now[a + $0].text }) { return top(d) }
        }
        let isChrome = chrome(prev), texts = Set(now.map(\.text)), words = afterClear ? Set(now.flatMap { $0.text.split(separator: " ") }) : []
        var left: [(row: Row, under: String?)] = [], under: String?
        for (k, r) in prev.enumerated() where !r.text.isEmpty {
            if texts.contains(r.text) || (k < now.count && now[k].text.hasPrefix(r.text)) {
                if !isChrome[k], !(k < now.count && now[k].text == r.text) { under = r.text }
                continue
            }
            if isChrome[k] || (afterClear && r.text.split(separator: " ").allSatisfy(words.contains)) { continue }
            left.append((r, under))
        }
        return left
    }

    /// The bytes with `CSI 3J`, the alternate-screen switches (`CSI ? 1049/1047/47 h/l`) and the synchronized-update ones
    /// (`CSI ? 2026 h/l`: SwiftTerm redraws the whole screen and arms a timer on each) taken out, and the offsets (in those
    /// bytes) of every frame boundary: `CSI 2J`, `CSI H`, `CSI 1;1H`, `CSI ? 2026 h`.
    /// ponytail: a switch sharing its CSI with another mode (`?1049;2004h`) stays; none seen
    static func forTranscript(_ data: Data) -> (bytes: [UInt8], cuts: [Int]) {
        let b = [UInt8](data)
        var out = [UInt8](), cuts: [Int] = [], i = 0
        out.reserveCapacity(b.count)
        while i < b.count {
            guard b[i] == 0x1B, i + 1 < b.count, b[i + 1] == 0x5B else { out.append(b[i]); i += 1; continue }
            var j = i + 2
            while j < b.count, !(0x40...0x7E).contains(b[j]) { j += 1 }
            guard j < b.count else { out.append(contentsOf: b[i...]); break }
            let p = b[(i + 2)..<j], f = b[j]
            func `is`(_ s: String, _ final: UInt8) -> Bool { f == final && p.elementsEqual(s.utf8) }
            let mode = (f == 0x68 || f == 0x6C) ? ["?1049", "?1047", "?47", "?2026"].first { p.elementsEqual($0.utf8) } : nil
            if `is`("2", 0x4A) || `is`("", 0x48) || `is`("1;1", 0x48) || (mode == "?2026" && f == 0x68) { cuts.append(out.count) }
            if mode == nil, !`is`("3", 0x4A) { out.append(contentsOf: b[i...j]) }
            i = j + 1
        }
        return (out, cuts)
    }

    // ponytail: replays the whole in-memory tail (≤ 1 MiB) on every call; a live mirror per terminal if this gets hot
    private static func feed<R>(_ data: Data, cols: Int, rows: Int, scrollback: Int, _ read: (Terminal) -> R) -> R {
        let sink = Sink()
        let t = Terminal(delegate: sink, options: TerminalOptions(cols: max(cols, 2), rows: max(rows, 1), scrollback: scrollback))
        t.feed(byteArray: [UInt8](data))
        return withExtendedLifetime(sink) { read(t) }
    }

    private static func text(_ l: BufferLine) -> String {
        // FIX-F P11: a wide glyph's trailing cell goes, a never-written cell is a space (both are NUL in the grid)
        l.translateToString(trimRight: true, skipNullCellsFollowingWide: true).replacingOccurrences(of: "\0", with: " ")
    }

    /// Replies the emulator would send back (device attributes, cursor reports) go nowhere: the real terminal answered them.
    private final class Sink: TerminalDelegate {
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
    }
}
