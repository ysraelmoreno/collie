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
        // back on the main screen: the same history
        expectHistory(check(raw + "\u{1B}[?1049l", lines: 200), "1049l")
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

/// FIX-H (watch 3 P29, P30): Claude's fullscreen TUI on the alternate screen, each frame in a synchronized update drawn
/// as a diff of the one before (a row's kept cells skipped with cursor-forward), the conversation scrolled by the TUI
/// itself (rows rewritten one up), a spinner and a token counter under it. The history above the screen is the grid's
/// too: words whole, no spinner debris, each line once.
@Suite struct CheckFullscreenHistoryTests {
    private let rows = 24, cols = 80
    private static let templates = [
        "⏺ Confirmado: a cópia do projeto já tem o mapa conectado no seu canvas",
        "⏺ Conferido: a cópia do projeto já tem a lista conectada ao seu canvas",
        "  apaga tudo que não está no caminho, num fio só e as estatísticas",
        "  os últimos comandos levam à aba Comandos e ao mapa conectado",
    ]
    static func said(_ i: Int) -> String { "\(templates[i % templates.count]) #\(i)" }

    /// Each row: its kept cells skipped with `CSI n C`, the rest written, `CSI K` when the old row was longer.
    private func diff(_ a: [String], _ b: [String]) -> String {
        var s = ""
        for r in 0..<rows where a[r] != b[r] {
            let x = Array(a[r]), y = Array(b[r])
            s += "\u{1B}[\(r + 1);1H"
            var skip = 0
            for (c, ch) in y.enumerated() {
                if c < x.count, x[c] == ch { skip += 1; continue }
                if skip > 0 { s += "\u{1B}[\(skip)C"; skip = 0 }
                s += "\u{1B}[1m" + String(ch) + "\u{1B}[22m"
            }
            if x.count > y.count { s += (skip > 0 ? "\u{1B}[\(skip)C" : "") + "\u{1B}[K" }
        }
        return s
    }
    private func frame(_ i: Int, header: Bool) -> [String] {
        var f = [String](repeating: "", count: rows)
        let top = header ? 1 : 0, body = rows - 4 - top
        if header { f[0] = "Claude Code · ~/projeto" }
        for (k, j) in (max(1, i - body + 1)...i).enumerated() { f[top + k] = Self.said(j) }
        f[rows - 3] = "✻ \(400 + i)"
        f[rows - 2] = "\(i)s · ↓ \(i * 3) tokens)"
        f[rows - 1] = "> "
        return f
    }
    private func claude(_ n: Int, header: Bool = false) -> String {
        var s = "\u{1B}[?1049h\u{1B}[2J\u{1B}[H", last = [String](repeating: "", count: rows)
        for i in 1...n {
            let f = frame(i, header: header)
            s += "\u{1B}[?2026h" + diff(last, f) + "\u{1B}[?2026l"
            last = f
        }
        return s
    }
    private func check(_ raw: String, lines: Int) -> [String] {
        let d = Data(raw.utf8)
        let out = CommandRouter.checkTail(d, evicted: false, lines: lines, rendered: ScreenRenderer.transcript(d, cols: cols, rows: rows)).text
        return out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    @Test func theHistoryKeepsTheWordsADiffRedrawSkipped() {
        for header in [false, true] {
            let said = check(claude(300, header: header), lines: 3000).filter { $0.contains("#") }
            let want = (1...300).map(Self.said)
            #expect(said == want, "header \(header): \(said.count) lines, first wrong: \(zip(said, want).first { $0 != $1 }.map { "\($0)" } ?? "-")")
        }
    }
    @Test func noSpinnerOrCounterDebrisInTheHistory() {
        for header in [false, true] {
            let bad = check(claude(300, header: header), lines: 3000).filter { $0.contains("✻") || $0.contains("tokens") || $0.hasPrefix(">") }
            #expect(bad.isEmpty, "header \(header): \(bad.prefix(5))")
        }
    }
    @Test func aLineRedrawnInEveryFrameIsThereOnce() {
        // said(100) is on the screen in 20 frames, the header in all 300
        for header in [false, true] {
            let out = check(claude(300, header: header), lines: 3000).filter { !$0.isEmpty }
            #expect(out.filter { $0 == Self.said(100) }.count == 1, "header \(header)")
            #expect(Set(out).count == out.count, "header \(header): \(out.count - Set(out).count) repeated")
        }
    }
    @Test func linesNIsNRealLines() {
        #expect(check(claude(300), lines: 200) == (101...300).map(Self.said))
        #expect(check(claude(300), lines: 5) == (296...300).map(Self.said))
    }
    @Test func theScreenIsTheLastFrame() {
        let screen = ScreenRenderer.render(Data(claude(300).utf8), cols: cols, rows: rows)
        #expect(screen == frame(300, header: false).joined(separator: "\n"), "\(screen)")
    }
}
