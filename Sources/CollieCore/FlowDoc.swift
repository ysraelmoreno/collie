import Foundation

public enum FlowLimit: Codable, Sendable, Equatable {
    case count(Int)
    case unlimited
}

public struct FlowDelegate: Codable, Sendable, Equatable {
    public var workers: FlowLimit
    public var agents: [String]
    public init(workers: FlowLimit = .unlimited, agents: [String] = []) {
        self.workers = workers; self.agents = agents
    }
}

public enum FlowThen: String, Codable, Sendable, Equatable {
    case human, `defer`, stop
}

public struct FlowFail: Codable, Sendable, Equatable {
    public var goto: String
    public var max: FlowLimit
    public var then: FlowThen
    public var reset: Bool
    public init(goto: String, max: FlowLimit = .unlimited, then: FlowThen = .human, reset: Bool = false) {
        self.goto = goto; self.max = max; self.then = then; self.reset = reset
    }
}

public enum FlowStepKind: Codable, Sendable, Equatable {
    case source(provider: String, server: String?, discover: String?, query: String, authors: [String], unverified: Bool)
    case task(agent: String, spec: String, scope: [String], check: String?, produces: String?, delegate: FlowDelegate?)
    case expand(from: String, agent: String, max: FlowLimit, delegate: FlowDelegate?)
    case decide(check: String?, criterion: String?, judge: String?)
    case review(persona: String, rounds: Int, until: String)
    case human
    case land
}

public struct FlowStep: Codable, Sendable, Equatable {
    public var id: String
    public var needs: [String]
    public var kind: FlowStepKind
    public var onFail: FlowFail?
    public var line: Int
    public init(id: String, needs: [String] = [], kind: FlowStepKind, onFail: FlowFail? = nil, line: Int = 0) {
        self.id = id; self.needs = needs; self.kind = kind; self.onFail = onFail; self.line = line
    }

    public static func == (a: FlowStep, b: FlowStep) -> Bool {
        a.id == b.id && a.needs == b.needs && a.kind == b.kind && a.onFail == b.onFail
    }
}

public struct FlowLane: Codable, Sendable, Equatable {
    public var id: String
    public var herd: String
    public var wip: Int
    public var steps: [String]
    public var enter: String?
    public var done: String?
    public var fail: String?
    public init(id: String, herd: String = "", wip: Int = 1, steps: [String] = [],
                enter: String? = nil, done: String? = nil, fail: String? = nil) {
        self.id = id; self.herd = herd; self.wip = wip; self.steps = steps
        self.enter = enter; self.done = done; self.fail = fail
    }
}

public struct FlowBudget: Codable, Sendable, Equatable {
    public var attempts: Int?
    public var tokens: String?
    public var minutes: Int?
    public var daily: String?
    public init(attempts: Int? = nil, tokens: String? = nil, minutes: Int? = nil, daily: String? = nil) {
        self.attempts = attempts; self.tokens = tokens; self.minutes = minutes; self.daily = daily
    }
}

public struct FlowDoc: Codable, Sendable, Equatable {
    public var name: String
    public var budget: FlowBudget
    public var gate: String?
    public var lanes: [FlowLane]
    public var steps: [FlowStep]
    public init(name: String, budget: FlowBudget = FlowBudget(), gate: String? = nil,
                lanes: [FlowLane] = [], steps: [FlowStep] = []) {
        self.name = name; self.budget = budget; self.gate = gate; self.lanes = lanes; self.steps = steps
    }

    public var isContinuous: Bool {
        steps.contains { if case .source = $0.kind { true } else { false } }
    }
}

public enum FlowFormat {
    public static let maxBytes = 262_144
    public static let maxSteps = 200
    public static let maxFiles = 64

    public static func isName(_ s: String) -> Bool {
        guard (1...64).contains(s.utf8.count), let first = s.utf8.first, isLowerOrDigit(first) else { return false }
        return s.utf8.allSatisfy { isLowerOrDigit($0) || $0 == 95 || $0 == 45 }
    }

    private static func isLowerOrDigit(_ c: UInt8) -> Bool { (97...122).contains(c) || (48...57).contains(c) }
}
