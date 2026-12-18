import Foundation

public struct FabItemInput: Codable, Sendable, Equatable {
    public var id: String
    public init(id: String) { self.id = id }
}

public enum FabStage: String, Codable, Sendable, Equatable {
    case run, check, judge, human
}

public enum FabPhase: String, Codable, Sendable, Equatable {
    case running, done, failed, deferred
}

public struct FabItemCursor: Codable, Sendable, Equatable {
    public var item: String
    public var passed: Set<String>
    public var stage: [String: FabStage]
    public var runs: [String: Int]
    public var loops: [String: Int]
    public var retries: [String: Int]?
    public var failures: Int
    public var minutes: Int
    public var lane: String?
    public var status: FabStatusEvent?
    public var blocked: String?
    public var skipped: Set<String>?
    public var phase: FabPhase

    public init(item: String) {
        self.item = item
        self.passed = []
        self.stage = [:]
        self.runs = [:]
        self.loops = [:]
        self.failures = 0
        self.minutes = 0
        self.lane = nil
        self.status = nil
        self.blocked = nil
        self.phase = .running
    }
}

public enum FabEventIn: Sendable, Equatable {
    case passed(String)
    case routed(String, lane: String?)
    case failed(String, String, FabCause = .dev)
    case humanAllowed(String)
    case humanDenied
    case blocked(String)
    case stopped
    case elapsed(Int)
}

public enum FabEffect: Sendable, Equatable {
    case runTask(String)
    case runExpand(String)
    case check(String)
    case judge(String)
    case review(String, Int)
    case askHuman(String)
    case land(String)
    case setStatus(FabStatusEvent)
    case resetWork(String)
    case cancel(String)
    case finish(FabCloseResult)
    case `defer`(String)
}

public struct FabMachine: Sendable {
    private let doc: FabDoc
    private let byId: [String: FabStep]
    private let dependents: [String: [String]]
    private let laneOf: [String: String]
    private let lanes: [String: FabLane]

    public init(doc: FabDoc) {
        var byId: [String: FabStep] = [:]
        var dependents: [String: [String]] = [:]
        for s in doc.steps where byId[s.id] == nil { byId[s.id] = s }
        for s in doc.steps {
            for n in s.needs { dependents[n, default: []].append(s.id) }
        }
        var laneOf: [String: String] = [:]
        var lanes: [String: FabLane] = [:]
        for l in doc.lanes {
            lanes[l.id] = l
            for sid in l.steps where laneOf[sid] == nil { laneOf[sid] = l.id }
        }
        self.doc = doc
        self.byId = byId
        self.dependents = dependents
        self.laneOf = laneOf
        self.lanes = lanes
    }

    public func start(item: FabItemInput) -> (FabItemCursor, [FabEffect]) {
        var c = FabItemCursor(item: item.id)
        var fx: [FabEffect] = []
        emit(.started, &c, &fx)
        for s in doc.steps {
            if case .source(let src) = s.kind {
                if c.lane == nil { c.lane = laneOf[s.id] }
                if src.triage != nil {
                    c.runs[s.id, default: 0] += 1
                    c.stage[s.id] = .run
                    fx.append(.runTask(s.id))
                } else {
                    c.passed.insert(s.id)
                }
            }
        }
        advance(&c, &fx)
        return (c, fx)
    }

    public func step(_ cursor: FabItemCursor, _ event: FabEventIn) -> (FabItemCursor, [FabEffect]) {
        guard cursor.phase == .running else { return (cursor, []) }
        var c = cursor
        var fx: [FabEffect] = []
        switch event {
        case .stopped: stop(&c, &fx)
        case .elapsed(let minutes): elapsed(minutes, &c, &fx)
        case .humanDenied: deny(&c, &fx)
        case .blocked: block(&c, &fx)
        case .humanAllowed(let id): allow(id, &c, &fx)
        case .passed(let id): pass(id, &c, &fx)
        case .routed(let id, let lane): route(id, lane, &c, &fx)
        case .failed(let id, _, let cause): fail(id, cause, &c, &fx)
        }
        return (c, fx)
    }

    /// Puts a deferred or failed item back to work: `passed`, `skipped` and `runs` stay; stages, the budget spent, loops and
    /// retries reset. nil for an item that is running or done.
    public func retry(_ cursor: FabItemCursor) -> (FabItemCursor, [FabEffect])? {
        guard cursor.phase == .deferred || cursor.phase == .failed else { return nil }
        var c = cursor
        var fx: [FabEffect] = []
        c.phase = .running
        c.stage = [:]
        c.blocked = nil
        c.minutes = 0
        c.failures = 0
        c.loops = [:]
        c.retries = nil
        if c.status != .inProgress { emit(.inProgress, &c, &fx) }
        advance(&c, &fx)
        return (c, fx)
    }

