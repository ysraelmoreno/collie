import Foundation
import CollieCore
import CollieProtocol

public enum FabField: String, CaseIterable, Sendable {
    case provider, server, discover, query, authors
    case agent, spec, scope, check, produces
    case from, max
    case criterion, judge
    case persona, rounds, until
    case claimAdd, claimRemove, triageAgent, triageSpec, mayLabels, mayLanes
}

extension FabStepKind {
    static func limit(_ text: String) -> FabLimit? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if t.isEmpty || t == "unlimited" || t == "∞" || t == "*" { return .unlimited }
        guard let n = Int(t), n >= 1 else { return nil }
        return .count(n)
    }

    static func limitText(_ l: FabLimit) -> String {
        if case .count(let n) = l { String(n) } else { "" }
    }

    func value(_ f: FabField) -> String? {
        switch (self, f) {
        case (.source(let src), .provider): return src.provider
        case (.source(let src), .server): return src.server ?? ""
        case (.source(let src), .discover): return src.discover ?? ""
        case (.source(let src), .query): return src.query
        case (.source(let src), .authors): return src.authors.joined(separator: ", ")
        case (.source(let src), .claimAdd): return (src.claimLabels?.add ?? []).joined(separator: ", ")
        case (.source(let src), .claimRemove): return (src.claimLabels?.remove ?? []).joined(separator: ", ")
        case (.source(let src), .triageAgent): return src.triage?.agent ?? ""
        case (.source(let src), .triageSpec): return src.triage?.spec ?? ""
        case (.source(let src), .mayLabels): return (src.triage?.may.labels ?? []).joined(separator: ", ")
        case (.source(let src), .mayLanes): return (src.triage?.may.lanes ?? []).joined(separator: ", ")
        case (.task(let a, _, _, _, _, _), .agent): return a
        case (.task(_, let s, _, _, _, _), .spec): return s
        case (.task(_, _, let s, _, _, _), .scope): return s.joined(separator: ", ")
        case (.task(_, _, _, let c, _, _), .check): return c ?? ""
        case (.task(_, _, _, _, let p, _), .produces): return p ?? ""
        case (.expand(let f, _, _, _), .from): return f
        case (.expand(_, let a, _, _), .agent): return a
        case (.expand(_, _, let m, _), .max): return Self.limitText(m)
        case (.decide(let c, _, _), .check): return c ?? ""
        case (.decide(_, let c, _), .criterion): return c ?? ""
        case (.decide(_, _, let j), .judge): return j ?? ""
        case (.review(let p, _, _), .persona): return p
        case (.review(_, let r, _), .rounds): return String(r)
        case (.review(_, _, let u), .until): return u
        default: return nil
        }
    }

    func with(_ f: FabField, _ v: String) -> FabStepKind {
        let t = v.trimmingCharacters(in: .whitespaces)
        let opt: String? = t.isEmpty ? nil : t
        let list = t.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        switch self {
        case .source(var src):
            switch f {
            case .provider: src.provider = t
            case .server: src.server = opt
            case .discover: src.discover = opt
            case .query: src.query = t
            case .authors: src.authors = list
            case .claimAdd, .claimRemove:
                var claim = src.claimLabels ?? FabLabelEdit()
                if f == .claimAdd { claim.add = list } else { claim.remove = list }
                src.claimLabels = claim.isEmpty ? nil : claim
            case .triageAgent, .triageSpec, .mayLabels, .mayLanes:
                var triage = src.triage ?? FabTriage()
                switch f {
                case .triageAgent: triage.agent = t
                case .triageSpec: triage.spec = t
                case .mayLabels: triage.may.labels = list
                default: triage.may.lanes = list
                }
                src.triage = triage == FabTriage() ? nil : triage
            default: return self
            }
            return .source(src)
        case .task(let a, let s, let sc, let c, let p, let d):
            switch f {
            case .agent: return .task(agent: t, spec: s, scope: sc, check: c, produces: p, delegate: d)
            case .spec: return .task(agent: a, spec: t, scope: sc, check: c, produces: p, delegate: d)
            case .scope: return .task(agent: a, spec: s, scope: list, check: c, produces: p, delegate: d)
            case .check: return .task(agent: a, spec: s, scope: sc, check: opt, produces: p, delegate: d)
            case .produces: return .task(agent: a, spec: s, scope: sc, check: c, produces: opt, delegate: d)
            default: return self
            }
        case .expand(let fr, let a, let m, let d):
            switch f {
            case .from: return .expand(from: t, agent: a, max: m, delegate: d)
            case .agent: return .expand(from: fr, agent: t, max: m, delegate: d)
            case .max:
                guard let l = Self.limit(t) else { return self }
                return .expand(from: fr, agent: a, max: l, delegate: d)
            default: return self
            }
        case .decide(let c, let cr, let j):
            switch f {
            case .check: return .decide(check: opt, criterion: cr, judge: j)
            case .criterion: return .decide(check: c, criterion: opt, judge: j)
            case .judge: return .decide(check: c, criterion: cr, judge: opt)
            default: return self
            }
        case .review(let p, let r, let u):
            switch f {
            case .persona: return .review(persona: t, rounds: r, until: u)
            case .rounds:
                guard let n = Int(t), n >= 1 else { return self }
                return .review(persona: p, rounds: n, until: u)
            case .until: return .review(persona: p, rounds: r, until: t)
            default: return self
            }
        case .human, .land:
            return self
        }
    }
}

