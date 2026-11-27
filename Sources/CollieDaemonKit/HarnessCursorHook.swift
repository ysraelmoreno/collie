import Foundation
import CollieCore

/// h6 (docs/superpowers/specs/harness/h6.md): Cursor's side of the harness. The same decisions as Claude's (h4: `pretool`,
/// `prompt`, `turnEndCommand`); only the payload in and the reply out change. Measured on cursor-agent 2026.11.22: `preToolUse`
/// honors `{"permission":"deny","user_message":…}` with exit 0 (exit 2 also refuses; not used), `sessionStart` fires, and
/// there is no end-of-turn hook (`stop` never fires): the daemon sees the turn end by idleness (~2 s).
extension HarnessHook {
    /// Follow-ups of a failing `turnEnd` per Cursor session.
    public static let maxCursorFollowUps = 3
    public static let cursorNoTurnEndHook = "Cursor não tem hook de fim de turno: harness.turnEnd em block vale como advisory no Cursor (o resultado chega como a próxima mensagem, no máximo \(maxCursorFollowUps) por sessão)"

    /// Which layer can stop the agent, per agent (spike H0).
    public static let layers: [(layer: String, claude: String, cursor: String)] = [
        ("pre-check (precheck)", "não (contexto no UserPromptSubmit)", "não (contexto no sessionStart)"),
        ("edição (edit, protect, deny)", "sim (PreToolUse deny)", "sim (preToolUse deny)"),
        ("fim do turno (turnEnd)", "sim (Stop block, até \(maxBlocks) seguidos)", "não (sem hook de fim de turno: follow-up depois da ociosidade)"),
        ("commit e push (git hooks)", "não de verdade (--no-verify contorna)", "não de verdade (--no-verify contorna)"),
        ("collie verify", "não (sob demanda)", "não (sob demanda)"),
    ]
    public static var layersText: String {
        (["pode bloquear, por camada (Claude | Cursor):"] + layers.map { "  \($0.layer): Claude \($0.claude) | Cursor \($0.cursor)" })
            .joined(separator: "\n")
    }

    /// Cursor's `preToolUse` as Claude's: `Shell` is `Bash`; a write tool is `Write` on its path. Other tools: nil (allowed).
    /// ponytail: tool names from cursor-agent 2026.11 (Shell, Write, Edit, StrReplace, Delete); a new write tool passes until listed
    static func claudePayload(cursor payload: Data) -> Data? {
        guard let o = try? JSONSerialization.jsonObject(with: payload) as? [String: Any], let tool = o["tool_name"] as? String,
              let input = o["tool_input"] as? [String: Any] else { return nil }
        var out = o
        // hb4: a payload cut by `oversized` goes on without its command or path: `pretool` refuses it
        let cut = o[oversizeKey] as? Bool == true
        if cut, tool.isEmpty { return payload }   // `pretool` refuses it
        switch tool {
        case "Shell", "Bash":
            guard let c = input["command"] as? String else { if cut { out["tool_name"] = "Bash"; out["tool_input"] = [String: Any](); break }; return nil }
            out["tool_name"] = "Bash"; out["tool_input"] = ["command": c]
            // hc7 m3: the Shell's own directory (a persistent `cd` of Cursor) is where relative paths start
            if let d = (input["working_directory"] ?? input["cwd"]) as? String, !d.isEmpty { out["cwd"] = d }
        case "Write", "Edit", "StrReplace", "MultiEdit", "Delete", "EditNotebook", "NotebookEdit":
            guard let p = (input["file_path"] ?? input["path"] ?? input["target_file"] ?? input["notebook_path"]) as? String else {
                if cut { out["tool_name"] = "Write"; out["tool_input"] = [String: Any](); break }; return nil
            }
            out["tool_name"] = "Write"; out["tool_input"] = ["file_path": p]
        default: return nil
        }
        return try? JSONSerialization.data(withJSONObject: out)
    }

    /// `preToolUse`: h4's `pretool` on the translated payload.
    public static func cursorPretool(payload: Data, loaded: Loaded, loopRunning: Bool, root: String, session: inout Session,
                                     checkPassed: (String) -> Bool = { _ in false }, ask: Asker) async -> Reply {
        guard let p = claudePayload(cursor: payload) else { return .none }
        return await pretool(payload: p, loaded: loaded, loopRunning: loopRunning, root: root, session: &session, checkPassed: checkPassed, ask: ask)
    }

    /// Cursor's `preToolUse` stdout: a refusal (or hc7's `ask`) only. Anything else prints nothing (an explicit `allow` would skip Cursor's
    /// own approval; context in `preToolUse` was not measured).
    public static func cursorPretoolJSON(_ r: Reply) -> String? {
        let permission: String, m: String
        switch r {
        case .deny(let t): permission = "deny"; m = t
        case .ask(let t): permission = "ask"; m = t   // hc7 m1
        default: return nil
        }
        let o = ["permission": permission, "user_message": prefix(clean(m, Int.max), bytes: maxOutput - 200)]
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes, .sortedKeys]) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    /// `sessionStart` stdout: the memory's `{"additional_context": …}` with the pre-check after it (Cursor's cap is 10 000).
    public static func mergeCursorStart(_ h: Reply, memory: String?) -> String? {
        guard case .context(let text) = h else { return memory }
        let o = memory.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        var out = o
        let mem = o["additional_context"] as? String
        out["additional_context"] = String(((mem.map { $0 + "\n\n" } ?? "") + text).prefix(10_000))
        guard let d = try? JSONSerialization.data(withJSONObject: out, options: [.withoutEscapingSlashes, .sortedKeys]) else { return memory }
        return String(decoding: d, as: UTF8.self)
    }

    /// The end of a Cursor turn (the daemon saw it idle) with files changed: runs `turnEnd` and, failing, returns the follow-up
    /// to type as the next message. Never blocks (there is no hook to block in): `block` counts as `advisory`, with the warning.
    /// At most `maxCursorFollowUps` per session; a loop in the paddock or no `turnEnd`: nil.
    /// hc4: `protectChanged` (protected files that differ from the harness base) is always in the follow-up: Cursor has
    /// no hook to block in, so every `protectMode` warns there.
    public static func cursorTurnEnd(loaded: Loaded, loopRunning: Bool, files: [String], session: inout Session,
                                     protectChanged: [String] = [], run: Runner) async -> String? {
        let protect = HarnessProtect.message(protectChanged)
        guard !loopRunning, !files.isEmpty || protect != nil, session.followUps < maxCursorFollowUps else { return nil }
        let (config, warning) = resolve(loaded, &session)
        var failed: String?
        var lines = [String]()
        if let warning { lines.append(warning) }
        if let protect { lines.append(protect) }
        if !files.isEmpty, let c = config, let t = c.harness?.turnEnd, let command = turnEndCommand(t, config: c, files: files) {
            let r = await run(command, t.timeout)
            if !r.ok {
                if t.mode == .block { lines.append("aviso: " + cursorNoTurnEndHook) }
                failed = "harness.turnEnd falhou (\(clean(command, 300))):\n" + tail(r.output, maxStopSummary)
            }
        }
        guard protect != nil || failed != nil else { return nil }
        session.followUps += 1
        if let failed { lines.append(failed) }
        lines.append("Corrija o que falhou (aviso \(session.followUps) de \(maxCursorFollowUps) nesta sessão).")
        return lines.joined(separator: "\n")
    }
}
