import Foundation
import CollieCore
import CollieProtocol

/// h4: what `collie hook claude-pretool` / `claude-stop` / `claude-prompt` ask the daemon about the harness (`guard.hook`),
/// minus the process plumbing. Fails open (but a fail-closed PreToolUse, hb6/hc7): any error is a line for `onError` and `.none`. The hook only talks to the
/// socket; the daemon runs whatever runs.
public enum HarnessHookClient {
    /// The socket exchange (`UnixSocketClient.send`); a test passes its own.
    public typealias Sender = @Sendable (Request, URL, Double) async throws(ProtocolError) -> Response

    /// hb6 m1: `failClosed` (a PreToolUse launched with a harness loaded): no answer in `timeout` is a refusal.
    /// hc7 m1: so is any other failure to get an answer (daemon down, refused, EOF, an error reply): `ask` when a rule
    /// can ask (the agent's own prompt), else `deny`. hc7 m4: a request over the socket's frame (`maxRequestBytes`, the
    /// payload escaped) goes as hb4's oversized payload, which `pretool` refuses with the limit's message.
    public static func reply(event: HarnessHook.Event, payload: Data, env: [String: String], timeout: Double = 65, failClosed: Bool = false,
                             onError: (String) -> Void = { _ in },
                             send: Sender = { r, u, t throws(ProtocolError) in try await UnixSocketClient.send(r, to: u, timeoutSeconds: t) }) async -> HarnessHook.Reply {
        let pretool = event == .pretool || event == .cursorPretool
        let ask = HarnessHook.PretoolPolicy.asks(timeout: timeout)
        guard let sock = env["COLLIE_SOCKET"], let tid = env["COLLIE_TERMINAL_ID"], let tok = env["COLLIE_TOKEN"] else {
            onError("COLLIE_SOCKET/COLLIE_TERMINAL_ID/COLLIE_TOKEN missing"); return .none
        }
        guard payload.count <= HarnessHook.maxPayload else { onError("guard.hook: payload over 1 MiB"); return .none }
        func request(_ p: Data) -> Request {
            Request(id: UUID().uuidString, terminalId: tid, token: tok, command: "guard.hook",
                    args: ["event": .string(event.rawValue), "payload": .string(String(decoding: p, as: UTF8.self))])
        }
        var req = request(payload)
        if pretool, (try? JSONEncoder().encode(req).count).map({ $0 > maxRequestBytes }) ?? true {
            onError("guard.hook: request over the socket's frame, sent cut to its tool and path")
            req = request(HarnessHook.oversized(head: payload))
        }
        do {
            let r = try await send(req, URL(fileURLWithPath: sock), timeout)
            guard r.ok, case .object(let o)? = r.result, case .string(let kind)? = o["kind"] else {
                let m = r.error?.message ?? "guard.hook: malformed reply"
                onError(m); return noAnswer(ProtocolError(code: r.error?.code ?? .internal, message: m), failClosed: failClosed && pretool, timeout: timeout, ask: ask)
            }
            if case .string(let t)? = o["text"] { return HarnessHook.Reply(kind: kind, text: t) }
            return HarnessHook.Reply(kind: kind, text: nil)
        } catch { onError("guard.hook: \(error)"); return noAnswer(error, failClosed: failClosed && pretool, timeout: timeout, ask: ask) }
    }

    /// hb6 m1: a timeout with `failClosed` refuses (the card, if any, already waited). hc7 m1: any other failure with
    /// `failClosed` too, as `ask` when a rule can ask. Without `failClosed` (no harness at launch): fails open.
    public static let noAnswerText = "a harness não respondeu"
    public static func noAnswer(_ e: ProtocolError, failClosed: Bool, timeout: Double, ask: Bool = false) -> HarnessHook.Reply {
        guard failClosed else { return .none }
        if e.code == .timeout { return .deny("\(noAnswerText) em \(Int(timeout)) s e há regra block nesta sessão: recusado (tente de novo)") }
        let m = "\(noAnswerText) (\(HarnessHook.clean(e.message, 200))) e há regra block nesta sessão"
        return ask ? .ask(m + ": confirme você mesmo") : .deny(m + ": recusado (tente de novo)")
    }

    /// Claude's Stop stdout: the harness's block first, then the plug-ins'/memory's (`other`, their JSON) in the same reason;
    /// a harness notice only when nothing else speaks. One JSON, ≤ 4 KB.
    public static func mergeStop(_ h: HarnessHook.Reply, other: String?) -> String? {
        let o = other.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        switch h {
        case .block(let reason):
            let more = (o?["decision"] as? String == "block") ? (o?["reason"] as? String) : nil
            let joined = more.map { reason + "\n\n" + $0 } ?? reason
            return HarnessHook.Reply.block(String(joined.prefix(3000))).json(.stop)
        case .notice(let text):
            guard let o else { return h.json(.stop) }
            if let m = o["systemMessage"] as? String, o["decision"] == nil { return HarnessHook.Reply.notice(text + "\n" + m).json(.stop) }
            return other
        default: return other
        }
    }

    /// UserPromptSubmit stdout: the memory's injection (`memory`, its JSON) with the pre-check's context after it.
    public static func mergePrompt(_ h: HarnessHook.Reply, memory: String?) -> String? {
        guard case .context(let text) = h else { return memory }
        guard let memory, let o = try? JSONSerialization.jsonObject(with: Data(memory.utf8)) as? [String: Any],
              let hs = o["hookSpecificOutput"] as? [String: Any], let mem = hs["additionalContext"] as? String else { return h.json(.prompt) ?? memory }
        var out = o, spec = hs
        spec["additionalContext"] = mem + "\n\n" + text
        out["hookSpecificOutput"] = spec
        guard let d = try? JSONSerialization.data(withJSONObject: out, options: [.withoutEscapingSlashes, .sortedKeys]) else { return memory }
        return String(decoding: d, as: UTF8.self)
    }
}
