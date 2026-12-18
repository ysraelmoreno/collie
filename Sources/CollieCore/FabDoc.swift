import Foundation

public enum FabLimit: Codable, Sendable, Equatable {
    case count(Int)
    case unlimited
}

public struct FabDelegate: Codable, Sendable, Equatable {
    public var workers: FabLimit
    public var agents: [String]
    public init(workers: FabLimit = .unlimited, agents: [String] = []) {
        self.workers = workers; self.agents = agents
    }
}

public enum FabThen: String, Codable, Sendable, Equatable {
    case human, `defer`, stop
}

public enum FabCause: String, Codable, Sendable, Equatable {
    case dev, env
}

public struct FabVerify: Codable, Sendable, Equatable {
    public var check: String?
    public var judge: String?
    public var spec: String?
    public init(check: String? = nil, judge: String? = nil, spec: String? = nil) {
        self.check = check; self.judge = judge; self.spec = spec
    }
}

public struct FabRetry: Codable, Sendable, Equatable {
    public var retry: Int
    public var then: FabThen
    public init(retry: Int, then: FabThen = .human) { self.retry = retry; self.then = then }
}

public struct FabEscalate: Codable, Sendable, Equatable {
    public var goto: String
    public var max: FabLimit
    public init(goto: String, max: FabLimit = .count(1)) { self.goto = goto; self.max = max }
}

public struct FabFail: Codable, Sendable, Equatable {
    public static let fabSelf = "self"

    public var goto: String
    public var max: FabLimit
    public var then: FabThen
    public var reset: Bool
    public var env: FabRetry?
    public var escalate: FabEscalate?
    public init(goto: String, max: FabLimit = .unlimited, then: FabThen = .human, reset: Bool = false,
                env: FabRetry? = nil, escalate: FabEscalate? = nil) {
        self.goto = goto; self.max = max; self.then = then; self.reset = reset; self.env = env; self.escalate = escalate
    }
}

public struct FabSourceOps: Codable, Sendable, Equatable {
    public var list: String?
    public var claim: String?
    public var report: String?
    public var close: String?
    public init(list: String? = nil, claim: String? = nil, report: String? = nil, close: String? = nil) {
        self.list = list; self.claim = claim; self.report = report; self.close = close
    }

    public var isEmpty: Bool { list == nil && claim == nil && report == nil && close == nil }
}

public struct FabLabelEdit: Codable, Sendable, Equatable {
    public var add: [String]
    public var remove: [String]
    public init(add: [String] = [], remove: [String] = []) { self.add = add; self.remove = remove }

    public var isEmpty: Bool { add.isEmpty && remove.isEmpty }
}

public struct FabMay: Codable, Sendable, Equatable {
    public var labels: [String]
    public var lanes: [String]
    public init(labels: [String] = [], lanes: [String] = []) { self.labels = labels; self.lanes = lanes }

    public var isEmpty: Bool { labels.isEmpty && lanes.isEmpty }
}

public struct FabTriage: Codable, Sendable, Equatable {
    public static let file = "route.json"

    public var agent: String
    public var spec: String
    public var may: FabMay
    public init(agent: String = "", spec: String = "", may: FabMay = FabMay()) { self.agent = agent; self.spec = spec; self.may = may }
}

public struct FabSourceSpec: Codable, Sendable, Equatable {
    public static let providers = ["github", "command", "mcp", "folder"]
    public static let labelProviders = ["github"]

    public var provider: String
    public var server: String?
    public var discover: String?
    public var query: String
    public var authors: [String]
    public var unverified: Bool
    public var poll: Int?
    public var repo: String?
    public var folder: String?
    public var tools: FabSourceOps
    public var command: String?
    public var commands: FabSourceOps
    public var claimLabels: FabLabelEdit?
    public var triage: FabTriage?

