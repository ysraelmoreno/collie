import Testing
import Foundation
@testable import CollieDaemonKit

private let t0: Double = 1_797_760_800   // 2026-12-20T10:00:00Z
private let now = Date(timeIntervalSince1970: t0 + 86_400)
private let opus = "claude-opus-5-5"

private func call(_ session: String = "aaaa0001", at: Double = t0, model: String? = opus, agent: String = "claude", turn: Int = 1,
                  input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, toolOut: Int = 0,
                  src: String = "transcript", sidechain: Bool = false) -> LedgerEntry {
    LedgerEntry(at: at, session: session, agent: agent, model: model, paddock: "0f0f0f0f", turn: turn, input: input, output: output,
                cacheRead: cacheRead, cacheWrite: cacheWrite, window: input + cacheRead + cacheWrite, toolOut: toolOut, src: src,
                sidechain: sidechain)
}

private func inject(_ tokens: Int, agent: String = "claude", at: Double = t0) -> ContextMetrics.Entry {
    ContextMetrics.Entry(at: at, channel: "memory", where: "start", source: "hook", agent: agent, model: nil, paddock: "0f0f0f0f",
                         bytesIn: tokens * 4, bytesOut: tokens * 4, tokensIn: tokens, tokensOut: tokens, wrapped: false, budgetOn: true, ref: nil)
}

/// `n` earlier sessions of `model`, each one call of relative index 100, 200, ...
private func history(_ n: Int, model: String? = opus, agent: String = "claude", prefix: String = "h") -> [LedgerEntry] {
    (1...max(n, 1)).prefix(n).map { k in call("\(prefix)\(k)", at: t0 - Double(k) * 3_600, model: model, agent: agent, input: k * 100) }
}

