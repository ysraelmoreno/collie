import Foundation

public enum FabEditError: Error, Equatable, Sendable {
    case unknownStep(String)
    case unknownLane(String)
    case invalidName(String)
    case duplicate(String)
    case notLinear
    case cycle
    case sourceExists
    case cannotRemoveSource
    case sourceTakesNoNeeds
    case noOutput
    case cannotMove
    case notLand(String)

    public var message: String {
        switch self {
        case .unknownStep(let id): return tr("passo '\(id.prefix(40))' não existe", "step '\(id.prefix(40))' does not exist")
        case .unknownLane(let id): return tr("etapa '\(id.prefix(40))' não existe", "lane '\(id.prefix(40))' does not exist")
        case .invalidName(let id): return tr("nome inválido '\(id.prefix(40))' (a-z0-9_-)", "invalid name '\(id.prefix(40))' (a-z0-9_-)")
        case .duplicate(let id): return tr("'\(id.prefix(40))' já existe", "'\(id.prefix(40))' already exists")
        case .notLinear: return tr("o fluxo tem ramificação: edite o arquivo", "the flow branches: edit the file")
        case .cycle: return tr("a ligação criaria um ciclo (use on.fail para voltar)", "the link would create a cycle (use on.fail to go back)")
        case .sourceExists: return tr("o fluxo já tem uma fonte", "the flow already has a source")
        case .cannotRemoveSource: return tr("a fonte não pode ser removida", "the source cannot be removed")
        case .sourceTakesNoNeeds: return tr("a fonte não recebe ligações", "a source takes no incoming links")
        case .noOutput: return tr("a entrega não tem saída", "land has no output")
        case .cannotMove: return tr("não dá para mover o passo para lá", "the step cannot move there")
        case .notLand(let id): return tr("'\(id.prefix(40))' não é um passo de entrega", "'\(id.prefix(40))' is not a land step")
        }
    }
}

public enum FabKindName: String, CaseIterable, Sendable, Equatable {
    case source, task, expand, decide, review, human, land

    public var base: String {
        switch self {
        case .source: return "intake"
        case .task: return "step"
        case .expand: return "expand"
        case .decide: return "decide"
        case .review: return "review"
        case .human: return "approve"
        case .land: return "ship"
        }
    }

    public var blank: FabStepKind {
        switch self {
        case .source: return .source(FabSourceSpec(provider: "github"))
        case .task: return .task(agent: "", spec: "", scope: [], check: nil, produces: nil, delegate: nil)
        case .expand: return .expand(from: "plan.json", agent: "", max: .unlimited, delegate: nil)
        case .decide: return .decide(check: nil, criterion: nil, judge: nil)
        case .review: return .review(persona: "security", rounds: 3, until: "no-major")
        case .human: return .human
        case .land: return .land(.merge)
        }
    }
}

extension FabDoc {
    public func nextId(for kind: FabKindName) -> String {
        let taken = Set(steps.map(\.id))
        var i = 0
        var id = kind.base
        while taken.contains(id) {
            i += 1
            id = kind.base + String(i + 1)
        }
        return id
    }

    public func chain() -> [String]? {
        if steps.isEmpty { return [] }
        let ids = Set(steps.map(\.id))
        guard ids.count == steps.count else { return nil }
        var next: [String: [String]] = [:]
        var roots: [String] = []
        for s in steps {
            guard s.needs.count <= 1 else { return nil }
            if let n = s.needs.first {
                guard ids.contains(n) else { return nil }
                next[n, default: []].append(s.id)
            } else {
                roots.append(s.id)
            }
        }
        guard roots.count == 1 else { return nil }
        var out = [roots[0]]
        var seen: Set<String> = [roots[0]]
        var cur = roots[0]
        while let n = next[cur] {
            guard n.count == 1, seen.insert(n[0]).inserted else { return nil }
            out.append(n[0])
            cur = n[0]
        }
        return out.count == steps.count ? out : nil
    }

