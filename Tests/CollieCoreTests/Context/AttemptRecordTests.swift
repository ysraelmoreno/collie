import Testing
import Foundation
@testable import CollieCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let t1 = Date(timeIntervalSince1970: 1_800_000_042)
private let ident: ContextBudget.Cleaner = { s, _ in s }

@Suite struct AttemptRecordTests {
    func record(_ outcome: String = "failed", failure: String? = "check exited 1") -> AttemptRecord {
        AttemptRecord(work: UUID(), task: "t1", attempt: 2, agent: "cursor", outcome: outcome, failure: failure, stateRef: "/s/w.json",
                      tokensIn: 1200, packet: "0a1b2c3d", packetTokens: 900, injected: ["abcd1234"], store: "repo-key",
                      model: "composer-2.5", startedAt: t0, endedAt: t1)
    }

    @Test func lineRoundTrip() throws {
        let r = record()
        let line = try #require(r.line())
        #expect(!line.contains("\n"))
        #expect(AttemptRecord.lines(line) == [r])
        #expect(line.contains("\"model\":\"composer-2.5\"") && line.contains("\"outcome\":\"failed\""))
    }

    @Test func linesSkipTornAndBlank() throws {
        let a = record("done", failure: nil), b = record()
        let text = try #require(a.line()) + "\n{\"work\":\"torn\n\n" + #require(b.line()) + "\n"
        #expect(AttemptRecord.lines(text) == [a, b])
        #expect(AttemptRecord.lines("").isEmpty)
    }

    @Test func failureCappedAt200BytesWithoutSplittingUTF8() {
        let c = record(failure: String(repeating: "é", count: 150)).clamped(clean: ident)   // 300 B
        #expect(c.failure.map { $0.utf8.count <= 200 && $0.allSatisfy { $0 == "é" } } == true)
        #expect(c.failure?.utf8.count == 200)
    }

    @Test func outcomeOnlyTheFour() {
        #expect(AttemptRecord.Outcome.allCases.map(\.rawValue) == ["done", "failed", "deferred", "rotated"])
        for o in AttemptRecord.Outcome.allCases { #expect(record(o.rawValue).clamped(clean: ident).outcome == o.rawValue) }
        #expect(record("exploded").clamped(clean: ident).outcome == "failed")
    }

    @Test func retentionIsThirtyDays() { #expect(AttemptRecord.retention == 30 * 86_400) }
}

@Suite struct TaskPacketMarkerTests {
    @Test func markerIsEightHexAndStable() {
        let m = TaskPacket.marker("packet text")
        #expect(m.count == 8 && m.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        #expect(TaskPacket.marker("packet text") == m)
        #expect(TaskPacket.marker("packet text.") != m)
        #expect(TaskPacket.marker("") == "811c9dc5")   // FNV-1a offset basis: the empty text
    }
}
