import Foundation

public struct FabIssue: Codable, Sendable, Equatable {
    public enum Level: String, Codable, Sendable { case error, warning }
    public var level: Level
    public var step: String?
    public var message: String
    public init(level: Level, step: String? = nil, message: String) {
        self.level = level; self.step = step; self.message = message
    }
}

public enum FabValidator {
    static func sourceIssues(_ id: String, _ src: FabSourceSpec) -> [FabIssue] {
        var out: [FabIssue] = []
        func error(_ pt: String, _ en: String) { out.append(FabIssue(level: .error, step: id, message: tr(pt, en))) }
        func warn(_ pt: String, _ en: String) { out.append(FabIssue(level: .warning, step: id, message: tr(pt, en))) }
        let provider = src.provider
        if provider.isEmpty {
            error("\(id): source sem provider", "\(id): source without provider")
        } else if !FabSourceSpec.providers.contains(provider) {
            error("\(id): provider '\(provider.prefix(40))' desconhecido (github, command, mcp, folder)",
                  "\(id): unknown provider '\(provider.prefix(40))' (github, command, mcp, folder)")
        }
        var stray: [String] = []
        if provider != "github", src.repo != nil { stray.append("repo") }
        if provider != "folder", src.folder != nil { stray.append("folder") }
        if provider != "mcp", src.server != nil { stray.append("server") }
        if provider != "mcp", !src.tools.isEmpty { stray.append("tools") }
        if provider != "command", src.command != nil { stray.append("command") }
        if provider != "command", !src.commands.isEmpty { stray.append("list/claim/report/close") }
        if provider != "command", src.discover != nil { stray.append("discover") }
        if !provider.isEmpty, !stray.isEmpty {
            warn("\(id): \(stray.joined(separator: ", ")) não vale para provider \(provider.prefix(40)) (ignorado)",
                 "\(id): \(stray.joined(separator: ", ")) does not apply to provider \(provider.prefix(40)) (ignored)")
        }
        switch provider {
        case "github":
            if let repo = src.repo, !isRepo(repo) {
                error("\(id): repo inválido '\(repo.prefix(60))' (use dono/nome)", "\(id): invalid repo '\(repo.prefix(60))' (use owner/name)")
            }
        case "mcp":
            if (src.server ?? "").isEmpty { error("\(id): provider mcp sem server", "\(id): mcp provider without server") }
            if (src.tools.list ?? "").isEmpty {
                warn("\(id): mcp sem tools.list: a fábrica não liga até mapear a ferramenta que lista os itens",
                     "\(id): mcp without tools.list: the factory will not start until the listing tool is mapped")
            }
        case "command":
            if (src.discover ?? "").isEmpty && (src.command ?? "").isEmpty {
                warn("\(id): provider command sem discover (status e filtros sem validação)",
                     "\(id): command provider without discover (statuses and filters unchecked)")
            }
            if (src.commands.list ?? "").isEmpty && (src.command ?? "").isEmpty {
                warn("\(id): command sem list nem command: a fábrica não liga até dizer como listar os itens",
                     "\(id): command without list or command: the factory will not start until it says how to list items")
            }
            let lines = [src.command, src.discover, src.commands.list, src.commands.claim, src.commands.report, src.commands.close]
            if lines.contains(where: { line in (line ?? "").contains(where: { c in c.isNewline || c == "\u{0}" }) }) {
                error("\(id): comando da fonte com quebra de linha", "\(id): source command with a line break")
            }
        case "folder":
            let path = src.folder ?? src.query
            if path.isEmpty {
                warn("\(id): folder sem pasta: a fábrica não liga até dizer a pasta (folder)",
                     "\(id): folder without a folder: the factory will not start until it names the folder")
            } else if path.hasPrefix("/") || path.split(separator: "/").contains("..") {
                error("\(id): pasta da fonte fora do projeto (/ inicial ou ..)", "\(id): source folder outside the project (leading / or ..)")
            }
        default: break
        }
        if let poll = src.poll, poll < 30 { warn("\(id): poll de \(poll) s; o mínimo é 30 s", "\(id): poll of \(poll) s; the minimum is 30 s") }
        if src.authors.isEmpty && !src.unverified {
            warn("\(id): sem accept.authors: qualquer um que escreva na fonte alimenta a fábrica",
                 "\(id): no accept.authors: anyone who writes to the source feeds the factory")
        }
        let relabels = FabSourceSpec.labelProviders.contains(provider)
        if let claim = src.claimLabels {
            if let bad = (claim.add + claim.remove).first(where: { !isLabel($0) }) {
                error("\(id): claim com rótulo inválido '\(bad.prefix(40))' (vazio, vírgula ou quebra de linha)",
                      "\(id): claim with an invalid label '\(bad.prefix(40))' (empty, comma or line break)")
            }
            if !Set(claim.add).isDisjoint(with: claim.remove) {
                error("\(id): claim com o mesmo rótulo em add e remove", "\(id): claim with the same label in add and remove")
            }
            if !claim.isEmpty, !provider.isEmpty, !relabels {
                warn("\(id): claim com rótulos só vale para github (ignorado em \(provider.prefix(40)))",
                     "\(id): claim labels only apply to github (ignored for \(provider.prefix(40)))")
            }
        }
        if let may = src.triage?.may, !may.labels.isEmpty, !provider.isEmpty, !relabels {
            warn("\(id): triage.may.labels só vale para github (ignorado em \(provider.prefix(40)))",
                 "\(id): triage.may.labels only applies to github (ignored for \(provider.prefix(40)))")
        }
        return out
    }

