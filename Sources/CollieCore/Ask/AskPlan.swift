import Foundation

public enum AskLevel: String, Codable, Sendable { case read, write, destructive }

/// One parameter of an action. Every parameter is required; `values`, when set, lists the exact accepted strings.
public struct AskParam: Sendable {
    public let name, help: String
    public let values: [String]?
    public init(_ name: String, _ help: String, values: [String]? = nil) {
        self.name = name; self.help = help; self.values = values
    }
}

/// One step of a plan, as flat JSON: `{"action": "go.to", "paddock": "front"}`.
public struct AskStep: Codable, Equatable, Sendable {
    public var action: String
    public var args: [String: String]

    public init(action: String, args: [String: String] = [:]) { self.action = action; self.args = args }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        var args: [String: String] = [:]
        for key in c.allKeys where key.stringValue != "action" {
            if let v = try c.decodeIfPresent(String.self, forKey: key) { args[key.stringValue] = v }  // null: absent
        }
        self.action = try c.decode(String.self, forKey: Key(stringValue: "action"))
        self.args = args
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(action, forKey: Key(stringValue: "action"))
        for (k, v) in args where k != "action" { try c.encode(v, forKey: Key(stringValue: k)) }
    }
}

public struct AskPlan: Codable, Equatable, Sendable {
    public var steps: [AskStep]
    public var question: String?
    public init(steps: [AskStep], question: String? = nil) { self.steps = steps; self.question = question }
}

/// What the validation knows about the world; each accepted step records what it creates.
public struct AskWorld: Codable, Equatable, Sendable {
    public var request: String
    public var repos: [String]
    public var paddocks: [String: String]   // name -> repoRoot
    public var terminals: [String]          // live and dead
    public init(request: String, repos: [String], paddocks: [String: String], terminals: [String]) {
        self.request = request; self.repos = repos; self.paddocks = paddocks; self.terminals = terminals
    }
}

public struct AskPreview: Equatable, Sendable {
    public let group, title: String
    public let detail, body: String?
    public init(group: String, title: String, detail: String? = nil, body: String? = nil) {
        self.group = group; self.title = title; self.detail = detail; self.body = body
    }
}

/// What a plan runs against (the app, as owner).
public protocol AskHost: Sendable {
    func createPaddock(name: String, repo: String) async throws
    /// Returns the `promptError` when the agent opened but the task was not delivered.
    func openAgent(paddock: String, name: String, preset: String, task: String) async throws -> String?
    func go(paddock: String) async throws
}

public struct AskAction: Sendable {
    public let id, summary: String
    public let level: AskLevel
    public let params: [AskParam]
    /// Error, or nil; on success it records in the world what the step creates. Runs after the params check.
    let check: @Sendable (AskStep, inout AskWorld, _ validName: (String) -> Bool) -> String?
    public let preview: @Sendable (AskStep) -> AskPreview
    /// Keys like "paddock:front": what the step creates and what it depends on.
    public let makes, needs: @Sendable (AskStep) -> String?
    /// A warning (task not delivered), or nil.
    public let run: @Sendable (AskStep, any AskHost) async throws -> String?
}
