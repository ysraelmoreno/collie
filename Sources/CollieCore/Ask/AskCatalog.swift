import Foundation

/// The actions an Ask plan may use. The schema and the planner's instructions come from here; a new feature is a new
/// entry. Wave 1: `paddock.create`, `agent.open`, `go.to`.
public enum AskCatalog {
    public static let maxPaddocks = 4
    public static let maxAgents = 8
    /// Exact values: `admin.spawn` reads the raw string with `Preset(rawValue:)`.
    public static let presets = [Preset.claude, .codex, .cursor].map(\.rawValue)

    public static let actions: [AskAction] = [
        AskAction(
            id: "paddock.create", summary: "Create a paddock (a git worktree) from a repository.", level: .write,
            params: [AskParam("name", "Short paddock name: a-z, 0-9 and -."),
                     AskParam("repo", "Absolute path of the repository, from the candidates or written in the request.")],
            check: { step, world, validName in
                let name = step.args["name"]!, repo = step.args["repo"]!
                guard validName(name) else { return tr("nome de paddock inválido: \(name)", "invalid paddock name: \(name)") }
                guard !has(world.paddocks.keys, name) else {
                    return tr("o paddock \(name) já existe", "paddock \(name) already exists")
                }
                guard world.repos.contains(repo) || written(repo, in: world.request) else {
                    return tr("repositório fora dos candidatos e não escrito no pedido: \(repo)",
                              "repository is not a candidate nor written in the request: \(repo)")
                }
                world.paddocks[name] = repo
                return nil
            },
            preview: { s in
                AskPreview(group: s.args["name"] ?? "", title: tr("Novo paddock", "New paddock"), detail: s.args["repo"])
            },
            makes: { key($0.args["name"]) }, needs: { _ in nil },
            run: { s, host in try await host.createPaddock(name: s.args["name"]!, repo: s.args["repo"]!); return nil }),
        AskAction(
            id: "agent.open", summary: "Open an agent terminal in a paddock and hand it a task.", level: .write,
            params: [AskParam("paddock", "Paddock name: an existing one or one created by an earlier step."),
                     AskParam("name", "Terminal name, unique."),
                     AskParam("preset", "Agent.", values: presets),
                     AskParam("task", "The task, in the owner's words, without invented requirements.")],
            check: { step, world, _ in
                let paddock = step.args["paddock"]!, name = step.args["name"]!
                guard has(world.paddocks.keys, paddock) else {
                    return tr("o paddock \(paddock) não existe nem é criado antes", "paddock \(paddock) does not exist nor is created earlier")
                }
                guard !has(world.terminals, name) else {
                    return tr("o terminal \(name) já existe", "terminal \(name) already exists")
                }
                world.terminals.append(name)
                return nil
            },
            preview: { s in
                AskPreview(group: s.args["paddock"] ?? "", title: "\(s.args["name"] ?? "") · \(s.args["preset"] ?? "")",
                           body: s.args["task"])
            },
            makes: { _ in nil }, needs: { key($0.args["paddock"]) },
            run: { s, host in
                try await host.openAgent(paddock: s.args["paddock"]!, name: s.args["name"]!,
                                         preset: s.args["preset"]!, task: s.args["task"]!)
            }),
        AskAction(
            id: "go.to", summary: "Show a paddock in the app.", level: .read,
            params: [AskParam("paddock", "Paddock name: an existing one or one created by an earlier step.")],
            check: { step, world, _ in
                let paddock = step.args["paddock"]!
                return has(world.paddocks.keys, paddock) ? nil
                    : tr("o paddock \(paddock) não existe nem é criado antes", "paddock \(paddock) does not exist nor is created earlier")
            },
            preview: { s in AskPreview(group: s.args["paddock"] ?? "", title: tr("Ir para o paddock", "Go to the paddock")) },
            makes: { _ in nil }, needs: { key($0.args["paddock"]) },
            run: { s, host in try await host.go(paddock: s.args["paddock"]!); return nil }),
    ]

