import Foundation
import CollieCore
import CollieProtocol

public enum FabWizardScreen: Int, CaseIterable, Sendable {
    case start, source, stages, limits

    public var title: String {
        switch self {
        case .start: return tr("Começar", "Start")
        case .source: return tr("De onde vêm as tarefas", "Where tasks come from")
        case .stages: return tr("Etapas", "Stages")
        case .limits: return tr("Limites e ligar", "Limits and start")
        }
    }

    public var hint: String {
        switch self {
        case .start:
            return tr("Dê um nome e escolha um modelo. Você ajusta tudo depois, aqui ou no editor visual.",
                      "Give it a name and pick a template. You adjust everything later, here or in the visual editor.")
        case .source:
            return tr("A fábrica fica ligada e puxa as tarefas de um sistema que você já usa.",
                      "The factory stays on and pulls tasks from a system you already use.")
        case .stages:
            return tr("Uma etapa é uma fase do seu processo (ex.: Desenvolvimento, QA). Cada uma tem um time e uma lista do que acontece nela.",
                      "A stage is a phase of your process (e.g. Development, QA). Each has a team and a list of what happens in it.")
        case .limits:
            return tr("Os limites são opcionais: vazio significa sem limite. Depois confira o resumo.",
                      "Limits are optional: empty means no limit. Then check the summary.")
        }
    }
}

public enum FabWizardTemplate: String, CaseIterable, Sendable {
    case features, bugs, blank

    public var title: String {
        switch self {
        case .features: return tr("Features", "Features")
        case .bugs: return tr("Correção de bugs", "Bug fixes")
        case .blank: return tr("Em branco", "Blank")
        }
    }

    public var detail: String {
        switch self {
        case .features:
            return tr("Entrada → planejar → dividir em subtarefas → conferir → revisar → entregar",
                      "Intake → plan → split into subtasks → check → review → ship")
        case .bugs:
            return tr("Entrada → reproduzir → corrigir → conferir → revisar → entregar",
                      "Intake → reproduce → fix → check → review → ship")
        case .blank:
            return tr("Só a entrada; você monta as etapas", "Only the intake; you build the stages")
        }
    }
}

public enum FabWizardProvider: String, CaseIterable, Sendable {
    case github, command, mcp, folder

    public var title: String {
        switch self {
        case .github: return "GitHub"
        case .command: return tr("Comando", "Command")
        case .mcp: return "MCP"
        case .folder: return tr("Pasta", "Folder")
        }
    }

    public var detail: String {
        switch self {
        case .github: return tr("issues e Projects", "issues and Projects")
        case .command: return tr("qualquer sistema, via seu script", "any system, through your script")
        case .mcp: return tr("Linear, Jira, Notion…", "Linear, Jira, Notion…")
        case .folder: return tr("arquivos .md no repositório", ".md files in the repository")
        }
    }
}

public enum FabWizardField: Sendable {
    case agent, spec, scope, check, produces, workers, delegateAgents, from, max, criterion, persona, rounds
}

public enum FabWizardLaneField: Sendable {
    case herd, wip, enter, done, fail
}

public enum FabWizardBudgetField: Sendable {
    case attempts, minutes, tokens, daily
}

public struct FabWizardSource: Equatable, Sendable {
    public var provider = "github"
    public var server = ""
    public var discover = ""
    public var query = ""
    public var authors: [String] = []
    public var unverified = false
    public init() {}
}

public struct FabWizardDiscovery: Equatable, Sendable {
    public var provider: String
    public var fields: [String]
    public var tools: [String]
    public var statuses: [String]
    public var suggested: [String: String]
    /// The source repo's labels (github); also part of `statuses`.
    public var labels: [String]

    public init(provider: String, fields: [String] = [], tools: [String] = [], statuses: [String] = [], suggested: [String: String] = [:],
                labels: [String] = []) {
        self.provider = provider; self.fields = fields; self.tools = tools; self.statuses = statuses; self.suggested = suggested
        self.labels = labels
    }