    public func addStep(kind: FabKindName, after: String? = nil, in lane: String) throws(FabEditError) -> FabDoc {
        guard let order = chain() else { throw .notLinear }
        guard let li = lanes.firstIndex(where: { $0.id == lane }) else { throw .unknownLane(lane) }
        if kind == .source && isContinuous { throw .sourceExists }
        var at = 0
        if let a = after {
            guard let i = order.firstIndex(of: a) else { throw .unknownStep(a) }
            at = i + 1
        } else {
            for (k, id) in order.enumerated() where (laneIndex(of: id) ?? -1) <= li { at = k + 1 }
        }
        if kind == .land {
            at = order.count
        } else {
            if at > 0, isLand(order[at - 1]) { at -= 1 }
            if kind == .source {
                at = 0
            } else if at == 0, let first = order.first, isSource(first) {
                at = 1
            }
        }
        let id = nextId(for: kind)
        var d = self
        d.steps.append(FabStep(id: id, kind: kind.blank))
        d.lanes[li].steps.append(id)
        var newOrder = order
        newOrder.insert(id, at: at)
        return d.rewired(newOrder)
    }

    public func removeStep(_ id: String) throws(FabEditError) -> FabDoc {
        guard let s = steps.first(where: { $0.id == id }) else { throw .unknownStep(id) }
        if case .source = s.kind { throw .cannotRemoveSource }
        if let order = chain() { return rewired(order.filter { $0 != id }) }
        var d = self
        d.steps.removeAll { $0.id == id }
        for i in d.steps.indices {
            if d.steps[i].needs.contains(id) {
                var n = d.steps[i].needs.filter { $0 != id }
                for p in s.needs where !n.contains(p) { n.append(p) }
                d.steps[i].needs = n
            }
            if d.steps[i].onFail?.goto == id { d.steps[i].onFail = nil }
        }
        for i in d.lanes.indices { d.lanes[i].steps.removeAll { $0 == id } }
        return d
    }

    public func connect(from: String, to: String) throws(FabEditError) -> FabDoc {
        guard let f = steps.first(where: { $0.id == from }) else { throw .unknownStep(from) }
        guard let ti = steps.firstIndex(where: { $0.id == to }) else { throw .unknownStep(to) }
        if case .land = f.kind { throw .noOutput }
        if case .source = steps[ti].kind { throw .sourceTakesNoNeeds }
        if from == to || descendants(of: to).contains(from) { throw .cycle }
        if steps[ti].needs.contains(from) { return self }
        var d = self
        d.steps[ti].needs.append(from)
        return d
    }

    public func disconnect(from: String, to: String) throws(FabEditError) -> FabDoc {
        guard steps.contains(where: { $0.id == from }) else { throw .unknownStep(from) }
        guard let ti = steps.firstIndex(where: { $0.id == to }) else { throw .unknownStep(to) }
        var d = self
        d.steps[ti].needs.removeAll { $0 == from }
        return d
    }

    public func setFail(_ id: String, _ fail: FabFail?) throws(FabEditError) -> FabDoc {
        guard let i = steps.firstIndex(where: { $0.id == id }) else { throw .unknownStep(id) }
        var d = self
        guard var f = fail else {
            d.steps[i].onFail = nil
            return d
        }
        guard steps.contains(where: { $0.id == f.goto }) else { throw .unknownStep(f.goto) }
        if steps[i].onFail == nil, f.max == .unlimited { f.max = .count(3) }
        d.steps[i].onFail = f
        return d
    }

    public func setLandMode(_ id: String, _ mode: FabLandMode) throws(FabEditError) -> FabDoc {
        guard let i = steps.firstIndex(where: { $0.id == id }) else { throw .unknownStep(id) }
        guard case .land = steps[i].kind else { throw .notLand(id) }
        var d = self
        d.steps[i].kind = .land(mode)
        return d
    }

    public func landMode(_ id: String) -> FabLandMode? {
        guard case .land(let m)? = steps.first(where: { $0.id == id })?.kind else { return nil }
        return m
    }

    public func rename(step old: String, to new: String) throws(FabEditError) -> FabDoc {
        guard FabFormat.isName(new) else { throw .invalidName(new) }
        guard steps.contains(where: { $0.id == old }) else { throw .unknownStep(old) }
        if old == new { return self }
        guard !steps.contains(where: { $0.id == new }) else { throw .duplicate(new) }
        var d = self
        for i in d.steps.indices {
            if d.steps[i].id == old { d.steps[i].id = new }
            d.steps[i].needs = d.steps[i].needs.map { $0 == old ? new : $0 }
            if d.steps[i].onFail?.goto == old { d.steps[i].onFail?.goto = new }
        }
        for i in d.lanes.indices { d.lanes[i].steps = d.lanes[i].steps.map { $0 == old ? new : $0 } }
        return d
    }

