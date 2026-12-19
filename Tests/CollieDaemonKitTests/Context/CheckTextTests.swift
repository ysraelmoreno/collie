import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieScreen
@testable import CollieDaemonKit

/// P3 (watch 2026-12-19): `check` reads a TUI's rows from its cursor moves, drops spinner frames and box borders before
/// any budget, and a summary cut inside one line says how many bytes went, never "0 lines omitted".
@Suite struct CheckTextTests {
    private func lines(_ s: String) -> [String] { CheckText.lines(Data(s.utf8)) }

    @Test func rowsComeFromCursorMovesAndLineBreaks() {
        #expect(lines("\u{1B}[1;1Hfirst\u{1B}[2;1Hsecond\r\nthird\nfourth\u{1B}[1Bfifth") == ["first", "second", "third", "fourth", "fifth"])
        #expect(lines("spin 1\r\u{1B}[Kspin 2\r\u{1B}[Kready\n") == ["ready"])   // a lone CR then text: the row drawn again
        #expect(lines("a\u{1B}[5Cb\u{1B}]0;title\u{07}") == ["a b"])
    }
    @Test func spinnerFramesAndBoxBordersAreDropped() {
        let raw = "\u{1B}[3;1H✻ Wandering…✶✳✢ 20· Wandering…\u{1B}[4;1H╭──────╮\u{1B}[5;1H│ done │\u{1B}[6;1H╰──────╯\n\n\n\nok\nok\n✻ Thinking… (3s)"
        #expect(lines(raw) == ["done", "", "ok", "✻ Thinking… (3s)"])   // the last spinner line is the state now
        #expect(CheckText.isSpinner("· Herding…") && !CheckText.isSpinner("⏺ Done… really") && !CheckText.isSpinner("plain…"))
    }
    @Test func aStreamWithNoNewlineStillHasLinesSoLinesNMatters() {
        let raw = (1...300).map { "\u{1B}[\($0 % 40 + 1);1Hrow \($0)" }.joined()
        let all = lines(raw)
        #expect(all.count == 300 && all.last == "row 300")
        #expect(all.suffix(40) != all.suffix(5))
    }
    @Test func aSummaryCutInsideOneLineCountsBytes() {
        let one = String(repeating: "x", count: 155_000)
        for tail in [true, false] {
            let s = OutputLayers.build(one, summaryBytes: 6_000, tail: tail).summary
            #expect(s.utf8.count <= 6_000)
            #expect(!s.contains("0 lines omitted") && !s.contains("0 linhas omitidas"), "\(s.prefix(80))")
            #expect(s.contains("bytes omitted") || s.contains("bytes omitidos"), "\(s.suffix(80))")
        }
        let many = (1...400).map { "line \($0) of output" }.joined(separator: "\n")
        let s = OutputLayers.build(many, summaryBytes: 2_000, tail: true).summary
        #expect(s.hasPrefix("… ") && (s.contains("lines omitted (") || s.contains("linhas omitidas (")), "\(s.prefix(80))")
    }
}

/// `check --lines N` on a stream drawn with cursor moves, never a `\n` (the 155 KB one-line stream of the watch).
@Suite struct CheckLinesTests {
    @Test func linesNChangesTheOutputOfACursorDrawnStream() {
        let raw = Data(((1...60).map { "\u{1B}[\($0 % 20 + 1);1Hrow \($0)" }.joined() + "\u{1B}[21;1Hrows-end").utf8)
        let five = CommandRouter.checkTail(raw, evicted: false, lines: 5).text, forty = CommandRouter.checkTail(raw, evicted: false, lines: 40).text
        #expect(five == "row 57\nrow 58\nrow 59\nrow 60\nrows-end", "\(five)")
        #expect(forty.split(separator: "\n").count == 40 && forty.hasPrefix("row 22\n"), "\(forty)")
        #expect(CommandRouter.checkTail(raw, evicted: true, lines: 100).truncated && !CommandRouter.checkTail(raw, evicted: true, lines: 5).truncated)
    }
}

