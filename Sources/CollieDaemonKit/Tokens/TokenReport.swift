import Foundation

struct Totals: Codable, Equatable, Sendable { var input = 0, output = 0, cacheRead = 0, cacheWrite = 0 }

/// One of the session's heaviest calls: `call` its position in the session (by time), `turn` the user turn it answers.
struct Heavy: Codable, Equatable, Sendable { var call: Int; var turn: Int; var index: Double }

/// The session against the median of the user's earlier sessions of the same agent and model (real usage only).
struct Comparison: Codable, Equatable, Sendable {
    var baseSessions: Int
    var medianIndex: Double?
    var ratio: Double?
    var state: String   // "ok" | "sem-base"

    /// The stable schema: an absent value is `null`, never a missing key.
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(baseSessions, forKey: .baseSessions); try c.encode(medianIndex, forKey: .medianIndex)
        try c.encode(ratio, forKey: .ratio); try c.encode(state, forKey: .state)
    }
}

/// Token cost visualizer: one session, counts only. `session` is the ledger's hash. `relativeIndex`: an approximation
/// with fixed weights, not money. `window`: the last main-thread call's. `heaviest`, `cacheMisses`, `bigToolOutputs`:
/// positions of calls in the session. `balance`: nil when no Collie line falls in the session (an empty state, not 0).
/// `usage`: "real" when the agent's own counts were read, "sem-dados" otherwise.
struct SessionReport: Codable, Equatable, Sendable {
    var schema = 1
    var session: String, agent: String
    var model: String?
    var turns: Int
    var totals: Totals
    var relativeIndex: Double
    var window: Int
    var windowLimit: Int?
    var windowFraction: Double?
    var heaviest: [Heavy]
    var cacheMisses: [Int]
    var bigToolOutputs: [Int]
    var comparison: Comparison
    var balance: TokenBalance?
    var usage: String

    /// Schema 1 of `tokens.report` and `collie tokens --json`: every key always there, an absent value is `null`.
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(schema, forKey: .schema); try c.encode(session, forKey: .session); try c.encode(agent, forKey: .agent)
        try c.encode(model, forKey: .model); try c.encode(turns, forKey: .turns); try c.encode(totals, forKey: .totals)
        try c.encode(relativeIndex, forKey: .relativeIndex); try c.encode(window, forKey: .window)
        try c.encode(windowLimit, forKey: .windowLimit); try c.encode(windowFraction, forKey: .windowFraction)
        try c.encode(heaviest, forKey: .heaviest); try c.encode(cacheMisses, forKey: .cacheMisses)
        try c.encode(bigToolOutputs, forKey: .bigToolOutputs); try c.encode(comparison, forKey: .comparison)
        try c.encode(balance, forKey: .balance); try c.encode(usage, forKey: .usage)
    }
}

struct SessionSummary: Codable, Equatable, Sendable {
    var session: String, agent: String
    var model: String?
    var first: Double, last: Double
    var turns: Int
    var relativeIndex: Double
    var usage: String
}

enum TokenReportMath {
    static let minBase = 5, missWrite = 20_000, missPause: Double = 300, bigToolOut = 8_000
    /// Context lines this long before the first call still belong to the session (the SessionStart injection).
    static let leadIn: Double = 300

    /// Relative index of one call: input 1, cache write 1.25, cache read 0.1, output 5.
    static func index(_ e: LedgerEntry) -> Double {
        Double(e.input) + 1.25 * Double(e.cacheWrite) + 0.1 * Double(e.cacheRead) + 5 * Double(e.output)
    }

    /// `session`: the ledger key (`TokenLedger.sessionKey(raw:)` of the raw agent session id). `events`: the journal's, for
    /// the rotations. `now` is unused for now: every rule reads the ledger's own times.
    static func make(session: String, ledger: [LedgerEntry], context: [ContextMetrics.Entry], events: [MemoryEvent], now: Date) -> SessionReport? {
        let calls = ledger.filter { e in e.session == session }.sorted { a, b in a.at < b.at }
        guard let first = calls.first, let last = calls.last else { return nil }
        let me = summary(calls)
        var totals = Totals()
        for c in calls { totals.input += c.input; totals.output += c.output; totals.cacheRead += c.cacheRead; totals.cacheWrite += c.cacheWrite }
        let window = TokenBalanceMath.mainThread(calls).last?.window ?? 0
        let limit = ModelWindows.limit(for: me.model)
        let heaviest = calls.indices.sorted { a, b in (index(calls[a]), b) > (index(calls[b]), a) }.prefix(3)
            .map { i in Heavy(call: i, turn: calls[i].turn, index: index(calls[i])) }
        let misses = calls.indices.dropFirst().filter { i in calls[i].cacheWrite > missWrite && calls[i].at - calls[i - 1].at > missPause }
        // ponytail: context.jsonl has no session id, so two sessions of one paddock and agent at once share these lines;
        // add the session to context.jsonl if that skews balances
        let mine = context.filter { e in e.paddock == first.paddock && e.agent == first.agent && e.at >= first.at - leadIn && e.at <= last.at }
        let balance = mine.isEmpty ? nil
            : TokenBalanceMath.make(session: calls, context: mine, events: events, ledger: ledger)
        return SessionReport(session: session, agent: me.agent, model: me.model, turns: me.turns, totals: totals,
                             relativeIndex: me.relativeIndex, window: window, windowLimit: limit,
                             windowFraction: limit.map { l in Double(window) / Double(l) }, heaviest: Array(heaviest),
                             cacheMisses: misses, bigToolOutputs: calls.indices.filter { i in calls[i].toolOut > bigToolOut },
                             comparison: comparison(me, ledger: ledger), balance: balance, usage: me.usage)
    }

    /// Every session of the ledger, the most recent first.
    static func list(ledger: [LedgerEntry]) -> [SessionSummary] {
        Dictionary(grouping: ledger) { e in e.session }.values.map { calls in summary(calls.sorted { a, b in a.at < b.at }) }
            .sorted { a, b in (a.last, a.session) > (b.last, b.session) }
    }

    /// `calls`: one session's, sorted by time, not empty. The model: the last main-thread call's that names one.
    private static func summary(_ calls: [LedgerEntry]) -> SessionSummary {
        let model = TokenBalanceMath.mainThread(calls).last { e in e.model != nil }?.model ?? calls.last { e in e.model != nil }?.model
        return SessionSummary(session: calls[0].session, agent: calls[calls.count - 1].agent, model: model, first: calls[0].at,
                              last: calls[calls.count - 1].at, turns: Set(calls.map(\.turn)).count,
                              relativeIndex: calls.reduce(0) { s, e in s + index(e) },
                              usage: calls.contains { e in e.src == "transcript" } ? "real" : "sem-dados")
    }

    private static func comparison(_ me: SessionSummary, ledger: [LedgerEntry]) -> Comparison {
        let base = list(ledger: ledger).filter { s in
            s.session != me.session && s.agent == me.agent && s.model == me.model && s.usage == "real" && s.first < me.first
        }.map(\.relativeIndex).sorted()
        guard base.count >= minBase else { return Comparison(baseSessions: base.count, medianIndex: nil, ratio: nil, state: "sem-base") }
        let mid = base.count / 2
        let median = base.count % 2 == 1 ? base[mid] : (base[mid - 1] + base[mid]) / 2
        return Comparison(baseSessions: base.count, medianIndex: median, ratio: median > 0 ? me.relativeIndex / median : nil, state: "ok")
    }
}
