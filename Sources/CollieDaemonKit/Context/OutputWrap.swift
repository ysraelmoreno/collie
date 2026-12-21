import Foundation
import CollieCore
import CollieProtocol

/// C2: a read above the `commandOutput` budget comes back as `<summary>\n<footer>` and the whole thing is kept in the
/// `ResultStore`. Below the budget the text is untouched.
extension OutputLayers {
    /// `text` itself when it fits `budget` tokens; else summary + footer, `text` stored for `source` in `paddock`.
    /// A store that fails never loses output: the text goes out as it is.
    static func wrap(_ text: String, source: String, paddock: UUID, budget: Int, store: ResultStore) -> String {
        wrapped(text, source: source, paddock: paddock, budget: budget, store: store)?.text ?? text
    }

    /// R6: reads whose answer depends on who asks (`check` needs a connection, a lot's reach its membership): their
    /// result is the creator's only.
    static func gated(_ command: String, _ args: [String: JSONValue]) -> Bool {
        ["check", "lot.board", "ask", "ask.result"].contains(command) || args["lot"] != nil
    }

    /// The wrapped text and its ref, or nil when `text` fits (or could not be stored).
    static func wrapped(_ text: String, source: String, paddock: UUID, creator: UUID? = nil, budget: Int, store: ResultStore) -> (text: String, ref: ResultRef)? {
        guard ContextBudget.tokens(text) > budget else { return nil }
        let footerBytes = footer(ref: ResultRef(id: "r-00000000")).utf8.count
        guard let r = try? store.put(text: text, source: source, paddock: paddock, creator: creator, tail: tailSources.contains(source),
                                     summaryBytes: max(0, budget * 4 - footerBytes - 1)) else { return nil }
        return (r.summary + "\n" + footer(ref: r.ref), r.ref)
    }
}

extension CommandRouter {
    /// What the client prints for `result`: `output` when there is one, else its compact JSON (`pretty`: one key per
    /// line, R2, so the line-based layers can page it).
    static func clientText(_ result: JSONValue, pretty: Bool = false) -> String {
        if case .object(let o) = result, case .string(let s)? = o["output"] { return s }
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(result)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// A fixed stage of `handle`'s response pipeline (D7): after the command ran, before the answer leaves. Wraps only when
    /// all hold: a closed-list read that succeeded, from a terminal of a paddock (never the app, never the pasture), no
    /// `json: true` (D3). No project switch (D9); only the daemon's brake (`COLLIE_CONTEXT=off`) leaves the response
    /// untouched, and the eligible read is still measured (`budgetOn` in the line).
    func wrapOutput(_ req: Request, _ resp: Response, caller: TerminalRecord?) -> Response {
        guard resp.ok, OutputLayers.wrappableCommands.contains(req.command), !flag(req, "json"), let me = caller, let paddock = me.paddockId,
              let result = resp.result, !isAdminToken(req.token) else { return resp }
        // phase 2 review: a plain ask's reply is never bounded; only an envelope ask's (and its `ask.result`), which says so
        if req.command == "ask" || req.command == "ask.result" {
            guard case .object(let o) = result, o["envelope"] == .bool(true) else { return resp }
        }
        let dbg = Debug.begin("ctx.wrap", ["source": req.command]); defer { Debug.end(dbg) }   // #27
        let on = config.contextEngine
        let text = Self.clientText(result, pretty: on)   // brake on: measured as before the engine
        var hit: (text: String, ref: ResultRef)?
        if on {
            let store = ResultStore(root: config.paths.root)
            store.sweepAll(known: Set(ws.paddocks.map(\.id)))
            hit = OutputLayers.wrapped(text, source: req.command, paddock: paddock, creator: OutputLayers.gated(req.command, req.args) ? me.id : nil,
                                       budget: ContextBudget.limit(.commandOutput), store: store)
        }
        let out = hit?.text ?? text
        ContextMetrics.record(ContextMetrics.entry(channel: "commandOutput", where: "output", source: req.command, agent: Self.agentName(me),
                                                   model: me.model, paddock: ws.paddocks.first { $0.id == paddock }?.name,
                                                   textIn: text, textOut: out, wrapped: hit != nil, budgetOn: on, ref: hit?.ref.id),
                              root: config.paths.root)
        guard let hit else { return resp }
        var o: [String: JSONValue] = [:]
        if case .object(let orig) = result { o = orig }   // keep siblings of `output` (e.g. `check`'s model)
        if case .array = result { o["items"] = result }   // R3: an array keeps its data too
        o["output"] = .string(hit.text); o["truncated"] = .bool(true); o["ref"] = .string(hit.ref.id)
        return Response(v: resp.v, id: resp.id, ok: true, result: .object(o))
    }

    private func isAdminToken(_ t: String?) -> Bool { t.map { constantTimeEqual($0, auth.adminToken) } ?? false }
}
