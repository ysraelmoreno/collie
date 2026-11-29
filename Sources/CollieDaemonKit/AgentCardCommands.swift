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
            switch agentCards.update(id: id, data: Data(try need(r, "data").utf8), by: caller?.id) {
            case .failure(let f): throw f.protocolError
            case .success(.dropped): return .object(["id": .string(id.uuidString.lowercased()), "dropped": .bool(true)])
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
        default:
            throw ProtocolError(code: .notFound, message: "\(ErrorTag.unknownCommand): \(r.command)")
        }
    }

    static func cardRow(_ c: AgentCards.Card) -> JSONValue {
        let f = c.frame
        return .object(["id": .string(f.id.uuidString.lowercased()), "createdBy": .string(f.createdBy.uuidString.lowercased()),
                        "creatorName": .string(f.creatorName), "paddock": .string(f.paddock.uuidString.lowercased()),
                        "kind": .string(c.spec.kind.rawValue), "title": .string(c.spec.title), "spec": .string(f.spec),
                        "createdAt": .string(ISO8601DateFormatter().string(from: f.createdAt))])
    }
}