    static func triageIssues(_ id: String, _ triage: FabTriage, _ doc: FabDoc, laneOf: [String: String]) -> [FabIssue] {
        var out: [FabIssue] = []
        func error(_ pt: String, _ en: String) { out.append(FabIssue(level: .error, step: id, message: tr(pt, en))) }
        func warn(_ pt: String, _ en: String) { out.append(FabIssue(level: .warning, step: id, message: tr(pt, en))) }
        if triage.agent.isEmpty { warn("\(id): triage sem agent", "\(id): triage without agent") }
        if triage.spec.isEmpty {
            error("\(id): triage sem spec", "\(id): triage without spec")
        } else if badPath(triage.spec) {
            error("\(id): triage.spec inválido (/ inicial, .. ou **)", "\(id): invalid triage.spec (leading /, .. or **)")
        }
        if triage.may.isEmpty {
            warn("\(id): triage sem may: a triagem não pode mudar rótulo nem etapa",
                 "\(id): triage without may: the triage can change no label and no lane")
        }
        if let bad = triage.may.labels.first(where: { !isLabel($0) }) {
            error("\(id): triage.may.labels com rótulo inválido '\(bad.prefix(40))' (vazio, vírgula ou quebra de linha)",
                  "\(id): triage.may.labels with an invalid label '\(bad.prefix(40))' (empty, comma or line break)")
        }
        var seen = Set<String>()
        for lane in triage.may.lanes {
            if !seen.insert(lane).inserted {
                error("\(id): triage.may.lanes repete '\(lane.prefix(40))'", "\(id): triage.may.lanes repeats '\(lane.prefix(40))'")
            } else if !doc.lanes.contains(where: { $0.id == lane }) {
                error("\(id): triage.may.lanes cita '\(lane.prefix(40))', que não existe", "\(id): triage.may.lanes cites '\(lane.prefix(40))', which does not exist")
            } else if laneOf[id] == lane {
                error("\(id): triage.may.lanes cita a etapa da própria fonte ('\(lane.prefix(40))')",
                      "\(id): triage.may.lanes cites the source's own lane ('\(lane.prefix(40))')")
            }
        }
        if triage.may.lanes.count == 1 {
            warn("\(id): triage.may.lanes com uma etapa só: não há etapa para escolher",
                 "\(id): triage.may.lanes with a single lane: there is no lane to choose")
        }
        return out
    }