    public func rename(lane old: String, to new: String) throws(FabEditError) -> FabDoc {
        guard FabFormat.isName(new) else { throw .invalidName(new) }
        guard let i = lanes.firstIndex(where: { $0.id == old }) else { throw .unknownLane(old) }
        if old == new { return self }
        guard !lanes.contains(where: { $0.id == new }) else { throw .duplicate(new) }
        var d = self
        d.lanes[i].id = new
        return d.mappingMay { $0 == old ? new : $0 }
    }

    public func addLane(_ id: String, herd: String = "", wip: Int = 1) throws(FabEditError) -> FabDoc {
        guard FabFormat.isName(id) else { throw .invalidName(id) }
        guard !lanes.contains(where: { $0.id == id }) else { throw .duplicate(id) }
        var d = self
        d.lanes.append(FabLane(id: id, herd: herd, wip: Swift.max(1, wip)))
        return d
    }

    public func removeLane(_ id: String) throws(FabEditError) -> FabDoc {
        guard let lane = lanes.first(where: { $0.id == id }) else { throw .unknownLane(id) }
        var d = self
        for sid in lane.steps {
            guard let s = d.steps.first(where: { $0.id == sid }) else { continue }
            if case .source = s.kind { continue }
            d = try d.removeStep(sid)
        }
        d.lanes.removeAll { $0.id == id }
        return d.mappingMay { $0 == id ? nil : $0 }
    }

    private func mappingMay(_ change: (String) -> String?) -> FabDoc {
        var d = self
        for i in d.steps.indices {
            guard case .source(var src) = d.steps[i].kind, var triage = src.triage else { continue }
            triage.may.lanes = triage.may.lanes.compactMap(change)
            src.triage = triage
            d.steps[i].kind = .source(src)
        }
        return d
    }

    public func moveLane(_ id: String, by offset: Int) throws(FabEditError) -> FabDoc {
        guard let i = lanes.firstIndex(where: { $0.id == id }) else { throw .unknownLane(id) }
        let j = Swift.min(Swift.max(i + offset, 0), lanes.count - 1)
        var d = self
        let lane = d.lanes.remove(at: i)
        d.lanes.insert(lane, at: j)
        return d.sortChain()
    }

    public func move(step id: String, toLane lane: String) throws(FabEditError) -> FabDoc {
        guard steps.contains(where: { $0.id == id }) else { throw .unknownStep(id) }
        guard let li = lanes.firstIndex(where: { $0.id == lane }) else { throw .unknownLane(lane) }
        var d = self
        for i in d.lanes.indices { d.lanes[i].steps.removeAll { $0 == id } }
        d.lanes[li].steps.append(id)
        return d.sortChain()
    }

    public func move(step id: String, by offset: Int) throws(FabEditError) -> FabDoc {
        guard let order = chain() else { throw .notLinear }
        guard let i = order.firstIndex(of: id) else { throw .unknownStep(id) }
        let j = i + offset
        guard j >= 1, j < order.count, laneIndex(of: id) == laneIndex(of: order[j]) else { throw .cannotMove }
        var o = order
        o.swapAt(i, j)
        return rewired(o)
    }

    public func sortChain() -> FabDoc {
        guard let order = chain() else { return self }
        var keyed: [(id: String, lane: Int, pos: Int)] = []
        for (i, id) in order.enumerated() {
            keyed.append((id: id, lane: isLand(id) ? Int.max : (laneIndex(of: id) ?? -1), pos: i))
        }
        keyed.sort { $0.lane != $1.lane ? $0.lane < $1.lane : $0.pos < $1.pos }
        return rewired(keyed.map(\.id))
    }