    static func decode(_ v: JSONValue, provider: String) -> FabWizardDiscovery? {
        guard case .object(let o) = v else { return nil }
        func strings(_ key: String) -> [String] {
            guard case .array(let a)? = o[key] else { return [] }
            return a.compactMap { (item: JSONValue) -> String? in
                switch item {
                case .string(let s): return s
                case .object(let t): if case .string(let n)? = t["name"] { return n } else { return nil }
                default: return nil
                }
            }
        }
        var suggested: [String: String] = [:]
        if case .object(let s)? = o["suggested"] {
            for (k, val) in s { if case .string(let name) = val { suggested[k] = name } }
        }
        return FabWizardDiscovery(provider: provider, fields: strings("fields"), tools: strings("tools"),
                                  statuses: strings("statuses") + strings("labels"), suggested: suggested, labels: strings("labels"))
    }
}

@MainActor public final class FabWizardModel: ObservableObject {
    @Published public private(set) var screen: FabWizardScreen = .start
    @Published public private(set) var doc: FabDoc
    @Published public private(set) var template: FabWizardTemplate = .features
    @Published public private(set) var revision = 0
    @Published public private(set) var error: String?
    @Published public private(set) var discovery: FabWizardDiscovery?
    @Published public private(set) var discovering = false
    @Published public private(set) var saving = false
    @Published public private(set) var savedId: String?
    @Published public private(set) var herdChoices: [String] = []
    @Published public private(set) var turns: [FabDraftTurn] = []
    @Published public private(set) var drafting = false
    /// A draft that removes steps waits here for `adoptPending` / `declinePending`; the doc stays as it was.
    @Published public private(set) var pending: FabDraftDiff?
    @Published public private(set) var missing = FabDraftMissing()
    /// Pieces being created right now (a spec path, or "labels"): their buttons wait.
    @Published public private(set) var creating: Set<String> = []
    /// What the last "Falta" action did, for the owner to read.
    @Published public private(set) var notice: String?
    private var pendingDoc: FabDoc?

    private let call: PanelHostContext.Call
    private let cwd: String
    private let existing: Set<String>
    private var discoverRun = 0

    public init(cwd: String, existing: [String] = [], doc: FabDoc? = nil, call: @escaping PanelHostContext.Call) {
        self.cwd = cwd; self.existing = Set(existing); self.call = call
        self.doc = doc ?? FabDoc.template(FabWizardTemplate.features.rawValue)
    }

    nonisolated private static func isSource(_ s: FabStep) -> Bool {
        if case .source = s.kind { return true }
        return false
    }

