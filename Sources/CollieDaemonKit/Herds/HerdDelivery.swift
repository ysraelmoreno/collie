import Foundation
import CollieCore
import CollieProtocol

extension Herd {
    func scrubbed(_ secrets: Set<String>) -> Herd {
        func clean(_ s: String?) -> String? { s.map { LotBoards.scrub($0, secrets: secrets) } }
        var p = self
        p.context = clean(context)
        for i in p.terminals.indices { p.terminals[i].rules = clean(terminals[i].rules); p.terminals[i].context = clean(terminals[i].context) }
        return p
    }

    func composedContext(_ t: HerdTerminal) -> String {
        [context, t.context].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

extension HerdDoc {
    func scrubbed(_ secrets: Set<String>) -> HerdDoc {
        func clean(_ parts: [HerdText]) -> [HerdText] {
            parts.map { if case .inline(let s) = $0 { .inline(LotBoards.scrub(s, secrets: secrets)) } else { $0 } }
        }
        var d = self
        d.context = clean(context)
        for i in d.terminals.indices { d.terminals[i].rules = clean(terminals[i].rules); d.terminals[i].context = clean(terminals[i].context) }
        return d
    }
}

struct DeliveredHerd: Sendable { var herd: Herd, doc: HerdDoc, text: String = "", needsPreview = false }

extension CommandRouter {
    static func isFormat1(_ text: String) -> Bool {
        guard text.utf8.count <= HerdFormat.maxBytes, let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return false }
        return o["format"] != nil
    }

    func herdDelivered(_ id: String, source: String?, cwd: String?, caller: TerminalRecord?) async throws -> DeliveredHerd {
        switch source {
        case nil, "saved", "factory": break
        case "repo":
            if caller != nil {
                throw ProtocolError(code: .unauthorized, message: tr("rebanho do repo '\(id)': só o app o lê e aplica", "repo herd '\(id)': only the app reads and applies it"))
            }
            guard cwd?.hasPrefix("/") == true else {
                throw ProtocolError(code: .invalidArgs, message: tr("o rebanho do repo '\(id)' pede a pasta do projeto", "repo herd '\(id)' needs the project folder"))
            }
            guard let found = await repoHerds(repoRoot(cwd)).herds.first(where: { $0.id == id }) else {
                throw ProtocolError(code: .notFound, message: tr("o projeto não tem o rebanho '\(id)'", "the project has no herd '\(id)'"))
            }
            return DeliveredHerd(herd: try await resolve(found.doc, id: id, cwd: cwd), doc: found.doc, text: found.text, needsPreview: true)
        default: throw ProtocolError(code: .invalidArgs, message: tr("source deve ser factory, saved ou repo", "source must be factory, saved or repo"))
        }
        switch await herds.saved(id) {
        case .herd(let p):
            let herd = p.following(ws.designFirst).scrubbed(await auth.secrets())
            return DeliveredHerd(herd: herd, doc: HerdDoc(herd))
        case .doc(let doc, let text):
            if doc.usesFiles, caller != nil {
                throw ProtocolError(code: .unauthorized, message: tr("o rebanho '\(id)' cita arquivos ({file}): só o app o lê e aplica",
                                                                     "herd '\(id)' cites files ({file}): only the app reads and applies it"))
            }
            return DeliveredHerd(herd: try await resolve(doc, id: id, cwd: cwd), doc: doc, text: text, needsPreview: doc.usesFiles)
        case nil: throw ProtocolError(code: .notFound, message: tr("rebanho '\(id)' não existe", "herd '\(id)' does not exist"))
        }
    }

    func repoRoot(_ cwd: String?) -> URL? {
        guard let cwd, cwd.hasPrefix("/") else { return nil }
        return ProjectRoot.resolve(cwd: cwd, paddock: nil, home: sandboxHomeDir)
    }

    func repoHerds(_ root: URL?) async -> (herds: [HerdStore.RepoHerd], warnings: [String]) {
        guard let root else { return ([], []) }
        return await HerdStore.repo(root: root, home: sandboxHomeDir)
    }

    func resolve(_ doc: HerdDoc, id: String, cwd: String?) async throws -> Herd {
        try await resolve(doc, id: id, cwd: cwd) { _ in [] }.herd
    }

    private func resolve(_ doc: HerdDoc, id: String, cwd: String?, then: @escaping @Sendable (Herd) -> [String]) async throws -> (herd: Herd, extra: [String]) {
        if doc.usesFiles, cwd?.hasPrefix("/") != true {
            throw ProtocolError(code: .invalidArgs, message: tr("o rebanho '\(id)' cita arquivos ({file}): escolha a pasta do projeto",
                                                                "herd '\(id)' cites files ({file}): choose the project folder"))
        }
        let home = sandboxHomeDir, secrets = await auth.secrets()
        return try await Task.detached { () throws -> (herd: Herd, extra: [String]) in
            let root = doc.usesFiles ? ProjectRoot.resolve(cwd: cwd ?? "/", paddock: nil, home: home) : URL(fileURLWithPath: "/")
            let herd = try HerdResolver.resolve(doc, id: id, root: root, home: home) { LotBoards.scrub($0, secrets: secrets) }.scrubbed(secrets)
            return (herd, then(herd))
        }.value
    }

    func checkHerd(_ text: String, cwd: String) async throws -> JSONValue {
        let doc: HerdDoc, herd: Herd, warnings: [String]
        let home = sandboxHomeDir, store = rulesStore
        let warn: @Sendable (Herd) -> [String] = { Self.herdWarnings($0, text: text, cwd: cwd, home: home, store: store) }
        if Self.isFormat1(text) {
            herd = try HerdFormat.decode(Data(text.utf8)).scrubbed(await auth.secrets())
            doc = HerdDoc(herd)
            let decoded = herd
            warnings = await Task.detached { warn(decoded) }.value
        } else {
            doc = try HerdYAML.parse(text)
            (herd, warnings) = try await resolve(doc, id: HerdFormat.slug(doc.name), cwd: cwd, then: warn)
        }
        return .object(["doc": try isoJSON(doc), "herd": try isoJSON(herd), "digest": .string(HerdFormat.digest(herd)),
                        "warnings": .array(warnings.map { .string($0) })])
    }

    func herdWarnings(_ herd: Herd, text: String, cwd: String) async -> [String] {
        let home = sandboxHomeDir, store = rulesStore
        return await Task.detached { Self.herdWarnings(herd, text: text, cwd: cwd, home: home, store: store) }.value
    }

    private nonisolated static func herdWarnings(_ herd: Herd, text: String, cwd: String, home: URL, store: RulesStore) -> [String] {
        var out: [String] = []
        let root = rulesRepoRoot(ProjectRoot.resolve(cwd: cwd, paddock: nil, home: home).path)
        for t in herd.terminals {
            let context = herd.composedContext(t)
            guard t.rules != nil || !context.isEmpty else { continue }
            if !AgentLaunch.receivesRules(TerminalRecord(id: UUID(), name: t.key, preset: t.preset, command: t.command, cwd: cwd, isShepherd: false)) {
                out.append(tr("'\(t.key)': shell e custom não recebem regras nem contexto", "'\(t.key)': shell and custom get no rules or context"))
            }
            if t.preset == .cursor, !context.isEmpty {
                let probe = TerminalRecord(id: UUID(), name: t.key, preset: .cursor, command: nil, cwd: cwd, isShepherd: false)
                let composed = RulesComposer(store: store).compose(terminal: probe, paddock: nil, projectRoot: root, own: t.rules ?? "", context: context)
                if composed?.count ?? 0 > 3000 {
                    out.append(tr("o contexto pode não chegar ao \(t.key) (Cursor)", "the context may not reach \(t.key) (Cursor)"))
                }
            }
        }
        if HerdDoc.hasComment(text) {
            out.append(tr("o arquivo tem comentários: o formulário e o Exportar os descartam", "the file has comments: the form and Export drop them"))
        }
        return out
    }

    func importHerd(_ text: String, replace: Bool) async throws -> JSONValue {
        func refuseTaken(_ id: String) async throws {
            if Herd.factory.contains(where: { $0.id == id }) {
                throw ProtocolError(code: .invalidArgs, message: tr("rebanho de fábrica não pode ser substituído", "a factory herd cannot be replaced"))
            }
            if !replace, let old = await herds.doc(id) {
                throw ProtocolError(code: .conflict, message: tr("já existe um rebanho \(old.name)", "a herd named \(old.name) already exists"))
            }
        }
        if Self.isFormat1(text) {
            let p = try HerdFormat.decode(Data(text.utf8))
            try await refuseTaken(p.id)
            try await herds.put(p)
            return .object(["id": .string(p.id), "preview": p.preview])
        }
        let doc = try HerdYAML.parse(text)
        let id = HerdFormat.slug(doc.name)
        let outline = HerdStore.outline(doc, id: id)
        try HerdFormat.validate(outline)
        try await refuseTaken(id)
        try await herds.put(id: id, text: text)
        var result: [String: JSONValue] = ["id": .string(id)]
        if !doc.usesFiles { result["preview"] = outline.preview }
        return .object(result)
    }
}
