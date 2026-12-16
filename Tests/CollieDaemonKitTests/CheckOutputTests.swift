import Testing
import Foundation
@testable import CollieDaemonKit

@Suite struct CheckOutputTests {
    @Test func defaultIsSixtyLines() {
        #expect(CheckOutput.defaultLines == 60)
    }

    @Test func trimsTrailingBlanksOnEachLineAndAtTheEnd() {
        #expect(CheckOutput.trim("a   \nb\t\n\n\n   \n") == "a\nb\n")
    }

    @Test func collapsesRunsOfBlankLines() {
        #expect(CheckOutput.trim("a\n\n\n\nb\n") == "a\n\nb\n")
    }

    @Test func keepsOnlyTheLastOfRepeatedSpinnerOrStatusLines() {
        let raw = "start\n⠋ Working (1s)\n⠙ Working (2s)\n⠹ Working (3s)\n✻ Thinking… 4s\n✽ Thinking… 5s\nend\n"
        #expect(CheckOutput.trim(raw) == "start\n⠹ Working (3s)\n✽ Thinking… 5s\nend\n")
    }

    @Test func keepsIdenticalLinesOnlyOnce() {
        #expect(CheckOutput.trim("x\nsame\nsame\nsame\ny\n") == "x\nsame\ny\n")
    }

    @Test func leavesDistinctLinesAlone() {
        let raw = "line 1 of the build\nCompiling A.swift\nCompiling B.swift\n"
        #expect(CheckOutput.trim(raw) == raw)
    }

    @Test func busyScreenFixtureShrinks() {
        var raw = ""
        for i in 0..<60 { raw += "⠋ Working (\(i)s)" + String(repeating: " ", count: 40) + "\n" + "\n\n" }
        raw += "done\n"
        let out = CheckOutput.trim(raw)
        #expect(out.utf8.count < 100, "\(out.utf8.count) bytes")
    }
}
