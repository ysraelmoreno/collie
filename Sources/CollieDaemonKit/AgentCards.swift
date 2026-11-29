import Foundation
import CollieCore
import CollieProtocol

/// cd2-1: the daemon's cards agents show (`card.show|update|close|list`). Pure and in memory only (ephemeral: a
/// restart is empty); the clock is injected. Limits: 4 per terminal, 16 per paddock (the new one is refused, the oldest
/// is never closed); updates at most 10 per second per card, the extra one kept (only the last) until the window opens.
struct AgentCards: Sendable {
    static let perTerminal = 4
    static let perPaddock = 16
    static let updatesPerWindow = 10
    static let window: TimeInterval = 1

    struct Card: Sendable, Equatable {
        let id: UUID
        let createdBy: UUID
        let creatorName: String
        let paddock: UUID
        let createdAt: Date
        var spec: AgentCardSpec

        var frame: AgentCardFrame {
            AgentCardFrame(id: id, createdBy: createdBy, creatorName: creatorName, paddock: paddock, createdAt: createdAt,
                           spec: String(decoding: spec.wire(), as: UTF8.self))
        }
    }

    enum Failure: Error, Equatable {
        case card(AgentCardError)
        case unauthorized(String)
        case notFound(String)

        /// A spec error is `invalidArgs` whose message starts with its `card.*` code, for the agent to match on.
        var protocolError: ProtocolError {
            switch self {
            case .card(let e): ProtocolError(code: .invalidArgs, message: "\(e.code): \(e.message)")
            case .unauthorized(let m): ProtocolError(code: .unauthorized, message: m)
            case .notFound(let m): ProtocolError(code: .notFound, message: m)
            }
        }
    }

    enum UpdateOutcome: Equatable {
        case applied(Card)
        /// Over the rate: kept (replacing any earlier dropped one), applied by `flush()` once the window opens.
        case dropped
    }

    /// Creation order (the stack's).
    private(set) var all: [Card] = []
    /// When each card's applied updates happened (the last window's).
    private var applied: [UUID: [Date]] = [:]
    /// The last dropped update of each card (no queue).
    private var pending: [UUID: Data] = [:]
    let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date) { self.now = now }

    static func tooMany(_ pt: String, _ en: String) -> AgentCardError {
        AgentCardError(code: "card.too_many_cards", pt: pt, en: en)
    }

    mutating func show(spec: Data, creator: UUID, paddock: UUID, creatorName: String) -> Result<Card, AgentCardError> {
        let parsed: AgentCardSpec
        switch AgentCardSpec.parse(spec) {
        case .failure(let e): return .failure(e)
        case .success(let s): parsed = s
        }
        guard all.filter({ $0.createdBy == creator }).count < Self.perTerminal else {
            return .failure(Self.tooMany("card: este terminal já tem \(Self.perTerminal) cards; feche um (collie ui close <id>)",
                                         "card: this terminal already has \(Self.perTerminal) cards; close one (collie ui close <id>)"))
        }
        guard all.filter({ $0.paddock == paddock }).count < Self.perPaddock else {
            return .failure(Self.tooMany("card: o cercado já tem \(Self.perPaddock) cards abertos",
                                         "card: the paddock already has \(Self.perPaddock) open cards"))
        }
        let card = Card(id: UUID(), createdBy: creator, creatorName: AgentCardText.clean(creatorName, limit: AgentCardFrame.maxCreatorName, lines: 1),
                        paddock: paddock, createdAt: now(), spec: parsed)
        all.append(card)
        return .success(card)
    }

    /// `by`: the calling terminal; nil = admin (the user), who may update any card.
    mutating func update(id: UUID, data: Data, by: UUID?) -> Result<UpdateOutcome, Failure> {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return .failure(Self.unknown(id)) }
        if let by, by != all[i].createdBy { return .failure(.unauthorized(Self.notYours)) }
        _ = flushOne(id)
        let t = now()
        guard roomy(id, at: t) else {
            if case .failure(let e) = all[i].spec.applying(update: data) { return .failure(.card(e)) }   // the agent still learns it is wrong
            pending[id] = data
            return .success(.dropped)
        }
        switch all[i].spec.applying(update: data) {
        case .failure(let e): return .failure(.card(e))   // atomic: nothing changed
        case .success(let s):
            all[i].spec = s
            applied[id, default: []].append(t)
            return .success(.applied(all[i]))
        }
    }

    /// The dropped updates whose window opened, applied now (one that no longer fits the card is discarded).
    mutating func flush() -> [Card] {
        pending.keys.sorted { $0.uuidString < $1.uuidString }.compactMap { flushOne($0) }
    }

    /// `by`: the creator or nil (admin); another terminal is refused.
    mutating func close(id: UUID, by: UUID?) -> Result<Card, Failure> {
        guard let card = all.first(where: { $0.id == id }) else { return .failure(Self.unknown(id)) }
        if let by, by != card.createdBy { return .failure(.unauthorized(Self.notYours)) }
        drop([id])
        return .success(card)
    }

    /// Every card of `terminal` (it was removed), closed; the closed ones.
    mutating func closeAll(terminal: UUID) -> [Card] {
        let gone = all.filter { $0.createdBy == terminal }
        drop(Set(gone.map(\.id)))
        return gone
    }

    /// nil: all (admin); otherwise the cards `terminal` showed.
    func cards(of terminal: UUID?) -> [Card] {
        guard let terminal else { return all }
        return all.filter { $0.createdBy == terminal }
    }

    // MARK: -

    static let notYours = "card: only the terminal that showed this card (or the user) may change or close it"
    static func unknown(_ id: UUID) -> Failure { .notFound("card: no open card \(id.uuidString.lowercased())") }

    private mutating func drop(_ ids: Set<UUID>) {
        all.removeAll { ids.contains($0.id) }
        for id in ids { applied[id] = nil; pending[id] = nil }
    }

    /// Fewer than `updatesPerWindow` applied in the last second (the window slides with the clock).
    private mutating func roomy(_ id: UUID, at t: Date) -> Bool {
        let kept = (applied[id] ?? []).filter { t.timeIntervalSince($0) < Self.window }
        applied[id] = kept
        return kept.count < Self.updatesPerWindow
    }

    private mutating func flushOne(_ id: UUID) -> Card? {
        guard let data = pending[id], let i = all.firstIndex(where: { $0.id == id }) else { pending[id] = nil; return nil }
        let t = now()
        guard roomy(id, at: t) else { return nil }
        pending[id] = nil
        guard case .success(let s) = all[i].spec.applying(update: data) else { return nil }
        all[i].spec = s
        applied[id, default: []].append(t)
        return all[i]
    }
}