    private func emit(_ e: FabStatusEvent, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        c.status = e
        fx.append(.setStatus(e))
    }

    private func settle(_ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        if c.status == .needsHuman, c.blocked == nil, !c.stage.values.contains(.human) {
            emit(.inProgress, &c, &fx)
        }
    }

    private func cancelAll(_ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        for s in doc.steps where c.stage[s.id] != nil { fx.append(.cancel(s.id)) }
        c.stage = [:]
        c.blocked = nil
    }

    private func deferItem(_ reason: String, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        cancelAll(&c, &fx)
        c.phase = .deferred
        fx.append(.defer(reason))
    }

    private func failItem(_ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        cancelAll(&c, &fx)
        emit(.failed, &c, &fx)
        c.phase = .failed
        fx.append(.finish(.failed))
    }

    private func stop(_ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        deferItem("stopped", &c, &fx)
    }

    private func elapsed(_ minutes: Int, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        c.minutes = minutes
        if let limit = doc.budget.minutes, minutes >= limit { deferItem("minutes", &c, &fx) }
    }

    private func block(_ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        guard c.blocked == nil else { return }
        guard let id = doc.steps.first(where: { c.stage[$0.id] != nil && c.stage[$0.id] != .human })?.id else {
            deferItem("blocked", &c, &fx)
            return
        }
        c.blocked = id
        emit(.needsHuman, &c, &fx)
        fx.append(.askHuman(id))
    }

    private func askHuman(_ id: String, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        c.stage[id] = .human
        emit(.needsHuman, &c, &fx)
        fx.append(.askHuman(id))
        advance(&c, &fx)
    }

    private func allow(_ id: String, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        guard let st = c.stage[id] else { return }
        if c.blocked == id {
            c.blocked = nil
            settle(&c, &fx)
            fx.append(effect(id, st, c))
            return
        }
        guard st == .human, c.blocked == nil else { return }
        c.stage[id] = nil
        c.passed.insert(id)
        settle(&c, &fx)
        advance(&c, &fx)
    }

    private func deny(_ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        guard c.blocked == nil, let id = doc.steps.first(where: { c.stage[$0.id] == .human })?.id, let s = byId[id],
              case .human = s.kind, let f = s.onFail, byId[f.goto] != nil else {
            failItem(&c, &fx)
            return
        }
        c.stage[id] = .run
        fail(id, .dev, &c, &fx)
        if c.phase == .running { settle(&c, &fx) }
    }

    private func pass(_ id: String, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        guard c.blocked == nil, let st = c.stage[id], st != .human, let s = byId[id] else { return }
        c.stage[id] = nil
        var next: FabStage?
        switch (s.kind, st) {
        case (.task(_, _, _, let check, _, _), .run) where s.verify != nil:
            let v = s.verify
            if !(v?.check ?? check ?? "").isEmpty { next = .check } else if !(v?.judge ?? "").isEmpty { next = .judge }
        case (.task, .check) where !(s.verify?.judge ?? "").isEmpty: next = .judge
        case (.task(_, _, _, let check?, _, _), .run) where !check.isEmpty: next = .check
        case (.decide(_, let criterion?, _), .check) where !criterion.isEmpty: next = .judge
        default: break
        }
        if let next {
            c.stage[id] = next
            fx.append(effect(id, next, c))
        } else {
            c.passed.insert(id)
        }
        advance(&c, &fx)
    }

    private func route(_ id: String, _ lane: String?, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        guard c.blocked == nil, c.stage[id] == .run, let s = byId[id], case .source(let src) = s.kind, let triage = src.triage else { return }
        if let lane, !triage.may.lanes.contains(lane) {
            block(&c, &fx)
            return
        }
        if lane == nil, !triage.may.lanes.isEmpty {
            block(&c, &fx)
            return
        }
        var skip = Set<String>()
        for l in triage.may.lanes where l != lane {
            for sid in lanes[l]?.steps ?? [] where sid != id && laneOf[sid] == l { skip.insert(sid) }
        }
        c.skipped = skip.isEmpty ? nil : skip
        c.passed.formUnion(skip)
        pass(id, &c, &fx)
    }

    private func exhausted(_ id: String, _ then: FabThen, _ reason: String, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        switch then {
        case .human: askHuman(id, &c, &fx)
        case .defer: deferItem(reason, &c, &fx)
        case .stop: failItem(&c, &fx)
        }
    }

