import Foundation

/// The `on` gate of the memory engine (spec 2026-12-20, 4.5 and 10), decided by the owner: coverage ≥ 0.393 (today's),
/// precision ≥ 0.30, silence ≥ 0.40, bytes per request ≤ today's, `recall` p95 ≤ 300 ms, capture rate ≥ 0.85 (revised 2026-12-20: the measured baseline is 0.69, so 2× was unreachable).
/// Pure: numbers in, verdict out. Ratios are compared at three decimals, as they are reported (11/28 is the 0.393).
enum MemoryGate {
    struct Numbers: Equatable {
        var precision: Double, coverage: Double, silence: Double
        var bytesPerRequest: Int, p95ms: Double
        /// nil: only live use (shadow) measures it for the new engine.
        var captureRate: Double?
    }

    struct Criterion: Equatable {
        var name: String, value: Double?, threshold: Double, pass: Bool
        /// `≥`, `≤` or `>`, as the criterion reads.
        var op: String
    }

    struct Verdict: Equatable {
        var criteria: [Criterion]
        var passed: Bool { criteria.allSatisfy(\.pass) }
        var rendered: String {
            let rows = criteria.map { c in
                "  " + c.name.padding(toLength: 10, withPad: " ", startingAt: 0)
                    + (c.value.map { String(format: "%.3f %@ %.3f ", $0, c.op, c.threshold) + (c.pass ? "ok" : "FALHA") }
                        ?? String(format: "não medido ainda (%@ %.3f)", c.op, c.threshold))
            }
            return (["gate: \(passed ? "passa" : "não passa")"] + rows).joined(separator: "\n")
        }
    }

    static let minCoverage = 0.393, minPrecision = 0.30, minSilence = 0.40, maxP95ms = 300.0

    static func evaluate(old: Numbers, new: Numbers) -> Verdict {
        func r(_ x: Double) -> Double { (x * 1_000).rounded() / 1_000 }
        func atLeast(_ n: String, _ v: Double, _ t: Double) -> Criterion { .init(name: n, value: v, threshold: t, pass: r(v) >= r(t), op: "≥") }
        func atMost(_ n: String, _ v: Double, _ t: Double) -> Criterion { .init(name: n, value: v, threshold: t, pass: v <= t, op: "≤") }
        let capture = Criterion(name: "capture", value: new.captureRate, threshold: 0.85,
                                pass: new.captureRate.map { r($0) >= r(0.85) } ?? false, op: "≥")
        return Verdict(criteria: [
            atLeast("coverage", new.coverage, minCoverage), atLeast("precision", new.precision, minPrecision),
            atLeast("silence", new.silence, minSilence),
            atMost("bytes", Double(new.bytesPerRequest), Double(old.bytesPerRequest)),
            atMost("p95", new.p95ms, maxP95ms), capture])
    }

    /// Decisions said that became a memory, over decisions said; a case never counts above what was said.
    static func captureRate(_ cases: [(said: Int, saved: Int)]) -> Double? {
        let said = cases.map(\.said).reduce(0, +)
        guard said > 0 else { return nil }
        return Double(cases.map { min($0.saved, $0.said) }.reduce(0, +)) / Double(said)
    }
}