    public init(provider: String, server: String? = nil, discover: String? = nil, query: String = "", authors: [String] = [],
                unverified: Bool = false, poll: Int? = nil, repo: String? = nil, folder: String? = nil,
                tools: FabSourceOps = FabSourceOps(), command: String? = nil, commands: FabSourceOps = FabSourceOps(),
                claimLabels: FabLabelEdit? = nil, triage: FabTriage? = nil) {
        self.provider = provider; self.server = server; self.discover = discover; self.query = query
        self.authors = authors; self.unverified = unverified; self.poll = poll; self.repo = repo; self.folder = folder
        self.tools = tools; self.command = command; self.commands = commands
        self.claimLabels = claimLabels; self.triage = triage
    }
}

public enum FabLandMode: String, Codable, Sendable, Equatable, CaseIterable {
    case merge, pr
}

public enum FabStepKind: Codable, Sendable, Equatable {
    case source(FabSourceSpec)
    case task(agent: String, spec: String, scope: [String], check: String?, produces: String?, delegate: FabDelegate?)
    case expand(from: String, agent: String, max: FabLimit, delegate: FabDelegate?)
    case decide(check: String?, criterion: String?, judge: String?)
    case review(persona: String, rounds: Int, until: String)
    case human
    case land(FabLandMode)
}

public struct FabStep: Codable, Sendable, Equatable {
    public var id: String
    public var needs: [String]
    public var kind: FabStepKind
    public var onFail: FabFail?
    public var verify: FabVerify?
    public var line: Int
    /// The plan's name for an expanded subtask (never read from the YAML); the card shows it instead of the id.
    public var title: String?
    public init(id: String, needs: [String] = [], kind: FabStepKind, onFail: FabFail? = nil, verify: FabVerify? = nil, line: Int = 0, title: String? = nil) {
        self.id = id; self.needs = needs; self.kind = kind; self.onFail = onFail; self.verify = verify; self.line = line; self.title = title
    }

    public static func == (a: FabStep, b: FabStep) -> Bool {
        a.id == b.id && a.needs == b.needs && a.kind == b.kind && a.onFail == b.onFail && a.verify == b.verify
    }
}

public struct FabLane: Codable, Sendable, Equatable {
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

public struct FabBudget: Codable, Sendable, Equatable {
    public var attempts: Int?
    public var tokens: String?
    public var minutes: Int?
    public var daily: String?
    public init(attempts: Int? = nil, tokens: String? = nil, minutes: Int? = nil, daily: String? = nil) {
        self.attempts = attempts; self.tokens = tokens; self.minutes = minutes; self.daily = daily
    }
}

public struct FabDoc: Codable, Sendable, Equatable {
    public var name: String
    public var budget: FabBudget
    public var gate: String?
    public var maxTerminals: Int?
    public var lanes: [FabLane]
    public var steps: [FabStep]
    public init(name: String, budget: FabBudget = FabBudget(), gate: String? = nil, maxTerminals: Int? = nil,
                lanes: [FabLane] = [], steps: [FabStep] = []) {
        self.name = name; self.budget = budget; self.gate = gate; self.maxTerminals = maxTerminals; self.lanes = lanes; self.steps = steps
    }

    public var isContinuous: Bool {
        steps.contains { if case .source = $0.kind { true } else { false } }
    }

    public func triage(_ id: String) -> FabTriage? {
        guard case .source(let src)? = steps.first(where: { $0.id == id })?.kind else { return nil }
        return src.triage
    }
}

public enum FabFormat {
    public static let maxBytes = 262_144
    public static let maxSteps = 200
    public static let maxFiles = 64

    public static func isName(_ s: String) -> Bool {
        guard (1...64).contains(s.utf8.count), let first = s.utf8.first, isLowerOrDigit(first) else { return false }
        return s.utf8.allSatisfy { isLowerOrDigit($0) || $0 == 95 || $0 == 45 }
    }

    private static func isLowerOrDigit(_ c: UInt8) -> Bool { (97...122).contains(c) || (48...57).contains(c) }
}
