import Foundation

/// Token cost visualizer: Collie's balance for one session, in tokens. `added` (measured): what Collie put in the
/// context, the injections plus the read-backs of its wraps (`result.get`), so the cut is never inflated by them. `cut`
/// (measured): `tokensIn - tokensOut` of the wrapped outputs. `measuredNet = cut - added`, kept negative when Collie cost
/// more than it cut. `avoided` (estimated, never in `measuredNet`): per rotation, the window that fell times the calls
/// from it to the end. `engineOff`: some line ran under `COLLIE_CONTEXT=off` (the panel says so instead of a 0).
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
    /// `session`: the session's ledger lines; `context`: its `context.jsonl` lines (the caller picks them);
    /// `rotationAt`: positions in the session's main-thread calls (`rotationPoints`).
    static func make(session: [LedgerEntry], context: [ContextMetrics.Entry], rotationAt: [Int]) -> TokenBalance {
        var added = 0, cut = 0
        for e in context {
            if e.wrapped { cut += e.tokensIn - e.tokensOut } else if e.where != "output" { added += e.tokensOut }
        }
        let main = mainThread(session)
        var avoided = 0
        for i in rotationAt where i > 0 && i < main.count {
            avoided += max(0, main[i - 1].window - main[i].window) * (main.count - i)
        }
        let net = cut - added
        return TokenBalance(added: added, cut: cut, avoided: avoided, measuredNet: net, withEstimate: net + avoided,
                            engineOff: context.contains { e in !e.budgetOn }, rotations: rotationAt.count)
    }

    /// The main-thread calls (sub-agents have their own, smaller window) where the window fell by more than 40% from the
    /// call before: a rotated session restarts small.
    // ponytail: any big fall counts, a Claude /compact too; tell them apart once context.jsonl carries the session's rotations
    static func rotationPoints(session: [LedgerEntry]) -> [Int] {
        let main = mainThread(session)
        return main.indices.dropFirst().filter { i in Double(main[i].window) < Double(main[i - 1].window) * 0.6 }
    }

    static func mainThread(_ session: [LedgerEntry]) -> [LedgerEntry] { session.filter { e in !e.sidechain }.sorted { a, b in a.at < b.at } }
}
