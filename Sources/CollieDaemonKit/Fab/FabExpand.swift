import Foundation
import CollieCore
import CollieProtocol

struct FabPlanTask: Sendable, Equatable {
    var id: String
    var title: String
    var spec: String
    var scope: [String]
    var needs: [String]
    var agent: String?
    var tests: String?
}

struct FabExpandChild: Sendable, Equatable {
    var step: FabStep
    var text: String
    var file: String
}

enum FabExpand {
    static let maxFileBytes = 262_144
    static let maxFiles = 64
    static let maxTasks = 500
    static let keys: Set<String> = ["id", "title", "spec", "scope", "needs", "agent", "tests"]
    static let testsPlaceholder = "{tests}"

    static func validTests(_ s: String) -> Bool {
        (1...200).contains(s.utf8.count) && s.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [95, 46, 124, 47, 45].contains($0)
        }
    }

    private static func refuse(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }

    static func childId(_ expand: String, _ task: String) -> String { expand + "." + task }

    static func doc(_ base: FabDoc, _ expanded: [String: [FabStep]]?) -> FabDoc {
        guard let expanded, !expanded.isEmpty else { return base }
        var out = base
        for s in base.steps {
            guard case .expand = s.kind, let kids = expanded[s.id], !kids.isEmpty else { continue }
            let ids = kids.map(\.id)
            for i in out.steps.indices where out.steps[i].needs.contains(s.id) && !ids.contains(out.steps[i].id) {
                out.steps[i].needs += ids.filter { !out.steps[i].needs.contains($0) }
            }
            if let at = out.steps.firstIndex(where: { $0.id == s.id }) {
                out.steps.insert(contentsOf: kids, at: at + 1)
            } else {
                out.steps += kids
            }
            if let l = out.lanes.firstIndex(where: { $0.steps.contains(s.id) }) {
                out.lanes[l].steps += ids.filter { !out.lanes[l].steps.contains($0) }
            }
        }
        return out
    }

    static func badPattern(_ p: String) -> Bool {
        p.isEmpty || p.hasPrefix("/") || p.contains("**") || p.contains("\0") || p.contains("\\")
            || p.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0.isEmpty || $0 == "." }
    }

    static func matches(_ pattern: String, _ name: String) -> Bool {
        let p = Array(pattern.unicodeScalars), t = Array(name.unicodeScalars)
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count, p[pi] == t[ti] || (p[pi] == "?" && t[ti] != "/") {
                pi += 1; ti += 1
            } else if pi < p.count, p[pi] == "*" {
                star = pi; mark = ti; pi += 1
            } else if star >= 0, t[mark] != "/" {
                pi = star + 1; mark += 1; ti = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    private static func real(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    private static func isDir(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func inside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    static func files(_ from: String, in dir: URL) throws(ProtocolError) -> [(name: String, data: Data)] {
        guard !badPattern(from) else {
            throw refuse(tr("from '\(FabIntake.clean(from, max: 100))' sai da pasta da tarefa (/ inicial, .., ** ou caminho vazio)",
                            "from '\(FabIntake.clean(from, max: 100))' leaves the task folder (leading /, .., ** or an empty path)"))
        }
        var parts = from.split(separator: "/").map(String.init)
        let pattern = parts.removeLast()
        guard !parts.contains(where: { $0.contains("*") || $0.contains("?") }) else {
            throw refuse(tr("from '\(FabIntake.clean(from, max: 100))': curinga só no nome do arquivo", "from '\(FabIntake.clean(from, max: 100))': a wildcard only in the file name"))
        }
        guard let root = real(dir.path) else {
            throw refuse(tr("a pasta da tarefa não existe", "the task folder does not exist"))
        }
        var folder = root
        for p in parts {
            folder += "/" + p
            guard isDir(folder) else {
                throw refuse(tr("nenhum arquivo combina com '\(FabIntake.clean(from, max: 100))'", "no file matches '\(FabIntake.clean(from, max: 100))'"))
            }
        }
        guard let resolved = real(folder), inside(resolved, root) else {
            throw refuse(tr("from '\(FabIntake.clean(from, max: 100))' sai da pasta da tarefa", "from '\(FabIntake.clean(from, max: 100))' leaves the task folder"))
        }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: resolved)) ?? [])
            .filter { matches(pattern, $0) && ($0.hasPrefix(".") == pattern.hasPrefix(".")) }
            .sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
        guard !names.isEmpty else {
            throw refuse(tr("nenhum arquivo combina com '\(FabIntake.clean(from, max: 100))'", "no file matches '\(FabIntake.clean(from, max: 100))'"))
        }
        guard names.count <= maxFiles else {
            throw refuse(tr("'\(FabIntake.clean(from, max: 100))' combina com \(names.count) arquivos (máximo \(maxFiles))",
                            "'\(FabIntake.clean(from, max: 100))' matches \(names.count) files (at most \(maxFiles))"))
        }
        var out: [(name: String, data: Data)] = []
        for n in names {
            let path = resolved + "/" + n
            let shown = FabIntake.clean(n, max: 100)
            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                throw refuse(tr("'\(shown)' não é um arquivo comum (atalho ou pasta)", "'\(shown)' is not a regular file (a link or a folder)"))
            }
            guard st.st_size <= maxFileBytes else {
                throw refuse(tr("'\(shown)' passa de \(maxFileBytes / 1024) KiB", "'\(shown)' is over \(maxFileBytes / 1024) KiB"))
            }
            guard let r = real(path), inside(r, root) else {
                throw refuse(tr("'\(shown)' sai da pasta da tarefa", "'\(shown)' leaves the task folder"))
            }
            let fd = open(path, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { throw refuse(tr("'\(shown)' não pôde ser lido", "'\(shown)' could not be read")) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            let data = (try? handle.read(upToCount: maxFileBytes + 1)) ?? Data()
            guard data.count <= maxFileBytes else {
                throw refuse(tr("'\(shown)' não pôde ser lido ou passa do limite", "'\(shown)' could not be read or is over the limit"))
            }
            out.append((n, data))
        }
        return out
    }

    static func parse(_ data: Data, file: String) throws(ProtocolError) -> [FabPlanTask] {
        let shown = FabIntake.clean(file, max: 100)
        func bad(_ why: String, _ en: String) -> ProtocolError { refuse("\(shown): " + tr(why, en)) }
        guard let raw = try? JSONSerialization.jsonObject(with: data), let list = raw as? [Any] else {
            throw bad("o plano precisa ser uma lista JSON [{id, title, spec, scope, needs?, agent?}]",
                      "the plan must be a JSON list [{id, title, spec, scope, needs?, agent?}]")
        }
        var out: [FabPlanTask] = []
        for (n, entry) in list.enumerated() {
            guard let o = entry as? [String: Any] else { throw bad("item \(n + 1) não é um objeto", "entry \(n + 1) is not an object") }
            if let k = o.keys.sorted().first(where: { !keys.contains($0) }) {
                throw bad("item \(n + 1): chave '\(FabIntake.clean(k, max: 40))' fora do formato (só tarefas: id, title, spec, scope, needs, agent)",
                          "entry \(n + 1): key '\(FabIntake.clean(k, max: 40))' is outside the format (tasks only: id, title, spec, scope, needs, agent)")
            }
            guard let id = o["id"] as? String, let title = o["title"] as? String, let spec = o["spec"] as? String else {
                throw bad("item \(n + 1): id, title e spec são texto obrigatório", "entry \(n + 1): id, title and spec are required text")
            }
            func strings(_ key: String) throws(ProtocolError) -> [String]? {
                guard let v = o[key] else { return nil }
                guard let a = v as? [Any], a.allSatisfy({ $0 is String }) else {
                    throw bad("item \(n + 1): \(key) precisa ser uma lista de textos", "entry \(n + 1): \(key) must be a list of text")
                }
                return a.compactMap { $0 as? String }
            }
            guard let scope = try strings("scope") else {
                throw bad("item \(n + 1): sem scope", "entry \(n + 1): no scope")
            }
            var agent: String?
            if let a = o["agent"] {
                guard let s = a as? String else { throw bad("item \(n + 1): agent precisa ser texto", "entry \(n + 1): agent must be text") }
                agent = s
            }
            var tests: String?
            if let t = o["tests"] {
                guard let s = t as? String, validTests(s) else {
                    throw bad("item \(n + 1): tests só aceita A-Z a-z 0-9 _ . | / - (até 200 caracteres)",
                              "entry \(n + 1): tests only accepts A-Z a-z 0-9 _ . | / - (up to 200 characters)")
                }
                tests = s
            }
            out.append(FabPlanTask(id: id, title: title, spec: spec, scope: scope, needs: try strings("needs") ?? [], agent: agent, tests: tests))
        }
        return out
    }

    private static func normalized(_ s: String) -> String {
        var x = s
        while x.hasPrefix("./") { x.removeFirst(2) }
        for tail in ["/**", "/*", "/"] where x.hasSuffix(tail) { x.removeLast(tail.count) }
        return x
    }

    static func within(_ child: String, _ mother: [String]) -> Bool {
        guard !mother.isEmpty else { return true }
        let c = normalized(child)
        guard !c.isEmpty, !badPattern(c) else { return false }
        return mother.contains { raw in
            let m = normalized(raw)
            if m.isEmpty || m == "." || m == "*" { return true }
            if c == m || c.hasPrefix(m + "/") { return true }
            return (m.contains("*") || m.contains("?")) && !c.contains("*") && !c.contains("?") && matches(m, c)
        }
    }

    static func motherScope(_ step: FabStep, _ doc: FabDoc, from: String) -> [String] {
        let byId = Dictionary(doc.steps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>(), todo = step.needs, producers: [[String]] = [], nearest: [String]?
        while !todo.isEmpty {
            let n = todo.removeFirst()
            guard seen.insert(n).inserted, let s = byId[n] else { continue }
            if case .task(_, _, let scope, _, let produces, _) = s.kind {
                if nearest == nil { nearest = scope }
                if let p = produces, !p.isEmpty, matches(p, from) || matches(from, p) { producers.append(scope) }
            }
            todo += s.needs
        }
        let chosen = producers.isEmpty ? [nearest ?? []] : producers
        return chosen.contains { $0.isEmpty } ? [] : chosen.flatMap { $0 }
    }

    static func plan(_ step: FabStep, doc: FabDoc, dir: URL) throws(ProtocolError) -> [FabExpandChild] {
        guard case .expand(let from, let agent, let max, let delegate) = step.kind else {
            throw refuse(tr("o passo '\(step.id)' não é um expand", "step '\(step.id)' is not an expand"))
        }
        var tasks: [FabPlanTask] = []
        var origin: [String: String] = [:]
        for f in try files(from, in: dir) {
            for t in try parse(f.data, file: f.name) {
                let id = FabIntake.clean(t.id, max: 64)
                guard FabFormat.isName(t.id) else {
                    throw refuse(tr("\(FabIntake.clean(f.name, max: 100)): id '\(id)' inválido (a-z, 0-9, _ e -)", "\(FabIntake.clean(f.name, max: 100)): invalid id '\(id)' (a-z, 0-9, _ and -)"))
                }
                if let first = origin[t.id] {
                    throw refuse(tr("id '\(id)' repetido (\(FabIntake.clean(first, max: 100)) e \(FabIntake.clean(f.name, max: 100)))",
                                    "id '\(id)' repeated (\(FabIntake.clean(first, max: 100)) and \(FabIntake.clean(f.name, max: 100)))"))
                }
                origin[t.id] = f.name
                tasks.append(t)
                guard tasks.count <= maxTasks else {
                    throw refuse(tr("o plano passa de \(maxTasks) subtarefas", "the plan is over \(maxTasks) subtasks"))
                }
            }
        }
        guard !tasks.isEmpty else { throw refuse(tr("o plano não tem subtarefas", "the plan has no subtasks")) }
        if case .count(let limit) = max, tasks.count > limit {
            throw refuse(tr("o plano tem \(tasks.count) subtarefas; o max é \(limit)", "the plan has \(tasks.count) subtasks; max is \(limit)"))
        }
        let taken = Set(doc.steps.map(\.id))
        let allowed = Set(([agent] + (delegate?.agents ?? [])).filter { !$0.isEmpty })
        let mother = motherScope(step, doc, from: from)
        for t in tasks {
            let id = FabIntake.clean(t.id, max: 64)
            guard !taken.contains(childId(step.id, t.id)) else {
                throw refuse(tr("o id '\(id)' colide com um passo do fluxo", "id '\(id)' collides with a step of the flow"))
            }
            for n in t.needs where n == t.id || origin[n] == nil {
                throw refuse(tr("'\(id)' precisa de '\(FabIntake.clean(n, max: 64))', que não está no plano", "'\(id)' needs '\(FabIntake.clean(n, max: 64))', which is not in the plan"))
            }
            let who = t.agent ?? agent
            guard !who.isEmpty, allowed.contains(who) else {
                throw refuse(tr("'\(id)': o agente '\(FabIntake.clean(who, max: 40))' não está na lista do expand", "'\(id)': agent '\(FabIntake.clean(who, max: 40))' is not in the expand's list"))
            }
            for s in t.scope where !within(s, mother) {
                throw refuse(tr("'\(id)': scope '\(FabIntake.clean(s, max: 100))' fora do scope da tarefa-mãe", "'\(id)': scope '\(FabIntake.clean(s, max: 100))' is outside the parent task's scope"))
            }
            if t.tests == nil, (step.verify?.check ?? "").contains(testsPlaceholder) {
                throw refuse(tr("'\(id)' precisa de tests (o verify.check usa {tests})", "'\(id)' needs tests (verify.check uses {tests})"))
            }
        }
        try acyclic(tasks)
        let f = step.onFail
        let inherits = step.verify != nil || f?.env != nil || f?.escalate != nil || f?.goto == FabFail.fabSelf
        return tasks.map { t in
            let sid = childId(step.id, t.id)
            let file = "plan-\(sid).md"
            let text = "# " + FabIntake.clean(t.title, max: 200) + "\n\n" + FabIntake.cleanBody(t.spec) + "\n"
            let kind = FabStepKind.task(agent: t.agent ?? agent, spec: FabItemFile.folder + "/" + file, scope: t.scope.isEmpty ? mother : t.scope,
                                        check: nil, produces: nil, delegate: delegate)
            var verify = step.verify
            if let tests = t.tests, let check = verify?.check {
                verify?.check = check.replacingOccurrences(of: testsPlaceholder, with: tests)
            }
            return FabExpandChild(step: FabStep(id: sid, needs: [step.id] + t.needs.map { childId(step.id, $0) }, kind: kind,
                                                onFail: inherits ? step.onFail : nil, verify: verify, line: step.line,
                                                title: FabIntake.clean(t.title, max: 120)),
                                  text: text, file: file)
        }
    }

    private static func acyclic(_ tasks: [FabPlanTask]) throws(ProtocolError) {
        let needs = Dictionary(tasks.map { ($0.id, $0.needs) }, uniquingKeysWith: { a, _ in a })
        var done = Set<String>(), open = Set<String>()
        func visit(_ id: String) -> Bool {
            if done.contains(id) { return true }
            guard open.insert(id).inserted else { return false }
            for n in needs[id] ?? [] where !visit(n) { return false }
            open.remove(id)
            done.insert(id)
            return true
        }
        for t in tasks where !visit(t.id) {
            throw refuse(tr("o plano tem um ciclo em needs ('\(FabIntake.clean(t.id, max: 64))')", "the plan has a cycle in needs ('\(FabIntake.clean(t.id, max: 64))')"))
        }
    }
}

extension FabRunner {
    func effective(_ flow: String, _ id: String) async -> FabDoc? {
        guard let base = docs[flow] else { return nil }
        return FabExpand.doc(base, await state.get(flow)?.items.first { $0.id == id }?.expanded)
    }

    func expanding(_ sid: String, _ bay: BayRef, _ failure: inout String?, _ flow: String, _ id: String) async -> FabEventIn {
        guard let base = docs[flow], let step = base.steps.first(where: { $0.id == sid }) else {
            return .failed(sid, tr("o passo '\(sid)' não é um expand", "step '\(sid)' is not an expand"))
        }
        await log(flow, id, "expand \(sid)")
        let dir = URL(fileURLWithPath: bay.path)
        let children: [FabExpandChild]
        do {
            children = try FabExpand.plan(step, doc: base, dir: dir)
            for c in children { _ = try FabItemFile.write(c.text, c.file, in: dir) }
        } catch {
            let why = tr("o plano de '\(sid)' foi recusado inteiro, nenhuma subtarefa criada:", "the plan of '\(sid)' was refused whole, no subtask created:")
                + "\n" + String(error.message.suffix(Self.failureMax))
            failure = why
            await edit(flow, id) { $0.expanded?[sid] = nil }
            await log(flow, id, "expand \(sid) refused")
            return .failed(sid, why)
        }
        let steps = children.map(\.step)
        await edit(flow, id) { s in
            var all = s.expanded ?? [:]
            all[sid] = steps
            s.expanded = all
        }
        failure = nil
        await log(flow, id, "expand \(sid) \(steps.count)")
        return .passed(sid)
    }

    private func current(_ flow: String, _ id: String) async -> FabItemState? {
        await state.get(flow)?.items.first { $0.id == id }
    }

    func note(_ flow: String, _ id: String, _ text: String) async {
        await log(flow, id, "note: " + FabIntake.clean(text, max: 500))
    }

    func block(_ flow: String, _ id: String, _ reason: String) async {
        let why = FabIntake.clean(reason, max: 500)
        guard let now = await current(flow, id), ![.done, .failed].contains(now.phase) else { return }
        await edit(flow, id) { s in
            guard ![.done, .failed].contains(s.phase) else { return }
            s.phase = .blocked
            s.note = why
        }
        guard await current(flow, id)?.phase == .blocked else { return }
        await log(flow, id, "blocked: " + why)
        dropAsks(flow, item: id)
        tasks[flow]?[id]?.cancel()
    }
}
