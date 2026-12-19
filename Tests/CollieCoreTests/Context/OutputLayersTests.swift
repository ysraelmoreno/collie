import Testing
import Foundation
import CollieProtocol
@testable import CollieCore

@Suite struct OutputLayersTests {
    private func lines(_ n: Int, _ f: (Int) -> String = { "line \($0) of the output" }) -> String { (1...n).map(f).joined(separator: "\n") }

    @Test func shortTextIsItsOwnSummary() {
        let l = OutputLayers.build("one\ntwo", summaryBytes: 100)
        #expect(l.summary == "one\ntwo")
        #expect(l.full == "one\ntwo")
    }
    @Test func summaryStaysInBudgetAtLineBoundaryAndSaysWhatWasOmitted() {
        let l = OutputLayers.build(lines(100), summaryBytes: 300)
        #expect(l.summary.utf8.count <= 300)
        #expect(l.summary.hasPrefix("line 1 of the output\nline 2"))
        let last = l.summary.split(separator: "\n").last!
        #expect(last.hasPrefix("…"))
        #expect(last.contains("linhas") || last.contains("lines"))
        for s in l.summary.split(separator: "\n").dropLast() { #expect(s.hasPrefix("line ") && s.hasSuffix("the output")) }
    }
    @Test func longLinesNeverPassTheBudget() {
        let l = OutputLayers.build(lines(5) { _ in String(repeating: "x", count: 5000) }, summaryBytes: 400)
        #expect(l.summary.utf8.count <= 400)
        #expect(!l.summary.isEmpty)
    }
    @Test func hugeTextCapsFullWithMarker() {
        let l = OutputLayers.build(String(repeating: "abcdefghi\n", count: 30_000), summaryBytes: 500)   // 300 KB
        #expect(l.full.utf8.count <= StoredResult.fullMaxBytes)
        #expect(l.full.hasSuffix(StoredResult.cutMarker))
    }
    @Test func emptyAndSingleLineDoNotBreak() {
        #expect(OutputLayers.build("", summaryBytes: 50).summary == "")
        let l = OutputLayers.build("only", summaryBytes: 50)
        #expect(l.summary == "only" && l.index == ["only"])
    }
    @Test func cutNeverSplitsAScalar() {
        let l = OutputLayers.build(String(repeating: "é🙂", count: 400), summaryBytes: 101)
        #expect(l.summary.utf8.count <= 101)
        #expect(!l.summary.isEmpty)
    }
    @Test func indexPicksTitlesIdsPathsAndKeyValues() {
        let t = """
        # Memories
        some prose that is not interesting at all
        a1b2c3d4  pitfall  keep the lock short
        see Sources/CollieCore/Work.swift for it
        status: running
        more prose
        """
        let idx = OutputLayers.build(t, summaryBytes: 50).index
        #expect(idx.contains("# Memories"))
        #expect(idx.contains { $0.contains("a1b2c3d4") })
        #expect(idx.contains { $0.contains("Sources/CollieCore/Work.swift") })
        #expect(idx.contains("status: running"))
        #expect(!idx.contains("more prose"))
    }
    @Test func indexFallsBackToFirstLinesAndIsBounded() {
        let idx = OutputLayers.build(lines(30) { "just words number \($0)" }, summaryBytes: 50).index
        #expect(idx.count == 10 && idx.first == "just words number 1")
        #expect(OutputLayers.build(lines(200) { "key\($0): value" }, summaryBytes: 50).index.count == 40)
        #expect(OutputLayers.build("# " + String(repeating: "t", count: 500), summaryBytes: 50).index[0].utf8.count <= 120)
    }
    @Test func sanitizeKeepsLinesDropsHiddenText() {
        let dirty = "ok\u{202E}evil\u{200B}\nsecond\u{1B}[31m line\r\n\tthird\u{7}"
        let c = OutputLayers.sanitize(dirty)
        #expect(!c.unicodeScalars.contains { $0.properties.generalCategory == .format })
        #expect(!c.unicodeScalars.contains { $0.value == 0x1B || $0.value == 7 || $0.value == 0x0D })
        #expect(c.split(separator: "\n").count == 3)
        #expect(c.contains("\tthird"))
        #expect(OutputLayers.build(dirty, summaryBytes: 500).full == c)
    }
    @Test func footerIsFixedAndNamesTheRef() {
        let f = OutputLayers.footer(ref: ResultRef(id: "r-1a2b3c4d"))
        #expect(f.hasPrefix("…"))
        #expect(f.contains("collie result get r-1a2b3c4d"))
        #expect(f.contains("(index | summary | full)"))
    }
    @Test func isDeterministic() {
        let t = lines(80)
        #expect(OutputLayers.build(t, summaryBytes: 300) == OutputLayers.build(t, summaryBytes: 300))
    }

    // R1: a terminal's scrollback has its newest lines at the end; `tail` keeps those.
    @Test func tailSummaryKeepsTheNewestLines() {
        let l = OutputLayers.build(lines(200), summaryBytes: 300, tail: true)
        #expect(l.summary.utf8.count <= 300)
        let ls = l.summary.split(separator: "\n")
        #expect(ls.first?.hasPrefix("…") == true)
        #expect(ls.last == "line 200 of the output")
        for s in ls.dropFirst() { #expect(s.hasPrefix("line ") && s.hasSuffix("the output")) }
        #expect(OutputLayers.tailSources == ["check"])
    }
    @Test func tailWithOneHugeLineKeepsItsEnd() {
        let l = OutputLayers.build("head\n" + String(repeating: "x", count: 5000) + "END", summaryBytes: 400, tail: true)
        #expect(l.summary.utf8.count <= 400 && l.summary.hasSuffix("END"))
    }
    // R3: a machine caller (the `collie_run` sandbox) asks for the plain data of a wrappable read (D3).
    @Test func machineArgsAskForJSONOnlyOnWrappableReads() {
        let a: [String: JSONValue] = ["lot": .string("L")]
        #expect(OutputLayers.machineArgs("lot.board", a) == ["lot": .string("L"), "json": .bool(true)])
        #expect(OutputLayers.machineArgs("lot.post", a) == a)
    }
}