    private func fail(_ id: String, _ cause: FabCause, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        guard c.blocked == nil, let st = c.stage[id], st != .human, let s = byId[id] else { return }
        if cause == .env, let r = s.onFail?.env {
            c.stage[id] = nil
            let n = (c.retries?[id] ?? 0) + 1
            if n <= r.retry {
                c.retries = (c.retries ?? [:]).merging([id: n]) { $1 }
                begin(s, &c, &fx)
            } else {
                exhausted(id, r.then, "retries", &c, &fx)
            }
            return
        }
        if case .source = s.kind {
            c.failures += 1
            if let limit = doc.budget.attempts, c.failures >= limit {
                c.stage[id] = nil
                deferItem("attempts", &c, &fx)
                return
            }
            block(&c, &fx)
            return
        }
        c.stage[id] = nil
        c.failures += 1
        if let limit = doc.budget.attempts, c.failures >= limit {
            deferItem("attempts", &c, &fx)
            return
        }
        guard let f = s.onFail else {
            askHuman(id, &c, &fx)
            return
        }
        let target = f.goto == FabFail.fabSelf ? id : f.goto
        guard byId[target] != nil else {
            askHuman(id, &c, &fx)
            return
        }
        let key = id + ">" + target
        let n = (c.loops[key] ?? 0) + 1
        c.loops[key] = n
        if case .count(let limit) = f.max, n > limit {
            guard let e = f.escalate, byId[e.goto] != nil else {
                exhausted(id, f.then, "loops", &c, &fx)
                return
            }
            let ekey = id + ">>" + e.goto
            let en = (c.loops[ekey] ?? 0) + 1
            c.loops[ekey] = en
            if case .count(let elimit) = e.max, en > elimit {
                exhausted(id, f.then, "loops", &c, &fx)
                return
            }
            loopBack(from: id, to: e.goto, reset: f.reset, &c, &fx)
            return
        }
        loopBack(from: id, to: target, reset: f.reset, &c, &fx)
    }

    private func loopBack(from id: String, to goto: String, reset: Bool, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        var closure: Set<String> = [goto]
        var queue = [goto]
        while let n = queue.popLast() {
            for d in dependents[n] ?? [] {
                if closure.insert(d).inserted { queue.append(d) }
            }
        }
        for s in doc.steps where closure.contains(s.id) && c.stage[s.id] != nil {
            fx.append(.cancel(s.id))
            c.stage[s.id] = nil
        }
        c.passed.subtract(closure)
        c.passed.formUnion(c.skipped ?? [])
        let taken = id + ">" + goto
        for sid in closure {
            c.retries?[sid] = nil
            let own = sid + ">" + sid
            if own != taken { c.loops[own] = nil }
        }
        if reset { fx.append(.resetWork(goto)) }
        if let from = laneOf[id], let to = laneOf[goto], from != to, lanes[from]?.fail != nil {
            emit(.failed, &c, &fx)
            c.lane = to
        }
        advance(&c, &fx)
    }

    private func effect(_ id: String, _ st: FabStage, _ c: FabItemCursor) -> FabEffect {
        switch (byId[id]?.kind, st) {
        case (.expand?, .run): return .runExpand(id)
        case (.land?, .run): return .land(id)
        case (_, .check): return .check(id)
        case (.review?, .judge): return .review(id, c.runs[id] ?? 1)
        case (_, .judge): return .judge(id)
        case (_, .human): return .askHuman(id)
        default: return .runTask(id)
        }
    }

    private func begin(_ s: FabStep, _ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        if let l = laneOf[s.id], l != c.lane {
            c.lane = l
            if lanes[l]?.enter != nil { emit(.inProgress, &c, &fx) }
        }
        c.runs[s.id, default: 0] += 1
        let st: FabStage
        switch s.kind {
        case .source(let src) where src.triage != nil:
            c.passed.subtract(c.skipped ?? [])
            c.skipped = nil
            st = .run
        case .source:
            c.passed.insert(s.id)
            return
        case .task, .expand, .land:
            st = .run
        case .decide(let check, let criterion, _):
            if !(check ?? "").isEmpty {
                st = .check
            } else if !(criterion ?? "").isEmpty {
                st = .judge
            } else {
                c.passed.insert(s.id)
                return
            }
        case .review:
            st = .judge
        case .human:
            st = .human
        }
        c.stage[s.id] = st
        if st == .human { emit(.needsHuman, &c, &fx) }
        fx.append(effect(s.id, st, c))
    }

    private func advance(_ c: inout FabItemCursor, _ fx: inout [FabEffect]) {
        var again = true
        while again, c.phase == .running, c.blocked == nil {
            again = false
            if doc.steps.allSatisfy({ c.passed.contains($0.id) }) {
                emit(.done, &c, &fx)
                c.phase = .done
                fx.append(.finish(.done))
                return
            }
            for s in doc.steps where !c.passed.contains(s.id) && c.stage[s.id] == nil {
                guard s.needs.allSatisfy({ c.passed.contains($0) }) else { continue }
                begin(s, &c, &fx)
                if c.passed.contains(s.id) { again = true }
            }
        }
    }
}
