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
    public static func transcript(_ data: Data, cols: Int, rows: Int) -> [String] {
        // ponytail: the current buffer only; a TUI on the alternate screen shows its screen, no history (as a real terminal)
        var out: [String] = feed(data, cols: cols, rows: rows, scrollback: 10_000) { t in
            var out: [String] = [], row = t.buffer.totalLinesTrimmed
            while let l = t.getScrollInvariantLine(row: row) {
                if l.isWrapped, !out.isEmpty { out[out.count - 1] += text(l) } else { out.append(text(l)) }
                row += 1
            }
            return out
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out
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
