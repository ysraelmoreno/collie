import Foundation
import CollieCore
import CollieProtocol

/// cd2-1: `card.show|update|close|list`. A terminal shows, changes and closes its own cards; the user (admin, nil
/// principal) lists and closes any. The spec arrives as text (the CLI read the file); the daemon never takes a path.
extension CommandRouter {
    func cardCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        let caller = try await principal(r, peer: peer)   // nil = admin (the user / app)
        for c in agentCards.flush() { await hub.emit(.agentCard(c.frame)) }   // dropped updates whose window opened
        func cardID() throws(ProtocolError) -> UUID {
            let s = try need(r, "id")
            guard let id = UUID(uuidString: s) else {
                throw ProtocolError(code: .notFound, message: "card: no open card \(AgentCardText.clean(s, limit: 40, lines: 1))")
            }
            return id
        }
        switch r.command {
        case "card.show":
            guard let me = caller else {
                throw ProtocolError(code: .invalidArgs, message: "card show is a terminal's: the card is drawn beside the terminal that shows it")
            }
            guard let pid = me.paddockId else {
                throw ProtocolError(code: .invalidArgs, message: "cards live in a paddock; '\(me.name)' is on the pasture")
            }
            let spec = try need(r, "spec")
            switch agentCards.show(spec: Data(spec.utf8), creator: me.id, paddock: pid, creatorName: me.name) {
            case .failure(let e): throw AgentCards.Failure.card(e).protocolError
            case .success(let c):
                var o: [String: JSONValue] = ["id": .string(c.id.uuidString.lowercased())]
                if c.spec.kind == .process {   // cd4-1: its App resolved in the creator's paddock (a missing one is still ok)
                    if refreshApps() { await publishPlugins() }
                    await emitProcessCard(c.id)
                    if let a = agentCards.cards(of: nil).first(where: { $0.id == c.id })?.process?.approval { o["approval"] = .string(a.rawValue) }
                } else {
                    await hub.emit(.agentCard(c.frame))
                }
                return .object(o)
            }
        case "card.update":
            let id = try cardID()
            let data = Data(try need(r, "data").utf8)
            // cd2-3: a kept update whose window opened goes out first, with its own frame (never applied unseen)
            if agentCards.cards(of: caller?.id).contains(where: { $0.id == id }), let c = agentCards.flush(id) {
                await hub.emit(.agentCard(c.frame))
            }
            switch agentCards.update(id: id, data: data, by: caller?.id) {
            case .failure(let f): throw f.protocolError
            case .success(.dropped):
                scheduleCardFlush(id)
                return .object(["id": .string(id.uuidString.lowercased()), "dropped": .bool(true)])
            case .success(.applied(let c)):
                await hub.emit(.agentCard(c.frame))
                return .object(["id": .string(id.uuidString.lowercased())])
            }
        case "card.close":
            let id = try cardID()
            switch agentCards.close(id: id, by: caller?.id) {
            case .failure(let f): throw f.protocolError
            case .success:
                await hub.emit(.agentCardRemoved(id))
                return .object(["id": .string(id.uuidString.lowercased())])
            }
        case "card.list":
            return .array(agentCards.cards(of: caller?.id).map(Self.cardRow))
        case "card.act":
            guard caller == nil else { throw ProtocolError(code: .unauthorized, message: tr("só o usuário clica num card", "only the user clicks a card")) }
            let id = try cardID()
            let values: JSONValue?
            switch r.args["values"] {
            case nil, .null?: values = nil
            case .string(let s)?:
                guard let v = try? JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) else {
                    throw AgentCards.badValues("values", "JSON inválido", "invalid JSON").protocolError
                }
                values = v
            case let v?: values = v
            }
            switch agentCards.act(id: id, node: str(r, "node"), action: try need(r, "action"), button: str(r, "button"), values: values) {
            case .failure(let f): throw f.protocolError
            case .success(.none): return .object(["ok": .bool(true)])
            case .success(.process(let c, let action)): return try await processAct(c, action)
            case .success(.notice(let e, let closed)):
                if closed { await hub.emit(.agentCardRemoved(e.card)) }
                cardNotice(e)
                return .object(["ok": .bool(true), "seq": .number(Double(e.seq))])
            }
        case "card.event":
            guard let n = try num(r, "seq", max: 1e15), let seq = Int(exactly: n), let e = agentCards.event(seq, by: caller?.id) else {
                throw ProtocolError(code: .notFound, message: "card: no card event #\(AgentCardText.clean(r.args["seq"].map { "\($0)" } ?? "", limit: 20, lines: 1))")
            }
            return e.body
        default:
            throw ProtocolError(code: .notFound, message: "\(ErrorTag.unknownCommand): \(r.command)")
        }
    }

    /// cd2-3: card `id` kept a dropped update: applied once its window opens, by the registry's (injected) `wait`, with
    /// no other `card.*` needed. At most one per card; a card closed meanwhile (or its terminal removed) is a no-op.
    func scheduleCardFlush(_ id: UUID) {
        guard let delay = agentCards.claimFlush(id) else { return }
        let wait = agentCards.wait
        cardFlushes[id] = Task { [weak self] in
            await wait(delay)
            await self?.cardFlushWoke(id)
        }
    }

    func cardFlushWoke(_ id: UUID) async {
        cardFlushes[id] = nil
        agentCards.unclaim(id)
        if let c = agentCards.flush(id) { await hub.emit(.agentCard(c.frame)) }
        scheduleCardFlush(id)   // still kept (the window filled again): once more
    }

    /// cd2-3 (tests): the registry with its clock and schedule (`AgentCards(now:wait:)`), before any card is shown.
    func useAgentCards(_ cards: AgentCards) { agentCards = cards }

    /// cd2-4 (tests): returns once every scheduled flush woke and ran (its frame, if any, already emitted), so a test
    /// can check that no late frame came without a real-time deadline. Hangs while a flush's `wait` is still parked.
    func cardFlushesSettled() async {
        while let t = cardFlushes.values.first { await t.value }
    }

    /// cd2-2: the `ui.action` notice, only to the card's creator (an agent; a shell would run the line), by the app
    /// events' batch (at most one notice per the router's `noticeGap`).
    func cardNotice(_ e: AgentCards.Event) {
        guard let t = ws.terminals.first(where: { $0.id == e.creator }), CommandRouter.isAgent(t) else { return }
        appNotices[t.id, default: []].append(AgentCards.noticeLine(e))
        if appNotices[t.id]?.count == 1 { Task { await flushAppNotices(t.id) } }
    }

    static func cardRow(_ c: AgentCards.Card) -> JSONValue {
        let f = c.frame
        return .object(["id": .string(f.id.uuidString.lowercased()), "createdBy": .string(f.createdBy.uuidString.lowercased()),
                        "creatorName": .string(f.creatorName), "paddock": .string(f.paddock.uuidString.lowercased()),
                        "kind": .string(c.spec.kind.rawValue), "title": .string(c.spec.title), "spec": .string(f.spec),
                        "createdAt": .string(ISO8601DateFormatter().string(from: f.createdAt))])
    }
}

