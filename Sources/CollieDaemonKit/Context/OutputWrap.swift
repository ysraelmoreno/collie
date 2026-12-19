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

    /// The wrapped text and its ref, or nil when `text` fits (or could not be stored).
    static func wrapped(_ text: String, source: String, paddock: UUID, budget: Int, store: ResultStore) -> (text: String, ref: ResultRef)? {
        guard ContextBudget.tokens(text) > budget else { return nil }
        let footerBytes = footer(ref: ResultRef(id: "r-00000000")).utf8.count
        guard let r = try? store.put(text: text, source: source, paddock: paddock, summaryBytes: max(0, budget * 4 - footerBytes - 1)) else { return nil }
        return (r.summary + "\n" + footer(ref: r.ref), r.ref)
    }
}

extension CommandRouter {
    /// What the client prints for `result`: `output` when there is one, else its compact JSON.
    static func clientText(_ result: JSONValue) -> String {
        if case .object(let o) = result, case .string(let s)? = o["output"] { return s }
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(result)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// Applied to every response by `handle`. Wraps only when all hold: a closed-list read that succeeded, from a terminal
    /// of a paddock (never the app, never the pasture), no `json: true` (D3), `context.budget` on. A paddock terminal's
    /// eligible read is measured whichever way the switch is (`budgetOn` in the line); with the switch off the response is
    /// returned untouched.
    func wrapOutput(_ req: Request, _ resp: Response, caller: TerminalRecord?) -> Response {
        guard resp.ok, OutputLayers.wrappableCommands.contains(req.command), !flag(req, "json"), let me = caller, let paddock = me.paddockId,
              let result = resp.result, !isAdminToken(req.token) else { return resp }
        let text = Self.clientText(result)
        let on = contextBudgetOn(me)
        let hit = on ? OutputLayers.wrapped(text, source: req.command, paddock: paddock, budget: ContextBudget.limit(.commandOutput),
                                            store: ResultStore(root: config.paths.root)) : nil
        let out = hit?.text ?? text
        ContextMetrics.record(ContextMetrics.entry(channel: "commandOutput", where: "output", source: req.command, agent: Self.agentName(me),
                                                   model: me.model, paddock: ws.paddocks.first { $0.id == paddock }?.name,
                                                   textIn: text, textOut: out, wrapped: hit != nil, budgetOn: on, ref: hit?.ref.id),
                              root: config.paths.root)
        guard let hit else { return resp }
        var o: [String: JSONValue] = [:]
        if case .object(let orig) = result { o = orig }   // keep siblings of `output` (e.g. `check`'s model)
        o["output"] = .string(hit.text); o["truncated"] = .bool(true); o["ref"] = .string(hit.ref.id)
        return Response(v: resp.v, id: resp.id, ok: true, result: .object(o))
    }

    private func isAdminToken(_ t: String?) -> Bool { t.map { constantTimeEqual($0, auth.adminToken) } ?? false }
}
