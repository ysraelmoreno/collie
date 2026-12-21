import Foundation

/// C6 data types (module 3 adds `TaskPacket.compose` in its own file) and C7, with revision 1's changes.
public struct WorkerReport: Codable, Equatable, Sendable {
    public static let summaryMax = 400, nextMax = 200
    public enum Status: String, Codable, Sendable, CaseIterable { case done, blocked, failed }
    public var status: Status
    public var summary: String            // ≤ 400 B
    public var refs: [AgentState.Ref]     // ≤ 10; the detail stays behind a reference
    public var next: String?              // ≤ 200 B
    public init(status: Status, summary: String, refs: [AgentState.Ref] = [], next: String? = nil) {
        self.status = status; self.summary = summary; self.refs = refs; self.next = next
    }
    public func clamped(clean: @escaping ContextBudget.Cleaner) -> WorkerReport {
        WorkerReport(status: status, summary: ContextBudget.field(summary, Self.summaryMax, clean),
                     refs: refs.suffix(AgentState.refsCount).map { $0.clamped(clean) },
                     next: next.map { ContextBudget.field($0, Self.nextMax, clean) })
    }
}

/// A memory handed to a task by reference: id8 + title, and for the 2 most relevant pitfalls one line of the body (decision D1).
public struct MemoryRef: Codable, Equatable, Sendable {
    public static let titleMax = 160, lineMax = 160
    public var id8: String
    public var kind: MemoryKind
    public var title: String              // ≤ 160 B
    public var line: String?              // ≤ 160 B
    public var provisional: Bool?         // a pitfall that has not earned its tier: shown with a mark (nil/false: no mark)
    public init(id8: String, kind: MemoryKind, title: String, line: String? = nil, provisional: Bool? = nil) {
        self.id8 = id8; self.kind = kind; self.title = title; self.line = line; self.provisional = provisional
    }
    public func clamped(clean: @escaping ContextBudget.Cleaner) -> MemoryRef {
        MemoryRef(id8: ContextBudget.field(id8, 8, clean), kind: kind, title: ContextBudget.field(title, Self.titleMax, clean),
                  line: line.map { ContextBudget.field($0, Self.lineMax, clean) }, provisional: provisional)
    }
}

/// C7: one line of `<root>/attempts/<work id>.jsonl`.
public struct AttemptRecord: Codable, Equatable, Sendable {
    public static let failureMax = 200
    public var work: UUID
    public var task: String              // `WorkTask.id`, a String (contract, item 17)
    public var attempt: Int; public var agent: String
    public var outcome: String           // done | failed | deferred | rotated
    public var failure: String?          // ≤ 200 B, clean
    public var stateRef: String?         // path of the AgentState written at the end
    public var tokensIn: Int?
    public var packet: String?           // the packet delivered (M3's measurement)
    public var packetTokens: Int?
    public var injected: [String]?       // id8 of the memories delivered
    public var store: String?            // repo / store
    public var model: String?            // e.g. "composer-2.5": per-model measurement (contract rev. 2)
    public var startedAt: Date; public var endedAt: Date
    public init(work: UUID, task: String, attempt: Int, agent: String, outcome: String, failure: String? = nil, stateRef: String? = nil,
                tokensIn: Int? = nil, packet: String? = nil, packetTokens: Int? = nil, injected: [String]? = nil, store: String? = nil,
                model: String? = nil, startedAt: Date, endedAt: Date) {
        self.work = work; self.task = task; self.attempt = attempt; self.agent = agent; self.outcome = outcome
        self.failure = failure; self.stateRef = stateRef; self.tokensIn = tokensIn; self.packet = packet
        self.packetTokens = packetTokens; self.injected = injected; self.store = store; self.model = model
        self.startedAt = startedAt; self.endedAt = endedAt
    }
    public func clamped(clean: @escaping ContextBudget.Cleaner) -> AttemptRecord {
        var r = self
        r.failure = failure.map { ContextBudget.field($0, Self.failureMax, clean) }
        if Outcome(rawValue: outcome) == nil { r.outcome = Outcome.failed.rawValue }   // task 5: only C7's four outcomes
        return r
    }
}
