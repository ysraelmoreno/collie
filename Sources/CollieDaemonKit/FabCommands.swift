import Foundation
import CollieCore
import CollieProtocol

extension CommandRouter {
    /// `fab.*`: list/get for the app and Shepherds (a Shepherd's own project, secrets scrubbed); check/save/remove are the app's.
    func fabCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        let caller = try await principal(r, peer: peer)
        if let caller {
            if ["fab.check", "fab.save", "fab.remove", "fab.discover", "fab.draft", "fab.draft.cancel", "fab.draft.spec", "fab.labels.create", "fab.stop", "fab.pause", "fab.resume"].contains(r.command) {
                throw ProtocolError(code: .unauthorized, message: tr("'\(r.command)' é só do app", "'\(r.command)' is app-only"))
            }
            guard caller.isShepherd else { throw ProtocolError(code: .notShepherd, message: tr("'\(r.command)' é só para Pastores", "'\(r.command)' is for Shepherds only")) }
        }
        func project() async throws -> URL? {
            if let caller { return try await projectRoot(of: caller) }   // a paddock's Shepherd: the paddock's own .collie/factories, as the app shows it
            return repoRoot(str(r, "cwd"))
        }
        func required() async throws -> URL {
            guard let root = try await project() else {
                throw ProtocolError(code: .invalidArgs, message: tr("'\(r.command)' pede a pasta do projeto (cwd)", "'\(r.command)' needs the project folder (cwd)"))
            }
            return root
        }
        func target(_ id: String) async throws -> String {
            if let root = try await project() { return await fabKey(id, root: root) }
            let found = Set(await fabState.keys(of: id) + fabCards.keys.filter { FabState.id(of: $0) == id })
            guard found.count <= 1 else {
                throw ProtocolError(code: .invalidArgs, message: tr("há fábricas '\(HerdFormat.printable(String(id.prefix(64))))' em mais de um projeto: informe cwd",
                                                                    "there are factories '\(HerdFormat.printable(String(id.prefix(64))))' in more than one project: pass cwd"))
            }
            return found.first ?? id
        }
        var secrets = Set<String>()
        if caller != nil { secrets = await auth.secrets() }
        let scrub = secrets
        func out(_ o: [String: JSONValue]) -> JSONValue { caller == nil ? .object(o) : Self.fabScrubbed(.object(o), scrub) }

