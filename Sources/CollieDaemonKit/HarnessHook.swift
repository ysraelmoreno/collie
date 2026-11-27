import Foundation
import CollieCore
import CollieProtocol

/// h4 (docs/superpowers/specs/harness/h4.md): what Claude's hooks get from the committed harness. Pure: the config, the
/// runner and the asker come in, so the tests need no process. The hook itself only talks to the daemon (`harness.hook`);
/// the daemon decides here. Every failure to read the rule is `allow` with a notice: the hook never stops the agent
/// without a readable rule, except a config already loaded in the session (it keeps guarding).
public enum HarnessHook {
    public static let maxOutput = 4096, maxStopSummary = 2048, maxPrecheck = 1024
    /// Our cap on Stop loops (spike H0: Claude has none, 19 measured): the 4th consecutive Stop is let through.
    public static let maxBlocks = 3
    /// `ask` waits this long for the user; no answer is a refusal.
    public static let askSeconds = 60
    /// The pre-check runs inside the UserPromptSubmit call: it has to be short.
    public static let precheckTimeout = HarnessConfig.defaultEditTimeout
    /// hb4: what `claude-pretool`/`cursor-pretool` read and `guard.hook` takes; above it the payload is cut (`oversized`).
    public static let maxPayload = 1 << 20
    public static let tooLarge = "payload grande demais para a harness"
    static let oversizeKey = "collie_oversize"

    public enum Event: String, Sendable {
        case pretool, stop, prompt
        /// h6: Cursor's `preToolUse` and `sessionStart` (the pre-check).
        case cursorPretool = "cursor-pretool", cursorStart = "cursor-start"
        public var isCursor: Bool { self == .cursorPretool || self == .cursorStart }
    }

    /// What the daemon read at HEAD: the file (nil without one), or why it could not.
    public enum Loaded: Sendable, Equatable {
        case file(ProjectWorkConfig?)
        case unreadable(String)
        /// hb1: HEAD's read was looser than the paddock's base (`HarnessPin`): the base applies, with the warning.
        case pinned(ProjectWorkConfig, warning: String)

        public var config: ProjectWorkConfig? {
            switch self { case .file(let c): c; case .pinned(let c, _): c; case .unreadable: nil }
        }
    }

    /// One Claude session's state (per terminal and `session_id`), in the daemon's memory.
    public struct Session: Sendable, Equatable {
        /// Consecutive Stop blocks; zero when a turn ends without one.
        public var blocks = 0
        /// The files of a blocked turn: the continuation's Stop checks them again.
        public var files: [String] = []
        /// The state the pre-check was last injected for (nil: not yet in this session).
        public var precheckState: String?
        /// The last harness read (with its file): a later unreadable one keeps it.
        public var config: ProjectWorkConfig?
        /// h6: follow-ups typed after a Cursor turn's failing `turnEnd`.
        public var followUps = 0
        public init() {}

        /// hb6 m6: what one call changed (`after` against the `before` it read) written over what is stored `now`, field
        /// by field: two calls of the same session in parallel (a PreToolUse during another) never lose each other's change.
        /// Synchronous: the router reads, merges and writes with no `await` in between.
        public static func merge(_ now: Session?, before: Session, after: Session) -> Session {
            var s = now ?? before
            if after.blocks != before.blocks || after.files != before.files { s.blocks = after.blocks; s.files = after.files }
            if after.precheckState != before.precheckState { s.precheckState = after.precheckState }
            if after.config != before.config { s.config = after.config }
            if after.followUps != before.followUps { s.followUps = after.followUps }
            return s
        }
    }

