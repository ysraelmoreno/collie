import Foundation
import CollieCore
import CollieProtocol

/// Token cost visualizer: `tokens.report` (schema 1, `SessionReport`), `tokens.list`, `token.usage` (the MCP tool
/// `token_usage`: the report's short text, through the output budget) for the app and any terminal; `tokens.clear`
/// and `tokens.pause` for the app/user alone. A session is named by a terminal name (its latest session in the ledger),
/// a raw Claude session id, or the ledger's short id; none: the caller terminal's latest, or the latest overall for the app.
extension CommandRouter {
    func tokensCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        let ledger = tokenCapture.ledger
        switch r.command {
        case "tokens.clear":
            try await adminOnly(r, peer: peer)
            await ledger.clear()
            return .object(["cleared": .bool(true)])
        case "tokens.pause":
            try await adminOnly(r, peer: peer)
            let on: Bool
            switch r.args["on"] {
            case .bool(let b)?: on = b
            case .string("on")?, .string("true")?: on = true
            case .string("off")?, .string("false")?: on = false
            default: throw ProtocolError(code: .invalidArgs, message: "'on' must be on or off")
            }
            await ledger.setPaused(on)
            return .object(["paused": .bool(on)])
        default: break
        }
        let caller = try await principal(r, peer: peer)   // nil = the app/user
        let now = Date()
        var since: Date?
        if let s = str(r, "since") {
            guard let d = MemoryObservability.since(s, now: now) else {
                throw ProtocolError(code: .invalidArgs, message: "since must be like 7d, 24h, 2w or an ISO 8601 date")
            }
            since = d
        }
        let entries = await ledger.entries(since: since)
        if r.command == "tokens.list" {
            return try isoJSON(Array(TokenReportMath.list(ledger: entries).prefix(Int(try num(r, "limit", max: 1_000) ?? 20))))
        }
        let none = ProtocolError(code: .notFound, message: tr("Nenhuma sessão com uso de tokens registrado ainda", "No session with recorded token usage yet"))
        guard let session = try tokenSession(str(r, "session"), caller: caller?.id, entries: entries) else {
            if r.command == "token.usage" { return .object(["output": .string(tr("Sem dados de uso do agente nesta sessão ainda.", "No usage data from the agent for this session yet."))]) }
            throw none
        }
        let first = entries.lazy.filter { e in e.session == session }.map(\.at).min() ?? now.timeIntervalSince1970
        let from = Date(timeIntervalSince1970: first - TokenReportMath.leadIn)
        guard let report = TokenReportMath.make(session: session, ledger: entries, context: ContextMetrics.entries(root: config.paths.root, since: from),
                                                events: memory.events.read(since: from), now: now) else { throw none }
        if r.command == "token.usage" { return .object(["output": .string(TokenReportText.text(report))]) }
        return try isoJSON(report)
    }

    /// The ledger key `arg` names, or the default session (nil when the ledger has none for it).
    private func tokenSession(_ arg: String?, caller: UUID?, entries: [LedgerEntry]) throws(ProtocolError) -> String? {
        func latest(_ keep: (LedgerEntry) -> Bool) -> String? { entries.filter(keep).max { a, b in a.at < b.at }?.session }
        guard let arg, !arg.isEmpty else {
            guard let caller else { return latest { _ in true } }
            let key = TokenLedger.terminalKey(caller)
            return latest { e in e.terminal == key }
        }
        if let t = try lookup(arg) {
            let key = TokenLedger.terminalKey(t.id)
            if let s = latest({ e in e.terminal == key }) { return s }
        }
        let raw = TokenLedger.sessionKey(raw: arg)
        if entries.contains(where: { e in e.session == raw }) { return raw }
        if entries.contains(where: { e in e.session == arg }) { return arg }
        throw ProtocolError(code: .notFound, message: tr("Sessão '\(arg)' não está no registro de tokens", "Session '\(arg)' is not in the token ledger"))
    }
}

/// The text form of `collie tokens` and of the `token_usage` tool: summary first, at most ~10 lines, measured and
/// estimated labelled, counts only (never money).
public enum TokenReportText {
    public static func text(_ v: JSONValue) -> String? {
        guard let data = try? JSONEncoder().encode(v), let r = try? JSONDecoder().decode(SessionReport.self, from: data) else { return nil }
        return text(r) + "\n"
    }