    public static func isLabel(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 100, s == s.trimmingCharacters(in: .whitespaces), !s.hasPrefix("-") else { return false }
        return !s.unicodeScalars.contains { u in
            if u == "," { return true }
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: return true
            default: return false
            }
        }
    }

    public static func isRepo(_ repo: String) -> Bool {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !repo.hasPrefix("-") else { return false }
        return parts.allSatisfy { p in
            !p.isEmpty && p != "." && p != ".." && p.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_.-".unicodeScalars.contains($0)) }
        }
    }

    public static func validate(_ doc: FabDoc) -> [FabIssue] {
        var out: [FabIssue] = []
        func error(_ step: String?, _ pt: String, _ en: String) { out.append(FabIssue(level: .error, step: step, message: tr(pt, en))) }
        func warn(_ step: String?, _ pt: String, _ en: String) { out.append(FabIssue(level: .warning, step: step, message: tr(pt, en))) }

        var byId: [String: FabStep] = [:]
        for s in doc.steps {
            if !FabFormat.isName(s.id) { error(s.id, "\(s.id): id inválido (a-z0-9_-)", "\(s.id): invalid id (a-z0-9_-)") }
            if byId[s.id] != nil { error(s.id, "\(s.id): id repetido (x2)", "\(s.id): duplicate id (x2)") } else { byId[s.id] = s }
        }

        var laneOf: [String: String] = [:]
        var laneIds = Set<String>()
        for l in doc.lanes {
            if !FabFormat.isName(l.id) { error(nil, "etapa \(l.id): id inválido (lanes a-z0-9_-)", "lane \(l.id): invalid id (lanes a-z0-9_-)") }
            if !laneIds.insert(l.id).inserted { error(nil, "etapa \(l.id): id repetido (lanes x2)", "lane \(l.id): duplicate id (lanes x2)") }
            if l.wip < 1 { error(nil, "etapa \(l.id): wip deve ser 1 ou mais", "lane \(l.id): wip must be 1 or more") }
            if l.herd.isEmpty { warn(nil, "etapa \(l.id): sem time (herd) dono", "lane \(l.id): no owning herd") }
            for sid in l.steps {
                if byId[sid] == nil {
                    error(nil, "etapa \(l.id): steps cita '\(sid)', que não existe", "lane \(l.id): steps cites '\(sid)', which does not exist")
                } else if let other = laneOf[sid], other != l.id {
                    error(sid, "\(sid): passo em 2 lanes (\(other), \(l.id))", "\(sid): step in 2 lanes (\(other), \(l.id))")
                } else { laneOf[sid] = l.id }
            }
        }

        let b = doc.budget
        for (key, value) in [("tokens", b.tokens), ("daily", b.daily)] {
            if let v = value, v.wholeMatch(of: /[0-9]+(\.[0-9]+)?[KMB]?/) == nil {
                error(nil, "budget.\(key): valor inválido '\(v.prefix(40))' (ex.: 3M)", "budget.\(key): invalid value '\(v.prefix(40))' (e.g. 3M)")
            }
        }
        if b.attempts == nil && b.tokens == nil && b.minutes == nil {
            warn(nil, "sem orçamento por item (budget: attempts, tokens, minutes): um item pode rodar sem fim",
                 "no per-item budget (attempts, tokens, minutes): an item can run forever")
        }
        if let m = doc.maxTerminals, m < 1 {
            error(nil, "max-terminals deve ser 1 ou mais", "max-terminals must be 1 or more")
        }
        if doc.isContinuous && b.daily == nil {
            warn(nil, "fábrica ligada sem teto diário (budget.daily): puxa itens e gasta até você desligar",
                 "running factory without a daily cap (budget.daily): it pulls items and spends until you stop it")
        }

        var dependents: [String: [String]] = [:]
        for s in doc.steps {
            for n in s.needs {
                if byId[n] == nil { error(s.id, "\(s.id): needs cita '\(n)', que não existe", "\(s.id): needs cites '\(n)', which does not exist") }
                else { dependents[n, default: []].append(s.id) }
            }
        }

        func ancestors(_ id: String) -> Set<String> {
            var seen = Set<String>(), stack = [id]
            while let c = stack.popLast() {
                for n in byId[c]?.needs ?? [] where byId[n] != nil && seen.insert(n).inserted { stack.append(n) }
            }
            return seen
        }

        var color: [String: Int] = [:]
        var cyclic = false
        func visit(_ id: String) {
            color[id] = 1
            for n in dependents[id] ?? [] {
                if color[n] == 1 { cyclic = true } else if color[n] == nil { visit(n) }
            }
            color[id] = 2
        }
        for s in doc.steps where color[s.id] == nil { visit(s.id) }
        if cyclic { error(nil, "ciclo em needs (↺): use on.fail para voltar", "cycle in needs (↺): use on.fail to go back") }

        var reached = Set<String>()
        var queue = doc.steps.filter { $0.needs.isEmpty }.map(\.id)
        while let c = queue.popLast() {
            guard reached.insert(c).inserted else { continue }
            queue.append(contentsOf: dependents[c] ?? [])
        }

        for s in doc.steps {
            let id = s.id
            if !reached.contains(id) { error(id, "\(id): inalcançável (⊘)", "\(id): unreachable (⊘)") }

            switch s.kind {
            case .source(let src):
                if !s.needs.isEmpty { error(id, "\(id): a source não recebe needs", "\(id): a source takes no needs") }
                out += sourceIssues(id, src)
                if let triage = src.triage { out += triageIssues(id, triage, doc, laneOf: laneOf) }
            case .task(let agent, _, _, _, let produces, let delegate):
                if agent.isEmpty { warn(id, "\(id): sem agent", "\(id): no agent") }
                if let produces, badPath(produces) {
                    error(id, "\(id): produces inválido (/ inicial, .. ou **)", "\(id): invalid produces (leading /, .. or **)")
                }
                if let delegate, delegate.workers == .unlimited { warn(id, "\(id): delegate sem limite de workers", "\(id): delegate without a workers limit") }
            case .expand(let from, _, let max, let delegate):
                if s.needs.isEmpty { error(id, "\(id): sem entrada (needs=[])", "\(id): no entry (needs=[])") }
                if from.isEmpty { error(id, "\(id): expand sem from", "\(id): expand without from") }
                else if badPath(from) { error(id, "\(id): from inválido (/ inicial, .. ou **)", "\(id): invalid from (leading /, .. or **)") }
                else if !from.hasPrefix("/") {
                    let wrote = ancestors(id).contains { a in
                        if case .task(_, _, _, _, let p?, _)? = byId[a]?.kind, !p.isEmpty { return globMatches(from, p) || globMatches(p, from) }
                        return false
                    }
                    if !wrote { warn(id, "\(id): nenhum passo anterior tem produces que combine com '\(from.prefix(40))'", "\(id): no earlier step has a produces matching '\(from.prefix(40))'") }
                }
                if max == .unlimited { warn(id, "\(id): expand sem max de subtarefas", "\(id): expand without a max of subtasks") }
                if let delegate, delegate.workers == .unlimited { warn(id, "\(id): delegate sem limite de workers", "\(id): delegate without a workers limit") }
            case .decide(let check, let criterion, _):
                if s.needs.isEmpty { error(id, "\(id): sem entrada (needs=[])", "\(id): no entry (needs=[])") }
                if (check ?? "").isEmpty && (criterion ?? "").isEmpty {
                    error(id, "\(id): sem check nem criterion", "\(id): neither check nor criterion")
                }
            case .review(let persona, _, _):
                if s.needs.isEmpty { error(id, "\(id): sem entrada (needs=[])", "\(id): no entry (needs=[])") }
                if persona.isEmpty { warn(id, "\(id): review sem persona", "\(id): review without persona") }
            case .human:
                if s.needs.isEmpty { error(id, "\(id): sem entrada (needs=[])", "\(id): no entry (needs=[])") }
            case .land:
                if s.needs.isEmpty { error(id, "\(id): sem entrada (needs=[])", "\(id): no entry (needs=[])") }
                var strong = false, judge = false
                for a in ancestors(id) {
                    switch byId[a]?.kind {
                    case .human?: strong = true
                    case .task(_, _, _, let check?, _, _)?: if !check.isEmpty { strong = true }
                    case .decide(let check, let criterion, _)?:
                        if !(check ?? "").isEmpty { strong = true }
                        if !(criterion ?? "").isEmpty { judge = true }
                    case .review?: judge = true
                    default: break
                    }
                }
                if !strong {
                    if judge { warn(id, "\(id): land decidido só por juiz (⚖)", "\(id): land decided by a judge only (⚖)") }
                    else { warn(id, "\(id): land sem nenhum check ou human antes (∅)", "\(id): land with no check or human before it (∅)") }
                }
            }

            if let f = s.onFail {
                if f.goto == FabFail.fabSelf {
                    if f.max == .unlimited { warn(id, "\(id): volta (on.fail) sem max: roda até passar", "\(id): on.fail without max: runs until it passes") }
                } else if !f.goto.isEmpty || f.env == nil {
                    if byId[f.goto] == nil { error(id, "\(id): goto '\(f.goto)' não existe", "\(id): goto '\(f.goto)' does not exist") }
                    else if !ancestors(id).contains(f.goto) {
                        error(id, "\(id): goto '\(f.goto)' precisa ser ancestral em needs", "\(id): goto '\(f.goto)' must be an ancestor in needs")
                    }
                    if f.max == .unlimited { warn(id, "\(id): volta (on.fail) sem max: roda até passar", "\(id): on.fail without max: runs until it passes") }
                }
                if let e = f.escalate {
                    if byId[e.goto] == nil { error(id, "\(id): escalate '\(e.goto)' não existe", "\(id): escalate '\(e.goto)' does not exist") }
                    else if !ancestors(id).contains(e.goto) {
                        error(id, "\(id): escalate '\(e.goto)' precisa ser ancestral em needs", "\(id): escalate '\(e.goto)' must be an ancestor in needs")
                    }
                }
                if let r = f.env, !(1...5).contains(r.retry) {
                    error(id, "\(id): env.retry deve ficar entre 1 e 5", "\(id): env.retry must be between 1 and 5")
                }
            }

            if let v = s.verify {
                switch s.kind {
                case .task, .expand: break
                default: error(id, "\(id): verify só vale em task ou expand", "\(id): verify only applies to a task or an expand")
                }
                if let judge = v.judge, !judge.isEmpty, (v.spec ?? "").isEmpty {
                    error(id, "\(id): verify.judge precisa de spec", "\(id): verify.judge needs a spec")
                }
                if case .task = s.kind, (v.check ?? "").contains("{tests}") {
                    warn(id, "\(id): {tests} só é preenchido nas subtarefas de um expand", "\(id): {tests} is only filled in the subtasks of an expand")
                }
            }

            if !doc.lanes.isEmpty && laneOf[id] == nil { warn(id, "\(id): fora de qualquer etapa [lanes]", "\(id): outside every lane [lanes]") }
        }
        return out
    }

    public static func worstCaseTerminals(_ doc: FabDoc) -> Int? {
        var byId: [String: FabStep] = [:]
        for s in doc.steps where byId[s.id] == nil { byId[s.id] = s }
        func workers(_ d: FabDelegate?) -> Int? {
            guard let d else { return 0 }
            if case .count(let n) = d.workers { return n }
            return nil
        }
        var total = 0
        for lane in doc.lanes {
            var extra = 0
            for id in lane.steps {
                switch byId[id]?.kind {
                case .task(_, _, _, _, _, let delegate)?:
                    guard let w = workers(delegate) else { return nil }
                    extra = Swift.max(extra, w)
                case .expand(_, _, let max, let delegate)?:
                    guard case .count(let c) = max, let w = workers(delegate) else { return nil }
                    extra = Swift.max(extra, c * (1 + w))
                default: break
                }
            }
            total += lane.wip * (1 + extra)
        }
        return total
    }

    private static func badPath(_ p: String) -> Bool {
        p.hasPrefix("/") || p.contains("**") || p.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    private static func globMatches(_ pattern: String, _ text: String) -> Bool {
        let p = Array(pattern), t = Array(text)
        var dp = Array(repeating: Array(repeating: false, count: t.count + 1), count: p.count + 1)
        dp[0][0] = true
        for i in 0..<p.count {
            for j in 0...t.count where dp[i][j] {
                if p[i] == "*" {
                    var k = j
                    dp[i + 1][k] = true
                    while k < t.count, t[k] != "/" { k += 1; dp[i + 1][k] = true }
                } else if j < t.count {
                    if p[i] == "?" {
                        if t[j] != "/" { dp[i + 1][j + 1] = true }
                    } else if p[i] == t[j] { dp[i + 1][j + 1] = true }
                }
            }
        }
        return dp[p.count][t.count]
    }
}