extension FabLandMode {
    public var label: String {
        switch self {
        case .merge: tr("Mesclar", "Merge")
        case .pr: tr("Abrir PR", "Open PR")
        }
    }

    public var hint: String {
        switch self {
        case .merge: tr("Mescla na base se o pré-check da árvore e o factory.land da base passarem.",
                        "Merges into the base if the tree precheck and the base's factory.land pass.")
        case .pr: tr("Empurra só a branch da baia para o remoto do cercado e abre uma PR para a base; não mescla nada.",
                     "Pushes only the bay's branch to the paddock's remote and opens a PR to the base; merges nothing.")
        }
    }
}

@MainActor public final class FabEditorModel: ObservableObject {
    public static let undoDepth = 100

    @Published public private(set) var doc: FabDoc
    @Published public private(set) var issues: [FabIssue]
    @Published public private(set) var error: String?
    @Published public private(set) var saving = false
    @Published public private(set) var commentsAccepted = false

    public let id: String
    private let cwd: String
    private let call: PanelHostContext.Call
    private let hadComment: Bool
    private var saved: FabDoc
    private var undoStack: [FabDoc] = []
    private var redoStack: [FabDoc] = []

    public init(id: String, doc: FabDoc, original: String, cwd: String, call: @escaping PanelHostContext.Call) {
        self.id = id; self.doc = doc; self.saved = doc; self.cwd = cwd; self.call = call
        self.hadComment = FabDoc.hasComment(original)
        self.issues = FabValidator.validate(doc)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var isDirty: Bool { doc != saved }
    public var hasErrors: Bool { issues.contains { $0.level == .error } }
    public var needsCommentConfirmation: Bool { hadComment && !commentsAccepted }

    public func confirmComments() { commentsAccepted = true }

    public func apply(_ edit: (FabDoc) throws -> FabDoc) {
        guard !saving else { return }
        let next: FabDoc
        do { next = try edit(doc) } catch {
            self.error = (error as? FabEditError)?.message ?? tr("edição inválida", "invalid edit")
            return
        }
        error = nil
        guard next != doc else { return }
        undoStack.append(doc)
        if undoStack.count > Self.undoDepth { undoStack.removeFirst(undoStack.count - Self.undoDepth) }
        redoStack = []
        show(next)
    }

    public func undo() {
        guard !saving, let previous = undoStack.popLast() else { return }
        redoStack.append(doc)
        error = nil
        show(previous)
    }

    public func redo() {
        guard !saving, let next = redoStack.popLast() else { return }
        undoStack.append(doc)
        error = nil
        show(next)
    }

    private func show(_ new: FabDoc) {
        doc = new
        issues = FabValidator.validate(new)
    }

    public func update(step id: String, _ change: (inout FabStep) -> Void) {
        apply { d in
            guard let i = d.steps.firstIndex(where: { $0.id == id }) else { throw FabEditError.unknownStep(id) }
            var n = d
            change(&n.steps[i])
            return n
        }
    }

    public func set(_ field: FabField, of id: String, to value: String) {
        update(step: id) { $0.kind = $0.kind.with(field, value) }
    }

    public func setLandMode(_ mode: FabLandMode, of id: String) {
        apply { try $0.setLandMode(id, mode) }
    }

    public static func landMode(of step: FabStep) -> FabLandMode? {
        if case .land(let m) = step.kind { return m }
        return nil
    }

    public static func fields(of step: FabStep) -> [FabField] {
        switch step.kind {
        case .source: [.provider, .server, .discover, .query, .authors, .claimAdd, .claimRemove, .triageAgent, .triageSpec, .mayLabels, .mayLanes]
        case .task: [.agent, .spec, .scope, .check, .produces]
        case .expand: [.from, .agent, .max]
        case .decide: [.check, .criterion, .judge]
        case .review: [.persona, .rounds, .until]
        case .human, .land: []
        }
    }

    public static func parseLimit(_ text: String) -> FabLimit? { FabStepKind.limit(text) }

    public static func limitText(_ limit: FabLimit) -> String { FabStepKind.limitText(limit) }

    public static func value(_ field: FabField, of step: FabStep) -> String { step.kind.value(field) ?? "" }

    public static func unverified(_ step: FabStep) -> Bool {
        if case .source(let src) = step.kind { src.unverified } else { false }
    }

    public func setUnverified(_ on: Bool, of id: String) {
        update(step: id) {
            if case .source(var src) = $0.kind {
                src.unverified = on
                $0.kind = .source(src)
            }
        }
    }

    public func rename(step old: String, to new: String) { apply { try $0.rename(step: old, to: new) } }

    public func setFail(_ id: String, _ fail: FabFail?) { apply { try $0.setFail(id, fail) } }

    public func connect(from: String, to: String) { apply { try $0.connect(from: from, to: to) } }

    public func disconnect(from: String, to: String) { apply { try $0.disconnect(from: from, to: to) } }

    public func move(step id: String, toLane lane: String) {
        guard laneId(of: id) != lane else { return }
        apply { try $0.move(step: id, toLane: lane) }
    }

    public func remove(step id: String) { apply { try $0.removeStep(id) } }

    @discardableResult
    public func add(_ kind: FabKindName, after: String?, in lane: String) -> String? {
        let before = Set(doc.steps.map(\.id))
        apply { try $0.addStep(kind: kind, after: after, in: lane) }
        return doc.steps.first { !before.contains($0.id) }?.id
    }

    public func update(lane id: String, _ change: (inout FabLane) -> Void) {
        apply { d in
            guard let i = d.lanes.firstIndex(where: { $0.id == id }) else { throw FabEditError.unknownLane(id) }
            var n = d
            change(&n.lanes[i])
            return n
        }
    }

    public func setWip(_ wip: Int, of lane: String) { update(lane: lane) { $0.wip = Swift.max(1, wip) } }

    public func addLane() {
        var i = doc.lanes.count + 1
        while doc.lanes.contains(where: { $0.id == "lane-\(i)" }) { i += 1 }
        let name = "lane-\(i)"
        apply { try $0.addLane(name) }
    }

    public func rename(lane old: String, to new: String) { apply { try $0.rename(lane: old, to: new) } }

    public func remove(lane id: String) { apply { try $0.removeLane(id) } }

    public func setName(_ name: String) {
        apply { d in
            var n = d
            n.name = name
            return n
        }
    }

    public func laneId(of step: String) -> String? { doc.lanes.first { $0.steps.contains(step) }?.id }

    public func ancestors(of id: String) -> [String] {
        let byId = Dictionary(doc.steps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [String] = []
        var seen: Set<String> = [id]
        var queue = byId[id]?.needs ?? []
        while !queue.isEmpty {
            let c = queue.removeFirst()
            guard seen.insert(c).inserted else { continue }
            out.append(c)
            queue.append(contentsOf: byId[c]?.needs ?? [])
        }
        return out
    }

    @discardableResult
    public func save(replace: Bool) async -> Bool {
        guard !saving, !needsCommentConfirmation else { return false }
        guard !hasErrors else {
            error = tr("corrija os erros antes de salvar", "fix the errors before saving")
            return false
        }
        saving = true
        defer { saving = false }
        let sent = doc
        var args: [String: JSONValue] = ["id": .string(id), "text": .string(sent.yaml()), "cwd": .string(cwd)]
        if replace { args["replace"] = .bool(true) }
        do {
            _ = try await call("fab.save", args)
            saved = sent
            error = nil
            return true
        } catch {
            self.error = error.message
            return false
        }
    }
}