    /// hb6 m1: how the PreToolUse hook is launched, from the harness read at launch. 65 s when a `deny` rule can `ask`
    /// (the card waits `askSeconds`), else 5 s. `failClosed` when a `block` rule is loaded: any harness, since the built-in
    /// rules are `block`; then a daemon that does not answer in time is a refusal, never a silent allow.
    public struct PretoolPolicy: Sendable, Equatable {
        public var ask: Bool, failClosed: Bool
        public init(ask: Bool = false, failClosed: Bool = false) { self.ask = ask; self.failClosed = failClosed }
        public init(_ h: HarnessConfig?) { self.init(ask: h?.deny.contains { $0.mode == .ask } ?? false, failClosed: h != nil) }
        /// The agent's timeout for the hook, in seconds.
        public var timeout: Int { ask ? askSeconds + 5 : 5 }
        /// The hook's own wait for the daemon: under the agent's timeout, so the hook answers before it is killed.
        public var clientTimeout: Int { timeout - 2 }
        /// After `hook <sub>`; none for the default (no harness at launch).
        public var args: String { self == PretoolPolicy() ? "" : " --timeout \(clientTimeout)" + (failClosed ? " --fail-closed" : "") }
        /// What `hook claude-pretool`/`cursor-pretool` reads back from its argv.
        public static func parse(_ argv: [String]) -> (timeout: Double, failClosed: Bool) {
            let t = argv.firstIndex(of: "--timeout").flatMap { $0 + 1 < argv.count ? Double(argv[$0 + 1]) : nil }
            return (t ?? Double(PretoolPolicy().clientTimeout), argv.contains("--fail-closed"))
        }
        /// hc7 m1: the hook's wait says whether a rule can `ask` (only then is it longer than the default's).
        public static func asks(timeout: Double) -> Bool { timeout > Double(PretoolPolicy().clientTimeout) }
    }

    /// hb6 m7: a new Cursor session in the terminal: its `turnEnd` follow-ups count from zero again.
    static func cursorTurnEndKey(_ tid: UUID) -> String { "\(tid.uuidString)/cursor-turnEnd" }
    static func cursorSessionStarted(_ sessions: inout [String: Session], terminal: UUID) {
        sessions[cursorTurnEndKey(terminal)]?.followUps = 0
    }

    public struct Ran: Sendable, Equatable {
        public var ok: Bool, output: String
        public init(ok: Bool, output: String) { self.ok = ok; self.output = output }
    }
    public typealias Runner = @Sendable (_ command: String, _ timeout: Int) async -> Ran
    /// The user's answer to a card, or nil when none came in `askSeconds`.
    public typealias Asker = @Sendable (_ message: String) async -> Bool?

    /// What to tell Claude.
    public enum Reply: Sendable, Equatable {
        case none
        /// PreToolUse refusal (the agent sees the reason).
        case deny(String)
        /// Text in the agent's context (PreToolUse advisory, the pre-check).
        case context(String)
        /// Stop: the agent goes on with this reason.
        case block(String)
        /// Shown to the user without stopping anything.
        case notice(String)
        /// hc7 m1: PreToolUse left to the agent's own prompt (the hook, the daemon gone, cannot open a card).
        case ask(String)

        public var text: String? {
            switch self { case .none: nil; case .deny(let s), .context(let s), .block(let s), .notice(let s), .ask(let s): s }
        }
        public var kind: String {
            switch self { case .none: "none"; case .deny: "deny"; case .context: "context"; case .block: "block"; case .notice: "notice"; case .ask: "ask" }
        }
        public init(kind: String, text: String?) {
            let t = text ?? ""
            switch kind {
            case "deny": self = .deny(t)
            case "context": self = .context(t)
            case "block": self = .block(t)
            case "notice": self = .notice(t)
            case "ask": self = .ask(t)
            default: self = .none
            }
            if t.isEmpty { self = .none }
        }

