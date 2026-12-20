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
        // live: the frame the next one is compared with; shown: the screen's rows as last read
        var history: [Row] = [], live: [Row] = [], liveTop = 0, shown: [Row] = [], shownTop = -1, at = 0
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
            if frozen.isEmpty, cut < bytes.count, shown.allSatisfy({ $0.text.isEmpty }) { continue }
            for r in gone(live, now: frozen + shown) where r.text.isEmpty || !history.suffix(t.rows).contains(where: { $0.text == r.text }) {
                history.append(r)
            }
            history += frozen
            live = shown; liveTop = top
        }
        withExtendedLifetime(sink) {}
        var out: [String] = []
        for r in history + live { if r.wrapped, !out.isEmpty { out[out.count - 1] += r.text } else { out.append(r.text) } }
        while out.last?.isEmpty == true { out.removeLast() }
        return out
    }

    struct Row: Equatable { var text: String, wrapped: Bool }

    /// The rows of the last frame `prev` that are not in `now` (the same grid rows read again, any that scrolled out
    /// first): those above where `now` starts in `prev` when the TUI moved its frame up; else every non-empty row whose text
    /// `now` has nowhere and that did not grow on its own row (a line still being written).
    /// ponytail: the frame's move found by its first 4 non-empty rows; a frame not moved whole falls back to text matching
    static func gone(_ prev: [Row], now: [Row]) -> [Row] {
        guard !prev.isEmpty else { return [] }
        guard let a = now.firstIndex(where: { !$0.text.isEmpty }) else { return prev }
        for d in 0..<prev.count {
            let l = min(4, prev.count - d - a, now.count - a)
            guard l > 0 else { break }
            if (0..<l).allSatisfy({ prev[d + a + $0].text == now[a + $0].text }) { return Array(prev[..<d]) }
        }
        let texts = Set(now.map(\.text))
        return prev.indices.filter { k in
            let r = prev[k].text
            return !r.isEmpty && !texts.contains(r) && !(k < now.count && now[k].text.hasPrefix(r))
        }.map { prev[$0] }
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
