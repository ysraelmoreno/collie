import Foundation
import CollieCore

/// What a draft changes in the current flow, by id: steps as their ids, lanes as `lane:<id>`.
public struct FabDraftDiff: Equatable, Sendable {
    public var added: [String]
    public var removed: [String]
    public var changed: [String]

    public init(added: [String] = [], removed: [String] = [], changed: [String] = []) {
        self.added = added; self.removed = removed; self.changed = changed
    }

    public var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty }

    public static func make(old: FabDoc, new: FabDoc) -> FabDraftDiff {
        var d = FabDraftDiff()
        func compare<T: Equatable>(_ before: [(id: String, value: T)], _ after: [(id: String, value: T)], prefix: String) {
            let was = Dictionary(before.map { ($0.id, $0.value) }, uniquingKeysWith: { a, _ in a })
            let now = Dictionary(after.map { ($0.id, $0.value) }, uniquingKeysWith: { a, _ in a })
            for e in after {
                if let w = was[e.id] { if w != e.value { d.changed.append(prefix + e.id) } } else { d.added.append(prefix + e.id) }
            }
            for e in before where now[e.id] == nil { d.removed.append(prefix + e.id) }
        }
        compare(old.steps.map { ($0.id, $0) }, new.steps.map { ($0.id, $0) }, prefix: "")
        compare(old.lanes.map { ($0.id, $0) }, new.lanes.map { ($0.id, $0) }, prefix: "lane:")
        return d
    }
}

/// What a draft names that the project does not have yet (the assistant's "Falta" list).
public struct FabDraftMissing: Equatable, Sendable {
    public var herds: [String]
    public var specs: [String]
    public var personas: [String]
    public var labels: [String]

    public init(herds: [String] = [], specs: [String] = [], personas: [String] = [], labels: [String] = []) {
        self.herds = herds; self.specs = specs; self.personas = personas; self.labels = labels
    }

    public var isEmpty: Bool { herds.isEmpty && specs.isEmpty && personas.isEmpty && labels.isEmpty }
}

/// One exchange of the describe conversation: what the owner wrote, what the assistant said and what it changed.
public struct FabDraftTurn: Equatable, Identifiable, Sendable {
    public let id: UUID
    public var mine: String
    public var reply: String
    public var diff: FabDraftDiff?
    public var question: Bool

    public init(id: UUID = UUID(), mine: String, reply: String, diff: FabDraftDiff? = nil, question: Bool = false) {
        self.id = id; self.mine = mine; self.reply = reply; self.diff = diff; self.question = question
    }
}
