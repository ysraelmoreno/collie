import Foundation
import CollieCore
import CollieProtocol
import CollieTerminal

public enum AgentLaunch {
    /// Every `collie hook <x>` name (HookCommands). Agents already running call the newer `collie` after an app-only
    /// update: a name is never removed or renamed without a version in between (spec §4; AgentLaunchTests freezes it).
    static let hookSubcommands = ["claude-session-start", "claude-prompt", "cursor-session-start", "claude-tool",
                                  "claude-subagent-stop", "claude-precompact", "claude-session-end", "claude-notification",
                                  "claude-statusline", "claude-stop", "codex-notify", "generic-stop", "cursor-tool",
                                  "claude-pretool", "cursor-pretool"]
    /// Claude's Stop hook timeout: the harness's longest turnEnd plus the memory and plug-in calls.
    static let stopTimeout = HarnessConfig.timeoutRange.upperBound + 10
    /// The tools Claude's PreToolUse hook sees (`HarnessHook.pretool` reads `file_path` or `notebook_path`).
    static let pretoolMatcher = "Bash|Edit|Write|MultiEdit|NotebookEdit"
    /// ` hook <sub>` for a launch command; `sub` must be in `hookSubcommands`.
    static func hookCommand(_ collie: URL, _ sub: String) -> String {
        assert(hookSubcommands.contains(sub), "hook \(sub) is not in AgentLaunch.hookSubcommands")
        return quote(collie.path) + " hook " + sub
    }
    /// Single-quote for POSIX sh.
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    public static func settingsFile(_ id: UUID, in hooksDir: URL) -> URL {
        hooksDir.appendingPathComponent("\(id.uuidString).claude.json")
    }
    public static func mcpFile(_ id: UUID, in hooksDir: URL) -> URL {
        hooksDir.appendingPathComponent("\(id.uuidString).mcp.json")
    }
    /// The composed Rules.md of a launch (`RulesComposer`), handed to the agent by its own flag; 0600 like the others.
    public static func rulesFile(_ id: UUID, in hooksDir: URL) -> URL {
        hooksDir.appendingPathComponent("\(id.uuidString).rules.md")
    }
    /// Cursor's per-terminal plugin (`--plugin-dir`). Its folder name is in the MCP tools' names (`plugin-collie-collie-…`).
    public static func cursorPluginDir(_ id: UUID, in hooksDir: URL) -> URL {
        hooksDir.appendingPathComponent("\(id.uuidString).cursor/collie")
    }
    /// The per-terminal files the sandbox lets the terminal read (each a subpath: Cursor's plugin is a dir).
    public static func ownFiles(_ id: UUID, in hooksDir: URL) -> [URL] {
        [settingsFile(id, in: hooksDir), mcpFile(id, in: hooksDir), rulesFile(id, in: hooksDir), cursorPluginDir(id, in: hooksDir).deletingLastPathComponent()]
    }
    public static func removeHooks(for id: UUID, in hooksDir: URL) {
        try? FileManager.default.removeItem(at: settingsFile(id, in: hooksDir))
        try? FileManager.default.removeItem(at: mcpFile(id, in: hooksDir))
        try? FileManager.default.removeItem(at: rulesFile(id, in: hooksDir))
        try? FileManager.default.removeItem(at: cursorPluginDir(id, in: hooksDir).deletingLastPathComponent())
    }
    private static func write(_ o: [String: Any], _ to: URL) throws {
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])
        guard FileManager.default.createFile(atPath: to.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
    private static func write(_ text: String, _ to: URL) throws {
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: to.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
    /// Collie's orientation and MCP server for Cursor, as a plugin in Collie's data (never ~/.cursor or the repo).
    /// sessionStart (§8) and preToolUse/postToolUse (§11) are what cursor-agent 2026.11.22 fires; sessionStart's `additional_context`
    /// (max 10 000 chars) carries the text Claude gets at SessionStart. `commands/` carries `/collie:loop` (`LoopCommand`). A stdio MCP child gets only HOME/LOGNAME/PATH/
    /// SHELL/TERM/USER from cursor, so the COLLIE_* names are listed as `${env:NAME}` (cursor expands them; no values on disk).
    /// hb6 m1: `pretool` (the harness at launch) sets `cursor-pretool`'s timeout and argv (`HarnessHook.PretoolPolicy`).
    static func cursorPlugin(_ id: UUID, hooksDir: URL, collie: URL, shepherd: Bool = false,
                             pretool: HarnessHook.PretoolPolicy = HarnessHook.PretoolPolicy(), rules: String? = nil, orientation: String? = nil) throws -> URL {
        let dir = cursorPluginDir(id, in: hooksDir)
        // a Shepherd's delegation rule is a rule (always applied), not a line of the orientation: that text has a 1500-character
        // cap, where it lost the "then hand over the task" step, and a Cursor Shepherd opened the terminal and did the work itself
        let rule = dir.appendingPathComponent("rules/\(delegateRuleFile)")
        if shepherd { try write(delegateRule, rule) } else { try? FileManager.default.removeItem(at: rule) }
        // Rules.md: always applied, like the delegate rule (sessionStart's additional_context carries it too: see `delegateBrief`)
        let rulesRule = dir.appendingPathComponent("rules/\(rulesRuleFile)")
        if let rules, !rules.isEmpty { try write(rulesRuleText(rules), rulesRule) } else { try? FileManager.default.removeItem(at: rulesRule) }
        let orientationRule = dir.appendingPathComponent("rules/\(orientationRuleFile)")
        if let orientation, !orientation.isEmpty { try write(orientationRuleText(orientation), orientationRule) } else { try? FileManager.default.removeItem(at: orientationRule) }
        try write(["name": "collie", "version": "1.0.0", "description": "Collie orientation and tools"],
                  dir.appendingPathComponent(".cursor-plugin/plugin.json"))
        // preToolUse/postToolUse (spike REPORT §11): the in-turn mark, and a write becomes the plug-ins' `edit` (D1)
        // h6: preToolUse also asks the harness (`cursor-pretool`: deny JSON, exit 0). One flat array per event: an array
        // inside an array is ignored by cursor-agent without a word
        let tool = [["command": hookCommand(collie, "cursor-tool")]]
        try write(["version": 1, "hooks": ["sessionStart": [["command": hookCommand(collie, "cursor-session-start")]],
                                           "preToolUse": tool + [["command": hookCommand(collie, "cursor-pretool") + pretool.args, "timeout": pretool.timeout]],
                                           "postToolUse": tool]],
                  dir.appendingPathComponent("hooks/hooks.json"))
        try write(["mcpServers": ["collie": ["command": collie.path, "args": ["mcp"],
                                             "env": Dictionary(uniqueKeysWithValues: mcpEnv.map { ($0, "${env:\($0)}") })]]],
                  dir.appendingPathComponent(".mcp.json"))
        try write(LoopCommand.markdown(arguments: false), dir.appendingPathComponent("commands/\(LoopCommand.cursorCommandFile)"))
        return dir
    }
    static let delegateRuleFile = "collie-delegate.mdc"
    static let rulesRuleFile = "collie-rules.mdc"
    static let orientationRuleFile = "collie-orientation.mdc"
    static func orientationRuleText(_ text: String) -> String {
        "---\ndescription: Where this terminal runs and the Collie commands it can use\nalwaysApply: true\n---\n" + text
    }
    static func rulesRuleText(_ rules: String) -> String {
        "---\ndescription: Collie rules for this terminal (Rules.md)\nalwaysApply: true\n---\n" + rules
    }
    /// The Cursor Shepherd's always-applied rule (`rules/` of the plugin): opening a terminal is delegation, not a second worker.
    static let delegateRule = """
    ---
    description: Collie Shepherd: delegate work to a terminal, never do it yourself
    alwaysApply: true
    ---
    \(delegateBrief)
    """
    /// The rule's text, also handed to a Cursor Shepherd in its sessionStart `additional_context` (`MemoryHookClient`): cursor-agent
    /// 2026.11 did not follow the plugin rule alone (a Shepherd asked to "open a terminal and count the files" counted them itself).
    static let delegateBrief = """
    You are a Collie Shepherd: you coordinate, other agents do the work.

    When the user asks you to open, create or start a terminal or an agent, that is a request to DELEGATE:
    1. `collie summon <name>` (no --preset: it is the same kind of agent as you).
    2. Hand that terminal the whole task: `collie ask <name> "<the task, with what it needs to know>" --no-wait`.
    3. Do not sleep or poll: a reply cannot reach you in the middle of a command, only when your turn ends. Either end your turn (the reply arrives as a new message; `collie ask result <id>` lists your asks) or, to stay in this turn, block with `collie wait <name>`. Then check what came back and answer the user.

    Do not do that work yourself, in parallel or before it answers: no shell commands, no file reads for the task. Do not use your own subagents. Do not edit the files you asked it to change.
    Your part is only to summon, ask, check, review what comes back, and report.
    """

    /// Env names the `collie mcp` child needs from the agent (names only: values never reach argv or files).
    static let mcpEnv = ["COLLIE_SOCKET", "COLLIE_TERMINAL_ID", "COLLIE_TOKEN", "COLLIE_TERMINAL_NAME", "COLLIE_WORKSPACE_ID", "COLLIE_SHEPHERD"]
    /// Claude has an earlier conversation for `cwd` (R25): a session file in `<config>/projects/<cwd, every
    /// non-alphanumeric character a dash>` (the unresolved or resolved cwd). `<config>`: `CLAUDE_CONFIG_DIR` from the
    /// terminal's `env`, else `~/.claude`. A name over 200 characters Claude cuts and suffixes with a hash: any dir with
    /// that 200-character prefix counts. ponytail: a near-twin long cwd may match (a plain `--continue` that finds nothing)
    static func hasClaudeConversation(cwd: String, home: URL, env: [String: String] = [:], session: String? = nil) -> Bool {
        let dir = env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            .map { $0.appendingPathComponent("projects") } ?? home.appendingPathComponent(".claude/projects")
        let fm = FileManager.default
        func sessions(_ name: String) -> Bool {
            ((try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent(name).path)) ?? []).contains { f in session.map { f == $0 + ".jsonl" } ?? f.hasSuffix(".jsonl") }
        }
        return Set([cwd, SignedAppCheck.realPath(URL(fileURLWithPath: cwd))]).contains { c in
            let enc = String(c.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
            guard enc.count > 200 else { return sessions(enc) }
            let head = String(enc.prefix(200))
            return ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).contains { $0.hasPrefix(head) && sessions($0) }
        }
    }
    /// Codex 0.173: `developer_instructions` is a config key (added to the developer message; the base instructions stay).
    static let noUpdateCheck = "check_for_update_on_startup=false"
    static func codexRules(_ rules: String) -> String { " -c " + quote("developer_instructions=" + literal(rules)) }
    /// JSON (and TOML-compatible) literal of a string or string array.
    static func literal(_ v: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
    }

    /// `rec` launches Claude (with Collie's settings file): the preset, or a claude/custom command whose program is `claude`.
    static func isClaude(_ rec: TerminalRecord) -> Bool {
        guard let c = rec.command else { return rec.preset == .claude }
        return (rec.preset == .claude || rec.preset == .custom) && EssentialPaths.commandAgent(c)?.name == "claude"
    }

    static func receivesRules(_ rec: TerminalRecord) -> Bool {
        if isClaude(rec) { return true }
        guard let c = rec.command else { return rec.preset == .codex || rec.preset == .cursor }
        return ["codex", "cursor-agent"].contains(EssentialPaths.commandAgent(c)?.name ?? "")
    }

    /// `env` is used verbatim as the child environment; hooks are wired by flag only (no global config touched).
    /// `codexMCP`: also give Codex the collie MCP server (opt-in, `COLLIE_CODEX_MCP=1` in the daemon env: its `env_vars` key is
    /// unverified against an installed codex, and an unknown key could stop Codex from launching).
    /// `resume`: restarted after a sandbox grant/revoke, the conversation goes on: Claude `--continue`. Codex and Cursor
    /// relaunch plain (their resume flags weren't confirmed by the spike; the app's card says so).
    /// `innerSandboxOff`: the terminal runs in Collie's sandbox, where Seatbelt can't nest (Task 1): agents start with
    /// their own sandbox off (Claude `sandbox.enabled false` in Collie's settings file, never the user's; Codex
    /// `--sandbox danger-full-access`; a custom `cursor-agent` command `--sandbox disabled`). Collie's still applies.
    /// `filesDir`: the sandboxed terminal's handed-over files (`SandboxLaunch.handOver`); Claude gets it as a working
    /// directory (`permissions.additionalDirectories`, in Collie's settings file only), so reading one never prompts.
    /// `pluginDirs`: Claude only, one `--plugin-dir` each, in order (the terminal's procedures as skills, `ProcedureSkills`;
    /// `/collie:loop`, `LoopCommand`).
    /// `reviewerNoMcp` (F2 W1): a loop reviewer (`reviewerHooksBare`) gets no MCP server at all: `--strict-mcp-config`
    /// with an empty `--mcp-config`, so a server the judged agent planted in `~/.claude.json` (writable in strict) or a
    /// project `.mcp.json` never loads, and not collie's either (it only judges and writes its JSON). Codex: no collie MCP.
    public static func launchSpec(for rec: TerminalRecord, env: [String: String], hooksDir: URL, collie: URL, shell: String,
                                  codexMCP: Bool = false, innerSandboxOff: Bool = false, resume: Bool = false,
                                  filesDir: URL? = nil, pluginDirs: [URL] = [], reviewerNoMcp: Bool = false,
                                  pretool: HarnessHook.PretoolPolicy = HarnessHook.PretoolPolicy(),
                                  rules: String? = nil, session: String? = nil, orientation: String? = nil) throws -> LaunchSpec {
        // Rules.md: never to a loop reviewer (text the judged agent may have written); no text: no file left from a past launch
        let rules = reviewerNoMcp ? nil : rules.flatMap { $0.isEmpty ? nil : $0 }
        let rulesPath = rulesFile(rec.id, in: hooksDir)
        let cursorOrientation = reviewerNoMcp ? nil : orientation
        let codexText = reviewerNoMcp ? nil : [orientation, rules].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        if let rules {
            try write(rules, rulesPath)
        } else { try? FileManager.default.removeItem(at: rulesPath) }
        func spec(_ args: [String]) -> LaunchSpec { LaunchSpec(executable: shell, arguments: args, environment: env, cwd: rec.cwd) }
        func claude(_ base: String) throws -> LaunchSpec {
            let f = settingsFile(rec.id, in: hooksDir)
            try FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            func hook(_ sub: String, _ timeout: Int, matcher: String? = nil, args: String = "") -> [[String: Any]] {
                var e: [String: Any] = ["hooks": [["type": "command", "command": hookCommand(collie, sub) + args, "timeout": timeout]]]
                if let matcher { e["matcher"] = matcher }
                return [e]
            }
            var json: [String: Any] = [
                // plan usage (ClaudeRateLimits): the hook records rate_limits, then runs the user's own statusLine
                "statusLine": ["type": "command", "command": hookCommand(collie, "claude-statusline"), "padding": 0],
                // h4: Stop also waits for the harness's turnEnd (up to HarnessConfig.timeoutRange's 600 s), run by the daemon
                "hooks": ["Stop": hook("claude-stop", stopTimeout),
                                                 "SessionStart": hook("claude-session-start", 5),
                                                 "UserPromptSubmit": hook("claude-prompt", 12),
                                                 // h4: the harness's guardrails (HarnessHook.pretool); the daemon answers, nothing heavy here
                                                 // hb6 m1: 65 s with an `ask` rule (the card's 60 s), else 5; m5: NotebookEdit's `notebook_path` too
                                                 "PreToolUse": hook("claude-pretool", pretool.timeout, matcher: pretoolMatcher, args: pretool.args),
                                                 // the work registry (WorkHookParser; ignores tools it does not know) and the chat body (every tool call)
                                                 "PostToolUse": hook("claude-tool", 8),
                                                 // a failed command (the memory engine's `failure` moment)
                                                 "PostToolUseFailure": hook("claude-tool", 8, matcher: "Bash"),
                                                 "SubagentStop": hook("claude-subagent-stop", 5),
                                                 "PreCompact": hook("claude-precompact", 5),
                                                 "SessionEnd": hook("claude-session-end", 5),
                                                 // permission dialogs: a pending approval (ApprovalTracker)
                                                 "Notification": hook("claude-notification", 5)]]
            if innerSandboxOff { json["sandbox"] = ["enabled": false] }
            if let filesDir { json["permissions"] = ["additionalDirectories": [filesDir.path]] }
            try write(json, f)
            // no `env`: the MCP child inherits COLLIE_SOCKET/COLLIE_TERMINAL_ID/COLLIE_TOKEN from claude, like the hooks.
            // Additive (no --strict-mcp-config): the user's own MCP servers stay. A reviewer: none (reviewerNoMcp).
            let m = mcpFile(rec.id, in: hooksDir)
            let servers: [String: Any] = reviewerNoMcp ? [:] : ["collie": ["type": "stdio", "command": collie.path, "args": ["mcp"]]]
            try write(["mcpServers": servers], m)
            // the model it ran (summon --model, collie model, its transcript), unless the command picks one itself
            let model = rec.model.flatMap { base.contains("--model") ? nil : " --model " + quote($0) } ?? ""
            return spec(["-lc", base + model + " --settings " + quote(f.path) + " --mcp-config " + quote(m.path) + (reviewerNoMcp ? " --strict-mcp-config" : "")
                         + (rules != nil ? " --append-system-prompt-file " + quote(rulesPath.path) : "")
                         + pluginDirs.map { " --plugin-dir " + quote($0.path) }.joined()
                         + (session.map { " --resume " + quote($0) } ?? (resume ? " --continue" : ""))])
        }
        if let c = rec.command {
            // M4: the program past `env VAR=…` and a path (R19/B3's detection): Claude gets Collie's settings file
            let agent = EssentialPaths.commandAgent(c)
            if isClaude(rec) { return try claude(c) }
            guard let agent else { return spec(["-lc", c]) }
            // a custom codex/cursor-agent command: the same inner-sandbox switch, unless it picks a sandbox itself
            var flags = innerSandboxOff && !c.contains("--sandbox")
                ? ["codex": " -c " + quote(#"sandbox_mode="danger-full-access""#), "cursor-agent": " --sandbox disabled"][agent.name] ?? "" : ""
            if agent.name == "cursor-agent" {
                // --trust only under Collie's sandbox (a free terminal keeps the dialog); never a second --model/--trust
                if innerSandboxOff && !c.contains("--trust") { flags += " --trust" }
                flags += " --plugin-dir " + quote(try cursorPlugin(rec.id, hooksDir: hooksDir, collie: collie, shepherd: rec.isShepherd, pretool: pretool, rules: rules, orientation: cursorOrientation).path)
                if let m = rec.model, !c.contains("--model") { flags += " --model " + quote(m) }
                if let session { flags += " --resume " + quote(session) }
            }
            if agent.name == "codex", let codexText, !codexText.isEmpty, !c.contains("developer_instructions") { flags += codexRules(codexText) }
            if agent.name == "codex", !c.contains("check_for_update_on_startup") { flags += " -c " + quote(noUpdateCheck) }
            if agent.name == "codex", let session { flags = " resume " + quote(session) + flags }   // the subcommand goes first
            return spec(["-lc", String(c[..<agent.end]) + flags + c[agent.end...]])
        }
        switch rec.preset {
        case .shell: return spec(["-l"])
        case .claude: return try claude("claude")
        case .codex:
            // TOML basic strings/arrays; JSON string escaping is compatible. `env_vars` forwards the names only.
            var o = ["notify=" + literal([collie.path, "hook", "codex-notify"]), noUpdateCheck]
            if codexMCP && !reviewerNoMcp {
                o += ["mcp_servers.collie.command=" + literal(collie.path), "mcp_servers.collie.args=" + literal(["mcp"]),
                      "mcp_servers.collie.env_vars=" + literal(mcpEnv)]
            }
            if let codexText, !codexText.isEmpty { o.append("developer_instructions=" + literal(codexText)) }
            return spec(["-lc", "codex" + (session.map { " resume " + quote($0) } ?? "") + (innerSandboxOff ? " --sandbox danger-full-access" : "") + o.map { " -c " + quote($0) }.joined()])
        case .cursor:
            // fail fast (nothing created): `env` is the user's interactive env, so its PATH is the login shell's.
            // No turn hooks: `--plugin-dir` registers only sessionStart (2026.10.22, retested 2026.11.17; spike REPORT §8),
            // the ask ends on idle once the latest frame lost the `ctrl+c to stop` footer (AskCoordinator.pollIdle).
            guard (env["PATH"] ?? "").split(separator: ":").contains(where: { FileManager.default.isExecutableFile(atPath: "\($0)/cursor-agent") }) else {
                throw ProtocolError(code: .invalidArgs, message: tr("cursor-agent não encontrado (instale com: curl https://cursor.com/install -fsS | bash)", "cursor-agent not found (install with: curl https://cursor.com/install -fsS | bash)"))
            }
            return spec(["-lc", "exec cursor-agent" + (innerSandboxOff ? " --sandbox disabled --trust" : "")
                         + " --plugin-dir " + quote(try cursorPlugin(rec.id, hooksDir: hooksDir, collie: collie, shepherd: rec.isShepherd, pretool: pretool, rules: rules, orientation: cursorOrientation).path)
                         + (rec.model.map { " --model " + quote($0) } ?? "") + (session.map { " --resume " + quote($0) } ?? "")])
        case .custom: throw ProtocolError(code: .invalidArgs, message: "custom preset needs a command")
        }
    }
}
