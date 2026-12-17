import Foundation
import CollieCore
import CollieProtocol

extension CommandRouter {
    /// `fab.*`: list/get for the app and Shepherds (a Shepherd's own project, secrets scrubbed); check/save/remove are the app's.
    func fabCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        let caller = try await principal(r, peer: peer)
        if let caller {
            if ["fab.check", "fab.save", "fab.remove", "fab.discover", "fab.start", "fab.stop", "fab.pause", "fab.resume"].contains(r.command) {
                throw ProtocolError(code: .unauthorized, message: tr("'\(r.command)' é só do app", "'\(r.command)' is app-only"))
            }
            guard caller.isShepherd else { throw ProtocolError(code: .notShepherd, message: tr("'\(r.command)' é só para Pastores", "'\(r.command)' is for Shepherds only")) }
        }
        func project() async throws -> URL? {
            if let caller { return try await projectRoot(of: caller) }
            return repoRoot(str(r, "cwd"))
        }
        func required() async throws -> URL {
            guard let root = try await project() else {
                throw ProtocolError(code: .invalidArgs, message: tr("'\(r.command)' pede a pasta do projeto (cwd)", "'\(r.command)' needs the project folder (cwd)"))
            }
            return root
        }
        var secrets = Set<String>()
        if caller != nil { secrets = await auth.secrets() }
        let scrub = secrets
        func out(_ o: [String: JSONValue]) -> JSONValue { caller == nil ? .object(o) : Self.fabScrubbed(.object(o), scrub) }

        switch r.command {
        case "fab.list":
            let found: (flows: [RepoFab], warnings: [String])
            if let root = try await project() { found = await FabFiles.list(root: root, home: sandboxHomeDir) } else { found = ([], []) }
            let sorted = found.flows.sorted { ($0.doc.name.lowercased(), $0.id) < ($1.doc.name.lowercased(), $1.id) }
            let items = JSONValue.array(sorted.map { f in
                out(["id": .string(f.id), "name": .string(HerdFormat.printable(String(f.doc.name.prefix(200)))),
                     "continuous": .bool(f.doc.isContinuous), "steps": .number(Double(f.doc.steps.count)), "lanes": .number(Double(f.doc.lanes.count)),
                     "errors": .number(Double(f.issues.filter { $0.level == .error }.count)),
                     "warnings": .number(Double(f.issues.filter { $0.level == .warning }.count)), "running": .bool(false)])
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
        case "fab.start":
            let id = try need(r, "id")
            let root = try await required()
            guard let f = await FabFiles.list(root: root, home: sandboxHomeDir).flows.first(where: { $0.id == id }) else {
                throw ProtocolError(code: .notFound, message: tr("o projeto não tem o fluxo '\(HerdFormat.printable(String(id.prefix(64))))'", "the project has no flow '\(HerdFormat.printable(String(id.prefix(64))))'"))
            }
            return try await fabStart(f, root: root, shepherd: str(r, "shepherd"))
        case "fab.status":
            let id = try need(r, "id")
            var mine: String?
            if caller != nil { mine = try await required().path }
            guard let run = await fabState.get(id), mine == nil || run.cwd == mine else {
                throw ProtocolError(code: .notFound, message: tr("a fábrica '\(HerdFormat.printable(String(id.prefix(64))))' não está ligada", "factory '\(HerdFormat.printable(String(id.prefix(64))))' is not on"))
            }
            let status = Self.fabStatusJSON(run, pending: fabCards[id] != nil)
            guard case .object(let fields) = status else { return status }
            return out(fields)
        case "fab.stop":
            return try await fabStop(try need(r, "id"))
        case "fab.pause":
            let id = try need(r, "id")
            guard await fabEngine().pause(id) else {
                throw ProtocolError(code: .invalidArgs, message: tr("a fábrica '\(HerdFormat.printable(String(id.prefix(64))))' não está rodando", "factory '\(HerdFormat.printable(String(id.prefix(64))))' is not running"))
            }
            return .object(["state": .string(FabRunState.Status.paused.rawValue)])
        case "fab.resume":
            let id = try need(r, "id")
            guard await fabEngine().resume(flow: id) else {
                throw ProtocolError(code: .invalidArgs, message: tr("a fábrica '\(HerdFormat.printable(String(id.prefix(64))))' não está pausada", "factory '\(HerdFormat.printable(String(id.prefix(64))))' is not paused"))
            }
            return .object(["state": .string(FabRunState.Status.running.rawValue)])
        default: throw ProtocolError(code: .internal, message: tr("'\(r.command)' ainda não existe", "'\(r.command)' does not exist yet"))
        }
    }

    func fabItemOf(_ t: TerminalRecord) async -> (flow: String, item: String, bay: BayRef?)? {
        guard let bay = t.bayId else { return nil }
        for run in await fabState.all() where run.status != .off {
            for i in run.items where (i.bay?.id == bay || i.bayId == bay) && ![.done, .failed].contains(i.phase) {
                return (run.flow, i.id, i.bay)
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
            let head = tr("Fábrica '\(FabIntake.clean(mine.flow, max: 100))', item '\(shown)' pergunta",
                          "Factory '\(FabIntake.clean(mine.flow, max: 100))', item '\(shown)' asks")
            let card = AppCard(kind: .confirm, paddock: p.id, paddockName: p.name, app: Self.fabAskApp, name: FabIntake.clean(mine.flow, max: 100), base: nil,
                               call: head + ": " + question, command: nil, by: caller.id)
            await engine.note(mine.flow, mine.item, "ask: " + question)
            let flow = mine.flow, item = mine.item
            Task { [weak self] in
                guard let self else { return }
                let yes = await self.confirmCard(card, wait: Self.fabHumanWait)
                await engine.note(flow, item, yes ? "ask answered: allow" : "ask answered: deny")
            }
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