/// FIX-F (watch 2 P13, P10, P11): `check` reads its text off a rendered grid with scrollback, so a TUI's in-place redraws
/// (cursor moves over cells kept from the last frame) keep their words; debris lines go; `--screen` has no NUL.
@Suite struct CheckGridTests {
    private func check(_ raw: String, lines: Int = 200, cols: Int = 80, rows: Int = 24) -> String {
        let d = Data(raw.utf8)
        return CommandRouter.checkTail(d, evicted: false, lines: lines, rendered: ScreenRenderer.transcript(d, cols: cols, rows: rows)).text
    }

    // A Claude TUI frame, then a diff redraw: only changed cells are written, cursor-forward skips the kept ones, SGR between
    @Test func aRedrawThatSkipsKeptCellsKeepsTheWords() {
        let frame = "\u{1B}[2J\u{1B}[H• buffers limites, amostrador abaixo de 1% de um núcleo\r\n  se o collied cair ou travar\r\n\r\n✻ Spinning… (3s)"
        let diff = "\u{1B}[1;3H\u{1B}[1mbuffers\u{1B}[22m \u{1B}[38;5;246mlimi\u{1B}[39m\u{1B}[2Cs, amostrador abaixo de 1% d\u{1B}[1C um"
            + "\u{1B}[2;16Hc\u{1B}[2Cr\u{1B}[4;1H\u{1B}[2K✻ Channeling… (4s)\u{1B}[3;1H"
        let out = check(frame + diff)
        #expect(out.contains("• buffers limites, amostrador abaixo de 1% de um núcleo"), "\(out)")
        #expect(out.contains("se o collied cair ou travar"), "\(out)")
        #expect(!out.contains("limi s") && !out.contains("d  um") && !out.contains("c ir") && !out.contains("Spinning"), "\(out)")
    }
    @Test func eraseInLineErasesOnlyWhatItSays() {
        let out = check("keep this tail\u{1B}[1;5H\u{1B}[0K\r\nwhole line\u{1B}[2K\r\nhead cut\u{1B}[3;5H\u{1B}[1K")
        #expect(out == "keep\n\n     cut", "\(out)")   // EL0 from col 5, EL2 the row, EL1 up to col 5
    }
    @Test func scrolledOutputAndWrappedLinesStayLines() {
        let long = String(repeating: "word ", count: 30)   // 150 columns: wraps on 80
        let out = check((1...60).map { "line \($0)" }.joined(separator: "\r\n") + "\r\n" + long)
        let ls = out.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(ls.count == 61 && ls.first == "line 1" && ls.last == Substring(long.trimmingCharacters(in: .whitespaces)), "\(out)")
        #expect(check((1...60).map { "line \($0)" }.joined(separator: "\r\n"), lines: 5) == "line 56\nline 57\nline 58\nline 59\nline 60")
    }
    @Test func debrisLinesAreDropped() {
        let raw = ["real text", "✶", "✳", " ✢", "Spinning…", "  Channeling…", "15s · ↓ 798 tokens)", "(2m 3s · ↑ 1.2k tokens)", "✢ C n", "x",
                   "ok", "  ⎿  Done", "1.", "✻ Thinking… (3s)"]
        #expect(CheckText.clean(raw) == ["real text", "ok", "  ⎿  Done", "1.", "✻ Thinking… (3s)"])
    }
    @Test func theScreenHasNoNulBytes() {
        let s = ScreenRenderer.render(Data("你好 wide\u{1B}[1;30Hgap\u{1B}[3;5Hx\u{1B}[5;1H\u{1B}[@y".utf8), cols: 40, rows: 6)
        #expect(!s.unicodeScalars.contains { $0.value == 0 }, "\(s.debugDescription)")
        #expect(s.contains("你好 wide") && s.contains("gap"), "\(s.debugDescription)")
        #expect(!ScreenRenderer.transcript(Data("你好\u{1B}[1;30Hz".utf8), cols: 40, rows: 6).joined().unicodeScalars.contains { $0.value == 0 })
    }
}
