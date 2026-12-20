import Foundation
import CollieCore
import CollieProtocol

/// One terminal's agent session, as the engine's hooks see it. In memory only: a restart starts it over.
struct EngineSession: Sendable {
    var id = ""
    /// Absolute paths edited, the latest last.
    var files: [String] = []
    /// What was already asked for: `edit:<path>`, `fail:<command>`.
    var asked: Set<String> = []
}

/// The pure part of the hooks' side: what a tool payload says.
enum EngineHooks {
    static let maxLinked = 5, maxError = 4_000

    static func object(_ payload: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
    }

    static func session(_ o: [String: Any]) -> String { (o["session_id"] ?? o["conversation_id"]) as? String ?? "" }

    /// The file a write tool (Claude's names) writes, as the payload gives it.
    static func editedPath(_ o: [String: Any]) -> String? {
        guard ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(o["tool_name"] as? String ?? ""),
              let input = o["tool_input"] as? [String: Any] else { return nil }
        return (input["file_path"] ?? input["notebook_path"]) as? String
    }

    /// The new text a write tool carries (Claude: `new_string`, `content`, `edits[].new_string`, `new_source`; Cursor's
    /// `Write`: `content`, the whole file), at most `maxContent` characters: what a code `quando` is matched against.
    static func editedContent(_ o: [String: Any]) -> String {
        guard let input = o["tool_input"] as? [String: Any] else { return "" }
        var parts = [input["new_string"], input["content"], input["new_source"]].compactMap { $0 as? String }
        parts += (input["edits"] as? [[String: Any]] ?? []).compactMap { $0["new_string"] as? String }
        return String(parts.joined(separator: "\n").prefix(maxContent))
    }
    static let maxContent = 20_000

    /// A shell command that failed (not one the user interrupted): the command and the end of what it printed.
    static func failure(_ o: [String: Any]) -> (command: String, error: String)? {
        guard o["tool_name"] as? String == "Bash", o["is_interrupt"] as? Bool != true,
              let command = (o["tool_input"] as? [String: Any])?["command"] as? String else { return nil }
        let response = o["tool_response"] as? [String: Any] ?? [:]
        let code = (response["exit_code"] ?? response["exitCode"] ?? response["returnCode"]) as? Int ?? 0
        guard o["hook_event_name"] as? String == "PostToolUseFailure" || code != 0
                || response["is_error"] as? Bool == true || response["success"] as? Bool == false else { return nil }
        let text = [o["error"], response["stderr"], response["stdout"]].compactMap { $0 as? String }.filter { !$0.isEmpty }
            .joined(separator: "\n")
        return text.isEmpty ? nil : (command, String(text.suffix(maxError)))
    }
}

/// `memory.engine` at the agents' hooks (spec memory-engine §7). A loop reviewer gets nothing (both hooks already turn
/// it away; this is the second door). No deadline of its own: recall reads files and SQLite, loads no model and runs no
/// sync, and a cold store gives the hook nothing while its words warm off the hook (`MemoryRecall.coldMax`).
///
/// What each agent's hooks expose to the engine (active recall §10; checked 2026-12-20 against `AgentLaunch`'s hook
/// files and the Cursor spike's §11, `cursor-agent` 2026.11.22). Where an event is missing nothing is triggered and
/// nothing fails: the agent has `start` where it has a prompt hook and always `query` (`memory_search`, `memory.task`).
///
/// | agent  | start (prompt)     | edit (file)                                 | edit content                                   | failure                                           |
/// |--------|--------------------|---------------------------------------------|------------------------------------------------|---------------------------------------------------|
/// | claude | `UserPromptSubmit` | `PreToolUse` Edit/Write/MultiEdit/NotebookEdit | `new_string`, `content`, `edits`, `new_source` | `PostToolUseFailure`, `PostToolUse` exit code (Bash) |
/// | cursor | none (`sessionStart` only) | `postToolUse` Write, after the write (Memória no Cursor: completa) | `tool_input.content` (the whole file) | none (the spike recorded no failed Shell's payload) |
/// | codex  | none (`notify` at a turn's end only) | none                              | none                                           | none                                              |
extension CommandRouter {
    private var engineMode: MemoryEngineMode { CollieSettings.load(config.paths.root).memoryEngineMode }

    /// The terminal's session `id`; another id starts it over.
    private func engineSession(_ tid: UUID, _ id: String) -> EngineSession {
        let s = engineSessions[tid]
        return s?.id == id ? s! : EngineSession(id: id)
    }

