import Foundation

/// r5-2: the curator's answer, declared ahead of its judgment (r5-3) so `AndarRisk.combine` compiles without it.
/// The curator can only ask (raise the risk), never lower it: `combine` makes that a fact of the type.
enum AndarCurator {
    enum Verdict: Sendable, Equatable, Codable {
        case ok
        /// What the curator wants the owner to look at, one line each.
        case ask([String])
    }
}
