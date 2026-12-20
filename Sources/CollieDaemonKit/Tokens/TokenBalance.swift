import Foundation

/// Token cost visualizer: Collie's balance for one session, in tokens. `added` (measured): what Collie put in the
/// context, the injections plus the read-backs of its wraps (`result.get`), so the cut is never inflated by them. `cut`
/// (measured): `tokensIn - tokensOut` of the wrapped outputs. `measuredNet = cut - added`, kept negative when Collie cost
/// more than it cut. `avoided` (estimated, never in `measuredNet`): per Collie rotation that ended the session, the
/// window that fell times the calls of the next session. `rotations`: those rotations. `engineOff`: some line ran under
/// `COLLIE_CONTEXT=off` (the panel says so instead of a 0).
struct TokenBalance: Codable, Equatable, Sendable {
    var added: Int
    var cut: Int
    var avoided: Int
    var measuredNet: Int
    var withEstimate: Int
    var engineOff: Bool
    var rotations: Int
}

enum TokenBalanceMath {
    /// `session`: the calls to balance (one session's, or several); `context`: their `context.jsonl` lines (the caller
    /// picks them); `events`: the journal's events (only `contextRotation` that rotated count); `ledger`: every call, for
    /// the session after a rotation. A rotation restarts the agent: it counts when the terminal's last main-thread call
    /// before it is one of `session` and its first one after it opens another session. A window drop inside a session
    /// (a /compact) is not a rotation and adds nothing.
    static func make(session: [LedgerEntry], context: [ContextMetrics.Entry], events: [MemoryEvent], ledger: [LedgerEntry]) -> TokenBalance {
        var added = 0, cut = 0
        for e in context {
            if e.wrapped { cut += e.tokensIn - e.tokensOut } else if e.where != "output" { added += e.tokensOut }
        }
        let mine = Set(session.map(\.session))
        var avoided = 0, counted = Set<String>()   // one rotation per next session, however many events led to it
        for ev in events where ev.type == .contextRotation && ev.ok == true {
            guard let tid = ev.terminal else { continue }
            let key = TokenLedger.terminalKey(tid), t = ev.at.timeIntervalSince1970
            let calls = mainThread(ledger.filter { e in e.terminal == key })
            guard let before = calls.last(where: { e in e.at < t }), mine.contains(before.session),
                  let after = calls.first(where: { e in e.at > t }), after.session != before.session,
                  counted.insert(after.session).inserted else { continue }
            avoided += max(0, before.window - after.window) * calls.filter { e in e.session == after.session }.count
        }
        let net = cut - added
        return TokenBalance(added: added, cut: cut, avoided: avoided, measuredNet: net, withEstimate: net + avoided,
                            engineOff: context.contains { e in !e.budgetOn }, rotations: counted.count)
    }

    static func mainThread(_ session: [LedgerEntry]) -> [LedgerEntry] { session.filter { e in !e.sidechain }.sorted { a, b in a.at < b.at } }
}