// MARK: - cd4-1: the process card on an approved App

extension CommandRouter {
    /// Card `c`'s App, resolved in the creator's paddock as `app.attach` does (`PaddockApps.discover` + the pin): not
    /// there (or not loading) → `missing`; not approved or its pin moved → `pending` (the approval card raised for the
    /// creator, once per App and SHA); approved without `service.start` → `noService`; else the service's phase and log.
    func processStatus(_ c: AgentCards.Card) async -> AgentCardProcessStatus {
        guard let proc = c.spec.process, let paddock = ws.paddocks.first(where: { $0.id == c.paddock }),
              let found = PaddockApps.discover(paddock).first(where: { $0.id == proc.app }),
              case .success(let (m, sha)) = found.app else { return AgentCardProcessStatus(approval: .missing) }
        guard paddock.apps?[proc.app] == sha else {
            await raiseApproval(m, sha: sha, in: paddock, by: c.createdBy)
            return AgentCardProcessStatus(approval: .pending)
        }
        let port = proc.show.contains(.port) ? m.serviceOrigin.flatMap { URLComponents(string: $0)?.port } : nil
        guard m.service?.start != nil else { return AgentCardProcessStatus(approval: .noService, port: port) }
        var phase = AgentCardProcessStatus.Phase.stopped, reason: String?
        if let s = appServices[serviceKey(c.paddock, proc.app)], s.pin == sha {
            let p = await s.phase
            phase = AgentCardProcessStatus.Phase(rawValue: p.name) ?? .stopped
            if case .failed(let why) = p { reason = why }
        }
        let n = proc.show.contains(.log) ? min(proc.logLines, AgentCardProcessStatus.maxLog) : 0
        var log: [String] = []
        if n > 0 {
            let text = AppLog(file: AppLog.file(root: config.paths.root, paddock: c.paddock, app: proc.app)).tail(n)
            if !text.isEmpty { log = text.split(separator: "\n", omittingEmptySubsequences: false).suffix(n).map(String.init) }
        }
        return AgentCardProcessStatus(approval: .approved, phase: phase, reason: reason, port: port, log: log, restartable: true)
    }

