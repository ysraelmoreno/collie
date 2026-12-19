import Foundation

/// Revision 2, item 12: the `context` object of a project's `collie-work.json`. Each module adds its own switch here,
/// one line each (M2 `state`; M1 `budget`; M3 `packet`). Every switch is on by default (#26): only an explicit `false` turns one off. Read only via `ContextSwitches`.
public struct ContextConfig: Sendable, Equatable {
    /// M2: the daemon writes and reads `AgentState`; the handoff, the loop prompt and the Stop advice use it.
    public var state: Bool = true
    /// M1: per-channel injection budgets and output wrapping (`ContextBudget`).
    public var budget: Bool = true
    /// M3: the loop's prompt is the task packet; `report` is open to loop workers.
    public var packet: Bool = true

    /// Keys the parser accepts (booleans).
    public static let keys: Set<String> = ["state", "budget", "packet"]

    public init(state: Bool = true, budget: Bool = true, packet: Bool = true) { self.state = state; self.budget = budget; self.packet = packet }

    /// Strict: a non-object, a non-boolean value or an unknown key is an error.
    static func parse(_ v: Any) throws(ProjectWorkConfig.ConfigError) -> ContextConfig {
        guard let o = v as? [String: Any] else { throw .wrongType(key: "context", expected: tr("objeto", "an object")) }
        if let k = o.keys.sorted().first(where: { !keys.contains($0) }) { throw .unknownContextKey(k) }
        var c = ContextConfig()
        for k in o.keys.sorted() {
            guard let n = o[k] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID()
            else { throw .wrongType(key: "context.\(k)", expected: tr("true ou false", "true or false")) }
            if k == "state" { c.state = n.boolValue }
            if k == "budget" { c.budget = n.boolValue }
            if k == "packet" { c.packet = n.boolValue }
        }
        return c
    }
}