        /// Claude's hook stdout for `event`; nil prints nothing (Claude goes on as without the hook: never an explicit
        /// `allow`, which would skip the user's own permission prompts). Clean (no control but newlines) and ≤ 4 KB.
        public func json(_ event: Event) -> String? {
            guard let raw = text else { return nil }
            // the text shrinks until the whole reply fits (escaping can double a byte)
            var budget = HarnessHook.maxOutput - 200
            while budget > 0 {
                let s = HarnessHook.prefix(HarnessHook.clean(raw, Int.max), bytes: budget)
                let o: [String: Any]
                switch (self, event) {
                case (.none, _): return nil
                case (.deny, _): o = ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": s]]
                case (.ask, _): o = ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "ask", "permissionDecisionReason": s]]
                case (.context, .pretool): o = ["hookSpecificOutput": ["hookEventName": "PreToolUse", "additionalContext": s]]
                case (.context, _): o = ["hookSpecificOutput": ["hookEventName": "UserPromptSubmit", "additionalContext": s]]
                case (.block, _): o = ["decision": "block", "reason": s]
                case (.notice, _): o = ["systemMessage": s]
                }
                guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes, .sortedKeys]) else { return nil }
                if d.count <= HarnessHook.maxOutput { return String(decoding: d, as: UTF8.self) }
                budget -= d.count - HarnessHook.maxOutput + 64
            }
            return nil
        }
    }

    // MARK: - PreToolUse

    /// `Bash`: the command through `HarnessMatcher` (deny, requireBefore, built-ins, and `protect` on its write targets).
    /// `Edit`/`Write`/`MultiEdit`: `protects(file_path)` (hb3: from the payload's `cwd`, symlinks resolved), then the `edit` rules that cover the file as context (their `run`
    /// is a check after the edit, never run before it). `ask` opens a card; no answer is a refusal.
    public static func pretool(payload: Data, loaded: Loaded, loopRunning: Bool, root: String, session: inout Session,
                               checkPassed: (String) -> Bool = { _ in false }, ask: Asker) async -> Reply {
        if loopRunning { return .none }   // the loop has its own gate
        let (config, warning) = resolve(loaded, &session)
        guard let h = config?.harness else { return warning.map { .context($0) } ?? .none }
        func withWarning(_ m: String) -> String { warning.map { m + "\n" + $0 } ?? m }
        guard let o = try? JSONSerialization.jsonObject(with: payload) as? [String: Any], let tool = o["tool_name"] as? String,
              let input = o["tool_input"] as? [String: Any] else { return .none }
        var verdict = HarnessVerdict.allow
        var context: [String] = []
        // hb3: relative targets and `cd` start where the agent is (Claude's payload carries it), else at the root
        let cwd = o["cwd"] as? String
        // hb4: a payload cut above `maxPayload` is refused unless its path alone decides it
        let oversize = o[oversizeKey] as? Bool == true
        switch tool {
        case "Bash":
            guard let command = input["command"] as? String else { return oversize ? .deny(withWarning(tooLarge)) : .none }
            verdict = HarnessMatcher.evaluate(command: command, config: h, root: root, cwd: cwd, checkPassed: checkPassed)
        case "Edit", "Write", "MultiEdit", "NotebookEdit":
            guard let path = (input["file_path"] ?? input["notebook_path"]) as? String else { return oversize ? .deny(withWarning(tooLarge)) : .none }
            if let g = HarnessMatcher.protects(path: path, config: h, root: root, cwd: cwd) {
                verdict = .of(HarnessMatcher.protectMode(g, h), "'\(clean(path, 300))' é protegido por harness.guardrails.protect '\(g)'", .protect(g))
            }
            let rel = HarnessMatcher.normalize(path: path, root: root)
            for e in h.edit where e.paths.contains(where: { fnmatch($0, rel, 0) == 0 }) {
                context.append("harness.edit: depois desta edição rode `\(e.run)` (\(e.mode.rawValue))")
            }
        default: return oversize && tool.isEmpty ? .deny(withWarning(tooLarge)) : .none   // hb4: the cut hid the tool
        }
        switch verdict {
        case .allow: break
        case .advisory(let m, _): context.insert("harness: \(m)", at: 0)
        case .ask(let m, _):
            guard await ask(m) == true else { return .deny(withWarning("\(m) (a harness pediu confirmação ao usuário e ela não veio em \(askSeconds) s: recusado)")) }
        case .block(let m, _): return .deny(withWarning(m))
        }
        if let warning { context.insert(warning, at: 0) }
        return context.isEmpty ? .none : .context(context.joined(separator: "\n"))
    }

    /// hb4: a tool call above `maxPayload` from its first bytes: the tool, its path (`file_path` and kin, read from the head of
    /// the JSON; the `content` is never parsed), `cwd` and `session_id`, marked so `pretool` refuses what the path cannot decide.
    public static func oversized(head: Data) -> Data {
        let text = String(decoding: head, as: UTF8.self)
        func string(_ keys: String) -> (String, String)? {
            guard let re = try? NSRegularExpression(pattern: "\"(\(keys))\"\\s*:\\s*(\"(?:[^\"\\\\]|\\\\.)*\")"),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let k = Range(m.range(at: 1), in: text), let v = Range(m.range(at: 2), in: text),
                  let s = try? JSONSerialization.jsonObject(with: Data(text[v].utf8), options: .fragmentsAllowed) as? String else { return nil }
            return (String(text[k]), s)
        }
        var o: [String: Any] = [oversizeKey: true, "tool_name": string("tool_name")?.1 ?? ""]
        if let (k, p) = string("file_path|notebook_path|target_file|path") { o["tool_input"] = [k: p] } else { o["tool_input"] = [String: Any]() }
        if let cwd = string("cwd")?.1 { o["cwd"] = cwd }
        if let sid = string("session_id")?.1 { o["session_id"] = sid }
        return (try? JSONSerialization.data(withJSONObject: o)) ?? Data()
    }

    // MARK: - Stop

    /// With `turnEnd` and files changed in the turn: runs its `run` (or the areas of the files) and, failing in `ask`/`block`,
    /// blocks with the summarized output. At most `maxBlocks` in a row: the next Stop (`stop_hook_active`) is let through.
    /// A Stop that is not a continuation is a new turn: the count starts over. `ask` blocks too: a card cannot wait inside Stop.
    /// hc4: `protectChanged` (the protected files that differ from the harness base, any writer) is `protectMode`'s
    /// decision: `block` blocks the Stop (within the same `maxBlocks`), `ask`/`advisory` warn with the names.
    /// hc13: `protectNotice` (the base-moved warning) is added to whatever the Stop answers, and never blocks by itself.
    public static func stop(payload: Data, loaded: Loaded, loopRunning: Bool, files: [String], session: inout Session,
                            protectChanged: [String] = [], protectNotice: String? = nil, run: Runner) async -> Reply {
        let r = await stopReply(payload: payload, loaded: loaded, loopRunning: loopRunning, files: files, session: &session,
                                protectChanged: protectChanged, run: run)
        guard let n = protectNotice, !loopRunning else { return r }
        switch r {
        case .block(let s): return .block(s + "\n" + n)
        case .notice(let s): return .notice(s + "\n" + n)
        default: return .notice(n)
        }
    }

    private static func stopReply(payload: Data, loaded: Loaded, loopRunning: Bool, files: [String], session: inout Session,
                                  protectChanged: [String], run: Runner) async -> Reply {
        let active = HookPayload.claudeStopHookActive(stdinJSON: payload) ?? false
        if !active { session.blocks = 0; session.files = [] }
        let all = session.files + files.filter { !session.files.contains($0) }
        func release() -> Reply { session.blocks = 0; session.files = []; return .none }
        if loopRunning { return release() }
        let (config, warning) = resolve(loaded, &session)
        if let m = HarnessProtect.message(protectChanged), let h = config?.harness {
            if h.protectMode == .block {
                if session.blocks >= maxBlocks && active {
                    _ = release(); return .notice("harness: arquivo protegido alterado bloqueou \(maxBlocks) vezes seguidas; o turno foi liberado\n" + m)
                }
                session.blocks += 1; session.files = all
                return .block(m + "\nRestaure e termine o turno de novo (bloqueio \(session.blocks) de \(maxBlocks)).")
            }
            switch await turnEnd(config, warning, all: all, active: active, session: &session, run: run) {
            case .block(let s): return .block(m + "\n" + s)
            case .notice(let s): return .notice(m + "\n" + s)
            default: return .notice(m)
            }
        }
        return await turnEnd(config, warning, all: all, active: active, session: &session, run: run)
    }

    private static func turnEnd(_ config: ProjectWorkConfig?, _ warning: String?, all: [String], active: Bool,
                                session: inout Session, run: Runner) async -> Reply {
        func release() -> Reply { session.blocks = 0; session.files = []; return .none }
        guard let c = config, let t = c.harness?.turnEnd, !all.isEmpty else {
            _ = release(); return warning.map { .notice($0) } ?? .none
        }
        if session.blocks >= maxBlocks && active {
            _ = release(); return .notice("harness: turnEnd bloqueou \(maxBlocks) vezes seguidas; o turno foi liberado")
        }
        guard let command = turnEndCommand(t, config: c, files: all) else { return release() }
        let r = await run(command, t.timeout)
        if r.ok { return release() }
        let summary = "harness.turnEnd falhou (\(clean(command, 300))):\n" + tail(r.output, maxStopSummary)
        if t.mode == .advisory { _ = release(); return .notice(summary) }
        session.blocks += 1; session.files = all
        return .block(summary + "\nCorrija e termine o turno de novo (bloqueio \(session.blocks) de \(maxBlocks)).")
    }

    /// `run`, or for `"areas"` the areas the files touch (an area whose name is a component of the file's path, any case,
    /// e.g. `colliecore` for `Sources/CollieCore/x.swift`) plus `smoke`; nil when there is nothing to run.
    /// ponytail: area by path component, a `paths` per area in collie-work.json if names ever stop matching folders
    static func turnEndCommand(_ t: HarnessConfig.TurnEnd, config c: ProjectWorkConfig, files: [String]) -> String? {
        guard t.run == HarnessConfig.areasRun else { return t.run }
        if files.count > HarnessEvidence.maxTurnFiles { return c.smoke }   // hb5: "many" files, no area picking
        let names = c.areas.keys.sorted().filter { a in files.contains { $0.lowercased().split(separator: "/").contains(Substring(a)) } }
        guard !names.isEmpty else { return c.smoke }
        guard case .success(let cmd) = c.composeCheck(areas: names) else { return nil }
        return cmd
    }

    // MARK: - UserPromptSubmit

    /// The `precheck` on the session's first prompt and again only when `state` changed (HEAD, the loop): ≤ 1 KB of
    /// context. A failing command is a short notice in the context, never a block.
    public static func prompt(loaded: Loaded, loopRunning: Bool, state: String, session: inout Session, run: Runner) async -> Reply {
        if loopRunning { return .none }
        let (config, warning) = resolve(loaded, &session)
        guard let p = config?.harness?.precheck else { return warning.map { .context($0) } ?? .none }
        guard session.precheckState != state else { return .none }
        session.precheckState = state
        let r = await run(p, precheckTimeout)
        let text = r.ok ? "pre-check da harness (\(clean(p, 200))):\n" + tail(r.output, maxPrecheck - 250)
                        : "aviso: o pre-check da harness (\(clean(p, 200))) falhou:\n" + tail(r.output, 400)
        return .context(String(((warning.map { $0 + "\n" } ?? "") + text).prefix(maxPrecheck)))
    }

    // MARK: - Helpers

    /// The config to apply and a warning: an unreadable file keeps the session's last config, else allows with a notice.
    static func resolve(_ loaded: Loaded, _ session: inout Session) -> (ProjectWorkConfig?, String?) {
        switch loaded {
        case .file(let c): session.config = c; return (c, nil)
        case .pinned(let c, let w): session.config = c; return (c, w)
        case .unreadable(let why):
            let w = "aviso: a harness do collie-work.json commitado não pôde ser lida (\(clean(why, 300)))"
            if let kept = session.config { return (kept, w + "; vale a lida antes nesta sessão") }
            return (nil, w + "; nada foi bloqueado")
        }
    }

    /// One line, no control or format characters, at most `max` characters.
    static func clean(_ s: String, _ max: Int) -> String {
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false).map { RerailText.plain(String($0)) }
        let c = lines.joined(separator: "\n")
        return c.count > max ? String(c.prefix(max)) + "…" : c
    }

    /// At most `bytes` UTF-8 bytes of `s`, cut on a character.
    static func prefix(_ s: String, bytes: Int) -> String {
        guard s.utf8.count > bytes else { return s }
        var out = "", n = 0
        for ch in s {
            let c = String(ch).utf8.count
            if n + c > bytes - 3 { break }
            out.append(ch); n += c
        }
        return out + "…"
    }

    /// The last `max` bytes (UTF-8) of `s`, cleaned: a check's failure is at its end.
    static func tail(_ s: String, _ max: Int) -> String {
        let c = clean(s.trimmingCharacters(in: .whitespacesAndNewlines), Int.max)
        guard c.utf8.count > max else { return c }
        var out = Substring(c)
        while out.utf8.count > max - 3 { out = out.dropFirst() }
        return "…" + out
    }
}