    /// Process card `id`'s frame, its App resolved now: at most 2 per second per card, the excess coalesced into one
    /// frame when the window opens (by the registry's injected `wait`, no polling).
    func emitProcessCard(_ id: UUID) async {
        guard agentCards.cards(of: nil).contains(where: { $0.id == id && $0.spec.kind == .process }) else { return }
        switch agentCards.processSlot(id) {
        case .coalesced: return
        case .later(let delay):
            let wait = agentCards.wait
            Task { [weak self] in
                await wait(delay)
                await self?.processFrameWoke(id)
            }
        case .now: await sendProcessCard(id)
        }
    }

    func processFrameWoke(_ id: UUID) async {
        guard agentCards.processWoke(id) else { return }
        await sendProcessCard(id)
    }

    private func sendProcessCard(_ id: UUID) async {
        guard let c = agentCards.cards(of: nil).first(where: { $0.id == id }) else { return }
        let ticket = agentCards.processTicket(id)   // cd4-3: before the awaits: an older read never overwrites a newer one
        let status = await processStatus(c)
        if let now = agentCards.setProcess(id, status, ticket: ticket) { await hub.emit(.agentCard(now.frame)) }   // still open, newest
    }

    /// The process cards of `app` in `paddock` (only those last seen as `only`, when given), sent again: a service phase
    /// change, an approval. Cards of another paddock never reach this App.
    func processCards(paddock: UUID, app: String, only: AgentCardProcessStatus.Approval? = nil) async {
        let ids = agentCards.cards(of: nil).filter { c in
            c.paddock == paddock && c.spec.process?.app == app && (only == nil || c.process?.approval == only)
        }.map(\.id)
        for id in ids { await emitProcessCard(id) }
    }

    /// The App's own URL for `open-url`: its `serviceOrigin`, only through `AgentCardAction.loopbackURL`.
    static func processURL(_ origin: String?) -> URL? { origin.flatMap(AgentCardAction.loopbackURL) }

    /// The user's click on a process card. Approval and pin checked again first (a manifest edited since the show is
    /// `pending` again, nothing run); the frame goes out again after it.
    func processAct(_ c: AgentCards.Card, _ action: String) async throws -> JSONValue {
        if refreshApps() { await publishPlugins() }
        let status = await processStatus(c)
        let app = c.spec.process?.app ?? ""
        let shown = AgentCardText.clean(app, limit: 70, lines: 1)
        switch status.approval {
        case .missing, .pending:
            await emitProcessCard(c.id)
            let why = status.approval == .missing ? tr("não existe neste cercado", "does not exist in this paddock")
                                                  : tr("aguarda a aprovação do usuário", "waits for the user's approval")
            throw AgentCards.clickError("card.app_not_approved", "card: o App \"\(shown)\" \(why); nada foi feito",
                                        "card: the App \"\(shown)\" \(why); nothing was done").protocolError
        case .approved, .noService: break
        }
        if action == "open-url" {
            await emitProcessCard(c.id)
            guard let url = Self.processURL(appManifests[c.paddock]?[app]?.serviceOrigin) else {
                throw AgentCards.clickError("card.url_not_loopback", "card: o App \"\(shown)\" não tem um endereço loopback",
                                            "card: the App \"\(shown)\" has no loopback address").protocolError
            }
            return .object(["ok": .bool(true), "url": .string(url.absoluteString)])
        }
        let notAllowed = AgentCards.clickError("card.action_not_allowed",
                                               "card: o App \"\(shown)\" não declara service.start; \(action) não vale",
                                               "card: the App \"\(shown)\" declares no service.start; \(action) is not allowed")
        guard status.approval == .approved, let s = await appService(paddock: c.paddock, app: app) else {
            await emitProcessCard(c.id)
            throw notAllowed.protocolError
        }
        switch action {
        case "process.start": await s.start()
        case "process.stop": await s.stop()
        case "process.restart":
            guard status.restartable else { throw notAllowed.protocolError }
            await s.stop()
            await s.start()
        default: throw notAllowed.protocolError
        }
        await emitProcessCard(c.id)
        return .object(["ok": .bool(true), "phase": .string(await s.phase.name)])
    }
}
