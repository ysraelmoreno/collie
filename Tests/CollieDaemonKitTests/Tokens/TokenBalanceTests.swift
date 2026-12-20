import Testing
import Foundation
@testable import CollieDaemonKit

private let t0: Double = 1_797_760_800   // 2026-12-20T10:00:00Z
private let tid = UUID(), other = UUID()
private let term = TokenLedger.terminalKey(tid)

/// Call `n` (at t0 + 10n) of `session` on the test's terminal.
private func call(_ n: Int, window: Int, session: String = "a1b2c3d4", terminal: String = term, sidechain: Bool = false) -> LedgerEntry {
    LedgerEntry(at: t0 + Double(n) * 10, session: session, agent: "claude", model: "claude-opus-5-5", paddock: "0f0f0f0f", turn: 1,
                input: window, output: 50, cacheRead: 0, cacheWrite: 0, window: window, toolOut: 0, src: "transcript", sidechain: sidechain,
                terminal: terminal)
}

/// A `contextRotation` event between call `n` and call `n + 1`; `ok` false: a skipped one.
private func rotation(after n: Int, terminal: UUID = tid, ok: Bool = true) -> MemoryEvent {
    MemoryEvent(at: Date(timeIntervalSince1970: t0 + Double(n) * 10 + 5), type: .contextRotation, terminal: terminal, ok: ok)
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

/// Session A (calls 0, 1: windows 80k, 90k), a Collie rotation, session B (calls 2, 3, 4: 10k, 12k, 15k).
private let sessionA = [call(0, window: 80_000), call(1, window: 90_000)]
private let sessionB = [10_000, 12_000, 15_000].enumerated().map { p in call(2 + p.offset, window: p.element, session: "b1b2b3b4") }

private func balance(_ session: [LedgerEntry], context: [ContextMetrics.Entry] = collieLines, events: [MemoryEvent] = [],
                     ledger: [LedgerEntry]? = nil) -> TokenBalance {
    TokenBalanceMath.make(session: session, context: context, events: events, ledger: ledger ?? session)
}

/// Token cost visualizer, Task 4: Collie's balance, the measured part apart from the estimated one.
@Suite struct TokenBalanceTests {
    @Test func measuredNetIsCutMinusAdded() {
        let b = balance([call(0, window: 1000)])
        #expect(b.added == 400 && b.cut == 1500 && b.measuredNet == 1100)
        #expect(b.avoided == 0 && b.withEstimate == 1100 && !b.engineOff)
    }

    @Test func readBackOfAWrapCountsAsAdded() {
        // the agent read 200 tokens of the wrapped output back: Collie gave them, the cut is not inflated by them
        let b = balance([call(0, window: 1000)], context: collieLines + [ctx("commandOutput", where: "summary", source: "result.get", tokensIn: 200, tokensOut: 200)])
        #expect(b.added == 600 && b.measuredNet == 900)
    }

    @Test func windowDropWithoutARotationEventAvoidsNothing() {
        // a /compact inside the session: the window falls, but Collie did not rotate
        let s = [80_000, 90_000, 20_000, 25_000].enumerated().map { p in call(p.offset, window: p.element) }
        let b = balance(s)
        #expect(b.avoided == 0 && b.rotations == 0 && b.withEstimate == b.measuredNet)
    }

    @Test func rotationEventGivesTheEstimate() {
        let b = balance(sessionA, events: [rotation(after: 1)], ledger: sessionA + sessionB)
        // (90k last before - 10k first after) x the next session's 3 calls; the measured part does not move
        #expect(b.avoided == 240_000 && b.rotations == 1)
        #expect(b.measuredNet == 1100 && b.withEstimate == 241_100)
    }

    @Test func twoRotationsAdd() {
        let c = [call(5, window: 4_000, session: "c1c2c3c4"), call(6, window: 5_000, session: "c1c2c3c4")]
        let b = balance(sessionA + sessionB, events: [rotation(after: 1), rotation(after: 4)], ledger: sessionA + sessionB + c)
        // 240k, then (15k - 4k) x 2
        #expect(b.avoided == 240_000 + 22_000 && b.rotations == 2)
    }

    @Test func rotationWithNoLaterSessionAvoidsNothing() {
        let b = balance(sessionA, events: [rotation(after: 1)])
        #expect(b.avoided == 0 && b.rotations == 0)
    }

    @Test func eventsOfAnotherTerminalOrSkippedAreIgnored() {
        let b = balance(sessionA, events: [rotation(after: 1, terminal: other), rotation(after: 1, ok: false)], ledger: sessionA + sessionB)
        #expect(b.avoided == 0 && b.rotations == 0)
        // the next session must be on the same terminal too
        let elsewhere = sessionB.map { e in var x = e; x.terminal = TokenLedger.terminalKey(other); return x }
        #expect(balance(sessionA, events: [rotation(after: 1)], ledger: sessionA + elsewhere).avoided == 0)
    }

    @Test func avoidedNeverNegative() {
        let big = [call(2, window: 95_000, session: "b1b2b3b4")]
        let b = balance(sessionA, events: [rotation(after: 1)], ledger: sessionA + big)
        #expect(b.avoided == 0 && b.withEstimate == b.measuredNet)
    }

    @Test func sidechainWindowIsNotTheWindowBefore() {
        // a sub-agent's small call right before the rotation: the window that fell is the parent's 90k
        let s = sessionA + [call(1, window: 3_000, sidechain: true)]
        #expect(balance(s, events: [rotation(after: 1)], ledger: s + sessionB).avoided == 240_000)
    }

    @Test func negativeBalanceIsKept() {
        // a short session: Collie injected 400 and cut nothing; the sign stays, no clamp to 0
        let b = balance([call(0, window: 1000)], context: Array(collieLines.prefix(2)))
        #expect(b.measuredNet == -400 && b.withEstimate == -400)
    }

    @Test func engineOffIsFlaggedNotZero() {
        let b = balance([call(0, window: 1000)], context: collieLines.map { line in var e = line; e.budgetOn = false; return e })
        #expect(b.engineOff)
        #expect(b.added == 400)   // what was injected still shows; the flag, not a 0, tells the engine was off
    }
}