    public static func template(_ name: String) -> FabDoc {
        let key = name.lowercased()
        let isFeature = key.hasPrefix("feat")
        let isBug = key.hasPrefix("bug") || key.hasPrefix("corre")
        let budget = FabBudget(attempts: 4, minutes: 180)
        let source = FabStep(id: "intake", kind: FabKindName.source.blank)
        let intake = FabLane(id: "intake", steps: ["intake"], enter: "claimed")
        guard isFeature || isBug else {
            return FabDoc(name: tr("Minha fábrica", "My factory"), budget: budget, lanes: [intake], steps: [source])
        }
        let first = isBug ? "repro" : "plan"
        let second = isBug ? "fix" : "build"
        let firstSpec = isBug
            ? tr("Leia item.md e reproduza o bug; escreva repro.md com os passos.", "Read item.md and reproduce the bug; write repro.md with the steps.")
            : tr("Leia item.md e escreva plan.json: uma subtarefa por item.", "Read item.md and write plan.json: one subtask per item.")
        let firstStep = FabStep(id: first, needs: ["intake"], kind: .task(
            agent: "shepherd", spec: firstSpec, scope: [], check: nil,
            produces: isBug ? "repro.md" : "plan.json", delegate: nil))
        let secondStep: FabStep
        if isBug {
            secondStep = FabStep(id: second, needs: [first], kind: .task(
                agent: "backend", spec: tr("Corrija o bug descrito em repro.md.", "Fix the bug described in repro.md."),
                scope: [], check: nil, produces: nil, delegate: nil))
        } else {
            secondStep = FabStep(id: second, needs: [first], kind: .expand(from: "plan.json", agent: "backend", max: .count(6), delegate: nil))
        }
        let criterion = tr("O resultado atende ao item e tem testes", "The result satisfies the item and has tests")
        let decide = FabStep(id: "decide", needs: [second],
                             kind: .decide(check: nil, criterion: criterion, judge: nil),
                             onFail: FabFail(goto: first, max: .count(3), then: .human))
        let review = FabStep(id: "review", needs: ["decide"],
                             kind: .review(persona: "security", rounds: isBug ? 2 : 3, until: "no-major"),
                             onFail: FabFail(goto: second, max: .count(2), then: .human))
        let ship = FabStep(id: "ship", needs: ["review"], kind: .land(.merge))
        let title = isBug ? tr("Fábrica de correção de bugs", "Bug fix factory") : tr("Fábrica de features", "Feature factory")
        return FabDoc(
            name: title,
            budget: budget,
            lanes: [
                intake,
                FabLane(id: "dev", wip: 1, steps: [first, second, "decide"], enter: "in-progress", done: "in-review", fail: "rework"),
                FabLane(id: "qa", wip: 1, steps: ["review", "ship"], enter: "in-review", done: "done", fail: "rework"),
            ],
            steps: [source, firstStep, secondStep, decide, review, ship])
    }

    private func laneIndex(of id: String) -> Int? { lanes.firstIndex { $0.steps.contains(id) } }

    private func isLand(_ id: String) -> Bool {
        if case .land? = steps.first(where: { $0.id == id })?.kind { return true }
        return false
    }

    private func isSource(_ id: String) -> Bool {
        if case .source? = steps.first(where: { $0.id == id })?.kind { return true }
        return false
    }

    private func descendants(of id: String) -> Set<String> {
        var out = Set<String>()
        var queue = [id]
        while let c = queue.popLast() {
            for s in steps where s.needs.contains(c) {
                if out.insert(s.id).inserted { queue.append(s.id) }
            }
        }
        return out
    }

    private func rewired(_ order: [String]) -> FabDoc {
        var byId: [String: FabStep] = [:]
        for s in steps where byId[s.id] == nil { byId[s.id] = s }
        var laneOf: [String: Int] = [:]
        for (i, l) in lanes.enumerated() {
            for sid in l.steps where laneOf[sid] == nil { laneOf[sid] = i }
        }
        var pos: [String: Int] = [:]
        for (i, id) in order.enumerated() { pos[id] = i }
        var d = self
        d.steps = []
        for (i, id) in order.enumerated() {
            guard var s = byId[id] else { continue }
            s.needs = i == 0 ? [] : [order[i - 1]]
            if var f = s.onFail {
                func earlier(_ target: String) -> Bool { (pos[target] ?? Int.max) < i }
                if let e = f.escalate, !earlier(e.goto) { f.escalate = nil }
                if !f.goto.isEmpty, f.goto != FabFail.fabSelf, !earlier(f.goto) {
                    f.goto = ""
                    f.escalate = nil
                }
                s.onFail = f.goto.isEmpty && f.env == nil ? nil : f
            }
            d.steps.append(s)
        }
        if order.count > 1, let last = order.last, case .land? = byId[last]?.kind, let prev = laneOf[order[order.count - 2]] {
            laneOf[last] = prev
        }
        let finalLanes = laneOf
        for i in d.lanes.indices { d.lanes[i].steps = order.filter { finalLanes[$0] == i } }
        return d
    }
}