        switch r.command {
        case "fab.list":
            let found: (flows: [RepoFab], warnings: [String])
            let root = try await project()
            if let root { found = await FabFiles.list(root: root, home: sandboxHomeDir) } else { found = ([], []) }
            let sorted = found.flows.sorted { ($0.doc.name.lowercased(), $0.id) < ($1.doc.name.lowercased(), $1.id) }
            var on = Set<String>()
            for f in sorted {
                guard let root, let status = await fabState.get(await fabKey(f.id, root: root))?.status, [.running, .paused].contains(status) else { continue }
                on.insert(f.id)
            }
            let running = on
            let items = JSONValue.array(sorted.map { f in
                out(["id": .string(f.id), "name": .string(HerdFormat.printable(String(f.doc.name.prefix(200)))),
                     "continuous": .bool(f.doc.isContinuous), "steps": .number(Double(f.doc.steps.count)), "lanes": .number(Double(f.doc.lanes.count)),
                     "errors": .number(Double(f.issues.filter { $0.level == .error }.count)),
                     "warnings": .number(Double(f.issues.filter { $0.level == .warning }.count)), "running": .bool(running.contains(f.id))])
            })
            guard flag(r, "warnings") else { return items }
            return .object(["items": items, "warnings": .array(found.warnings.map { .string($0) })])
        case "fab.get":
            let id = try need(r, "id")
            let root = try await required()
            guard let f = await FabFiles.list(root: root, home: sandboxHomeDir).flows.first(where: { $0.id == id }) else {
                throw ProtocolError(code: .notFound, message: tr("o projeto não tem o fluxo '\(HerdFormat.printable(String(id.prefix(64))))'", "the project has no flow '\(HerdFormat.printable(String(id.prefix(64))))'"))
            }
            var o: [String: JSONValue] = ["id": .string(f.id), "name": .string(HerdFormat.printable(String(f.doc.name.prefix(200)))),
                                          "doc": try isoJSON(f.doc), "text": .string(f.text), "issues": try isoJSON(f.issues)]
            if let n = FabValidator.worstCaseTerminals(f.doc) { o["worstCaseTerminals"] = .number(Double(n)) }
            return out(o)
        case "fab.check":
            let doc = try FabYAML.parse(try need(r, "text"))
            var o: [String: JSONValue] = ["doc": try isoJSON(doc), "issues": try isoJSON(FabValidator.validate(doc))]
            if let n = FabValidator.worstCaseTerminals(doc) { o["worstCaseTerminals"] = .number(Double(n)) }
            return .object(o)
        case "fab.save":
            let id = try need(r, "id"), text = try need(r, "text")
            let root = try await required()
            try await FabFiles.write(id: id, text: text, root: root, replace: flag(r, "replace"))
            return .object(["id": .string(id), "issues": try isoJSON(FabValidator.validate(try FabYAML.parse(text)))])
        case "fab.remove":
            let id = try need(r, "id"), root = try await required()
            try await FabFiles.remove(id: id, root: root)
            return .object([:])
        case "fab.discover":
            let root = try await required()
            var provider = str(r, "provider"), server = str(r, "server"), discover = str(r, "discover")
            if let id = str(r, "id") {
                guard let f = await FabFiles.list(root: root, home: sandboxHomeDir).flows.first(where: { $0.id == id }) else {
                    throw ProtocolError(code: .notFound, message: tr("o projeto não tem o fluxo '\(HerdFormat.printable(String(id.prefix(64))))'", "the project has no flow '\(HerdFormat.printable(String(id.prefix(64))))'"))
                }
                guard let found = FabFeedBuilder.spec(f.doc) else {
                    throw ProtocolError(code: .invalidArgs, message: tr("o fluxo '\(f.id)' não tem passo source", "flow '\(f.id)' has no source step"))
                }
                provider = found.provider; server = found.server; discover = found.discover ?? found.command
            }
            guard let provider, !provider.isEmpty else {
                throw ProtocolError(code: .invalidArgs, message: tr("'fab.discover' pede id ou provider", "'fab.discover' needs id or provider"))
            }
            if let argv = try fabDiscoverArgv(provider: provider, server: server, discover: discover, root: root) {
                try await fabDiscoverConfirm(argv, provider: provider, root: root)
            }
            let result = try await FabDiscover.run(provider: provider, server: server, discover: discover.map(FabDiscover.argv),
                                                   project: root, runDir: config.paths.runDir, env: await loopUserEnv())
            return try isoJSON(result)
        case "fab.draft": return try await fabDraft(r)
        case "fab.draft.cancel": await curator.cancelAsk(); return .object([:])
        case "fab.draft.spec": return try await fabDraftSpec(r)
        case "fab.labels.create": return try await fabLabelsCreate(r)
        case "fab.start":
            let id = try need(r, "id")
            let root = try await required()
            if let caller { _ = try await fabAsker(caller, root: root) }
            guard let f = await FabFiles.list(root: root, home: sandboxHomeDir).flows.first(where: { $0.id == id }) else {
                throw ProtocolError(code: .notFound, message: tr("o projeto não tem o fluxo '\(HerdFormat.printable(String(id.prefix(64))))'", "the project has no flow '\(HerdFormat.printable(String(id.prefix(64))))'"))
            }
            return try await fabStart(f, root: root, shepherd: caller == nil ? str(r, "shepherd") : nil, asker: caller)
        case "fab.status":
            let id = try need(r, "id")
            if caller != nil { _ = try await required() }
            let key = try await target(id)
            guard let run = await fabState.get(key) else {
                throw ProtocolError(code: .notFound, message: tr("a fábrica '\(HerdFormat.printable(String(id.prefix(64))))' não está ligada", "factory '\(HerdFormat.printable(String(id.prefix(64))))' is not on"))
            }
            let doc = await fabRunner?.doc(key)
            let status = Self.fabStatusJSON(run, pending: fabCards[key] != nil, doc: doc)
            guard case .object(let fields) = status else { return status }
            return out(fields)
        case "fab.stop":
            let key = try await target(try need(r, "id"))
            return try await fabStop(key)
        case "fab.pause":
            let id = try need(r, "id")
            let key = try await target(id)
            guard await fabEngine().pause(key) else {
                throw ProtocolError(code: .invalidArgs, message: tr("a fábrica '\(HerdFormat.printable(String(id.prefix(64))))' não está rodando", "factory '\(HerdFormat.printable(String(id.prefix(64))))' is not running"))
            }
            return .object(["state": .string(FabRunState.Status.paused.rawValue)])
        case "fab.resume":
            let id = try need(r, "id")
            let key = try await target(id)
            guard await fabEngine().resume(flow: key) else {
                throw ProtocolError(code: .invalidArgs, message: tr("a fábrica '\(HerdFormat.printable(String(id.prefix(64))))' não está pausada", "factory '\(HerdFormat.printable(String(id.prefix(64))))' is not paused"))
            }
            return .object(["state": .string(FabRunState.Status.running.rawValue)])
        case "fab.item.retry":
            let id = try need(r, "id"), item = try need(r, "item")
            if caller != nil { _ = try await required() }
            let key = try await target(id)
            guard await fabEngine().retry(key, item) else {
                let shown = HerdFormat.printable(String(item.prefix(64)))
                throw ProtocolError(code: .invalidArgs, message: tr("o item '\(shown)' não está parado", "item '\(shown)' is not stuck"))
            }
            return .object(["item": .string(item), "phase": .string(FabItemState.Phase.waiting.rawValue)])
        default: throw ProtocolError(code: .internal, message: tr("'\(r.command)' ainda não existe", "'\(r.command)' does not exist yet"))
        }
    }

    func fabKey(_ id: String, root: URL) async -> String { await fabState.adopt(cwd: root.path, flow: id) }

    static let fabAskLimit = 3

    func fabAsker(_ t: TerminalRecord, root: URL) async throws -> TerminalRecord {
        let item = await fabItemOf(t)
        guard t.isShepherd, t.bayId == nil, t.summonedBy == nil, t.paddockId != nil, item == nil, try await fabServes(t, root: root) else {
            throw ProtocolError(code: .notShepherd, message: tr("só um Pastor de um cercado deste projeto pede para ligar a fábrica",
                                                                "only a Shepherd in a paddock of this project can ask to turn the factory on"))
        }
        return t
    }

    func fabAskAllowed(_ key: String, _ t: TerminalRecord) throws {
        guard (fabAskDenials[key]?[t.id] ?? 0) < Self.fabAskLimit else {
            throw ProtocolError(code: .tooMany, message: tr("o dono negou \(Self.fabAskLimit) pedidos seguidos deste Pastor para esta fábrica: só o dono pode ligá-la agora",
                                                            "the owner denied \(Self.fabAskLimit) requests in a row from this Shepherd for this factory: only the owner can turn it on now"))
        }
    }

    func fabAskDenied(_ key: String, _ shepherd: UUID) {
        fabAskDenials[key, default: [:]][shepherd, default: 0] += 1
    }

    static func fabAskedLine(_ t: TerminalRecord?) -> String {
        guard let t else { return "" }
        let name = "«" + FabIntake.clean(t.name, max: 40).replacingOccurrences(of: "«", with: "‹").replacingOccurrences(of: "»", with: "›") + "»"
        return FabAllowText.mark + tr("pedido por um agente: o Pastor \(name) pediu; só o seu Permitir liga",
                                      "requested by an agent: Shepherd \(name) asked; only your Allow turns it on") + "\n"
    }

    func fabItemOf(_ t: TerminalRecord) async -> (flow: String, item: String, bay: BayRef?)? {
        guard let bay = t.bayId else { return nil }
        for (key, run) in await fabState.entries() where run.status != .off {
            for i in run.items where (i.bay?.id == bay || i.bayId == bay) && ![.done, .failed].contains(i.phase) {
                return (key, i.id, i.bay)
            }
        }
        return nil
    }

    func fabItemCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        let caller = try await principal(r, peer: peer)
        guard let caller, let mine = await fabItemOf(caller) else {
            throw ProtocolError(code: .unauthorized, message: tr("'\(r.command)' é só do agente de um item da fábrica, para o próprio item",
                                                                 "'\(r.command)' is only for a factory item's agent, on its own item"))
        }
        let engine = fabEngine()
        let shown = FabIntake.clean(mine.item, max: 100)
        switch r.command {
        case "item.note":
            let text = try need(r, "text")
            await engine.note(mine.flow, mine.item, text)
            return .object(["item": .string(shown)])
        case "item.block":
            let reason = try need(r, "reason")
            await engine.block(mine.flow, mine.item, reason)
            return .object(["item": .string(shown), "phase": .string(FabItemState.Phase.blocked.rawValue)])
        case "item.ask":
            let asked = try need(r, "question")
            let question = FabIntake.clean(asked, max: 1000)
            guard let ref = mine.bay, let a = ws.bays.first(where: { $0.id == ref.id }), let p = ws.paddocks.first(where: { $0.id == a.paddockId }) else {
                throw ProtocolError(code: .notFound, message: tr("a baia do item não existe mais", "the item's bay is gone"))
            }
            let name = FabIntake.clean(FabState.id(of: mine.flow), max: 100)
            let head = tr("Fábrica '\(name)', item '\(shown)' pergunta", "Factory '\(name)', item '\(shown)' asks")
            let card = AppCard(kind: .confirm, paddock: p.id, paddockName: p.name, app: Self.fabAskApp, name: name, base: nil,
                               call: head + ": " + question, command: nil, by: caller.id)
            await engine.note(mine.flow, mine.item, "ask: " + question)
            let flow = mine.flow, item = mine.item, cardId = card.id, token = UUID()
            let asking = Task { [weak self] in
                guard let self else { return }
                let yes: Bool = await withTaskCancellationHandler {
                    if Task.isCancelled { return false }
                    return await self.confirmCard(card, wait: Self.fabHumanWait)
                } onCancel: {
                    Task { await self.fabDropHuman(cardId) }
                }
                await engine.asked(flow, token)
                guard !Task.isCancelled else { return }
                await engine.note(flow, item, yes ? "ask answered: allow" : "ask answered: deny")
            }
            await engine.asking(flow, item, token, asking)
            return .object(["item": .string(shown), "card": .string(card.id.uuidString.lowercased())])
        default:
            throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'")
        }
    }

    static let fabAskApp = "fab-ask"

    nonisolated static func fabScrubbed(_ v: JSONValue, _ secrets: Set<String>) -> JSONValue {
        switch v {
        case .string(let s): .string(LotBoards.scrub(s, secrets: secrets))
        case .array(let a): .array(a.map { fabScrubbed($0, secrets) })
        case .object(let o): .object(o.mapValues { fabScrubbed($0, secrets) })
        default: v
        }
    }
}
