import Testing
import Foundation
import CollieCore
import CollieProtocol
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
