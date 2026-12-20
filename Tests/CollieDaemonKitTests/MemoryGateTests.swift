import Testing
@testable import CollieDaemonKit

/// The owner's `on` gate (spec 2026-12-20, 4.5 and 10): six criteria, a pure function of the old and new numbers.
@Suite struct MemoryGateTests {
    private let old = MemoryGate.Numbers(precision: 0.168, coverage: 0.393, silence: 0.10, bytesPerRequest: 1_000, p95ms: 0, captureRate: 0.69)
    /// Passes every criterion with room to spare.
    private var good: MemoryGate.Numbers {
        .init(precision: 0.388, coverage: 0.5, silence: 0.9, bytesPerRequest: 900, p95ms: 120, captureRate: 0.9)
    }
    private func verdict(_ edit: (inout MemoryGate.Numbers) -> Void) -> MemoryGate.Verdict {
        var n = good; edit(&n)
        return MemoryGate.evaluate(old: old, new: n)
    }

    @Test func allSixPass() {
        let v = verdict { _ in }
        #expect(v.passed && v.criteria.count == 6 && v.criteria.allSatisfy(\.pass))
    }

    @Test func eachOneFailingAloneFailsTheVerdict() {
        let cases: [(String, (inout MemoryGate.Numbers) -> Void)] = [
            ("coverage", { $0.coverage = 0.3 }), ("precision", { $0.precision = 0.2 }), ("silence", { $0.silence = 0.3 }),
            ("bytes", { $0.bytesPerRequest = 1_001 }), ("p95", { $0.p95ms = 301 }), ("capture", { $0.captureRate = 0.849 })]
        for (name, edit) in cases {
            let v = verdict(edit)
            #expect(!v.passed, "\(name)")
            #expect(v.criteria.filter { !$0.pass }.map(\.name) == [name], "\(name): \(v.criteria)")
        }
    }

    @Test func boundaries() {
        #expect(verdict { $0.coverage = 0.393 }.passed)
        #expect(!verdict { $0.coverage = 0.392 }.passed)
        #expect(verdict { $0.coverage = 11.0 / 28.0 }.passed, "today's own 11/28 rounds to 0.393")
        #expect(verdict { $0.precision = 0.30 }.passed && !verdict { $0.precision = 0.299 }.passed)
        #expect(verdict { $0.silence = 0.40 }.passed && !verdict { $0.silence = 0.399 }.passed)
        #expect(verdict { $0.bytesPerRequest = 1_000 }.passed)
        #expect(verdict { $0.p95ms = 300 }.passed)
        #expect(verdict { $0.captureRate = 0.85 }.passed && !verdict { $0.captureRate = 0.849 }.passed, "absolute 0.85, not relative to the baseline")
    }

    @Test func captureNotMeasuredYetFailsAndSaysSo() {
        var n = good; n.captureRate = nil
        let v = MemoryGate.evaluate(old: old, new: n)
        #expect(!v.passed && v.criteria.filter { !$0.pass }.map(\.name) == ["capture"])
        #expect(v.rendered.contains("não medido ainda"))
    }

    @Test func captureRateIsSavedOverSaid() {
        #expect(MemoryGate.captureRate([(said: 4, saved: 1), (said: 2, saved: 2)]) == 0.5)
        #expect(MemoryGate.captureRate([(said: 1, saved: 3)]) == 1, "never above 1")
        #expect(MemoryGate.captureRate([]) == nil)
    }

    @Test func renderPrintsSixLines() {
        let lines = verdict { _ in }.rendered.split(separator: "\n")
        #expect(lines.count == 7 && lines[0].hasPrefix("gate:") && lines.dropFirst().allSatisfy { $0.contains("ok") })
    }
}
