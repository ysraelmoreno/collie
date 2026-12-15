import Foundation
import CollieCore
import CollieProtocol

extension Herd {
    /// Rules and context without the known secrets: a launch scrubs what it composes, so a preview shows the same.
    func scrubbed(_ secrets: Set<String>) -> Herd {
        func clean(_ s: String?) -> String? { s.map { LotBoards.scrub($0, secrets: secrets) } }
        var p = self
        p.context = clean(context)
        for i in p.terminals.indices { p.terminals[i].rules = clean(terminals[i].rules); p.terminals[i].context = clean(terminals[i].context) }
        return p
    }

    /// What `t` is told it works on: the herd's context, then its own; "" when neither.
    func composedContext(_ t: HerdTerminal) -> String {
        [context, t.context].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

extension HerdDoc {
    /// The inline texts without the known secrets (`{file}` stays a reference).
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

/// A herd as delivered, with where it came from. `needsPreview`: from the repo or citing files, so applying it asks
/// for the `expect` of what was shown. `text`: the stored one, "" for a factory herd or a `.collieherd`.
struct DeliveredHerd: Sendable { var herd: Herd, doc: HerdDoc, text: String = "", needsPreview = false }

extension CommandRouter {
    /// A `format: 1` document (`.collieherd`), as opposed to the authored one.
    static func isFormat1(_ text: String) -> Bool {
        guard text.utf8.count <= HerdFormat.maxBytes, let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return false }
        return o["format"] != nil
    }

    /// The herd `id` as it is delivered: `{file}` read from the project of `cwd`. A Shepherd gets none that cites a file:
    /// its content may have changed since a person last looked, and the daemon reads for nobody outside their own sandbox.
    func herdDelivered(_ id: String, source: String?, cwd: String?, caller: TerminalRecord?) async throws -> DeliveredHerd {
        switch source {
        case nil, "saved", "factory": break
        case "repo":
            // a colleague's text: only the app applies it, after showing it
            if caller != nil {
                throw ProtocolError(code: .unauthorized, message: tr("rebanho do repo '\(id)': só o app o lê e aplica", "repo herd '\(id)': only the app reads and applies it"))
            }
            guard cwd?.hasPrefix("/") == true else {
                throw ProtocolError(code: .invalidArgs, message: tr("o rebanho do repo '\(id)' pede a pasta do projeto", "repo herd '\(id)' needs the project folder"))
            }
            guard let found = await repoHerds(repoRoot(cwd)).first(where: { $0.id == id }) else {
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

    /// The project of the folder the app chose (a paddock's worktree, not the main checkout).
    func repoRoot(_ cwd: String?) -> URL? {
        guard let cwd, cwd.hasPrefix("/") else { return nil }
        return ProjectRoot.resolve(cwd: cwd, paddock: nil, home: sandboxHomeDir)
    }

    /// The herds in `.collie/herds` of the project at `root`.
    func repoHerds(_ root: URL?) async -> [HerdStore.RepoHerd] {
        guard let root else { return [] }
        let found = await HerdStore.repo(root: root, home: sandboxHomeDir)
        // ponytail: stderr only; the list has no place for a note
        for w in found.warnings { FileHandle.standardError.write(Data("collied: \(w)\n".utf8)) }
        return found.herds
    }

    /// Off the actor: it reads untrusted files of an untrusted project.
    func resolve(_ doc: HerdDoc, id: String, cwd: String?) async throws -> Herd {
        try await resolve(doc, id: id, cwd: cwd) { _ in [] }.herd
    }

    /// `then` reads the project too (rules), so it runs in the same task.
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

    /// `herd.check`: what `text` would deliver in `cwd`, nothing written.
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

    /// The warnings of `herd.check` for a stored herd, off the actor (they read the project's rules).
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
            if t.preset == .shell || t.preset == .custom {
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

    /// `herd.import`: the authored text kept as it came; a `.collieherd` as before.
    func importHerd(_ text: String, replace: Bool) async throws -> JSONValue {
        func refuseTaken(_ id: String) async throws {
            if Herd.factory.contains(where: { $0.id == id }) {
                throw ProtocolError(code: .invalidArgs, message: tr("rebanho de fábrica não pode ser substituído", "a factory herd cannot be replaced"))
            }
            if !replace, let old = await herds.doc(id) {   // `conflict`: the one refusal "Substituir" answers
                throw ProtocolError(code: .conflict, message: tr("já existe um rebanho \(old.name)", "a herd named \(old.name) already exists"))
            }
        }
        if Self.isFormat1(text) {
            let p = try HerdFormat.decode(Data(text.utf8))   // size, format, keys, state, leashes: nothing is written when it fails
            try await refuseTaken(p.id)
            try await herds.put(p)
            return .object(["id": .string(p.id), "preview": p.preview])
        }
        let doc = try HerdYAML.parse(text)
        let id = HerdFormat.slug(doc.name)
        // no folder yet: structure and limits only; what `{file}` brings is checked when it is previewed and applied
        let outline = HerdStore.outline(doc, id: id)
        try HerdFormat.validate(outline)
        try await refuseTaken(id)
        try await herds.put(id: id, text: text)
        var result: [String: JSONValue] = ["id": .string(id)]
        if !doc.usesFiles { result["preview"] = outline.preview }
        return .object(result)
    }
}
