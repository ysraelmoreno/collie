import Foundation
import CollieCore
import CollieProtocol

/// h4: what `collie hook claude-pretool` / `claude-stop` / `claude-prompt` ask the daemon about the harness (`guard.hook`),
/// minus the process plumbing. Fails open: any error is a line for `onError` and `.none`. The hook only talks to the
/// socket; the daemon runs whatever runs.
public enum HarnessHookClient {
    /// hb6 m1: `failClosed` (a PreToolUse launched with a `block` rule loaded): no answer in `timeout` is a refusal.
    public static func reply(event: HarnessHook.Event, payload: Data, env: [String: String], timeout: Double = 65, failClosed: Bool = false,
                             onError: (String) -> Void = { _ in }) async -> HarnessHook.Reply {
        guard let sock = env["COLLIE_SOCKET"], let tid = env["COLLIE_TERMINAL_ID"], let tok = env["COLLIE_TOKEN"] else {
            onError("COLLIE_SOCKET/COLLIE_TERMINAL_ID/COLLIE_TOKEN missing"); return .none
        }
        guard payload.count <= HarnessHook.maxPayload else { onError("guard.hook: payload over 1 MiB"); return .none }
        do {
            let r = try await UnixSocketClient.send(
                Request(id: UUID().uuidString, terminalId: tid, token: tok, command: "guard.hook",
                        args: ["event": .string(event.rawValue), "payload": .string(String(decoding: payload, as: UTF8.self))]),
                to: URL(fileURLWithPath: sock), timeoutSeconds: timeout)
            guard r.ok, case .object(let o)? = r.result, case .string(let kind)? = o["kind"] else {
                onError(r.error?.message ?? "guard.hook: malformed reply"); return .none
            }
            if case .string(let t)? = o["text"] { return HarnessHook.Reply(kind: kind, text: t) }
            return HarnessHook.Reply(kind: kind, text: nil)
        } catch { onError("guard.hook: \(error)"); return noAnswer(error, failClosed: failClosed, timeout: timeout) }
    }

    /// hb6 m1: a timeout with `failClosed` refuses; anything else (the daemon down, a bad reply) fails open as before.
    public static func noAnswer(_ e: ProtocolError, failClosed: Bool, timeout: Double) -> HarnessHook.Reply {
        guard failClosed, e.code == .timeout else { return .none }
        return .deny("a harness não respondeu em \(Int(timeout)) s e há regra block nesta sessão: recusado (tente de novo)")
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
