import Foundation

/// C4 (revision 1: `AgentState`, since `TaskState` is the task enum in Work.swift). Data, caps and coding only;
/// `render(lang:)` and the store belong to module 2.
public struct AgentState: Codable, Equatable, Sendable {
    public static let maxBytes = 4096                       // same as `Handoff.maxBytes`
    public static let goalMax = 300, decisionMax = 160, doneMax = 120, whatMax = 120, whyMax = 200, nextMax = 200, pathMax = 200
    public static let decisionsCount = 8, doneCount = 12, failedCount = 6, refsCount = 10

    public struct Failure: Codable, Equatable, Sendable {
        public var what: String   // ≤ 120 B
        public var why: String    // ≤ 200 B
        public init(what: String, why: String) { self.what = what; self.why = why }
    }

    public enum Ref: Codable, Equatable, Sendable {
        case result(ResultRef), memory(String), path(String)   // memory: id8
        private enum K: String, Codable { case result, memory, path }
        private enum CodingKeys: String, CodingKey { case kind, value }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            let v = try c.decode(String.self, forKey: .value)
            switch try c.decode(K.self, forKey: .kind) {
            case .result: self = .result(ResultRef(id: v))
            case .memory: self = .memory(v)
            case .path: self = .path(v)
            }
        }
        public func encode(to e: Encoder) throws {
            var c = e.container(keyedBy: CodingKeys.self)
            switch self {
            case .result(let r): try c.encode(K.result, forKey: .kind); try c.encode(r.id, forKey: .value)
            case .memory(let m): try c.encode(K.memory, forKey: .kind); try c.encode(m, forKey: .value)
            case .path(let p): try c.encode(K.path, forKey: .kind); try c.encode(p, forKey: .value)
            }
        }
        func clamped(_ clean: ContextBudget.Cleaner) -> Ref {
            switch self {
            case .result: return self                 // a ResultRef id is fixed-format, nothing to clean
            case .memory(let m): return .memory(ContextBudget.field(m, 8, clean))
            case .path(let p): return .path(ContextBudget.field(p, AgentState.pathMax, clean))
            }
        }
    }

    public var version = 1
    public var goal: String                       // ≤ 300 B
    public var decisions: [String]                // ≤ 8 items, ≤ 160 B each
    public var done: [String]                     // ≤ 12 items, ≤ 120 B
    public var failed: [Failure]                  // ≤ 6
    public var next: String                       // ≤ 200 B
    public var refs: [Ref]                        // ≤ 10
    public var updatedAt: Date

    public init(goal: String = "", decisions: [String] = [], done: [String] = [], failed: [Failure] = [], next: String = "",
                refs: [Ref] = [], updatedAt: Date = Date()) {
        self.goal = goal; self.decisions = decisions; self.done = done; self.failed = failed; self.next = next
        self.refs = refs; self.updatedAt = updatedAt
    }

    /// The encoder whose output the 4096 cap is measured on (and the store should write with).
    public static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }

    /// Cleaned with `clean` (the caller passes `RerailText.clean`), every field cut to its cap (an overflowing list keeps
    /// its newest items: the state accumulates by appending), then trimmed until it serializes in `maxBytes`: the
    /// oldest refs, then the oldest done (rebuildable from the work's tasks), decisions, and failed last (the "do not
    /// repeat" signal); the goal and next are cut last. Never rejects.
    public func clamped(clean: @escaping ContextBudget.Cleaner, maxBytes: Int = AgentState.maxBytes) -> AgentState {
        func f(_ s: String, _ n: Int) -> String { ContextBudget.field(s, n, clean) }
        var s = self
        s.goal = f(goal, Self.goalMax); s.next = f(next, Self.nextMax)
        s.decisions = decisions.suffix(Self.decisionsCount).map { f($0, Self.decisionMax) }
        s.done = done.suffix(Self.doneCount).map { f($0, Self.doneMax) }
        s.failed = failed.suffix(Self.failedCount).map { Failure(what: f($0.what, Self.whatMax), why: f($0.why, Self.whyMax)) }
        s.refs = Array(refs.map { $0.clamped(clean) }.filter(\.isValid).suffix(Self.refsCount))   // task 2: a malformed ref is dropped
        func size() -> Int { (try? Self.encoder.encode(s).count) ?? Int.max }
        while size() > maxBytes {
            if !s.refs.isEmpty { s.refs.removeFirst() }
            else if !s.done.isEmpty { s.done.removeFirst() }
            else if !s.decisions.isEmpty { s.decisions.removeFirst() }
            else if !s.failed.isEmpty { s.failed.removeFirst() }
            else if !s.next.isEmpty { s.next = ContextBudget.cut(s.next, maxBytes: s.next.utf8.count / 2) }
            else if !s.goal.isEmpty { s.goal = ContextBudget.cut(s.goal, maxBytes: s.goal.utf8.count / 2) }
            else { break }
        }
        return s
    }
}