    nonisolated private static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    nonisolated private static func limit(_ text: String) -> FabLimit? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.isEmpty || t == "*" || t == "unlimited" { return .unlimited }
        guard let n = Int(t), n >= 1 else { return nil }
        return .count(n)
    }

    private func isLand(_ id: String) -> Bool {
        if case .land? = step(id)?.kind { return true }
        return false
    }

    private func invalid(_ value: String) {
        error = tr("valor inválido: \(FabText.shown(value, max: 40))", "invalid value: \(FabText.shown(value, max: 40))")
    }

    public var issues: [FabIssue] { FabValidator.validate(doc) }
    public var hasErrors: Bool { issues.contains { $0.level == .error } }
    public var worstCaseTerminals: Int? { FabValidator.worstCaseTerminals(doc) }
    public var linear: Bool { doc.chain() != nil }
    public var needsEditor: Bool { !linear }
    public var order: [String] { doc.chain() ?? doc.steps.map(\.id) }
    public var name: String { doc.name }

    public var stages: [FabLane] {
        doc.lanes.filter { lane in
            let steps = lane.steps.compactMap { sid in doc.steps.first { $0.id == sid } }
            return steps.isEmpty || !steps.allSatisfy(Self.isSource)
        }
    }

    public func actions(in lane: String) -> [FabStep] {
        guard let l = doc.lanes.first(where: { $0.id == lane }) else { return [] }
        let byId = Dictionary(doc.steps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return order.compactMap { byId[$0] }.filter { l.steps.contains($0.id) && !Self.isSource($0) }
    }

    public func step(_ id: String) -> FabStep? { doc.steps.first { $0.id == id } }

    public var source: FabWizardSource {
        var s = FabWizardSource()
        if case .source(let src)? = doc.steps.first(where: Self.isSource)?.kind {
            s.provider = src.provider; s.server = src.server ?? ""; s.discover = src.discover ?? ""
            s.query = src.query; s.authors = src.authors; s.unverified = src.unverified
        }
        return s
    }

    public var canNext: Bool {
        switch screen {
        case .start:
            return !doc.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .source:
            let s = source
            guard FabWizardProvider(rawValue: s.provider) != nil else { return false }
            return s.provider != "mcp" || !s.server.trimmingCharacters(in: .whitespaces).isEmpty
        case .stages:
            return linear && !stages.isEmpty
        case .limits:
            return false
        }
    }

    public var canSave: Bool {
        !doc.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasErrors && !saving
    }

    public func next() {
        guard canNext, let n = FabWizardScreen(rawValue: screen.rawValue + 1) else { return }
        screen = n
        error = nil
    }

    public func back() {
        guard let p = FabWizardScreen(rawValue: screen.rawValue - 1) else { return }
        screen = p
        error = nil
    }

    public func go(to target: FabWizardScreen) {
        guard target.rawValue <= screen.rawValue || canReach(target) else { return }
        screen = target
        error = nil
    }

    private func canReach(_ target: FabWizardScreen) -> Bool {
        guard !doc.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if target.rawValue > FabWizardScreen.source.rawValue, source.provider == "mcp", source.server.isEmpty { return false }
        if target.rawValue > FabWizardScreen.stages.rawValue, !linear { return false }
        return true
    }

    public func setName(_ value: String) {
        doc.name = value
    }

    public func choose(_ t: FabWizardTemplate) {
        let typed = doc.name
        let keep = !typed.trimmingCharacters(in: .whitespaces).isEmpty && !isTemplateName(typed)
        var fresh = FabDoc.template(t.rawValue)
        if keep { fresh.name = typed }
        doc = fresh
        template = t
        discovery = nil
        revision += 1
        error = nil
    }

    private func isTemplateName(_ s: String) -> Bool {
        FabWizardTemplate.allCases.contains { FabDoc.template($0.rawValue).name == s }
    }

    private func updateSource(_ change: (inout FabWizardSource) -> Void) {
        guard let i = doc.steps.firstIndex(where: Self.isSource) else { return }
        var s = source
        change(&s)
        var src = FabSourceSpec(provider: s.provider)
        if case .source(let old) = doc.steps[i].kind { src = old }
        src.provider = s.provider
        src.server = s.server.isEmpty ? nil : s.server
        src.discover = s.discover.isEmpty ? nil : s.discover
        src.query = s.query
        src.authors = s.authors
        src.unverified = s.unverified
        doc.steps[i].kind = .source(src)
    }

    public func setProvider(_ p: FabWizardProvider) {
        updateSource { $0.provider = p.rawValue }
        discovery = nil
        error = nil
    }

    public func setServer(_ v: String) { updateSource { $0.server = v.trimmingCharacters(in: .whitespaces) } }
    public func setDiscoverCommand(_ v: String) { updateSource { $0.discover = v.trimmingCharacters(in: .whitespaces) } }
    public func setQuery(_ v: String) { updateSource { $0.query = v } }
    public func setAuthors(_ v: String) { updateSource { $0.authors = Self.list(v) } }
    public func setUnverified(_ v: Bool) { updateSource { $0.unverified = v } }

    public func addStage() {
        let taken = Set(doc.lanes.map(\.id))
        var n = 1
        while taken.contains("etapa\(n)") { n += 1 }
        do throws(FabEditError) { doc = try doc.addLane("etapa\(n)"); error = nil } catch { self.error = error.message }
    }

    public func removeStage(_ id: String) {
        do throws(FabEditError) { doc = try doc.removeLane(id); error = nil } catch { self.error = error.message }
        revision += 1
    }

    public func renameStage(_ old: String, to new: String) {
        let t = new.trimmingCharacters(in: .whitespaces)
        do throws(FabEditError) { doc = try doc.rename(lane: old, to: t); error = nil } catch { self.error = error.message }
        revision += 1
    }

    public func moveStage(_ id: String, by offset: Int) {
        do throws(FabEditError) { doc = try doc.moveLane(id, by: offset); error = nil } catch { self.error = error.message }
    }

    public func setLane(_ field: FabWizardLaneField, _ value: String, of id: String) {
        guard let i = doc.lanes.firstIndex(where: { $0.id == id }) else { return }
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field {
        case .herd: doc.lanes[i].herd = t
        case .wip:
            guard let n = Int(t), n >= 1 else { invalid(value); return }
            doc.lanes[i].wip = n
        case .enter: doc.lanes[i].enter = t.isEmpty ? nil : t
        case .done: doc.lanes[i].done = t.isEmpty ? nil : t
        case .fail: doc.lanes[i].fail = t.isEmpty ? nil : t
        }
        error = nil
    }

    public func laneValue(_ field: FabWizardLaneField, of id: String) -> String {
        guard let l = doc.lanes.first(where: { $0.id == id }) else { return "" }
        switch field {
        case .herd: return l.herd
        case .wip: return String(l.wip)
        case .enter: return l.enter ?? ""
        case .done: return l.done ?? ""
        case .fail: return l.fail ?? ""
        }
    }

    @discardableResult
    public func addAction(_ kind: FabKindName, in lane: String) -> String? {
        guard kind != .source else { return nil }
        let id = doc.nextId(for: kind)
        do throws(FabEditError) { doc = try doc.addStep(kind: kind, in: lane); error = nil } catch { self.error = error.message; return nil }
        return id
    }

    public func removeAction(_ id: String) {
        do throws(FabEditError) { doc = try doc.removeStep(id); error = nil } catch { self.error = error.message }
        revision += 1
    }

    public func moveAction(_ id: String, by offset: Int) {
        let o = order
        guard let i = o.firstIndex(of: id), o.indices.contains(i + offset), !isLand(id), !isLand(o[i + offset]) else {
            error = FabEditError.cannotMove.message
            return
        }
        do throws(FabEditError) { doc = try doc.move(step: id, by: offset); error = nil } catch { self.error = error.message }
    }

    public func renameAction(_ old: String, to new: String) {
        let t = new.trimmingCharacters(in: .whitespaces)
        do throws(FabEditError) { doc = try doc.rename(step: old, to: t); error = nil } catch { self.error = error.message }
        revision += 1
    }

    private enum Delegation {
        case keep(FabDelegate?)
        case invalid
    }

    private func delegation(_ current: FabDelegate?, _ field: FabWizardField, _ value: String) -> Delegation {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field {
        case .workers:
            if t.isEmpty { return .keep(nil) }
            guard let limit = Self.limit(t) else { return .invalid }
            return .keep(FabDelegate(workers: limit, agents: current?.agents ?? []))
        case .delegateAgents:
            guard var d = current else { return .keep(nil) }
            d.agents = Self.list(value)
            return .keep(d)
        default:
            return .invalid
        }
    }

    public func set(_ field: FabWizardField, _ value: String, of id: String) {
        guard let i = doc.steps.firstIndex(where: { $0.id == id }) else { return }
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let optional: String? = t.isEmpty ? nil : t
        switch doc.steps[i].kind {
        case .task(var agent, var spec, var scope, var check, var produces, var delegate):
            switch field {
            case .agent: agent = t
            case .spec: spec = value
            case .scope: scope = Self.list(value)
            case .check: check = optional
            case .produces: produces = optional
            case .workers, .delegateAgents:
                guard case .keep(let d) = delegation(delegate, field, value) else { invalid(value); return }
                delegate = d
            default: return
            }
            doc.steps[i].kind = .task(agent: agent, spec: spec, scope: scope, check: check, produces: produces, delegate: delegate)
        case .expand(var from, var agent, var max, var delegate):
            switch field {
            case .from: from = t
            case .agent: agent = t
            case .max:
                guard let l = Self.limit(value) else { invalid(value); return }
                max = l
            case .workers, .delegateAgents:
                guard case .keep(let d) = delegation(delegate, field, value) else { invalid(value); return }
                delegate = d
            default: return
            }
            doc.steps[i].kind = .expand(from: from, agent: agent, max: max, delegate: delegate)
        case .decide(var check, var criterion, let judge):
            switch field {
            case .check: check = optional
            case .criterion: criterion = optional
            default: return
            }
            doc.steps[i].kind = .decide(check: check, criterion: criterion, judge: judge)
        case .review(var persona, var rounds, let until):
            switch field {
            case .persona: persona = t
            case .rounds:
                guard let n = Int(t), n >= 1 else { invalid(value); return }
                rounds = n
            default: return
            }
            doc.steps[i].kind = .review(persona: persona, rounds: rounds, until: until)
        case .source, .human, .land:
            return
        }
        error = nil
    }

    public func value(_ field: FabWizardField, of id: String) -> String {
        guard let s = step(id) else { return "" }
        func limitText(_ l: FabLimit) -> String {
            if case .count(let n) = l { return String(n) }
            return ""
        }
        func workers(_ d: FabDelegate?) -> String { d.map { limitText($0.workers).isEmpty ? "*" : limitText($0.workers) } ?? "" }
        switch (s.kind, field) {
        case (.task(let agent, _, _, _, _, _), .agent): return agent
        case (.task(_, let spec, _, _, _, _), .spec): return spec
        case (.task(_, _, let scope, _, _, _), .scope): return scope.joined(separator: ", ")
        case (.task(_, _, _, let check, _, _), .check): return check ?? ""
        case (.task(_, _, _, _, let produces, _), .produces): return produces ?? ""
        case (.task(_, _, _, _, _, let d), .workers): return workers(d)
        case (.task(_, _, _, _, _, let d), .delegateAgents): return d?.agents.joined(separator: ", ") ?? ""
        case (.expand(let from, _, _, _), .from): return from
        case (.expand(_, let agent, _, _), .agent): return agent
        case (.expand(_, _, let max, _), .max): return limitText(max)
        case (.expand(_, _, _, let d), .workers): return workers(d)
        case (.expand(_, _, _, let d), .delegateAgents): return d?.agents.joined(separator: ", ") ?? ""
        case (.decide(let check, _, _), .check): return check ?? ""
        case (.decide(_, let criterion, _), .criterion): return criterion ?? ""
        case (.review(let persona, _, _), .persona): return persona
        case (.review(_, let rounds, _), .rounds): return String(rounds)
        default: return ""
        }
    }

    public func failTargets(for id: String) -> [String] {
        let o = order
        guard let i = o.firstIndex(of: id) else { return [] }
        return o[..<i].filter { sid in step(sid).map { !Self.isSource($0) } ?? false }
    }

    public func failGoto(of id: String) -> String? { step(id)?.onFail?.goto }
    public func failThen(of id: String) -> FabThen { step(id)?.onFail?.then ?? .human }

    public func failMax(of id: String) -> String {
        if case .count(let n)? = step(id)?.onFail?.max { return String(n) }
        return ""
    }

    public func landMode(of id: String) -> FabLandMode? { doc.landMode(id) }

    public func setLandMode(_ mode: FabLandMode, of id: String) {
        do throws(FabEditError) { doc = try doc.setLandMode(id, mode); error = nil } catch { self.error = error.message }
        revision += 1
    }

    public func setFailGoto(_ goto: String?, of id: String) {
        let current = step(id)?.onFail
        let fail = goto.map { FabFail(goto: $0, max: current?.max ?? .unlimited, then: current?.then ?? .human, reset: current?.reset ?? false) }
        do throws(FabEditError) { doc = try doc.setFail(id, fail); error = nil } catch { self.error = error.message }
    }

    public func setFailMax(_ value: String, of id: String) {
        guard var f = step(id)?.onFail else { return }
        guard let l = Self.limit(value) else { invalid(value); return }
        f.max = l
        guard let i = doc.steps.firstIndex(where: { $0.id == id }) else { return }
        doc.steps[i].onFail = f
        error = nil
    }

    public func setFailThen(_ then: FabThen, of id: String) {
        guard let i = doc.steps.firstIndex(where: { $0.id == id }), doc.steps[i].onFail != nil else { return }
        doc.steps[i].onFail?.then = then
    }

    public func setBudget(_ field: FabWizardBudgetField, _ value: String) {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field {
        case .attempts, .minutes:
            var n: Int?
            if !t.isEmpty {
                guard let parsed = Int(t), parsed >= 1 else { invalid(value); return }
                n = parsed
            }
            if field == .attempts { doc.budget.attempts = n } else { doc.budget.minutes = n }
        case .tokens: doc.budget.tokens = t.isEmpty ? nil : t
        case .daily: doc.budget.daily = t.isEmpty ? nil : t
        }
        error = nil
    }

    public func budgetValue(_ field: FabWizardBudgetField) -> String {
        switch field {
        case .attempts: return doc.budget.attempts.map(String.init) ?? ""
        case .minutes: return doc.budget.minutes.map(String.init) ?? ""
        case .tokens: return doc.budget.tokens ?? ""
        case .daily: return doc.budget.daily ?? ""
        }
    }

    public var statusSuggestions: [String] {
        guard let d = discovery, d.provider == source.provider else { return [] }
        return d.statuses
    }

    public func setHerdChoices(_ ids: [String]) {
        var seen = Set<String>()
        herdChoices = ids.filter { seen.insert($0).inserted }
    }

    public func selectCreatedHerd(named herdName: String, in lane: String, herds: HerdsModel) async {
        await herds.refresh(cwd: cwd)
        let id = HerdFormat.slug(herdName)
        guard let item = herds.items.first(where: { $0.id == "saved/\(id)" }) else {
            error = tr("o time criado não apareceu na lista", "the created team did not show up in the list")
            return
        }
        setHerdChoices(herds.items.map(\.herdID))
        let named = doc.lanes.first { $0.id == lane }?.herd
        setLane(.herd, item.herdID, of: lane)
        if let named, !doc.lanes.contains(where: { $0.herd == named }) { missing.herds.removeAll { $0 == named } }
        revision += 1
    }

    public func discover() async {
        let s = source
        guard !discovering else { return }
        discovering = true
        discoverRun += 1
        let run = discoverRun
        defer { if run == discoverRun { discovering = false } }
        var args: [String: JSONValue] = ["provider": .string(s.provider), "cwd": .string(cwd)]
        if !s.server.isEmpty { args["server"] = .string(s.server) }
        if !s.discover.isEmpty { args["discover"] = .string(s.discover) }
        do throws(ProtocolError) {
            let v = try await call("fab.discover", args)
            guard run == discoverRun, source.provider == s.provider else { return }
            guard let found = FabWizardDiscovery.decode(v, provider: s.provider) else {
                error = tr("resposta da descoberta inválida", "invalid discovery reply")
                return
            }
            discovery = found
            error = nil
        } catch {
            guard run == discoverRun else { return }
            self.error = error.message
        }
    }

    /// One message of the describe conversation: sends the request and the current doc (as the writer prints it, so hand
    /// edits count) to `fab.draft`. A reply that removes steps waits in `pending`; any other is adopted at once.
    public func describe(_ text: String) async {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !drafting else { return }
        drafting = true
        defer { drafting = false }
        var args: [String: JSONValue] = ["request": .string(request), "cwd": .string(cwd)]
        if doc != FabDoc.template(template.rawValue) { args["current"] = .string(doc.yaml()) }
        if let d = discovery, d.provider == "github" { args["labels"] = .array(d.labels.map(JSONValue.string)) }
        pending = nil; pendingDoc = nil; notice = nil
        let reply: JSONValue
        do throws(ProtocolError) { reply = try await call("fab.draft", args) } catch {
            self.error = error.message
            return
        }
        guard case .object(let o) = reply else { error = tr("resposta do assistente inválida", "invalid assistant reply"); return }
        func string(_ k: String) -> String? { if case .string(let s)? = o[k], !s.isEmpty { s } else { nil } }
        func strings(_ v: JSONValue?) -> [String] {
            guard case .array(let a)? = v else { return [] }
            return a.compactMap { if case .string(let s) = $0 { s } else { nil } }
        }
        if let q = string("question"), o["doc"] == nil {
            turns.append(FabDraftTurn(mine: request, reply: q, question: true))
            error = nil
            return
        }
        guard let raw = o["doc"], let data = try? JSONEncoder().encode(raw), let drafted = try? JSONDecoder().decode(FabDoc.self, from: data) else {
            error = tr("resposta do assistente inválida", "invalid assistant reply"); return
        }
        var found = FabDraftMissing()
        if case .object(let m)? = o["missing"] {
            found = FabDraftMissing(herds: strings(m["herds"]), specs: strings(m["specs"]), personas: strings(m["personas"]), labels: strings(m["labels"]))
        }
        let diff = FabDraftDiff.make(old: doc, new: drafted)
        turns.append(FabDraftTurn(mine: request, reply: string("summary") ?? "", diff: diff))
        missing = found
        error = nil
        if diff.removed.isEmpty { adopt(drafted) } else { pending = diff; pendingDoc = drafted }
    }

    public func adoptPending() {
        guard let d = pendingDoc else { return }
        pending = nil; pendingDoc = nil
        adopt(d)
    }

    public func declinePending() { pending = nil; pendingDoc = nil }

    /// Ends the draft in flight: `describe` then returns with the daemon's "cancelled" as `error`.
    public func cancelDraft() async {
        guard drafting else { return }
        _ = try? await call("fab.draft.cancel", [:])
    }

    /// Writes a markdown draft of a missing spec (never over an existing file). It stays uncommitted: say so in `notice`.
    public func createSpec(_ path: String) async {
        guard !creating.contains(path) else { return }
        let step = doc.steps.first { s in
            switch s.kind {
            case .task(_, let spec, _, _, _, _): return spec == path
            case .source(let src): return src.triage?.spec == path
            default: return false
            }
        }?.id ?? "spec"
        creating.insert(path)
        defer { creating.remove(path) }
        do throws(ProtocolError) {
            let v = try await call("fab.draft.spec", ["cwd": .string(cwd), "path": .string(path), "step": .string(step),
                                                      "request": .string(turns.last?.mine ?? path)])
            missing.specs.removeAll { $0 == path }
            error = nil
            if case .object(let o) = v, o["written"] == .bool(false) {
                notice = tr("\(path) já existe: não foi alterado.", "\(path) already exists: left as it is.")
            } else {
                notice = tr("Rascunho escrito em \(path). Faça commit antes de ligar: a baia só vê arquivos commitados.",
                            "Draft written to \(path). Commit it before turning on: a bay only sees committed files.")
            }
        } catch { self.error = error.message }
    }

    /// Creates the missing labels on the source repo (GitHub only; the flow is not saved yet, so by provider and repo).
    public func createLabels(_ names: [String]) async {
        guard source.provider == "github", !names.isEmpty, !creating.contains("labels") else { return }
        creating.insert("labels")
        defer { creating.remove("labels") }
        var args: [String: JSONValue] = ["cwd": .string(cwd), "provider": .string("github"), "labels": .array(names.map(JSONValue.string))]
        if case .source(let src)? = doc.steps.first(where: Self.isSource)?.kind, let repo = src.repo { args["repo"] = .string(repo) }
        do throws(ProtocolError) {
            _ = try await call("fab.labels.create", args)
            missing.labels.removeAll { names.contains($0) }
            error = nil
            notice = tr("Rótulos criados no GitHub.", "Labels created on GitHub.")
        } catch { self.error = error.message }
    }

    private func adopt(_ drafted: FabDoc) {
        doc = drafted
        revision += 1
        var ids = herdChoices
        for l in drafted.lanes where !l.herd.isEmpty && !ids.contains(l.herd) { ids.append(l.herd) }
        herdChoices = ids
    }

    public func saveAndOpen() async {
        guard canSave else { return }
        saving = true
        defer { saving = false }
        let id = freeId()
        do throws(ProtocolError) {
            _ = try await call("fab.save", ["id": .string(id), "text": .string(doc.yaml()), "cwd": .string(cwd), "replace": .bool(false)])
            savedId = id
            error = nil
        } catch {
            self.error = error.message
        }
    }

    public static let addable: [FabKindName] = [.task, .expand, .decide, .review, .human, .land]

    public func canAdd(_ kind: FabKindName) -> Bool {
        guard kind == .land else { return kind != .source }
        return !doc.steps.contains { if case .land = $0.kind { true } else { false } }
    }

    public func pickHerd(_ id: String, in lane: String) {
        setLane(.herd, id, of: lane)
        revision += 1
    }

    public static func addTitle(_ kind: FabKindName) -> String {
        switch kind {
        case .source: return tr("Entrada", "Intake")
        case .task: return tr("Fazer: um agente executa algo", "Do: an agent runs something")
        case .expand: return tr("Dividir: transforma um plano em várias subtarefas", "Split: turns a plan into several subtasks")
        case .decide: return tr("Conferir: comando e/ou critério em texto", "Check: a command and/or a text criterion")
        case .review: return tr("Revisar: um revisor independente avalia", "Review: an independent reviewer evaluates")
        case .human: return tr("Sua aprovação: espera você", "Your approval: waits for you")
        case .land: return tr("Entregar: merge na base ou PR", "Ship: merge into the base or a PR")
        }
    }

    public static func kindLabel(_ kind: FabStepKind) -> String {
        switch kind {
        case .source: return tr("Entrada", "Intake")
        case .task: return tr("Fazer", "Do")
        case .expand: return tr("Dividir", "Split")
        case .decide: return tr("Conferir", "Check")
        case .review: return tr("Revisar", "Review")
        case .human: return tr("Sua aprovação", "Your approval")
        case .land: return tr("Entregar", "Ship")
        }
    }

    public func sentence(of id: String) -> String {
        guard let s = step(id) else { return "" }
        switch s.kind {
        case .source(let src):
            return FabText.shown(src.query.isEmpty ? src.provider : "\(src.provider) · \(src.query)", max: 70)
        case .task(let agent, let spec, _, _, _, _):
            let who = agent.isEmpty ? tr("um agente", "an agent") : FabText.shown(agent, max: 30)
            let what = spec.isEmpty ? tr(" (descreva o que fazer)", " (describe what to do)") : ": " + FabText.shown(spec, max: 70)
            return tr("\(who) faz\(what)", "\(who) does\(what)")
        case .expand(let from, _, let max, _):
            let count: String
            if case .count(let n) = max { count = String(n) } else { count = "∞" }
            let plan = from.isEmpty ? tr("o plano", "the plan") : FabText.shown(from, max: 40)
            return tr("divide \(plan) em até \(count) subtarefas", "splits \(plan) into up to \(count) subtasks")
        case .decide(let check, let criterion, _):
            var parts: [String] = []
            if check != nil { parts.append(tr("comando", "command")) }
            if criterion != nil { parts.append(tr("critério em texto", "text criterion")) }
            let what = parts.isEmpty ? tr("defina como conferir", "define how to check") : parts.joined(separator: " + ")
            return tr("confere: \(what)", "checks: \(what)")
        case .review(let persona, let rounds, _):
            let who = persona.isEmpty ? tr("sem persona", "no persona") : FabText.shown(persona, max: 30)
            return tr("revisão independente (\(who), até \(rounds) rodadas)", "independent review (\(who), up to \(rounds) rounds)")
        case .human:
            return tr("espera a sua aprovação", "waits for your approval")
        case .land(.merge):
            return tr("entrega na base (merge)", "ships to the base (merge)")
        case .land(.pr):
            return tr("abre uma PR para a base (sem merge)", "opens a PR to the base (no merge)")
        }
    }

    public func backEdge(of id: String) -> String? {
        guard let f = step(id)?.onFail else { return nil }
        if case .count(let n) = f.max { return "↩ \(FabText.shown(f.goto, max: 30)) (\(n)x)" }
        return "↩ \(FabText.shown(f.goto, max: 30)) (\(tr("sem limite", "no limit")))"
    }

    private func freeId() -> String {
        var base = HerdFormat.slug(doc.name, max: 40)
        if !FabFormat.isName(base) { base = "fabrica" }
        guard existing.contains(base) else { return base }
        var n = 2
        while existing.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }
}