/// Token cost visualizer, Task 5: one session's report and its comparison with the user's own earlier sessions.
@Suite struct TokenReportTests {
    @Test func relativeIndexUsesTheFixedWeights() throws {
        // input 1, cache write 1.25, cache read 0.1, output 5
        let l = [call(input: 100, output: 200, cacheRead: 10_000, cacheWrite: 1_000)]
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: l, context: [], events: [], now: now))
        #expect(r.relativeIndex == 100 + 1_250 + 1_000 + 1_000)
        #expect(r.totals == Totals(input: 100, output: 200, cacheRead: 10_000, cacheWrite: 1_000))
        #expect(r.schema == 1 && r.turns == 1 && r.usage == "real")
    }

    @Test func heaviestIsTopThree() throws {
        let l = [10, 50, 30, 40, 20].enumerated().map { p in call(at: t0 + Double(p.offset), turn: p.offset + 1, input: p.element) }
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: l, context: [], events: [], now: now))
        #expect(r.heaviest.map(\.call) == [1, 3, 2])
        #expect(r.heaviest.map(\.turn) == [2, 4, 3] && r.heaviest[0].index == 50)
        #expect(r.turns == 5)
    }

    @Test func cacheMissAfterAPause() throws {
        let l = [call(at: t0, cacheWrite: 5_000), call(at: t0 + 301, cacheWrite: 25_000)]
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: l, context: [], events: [], now: now))
        #expect(r.cacheMisses == [1])
    }

    @Test func noCacheMissWithoutAPause() throws {
        // a big write right after the call before; a small write after a pause; the first call's write
        let l = [call(at: t0, cacheWrite: 30_000), call(at: t0 + 200, cacheWrite: 25_000), call(at: t0 + 900, cacheWrite: 15_000)]
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: l, context: [], events: [], now: now))
        #expect(r.cacheMisses.isEmpty)
    }

    @Test func bigToolOutputIsFlagged() throws {
        let l = [call(at: t0, toolOut: 8_000), call(at: t0 + 1, toolOut: 8_001)]
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: l, context: [], events: [], now: now))
        #expect(r.bigToolOutputs == [1])
    }

    @Test func comparisonNeedsFiveSessions() throws {
        let me = call(at: t0, input: 600)
        let later = call("later01", at: t0 + 3_600, input: 9_999)   // after this session: not its history
        let four = try #require(TokenReportMath.make(session: "aaaa0001", ledger: history(4) + [me, later], context: [], events: [], now: now))
        #expect(four.comparison == Comparison(baseSessions: 4, medianIndex: nil, ratio: nil, state: "sem-base"))
        let five = try #require(TokenReportMath.make(session: "aaaa0001", ledger: history(5) + [me, later], context: [], events: [], now: now))
        // indices 100...500: median 300; this session 600
        #expect(five.comparison == Comparison(baseSessions: 5, medianIndex: 300, ratio: 2, state: "ok"))
    }

    @Test func otherModelsDoNotCount() throws {
        let l = history(5, model: "claude-sonnet-5-5", prefix: "s") + history(5, model: nil, agent: "codex", prefix: "c")
            + history(5, model: opus, agent: "cursor", prefix: "u") + [call(at: t0, input: 600)]
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: l, context: [], events: [], now: now))
        #expect(r.comparison.state == "sem-base" && r.comparison.baseSessions == 0)
    }

    @Test func codexSessionHasNoUsage() throws {
        let l = [call("cdx00001", at: t0, model: nil, agent: "codex", src: "estimate")]
        let ctx = [inject(400, agent: "codex"), inject(900, agent: "claude")]
        let r = try #require(TokenReportMath.make(session: "cdx00001", ledger: l, context: ctx, events: [], now: now))
        #expect(r.usage == "sem-dados")
        #expect(r.balance?.added == 400)   // Collie's own numbers still show, only the codex lines
        #expect(r.windowLimit == nil && r.windowFraction == nil)
    }

    @Test func emptySessionIsNil() {
        #expect(TokenReportMath.make(session: "nope0000", ledger: [call()], context: [inject(100)], events: [], now: now) == nil)
    }

    @Test func noCollieLinesNoBalance() throws {
        // no context line in the session's span: an empty state, not a balance of zeros
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: [call(at: t0)], context: [inject(100, at: t0 - 7_200)], events: [], now: now))
        #expect(r.balance == nil)
    }

    @Test func balanceTakesTheSessionsRotations() throws {
        // a window drop inside the session (a /compact) and a Collie rotation into the next session of the same terminal
        let tid = UUID()
        let l = [call(at: t0, input: 80_000), call(at: t0 + 1, input: 20_000), call(at: t0 + 2, input: 30_000),
                 call("bbbb0002", at: t0 + 10, input: 5_000), call("bbbb0002", at: t0 + 11, input: 6_000)]
            .map { e in var x = e; x.terminal = TokenLedger.terminalKey(tid); return x }
        let ev = MemoryEvent(at: Date(timeIntervalSince1970: t0 + 5), type: .contextRotation, terminal: tid, ok: true)
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: l, context: [inject(100)], events: [ev], now: now))
        // only the rotation counts: (30k - 5k) x the next session's 2 calls
        #expect(r.balance?.rotations == 1 && r.balance?.avoided == 50_000 && r.balance?.measuredNet == -100)
    }

    @Test func sidechainCountsButKeepsTheMainWindow() throws {
        let l = [call(at: t0, input: 50_000), call(at: t0 + 1, input: 3_000, sidechain: true)]
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: l, context: [], events: [], now: now))
        #expect(r.totals.input == 53_000 && r.window == 50_000)
    }

    @Test func windowFractionNilForUnknownModel() throws {
        for m in ["gpt-5-codex", nil] as [String?] {
            let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: [call(model: m, input: 1_000)], context: [], events: [], now: now))
            #expect(r.windowLimit == nil && r.windowFraction == nil && r.window == 1_000)
        }
    }

    @Test func oneMillionContextSuffix() throws {
        #expect(ModelWindows.limit(for: opus) == 200_000)
        #expect(ModelWindows.limit(for: "\(opus)[1m]") == 1_000_000)
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: [call(model: "\(opus)[1m]", input: 250_000)], context: [], events: [], now: now))
        #expect(r.windowLimit == 1_000_000 && r.windowFraction == 0.25)
    }

    @Test func listIsNewestFirst() {
        let l = [call("old00001", at: t0 - 100, input: 10), call("new00001", at: t0, input: 20), call("new00001", at: t0 + 5, turn: 2, input: 30)]
        let s = TokenReportMath.list(ledger: l)
        #expect(s.map(\.session) == ["new00001", "old00001"])
        #expect(s[0].turns == 2 && s[0].relativeIndex == 50 && s[0].usage == "real")
    }
}
