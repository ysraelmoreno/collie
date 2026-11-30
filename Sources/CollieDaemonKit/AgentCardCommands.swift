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
                await hub.emit(.agentCard(c.frame))
                var o: [String: JSONValue] = ["id": .string(c.id.uuidString.lowercased())]
                if c.spec.kind == .process {
                    o["warnings"] = .array([.string(tr("card process: ainda não ligado ao App (só o título aparece por ora)",
                                                       "process card: not tied to the App yet (only the title shows for now)"))])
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