    /// JSON Schema of `AskPlan`: `action` is an enum of the catalog ids, every parameter a string.
    public static func schema() -> String {
        var props: [String: Any] = ["action": ["type": "string", "enum": actions.map(\.id)]]
        for p in actions.flatMap(\.params) {
            props[p.name] = p.values.map { ["type": "string", "enum": $0] } ?? ["type": "string"]
        }
        let step: [String: Any] = ["type": "object", "properties": props, "required": ["action"],
                                   "additionalProperties": false]
        let plan: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["steps", "question"],
            "properties": ["steps": ["type": "array", "items": step], "question": ["type": ["string", "null"]]],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: plan, options: [.sortedKeys])) ?? Data()  // plain JSON types: never throws
        return String(decoding: data, as: UTF8.self)
    }

    /// Ids, summaries and parameters, for the planner's instructions.
    public static func describe() -> String {
        actions.map { a in
            let ps = a.params.map { p in
                "  - \(p.name): \(p.help)" + (p.values.map { " One of: \($0.joined(separator: ", "))." } ?? "")
            }
            return (["- \(a.id): \(a.summary)"] + ps).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// The first error, or nil. A plan with a `question` is not validated (nothing will run).
    public static func validate(_ plan: AskPlan, _ world: AskWorld, validName: (String) -> Bool) -> String? {
        if plan.question != nil { return nil }
        let count = { id in plan.steps.filter { $0.action == id }.count }
        if count("paddock.create") > maxPaddocks {
            return tr("mais de \(maxPaddocks) paddocks no plano", "more than \(maxPaddocks) paddocks in the plan")
        }
        if count("agent.open") > maxAgents {
            return tr("mais de \(maxAgents) agentes no plano", "more than \(maxAgents) agents in the plan")
        }
        var world = world
        for (i, step) in plan.steps.enumerated() {
            let n = i + 1
            guard let action = actions.first(where: { $0.id == step.action }) else {
                return tr("passo \(n): ação fora do catálogo: \(step.action)", "step \(n): action not in the catalog: \(step.action)")
            }
            for p in action.params {
                let v = step.args[p.name] ?? ""
                if v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return tr("passo \(n): falta \(p.name)", "step \(n): missing \(p.name)")
                }
                if let values = p.values, !values.contains(v) {
                    return tr("passo \(n): \(p.name) desconhecido: \(v)", "step \(n): unknown \(p.name): \(v)")
                }
            }
            if let error = action.check(step, &world, validName) { return tr("passo \(n): ", "step \(n): ") + error }
        }
        return nil
    }

    // MARK: helpers

    private static func key(_ paddock: String?) -> String? { paddock.map { "paddock:\($0.lowercased())" } }

    /// Names compare without case.
    private static func has<S: Sequence>(_ names: S, _ name: String) -> Bool where S.Element == String {
        names.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    private static let quotes: Set<Character> = ["\"", "'", "`", "“", "”", "‘", "’"]
    private static let stops: Set<Character> = [".", ",", ";", ":", "!", "?"]

    /// `repo` is written in the request as a whole path: before it the start, a space or a quote; after it, with one
    /// optional trailing `/`, the end, a space, a quote, or sentence punctuation followed by one of those.
    /// `~` at the start of a word is expanded first. `/x/y/z`, `/x/y.old` and `/a/x/y` do not write `/x/y`.
    static func written(_ repo: String, in request: String, home: String = NSHomeDirectory()) -> Bool {
        guard repo.hasPrefix("/"), repo.count > 1 else { return false }
        let text = expandTilde(request, home: home)
        func boundary(_ c: Character?) -> Bool { c.map { $0.isWhitespace || quotes.contains($0) } ?? true }
        var from = text.startIndex
        while let r = text.range(of: repo, range: from..<text.endIndex) {
            from = text.index(after: r.lowerBound)
            if r.lowerBound > text.startIndex, !boundary(text[text.index(before: r.lowerBound)]) { continue }
            var rest = text[r.upperBound...]
            if rest.first == "/" { rest = rest.dropFirst() }
            let tail = rest.drop(while: { stops.contains($0) })
            if boundary(tail.first) { return true }
        }
        return false
    }

    private static func expandTilde(_ text: String, home: String) -> String {
        var out = ""
        var prev: Character? = nil
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            let startsWord = prev.map { $0.isWhitespace || quotes.contains($0) } ?? true
            let endsTilde = next.map { $0 == "/" || $0.isWhitespace || quotes.contains($0) } ?? true
            if c == "~", startsWord, endsTilde { out += home } else { out.append(c) }
            prev = c
        }
        return out
    }
}
