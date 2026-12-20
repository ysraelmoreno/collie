import Testing
import Foundation
@testable import CollieDaemonKit
import CollieScreen

/// FIX-G (watch 3 P23): `check --lines N` keeps the history a TUI's full redraws wipe off the grid. Claude's TUI clears
/// with `CSI 2J CSI 3J CSI H` and draws its frame again: the grid replay drops every row that scrolled off (3J), so
/// `check` had only the last screen. The lines above the screen now come from the stream, the screen from the grid.
@Suite struct CheckHistoryTests {
    private let rows = 24, cols = 80
    private func check(_ raw: String, lines: Int) -> [String] {
        let d = Data(raw.utf8)
        let out = CommandRouter.checkTail(d, evicted: false, lines: lines, rendered: ScreenRenderer.transcript(d, cols: cols, rows: rows)).text
        return out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
    /// 300 lines of content, scrolling; every 40 a full redraw of the screen (`clear` before it) and a spinner row
    /// updated in place at the bottom.
    private func tui(clear: String) -> String {
        var s = "", shown: [String] = []
        for i in 1...300 {
            let l = "content line \(i) of the answer"
            s += l + "\r\n"; shown.append(l)
            if i % 40 == 0 {
                s += clear + shown.suffix(rows - 2).joined(separator: "\r\n") + "\r\n"
                s += "\u{1B}[\(rows);1H\u{1B}[2K✻ Spinning… (\(i)s)\u{1B}[\(rows - 1);1H"
                s += "\u{1B}[\(rows);1H\u{1B}[2K✻ Channeling… (\(i + 1)s)\u{1B}[\(rows - 1);1H"
            }
        }
        return s
    }
    private func expectHistory(_ out: [String], _ label: String) {
        let content = out.compactMap { l in l.firstMatch(of: /^content line (\d+) of the answer$/).map { Int($0.1)! } }
        #expect(content.count >= 190, "\(label): \(content.count) content lines of \(out.count)")
        #expect(content == content.sorted() && Set(content).count == content.count, "\(label): out of order or repeated")
        #expect(content.last == 300, "\(label)")
    }

    @Test func linesNKeepsTheHistoryAcrossFullRedraws() {
        for (clear, label) in [("\u{1B}[2J\u{1B}[3J\u{1B}[H", "2J 3J H"), ("\u{1B}[3J\u{1B}[H\u{1B}[2J", "3J H 2J"), ("\u{1B}[H", "H rewrite"), ("\u{1B}[2J\u{1B}[H", "2J H")] {
            expectHistory(check(tui(clear: clear), lines: 200), label)
            // `--screen` is still the screen alone
            let screen = ScreenRenderer.render(Data(tui(clear: clear).utf8), cols: cols, rows: rows).split(separator: "\n", omittingEmptySubsequences: false)
            #expect(screen.count <= rows && screen.contains("content line 300 of the answer"), "\(label): \(screen.count) screen rows")
        }
    }
    @Test func aTuiOnTheAlternateScreenStillHasItsHistory() {
        let raw = (1...300).map { "content line \($0) of the answer\r\n" }.joined() + "\u{1B}[?1049h\u{1B}[H" + (277...300).map { "content line \($0) of the answer" }.joined(separator: "\r\n")
        expectHistory(check(raw, lines: 200), "1049h")
        #expect(check(raw, lines: 5) == (296...300).map { "content line \($0) of the answer" })
        // back on the main screen: its grid has the history, the stream is not read
        #expect(!CheckText.onAlternateScreen(Data((raw + "\u{1B}[?1049l").utf8)) && CheckText.onAlternateScreen(Data(raw.utf8)))
    }
    @Test func theScreenPartKeepsTheRedrawnWords() {
        // the last frame a diff redraw: the stream reads "limi s"; the grid (and so `check`) the whole word
        let raw = tui(clear: "\u{1B}[2J\u{1B}[3J\u{1B}[H") + "buffers limites here\r\n\u{1B}[1Abuffers limi\u{1B}[2Cs here"
        let out = check(raw, lines: 200)
        #expect(out.contains("buffers limites here") && !out.contains { $0.contains("limi s") }, "\(out.suffix(5))")
        expectHistory(out, "diff redraw")
    }
    @Test func aShortStreamIsTheGridAlone() {
        let out = check((1...10).map { "line \($0)" }.joined(separator: "\r\n"), lines: 200)
        #expect(out == (1...10).map { "line \($0)" })
    }
}