    /// `edit` or `failure`, once per session per `key`: the memories (`on`), or only the event (`shadow`).
    private func engineDeliver(_ me: TerminalRecord, _ moment: RecallMoment, session: String, key: String,
                               text: String = "", path: String? = nil, content: String = "") async -> String {
        let mode = engineMode
        guard mode != .off, !reviewerHooksBare(me) else { return "" }
        var s = engineSession(me.id, session)
        let first = s.asked.insert(key).inserted
        engineSessions[me.id] = s   // no await above: two parallel hooks never both take `key`
        guard first else { return "" }
        let paddock = me.paddockId.flatMap { id in ws.paddocks.first { $0.id == id }?.name }, lot = ws.lot(of: me.id)?.id
        if mode == .shadow {
            await memory.shadow(moment, for: me.id, cwd: me.cwd, paddock: paddock, lot: lot, text: text, path: path, content: content)
            return ""
        }
        let found = await memory.engineHits(moment, for: me.id, cwd: me.cwd, paddock: paddock, lot: lot, text: text, path: path, content: content)
        return found.isEmpty ? "" : LotBoards.scrub(found, secrets: await auth.secrets())
    }

    /// An edit: the file's first in the session asks by its path and content; a later one, by its content alone (a code
    /// `quando` it holds), once per distinct content. ponytail: every later edit with content runs one recall.
    private func engineEdit(_ me: TerminalRecord, session: String, path: String, content: String) async -> String {
        if !engineSession(me.id, session).asked.contains("edit:" + path) {
            return await engineDeliver(me, .edit, session: session, key: "edit:" + path, path: path, content: content)
        }
        guard !content.isEmpty else { return "" }
        return await engineDeliver(me, .edit, session: session, key: "code:\(path):\(content.hashValue)", content: content)
    }

    /// Claude's `claude-pretool`: the first edit of a file adds its memories as context; a refusal or an `ask` goes as is.
    func engineOnPretool(_ r: Request, from tid: UUID, _ reply: HarnessHook.Reply) async -> HarnessHook.Reply {
        switch reply {
        case .none, .context: break
        default: return reply
        }
        guard str(r, "event") == HarnessHook.Event.pretool.rawValue, let me = ws.terminals.first(where: { $0.id == tid }),
              AgentLaunch.isClaude(me), let o = str(r, "payload").flatMap({ EngineHooks.object(Data($0.utf8)) }),
              let path = EngineHooks.editedPath(o) else { return reply }
        let found = await engineEdit(me, session: EngineHooks.session(o), path: path, content: EngineHooks.editedContent(o))
        guard !found.isEmpty else { return reply }
        return .context([reply.text, found].compactMap { $0 }.joined(separator: "\n\n"))
    }

    /// A tool that ran (`plugin.hook` `edit`: Claude's PostToolUse, Cursor's postToolUse): the edited file joins the
    /// session's; Claude's failed command and Cursor's first edit of a file bring memories. Cursor's `preToolUse` can only
    /// deny or ask, so its edit memories come here, after the write.
    func engineOnTool(_ me: TerminalRecord, payload: Data) async -> String {
        guard engineMode != .off, !reviewerHooksBare(me), let o = EngineHooks.object(payload) else { return "" }
        let cursor = CommandRouter.agentName(me) == "cursor", session = EngineHooks.session(o)
        let tool = cursor ? HarnessHook.claudePayload(cursor: payload).flatMap(EngineHooks.object) : o
        guard let tool else { return "" }
        if let path = EngineHooks.editedPath(tool) {
            let file = path.hasPrefix("/") ? path : me.cwd + "/" + path
            var s = engineSession(me.id, session)
            s.files.removeAll { $0 == file }
            s.files = Array((s.files + [file]).suffix(EngineHooks.maxLinked))
            engineSessions[me.id] = s
            // the user's "Memória no Cursor" preference: only `full` gets memory after the start
            let asks = cursor && CollieSettings.load(config.paths.root).cursorMemoryMode == .full
            // the content from Cursor's own payload: the translated one keeps only the path
            return asks ? await engineEdit(me, session: session, path: path, content: EngineHooks.editedContent(o)) : ""
        }
        guard !cursor, let f = EngineHooks.failure(tool) else { return "" }
        return await engineDeliver(me, .failure, session: session, key: "fail:" + f.command, text: f.error)
    }

    /// A memory saved by an agent gets `about-file` edges to the files its session edited (at most 5, the latest).
    func engineLink(_ id: UUID, store: RepoMemory, repo: RepoMemory, me: TerminalRecord) async {
        guard engineMode != .off, let files = engineSessions[me.id]?.files, !files.isEmpty, let root = repo.root?.path else { return }
        var bases = [root]
        if let g = try? await GitRunner.run(["rev-parse", "--show-toplevel"], in: URL(fileURLWithPath: me.cwd)), g.status == 0 {
            bases.append(g.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let paths = files.flatMap { MemoryRecall.relative($0, cwd: me.cwd, bases: bases) }
        guard !paths.isEmpty else { return }
        do { try await store.run { m in try m.graph().touch(id.uuidString.lowercased(), paths, repo: root) } }
        catch { NSLog("memory engine: link %@: %@", id.uuidString, "\(error)") }   // never fails the save
    }
}