    /// `tokens.list`: one line per session.
    public static func list(_ v: JSONValue) -> String? {
        guard let data = try? JSONEncoder().encode(v), let rows = try? JSONDecoder().decode([SessionSummary].self, from: data) else { return nil }
        if rows.isEmpty { return tr("Nenhuma sessão no registro de tokens.", "No session in the token ledger.") + "\n" }
        let iso = ISO8601DateFormatter()
        return rows.map { s in
            [s.session, s.agent, s.model ?? "-", "\(s.turns) " + tr("turnos", "turns"), tr("índice", "index") + " " + n(s.relativeIndex),
             iso.string(from: Date(timeIntervalSince1970: s.last))].joined(separator: "  ") + "\n"
        }.joined()
    }

    static func text(_ r: SessionReport) -> String {
        var out = [[tr("Sessão", "Session") + " " + r.session, r.agent, r.model, "\(r.turns) " + tr("turnos", "turns")].compactMap { $0 }.joined(separator: " · ")]
        if r.usage == "real" {
            let c = r.comparison
            let vs = c.state == "ok" ? c.ratio.map { String(format: "%.1f× ", $0) + tr("a sua mediana", "your median") + " (\(c.baseSessions) " + tr("sessões", "sessions") + ")" }
                : nil
            out.append(tr("Índice relativo", "Relative index") + " " + n(r.relativeIndex) + " (" + tr("aproximação", "approximation") + ") · "
                       + (vs ?? tr("sem base ainda", "no baseline yet") + " (\(c.baseSessions)/\(TokenReportMath.minBase))"))
            var w = tr("Janela", "Window") + " " + n(Double(r.window))
            if let l = r.windowLimit, let f = r.windowFraction { w += " " + tr("de", "of") + " " + n(Double(l)) + " (\(Int((f * 100).rounded()))%)" }
            out.append(w)
            let t = r.totals
            out.append(tr("Uso do agente (medido)", "Agent usage (measured)") + ": " + tr("entrada", "input") + " " + n(Double(t.input)) + " · "
                       + tr("saída", "output") + " " + n(Double(t.output)) + " · " + tr("cache lido", "cache read") + " " + n(Double(t.cacheRead))
                       + " · " + tr("cache gravado", "cache write") + " " + n(Double(t.cacheWrite)))
        } else {
            out.append(tr("sem dados de uso do agente: só os números do Collie abaixo", "no usage data from the agent: only Collie's own numbers below"))
        }
        if let b = r.balance {
            if b.engineOff { out.append(tr("Collie sem camada de contexto", "Collie without its context layer")) }
            else {
                out.append("Collie (" + tr("medido", "measured") + "): " + tr("cortou", "cut") + " " + n(Double(b.cut)) + ", " + tr("acrescentou", "added")
                           + " " + n(Double(b.added)) + ", " + tr("saldo", "net") + " " + signed(b.measuredNet))
                out.append("Collie (" + tr("estimado", "estimated") + "): " + tr("evitou", "avoided") + " ~" + n(Double(b.avoided)) + " " + tr("em", "in")
                           + " \(b.rotations) " + tr("rotações", "rotations") + " · " + tr("saldo com estimativa", "net with estimate") + " " + signed(b.withEstimate))
            }
        } else {
            out.append(tr("Collie: nenhuma linha de contexto nesta sessão", "Collie: no context line in this session"))
        }
        if r.usage == "real" {
            if !r.heaviest.isEmpty {
                out.append(tr("Chamadas mais pesadas", "Heaviest calls") + ": "
                           + r.heaviest.map { h in "#\(h.call + 1) (" + tr("turno", "turn") + " \(h.turn), " + n(h.index) + ")" }.joined(separator: ", "))
            }
            if !r.cacheMisses.isEmpty { out.append(tr("Cache perdido após pausa", "Cache missed after a pause") + ": " + calls(r.cacheMisses)) }
            if !r.bigToolOutputs.isEmpty { out.append(tr("Saídas de ferramenta grandes", "Big tool outputs") + ": " + calls(r.bigToolOutputs)) }
        }
        return out.joined(separator: "\n")
    }

    private static func calls(_ xs: [Int]) -> String { xs.prefix(8).map { "#\($0 + 1)" }.joined(separator: ", ") + (xs.count > 8 ? " …" : "") }
    private static func signed(_ x: Int) -> String { (x > 0 ? "+" : "") + n(Double(x)) }
    /// 1234 → 1.2k, 1234567 → 1.2M.
    static func n(_ x: Double) -> String {
        let a = abs(x)
        return a >= 1e6 ? String(format: "%.1fM", x / 1e6) : a >= 1e3 ? String(format: "%.1fk", x / 1e3) : String(Int(x.rounded()))
    }
}
