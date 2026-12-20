import Testing
import Foundation
@testable import CollieDaemonKit

private let t0: Double = 1_797_760_800   // 2026-12-20T10:00:00Z

private func call(_ n: Int, window: Int, sidechain: Bool = false) -> LedgerEntry {
    LedgerEntry(at: t0 + Double(n) * 10, session: "a1b2c3d4", agent: "claude", model: "claude-opus-5-5", paddock: "0f0f0f0f", turn: 1,
                input: window, output: 50, cacheRead: 0, cacheWrite: 0, window: window, toolOut: 0, src: "transcript", sidechain: sidechain)
}

private func ctx(_ channel: String, where w: String, source: String = "hook", tokensIn: Int, tokensOut: Int,
                 wrapped: Bool = false, budgetOn: Bool = true) -> ContextMetrics.Entry {
    ContextMetrics.Entry(at: t0, channel: channel, where: w, source: source, agent: "claude", model: "claude-opus-5-5", paddock: "0f0f0f0f",
                         bytesIn: tokensIn * 4, bytesOut: tokensOut * 4, tokensIn: tokensIn, tokensOut: tokensOut,
                         wrapped: wrapped, budgetOn: budgetOn, ref: nil)
}

/// Memory 300 + orientation 100 injected; one output of 2000 wrapped down to 500; one plain output (not Collie's).
private let collieLines = [
    ctx("memory", where: "start", tokensIn: 300, tokensOut: 300),
    ctx("orientation", where: "start", tokensIn: 100, tokensOut: 100),
    ctx("commandOutput", where: "output", source: "list", tokensIn: 2000, tokensOut: 500, wrapped: true),
    ctx("commandOutput", where: "output", source: "check", tokensIn: 80, tokensOut: 80),
]

/// Token cost visualizer, Task 4: Collie's balance, the measured part apart from the estimated one.
@Suite struct TokenBalanceTests {
    @Test func measuredNetIsCutMinusAdded() {
        let b = TokenBalanceMath.make(session: [call(0, window: 1000)], context: collieLines, rotationAt: [])
        #expect(b.added == 400 && b.cut == 1500 && b.measuredNet == 1100)
        #expect(b.avoided == 0 && b.withEstimate == 1100 && !b.engineOff)
    }

    @Test func readBackOfAWrapCountsAsAdded() {
        // the agent read 200 tokens of the wrapped output back: Collie gave them, the cut is not inflated by them
        let lines = collieLines + [ctx("commandOutput", where: "summary", source: "result.get", tokensIn: 200, tokensOut: 200)]
        let b = TokenBalanceMath.make(session: [call(0, window: 1000)], context: lines, rotationAt: [])
        #expect(b.added == 600 && b.measuredNet == 900)
    }

    @Test func avoidedIsEstimateOnly() {
        let s = [10_000, 50_000, 80_000, 20_000, 25_000].enumerated().map { p in call(p.offset, window: p.element) }
        let points = TokenBalanceMath.rotationPoints(session: s)
        #expect(points == [3])
        let b = TokenBalanceMath.make(session: s, context: collieLines, rotationAt: points)
        let plain = TokenBalanceMath.make(session: s, context: collieLines, rotationAt: [])
        // (80k before - 20k after) x the 2 calls from the rotation on; the measured part does not move
        #expect(b.avoided == 120_000 && b.rotations == 1)
        #expect(b.measuredNet == plain.measuredNet && b.measuredNet == 1100)
        #expect(b.withEstimate == 121_100)
    }

    @Test func sidechainIsNotARotation() {
        // a sub-agent's small window between two big parent calls is not a fall of the session's window
        let s = [call(0, window: 80_000), call(1, window: 3_000, sidechain: true), call(2, window: 82_000)]
        #expect(TokenBalanceMath.rotationPoints(session: s).isEmpty)
    }

    @Test func negativeBalanceIsKept() {
        // a short session: Collie injected 400 and cut nothing; the sign stays, no clamp to 0
        let b = TokenBalanceMath.make(session: [call(0, window: 1000)], context: Array(collieLines.prefix(2)), rotationAt: [])
        #expect(b.measuredNet == -400 && b.withEstimate == -400)
    }

    @Test func engineOffIsFlaggedNotZero() {
        let off = collieLines.map { line in var e = line; e.budgetOn = false; return e }
        let b = TokenBalanceMath.make(session: [call(0, window: 1000)], context: off, rotationAt: [])
        #expect(b.engineOff)
        #expect(b.added == 400)   // what was injected still shows; the flag, not a 0, tells the engine was off
    }

    @Test func noRotationNoAvoided() {
        let s = [10_000, 20_000, 30_000].enumerated().map { p in call(p.offset, window: p.element) }
        #expect(TokenBalanceMath.rotationPoints(session: s).isEmpty)
        let b = TokenBalanceMath.make(session: s, context: collieLines, rotationAt: [])
        #expect(b.avoided == 0 && b.rotations == 0 && b.withEstimate == b.measuredNet)
    }

    @Test func avoidedNeverNegative() {
        // a point where the window grew (a caller's mistake) adds nothing, never subtracts
        let s = [10_000, 30_000].enumerated().map { p in call(p.offset, window: p.element) }
        let b = TokenBalanceMath.make(session: s, context: collieLines, rotationAt: [1, 7])
        #expect(b.avoided == 0 && b.withEstimate == b.measuredNet)
    }
}
