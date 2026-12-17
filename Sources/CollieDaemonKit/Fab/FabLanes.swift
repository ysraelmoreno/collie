import Foundation
import CollieCore
import CollieProtocol

typealias FabTeamLookup = @Sendable (_ herd: String, _ cwd: String) async -> FabTeam?

struct FabTeam: Codable, Sendable, Equatable {
    var herd: String
    var agent: String
    var command: String?
    var prompt: String?
    var rules: String?
    var context: String?

    init(herd: String, agent: String, command: String? = nil, prompt: String? = nil, rules: String? = nil, context: String? = nil) {
        self.herd = herd; self.agent = agent; self.command = command; self.prompt = prompt; self.rules = rules; self.context = context
    }

    init?(herd: Herd) {
        guard let t = herd.terminals.first(where: { !$0.isShepherd }) ?? herd.terminals.first else { return nil }
        self.init(herd: herd.id, agent: t.preset.rawValue, command: t.command, prompt: t.role, rules: t.rules, context: t.context ?? herd.context)
    }

    var note: String? {
        var parts: [String] = []
        if let rules, !rules.isEmpty { parts.append(tr("# Regras do time", "# Team rules") + "\n\n" + FabIntake.cleanBody(rules)) }
        if let context, !context.isEmpty { parts.append(tr("# Contexto do time", "# Team context") + "\n\n" + FabIntake.cleanBody(context)) }
        if let prompt, !prompt.isEmpty { parts.append(tr("# Papel do time", "# Team role") + "\n\n" + FabIntake.cleanBody(prompt)) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    func applied(to step: FabStep) -> FabStep {
        guard case .task(_, let spec, let scope, let check, let produces, let delegate) = step.kind, !agent.isEmpty else { return step }
        var out = step
        out.kind = .task(agent: agent, spec: spec, scope: scope, check: check, produces: produces, delegate: delegate)
        return out
    }
}

struct FabLaneWord: Sendable, Equatable {
    var send: Bool
    var word: String?
}

struct FabLaneGate: Sendable, Equatable {
    enum Verdict { case take, skip, drop }

    private(set) var holding: [String: String] = [:]
    private(set) var queue: [String: [String]] = [:]

    func count(_ lane: String) -> Int { holding.values.filter { $0 == lane }.count }
    func holds(_ id: String, _ lane: String) -> Bool { holding[id] == lane }
    func isQueued(_ id: String) -> Bool { queue.values.contains { $0.contains(id) } }
    func waiting(_ lane: String) -> [String] { queue[lane] ?? [] }

    mutating func request(_ id: String, lane: String, wip: Int) -> Bool {
        if holding[id] == lane { return true }
        holding[id] = nil
        if queue[lane]?.contains(id) == true { return false }
        if count(lane) < wip, (queue[lane] ?? []).isEmpty {
            holding[id] = lane
            return true
        }
        queue[lane, default: []].append(id)
        return false
    }

    mutating func release(_ id: String) { holding[id] = nil }

    mutating func forget(_ id: String) {
        holding[id] = nil
        for lane in Array(queue.keys) {
            queue[lane]?.removeAll { $0 == id }
            if queue[lane]?.isEmpty == true { queue[lane] = nil }
        }
    }

    mutating func promote(_ lane: String, wip: Int, _ decide: (String) -> Verdict) {
        var rest = queue[lane] ?? []
        var index = 0
        while index < rest.count, count(lane) < wip {
            let id = rest[index]
            switch decide(id) {
            case .take:
                rest.remove(at: index)
                holding[id] = lane
            case .skip: index += 1
            case .drop: rest.remove(at: index)
            }
        }
        queue[lane] = rest.isEmpty ? nil : rest
    }
}

enum FabLanes {
    static func stepId(_ fx: FabEffect) -> String? {
        switch fx {
        case .runTask(let s), .runExpand(let s), .check(let s), .judge(let s), .review(let s, _), .askHuman(let s), .land(let s): s
        case .setStatus, .resetWork, .cancel, .finish, .defer: nil
        }
    }

    static func lane(of step: String, _ doc: FabDoc) -> String? {
        doc.lanes.first { $0.steps.contains(step) }?.id
    }

    static func entry(_ doc: FabDoc, _ machine: FabMachine, _ item: FabItemState) -> String? {
        let effects = item.cursor.map { FabRunner.resume($0, doc) } ?? machine.start(item: FabItemInput(id: item.id)).1
        for fx in effects {
            if let sid = stepId(fx), let lane = lane(of: sid, doc) { return lane }
        }
        return nil
    }

    static func word(_ event: FabStatusEvent, before: String?, after: String?, _ doc: FabDoc) -> String? {
        func find(_ id: String?) -> FabLane? { id.flatMap { i in doc.lanes.first { $0.id == i } } }
        switch event {
        case .inProgress: return find(after)?.enter
        case .failed: return find(before)?.fail
        case .done: return find(after ?? before)?.done
        case .started, .needsHuman: return nil
        }
    }

    static func words(_ effects: [FabEffect], before: FabItemCursor?, after: FabItemCursor, _ doc: FabDoc) -> [FabStatusEvent: FabLaneWord] {
        var out: [FabStatusEvent: FabLaneWord] = [:]
        for case .setStatus(let e) in effects {
            let send: Bool
            switch e {
            case .started, .done: send = false
            case .failed: send = after.phase == .running
            case .inProgress, .needsHuman: send = true
            }
            out[e] = FabLaneWord(send: send, word: word(e, before: before?.lane, after: after.lane, doc))
        }
        return out
    }
}
