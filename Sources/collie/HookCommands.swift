import Foundation
import CollieCore
import CollieProtocol
import CollieDaemonKit

/// `collie hook ...`: never fails, never prints (but the memory hooks print their injection JSON, and claude-stop its block reply). Errors go to hooks.log.
enum HookCommands {
    static func run(_ args: [String]) async {
        do { try await dispatch(args) } catch { log("\(args.first ?? "?"): \(error)") }
    }

    private static func dispatch(_ a: [String]) async throws {
        var message: String?
        var source = "generic"
        var session: String?
        switch a.first {
        case "claude-session-start", "claude-prompt":
            // prints the injection JSON on success only; every failure is just a log line
            let isPrompt = a.first == "claude-prompt"
            let stdin = FileHandle.standardInput.readDataToEndOfFile()
            let prompt = isPrompt ? HookPayload.userPromptSubmitPrompt(stdinJSON: stdin) : nil
            if isPrompt && prompt == nil { log("claude-prompt: no prompt in the stdin payload"); return }
            let source = isPrompt ? nil : HookPayload.claudeSessionSource(stdinJSON: stdin)
            let env = ProcessInfo.processInfo.environment
            let memory = await MemoryHookClient.output(event: isPrompt ? .userPromptSubmit : .sessionStart, prompt: prompt, source: source,
                                                       transcript: HookPayload.transcriptPath(stdinJSON: stdin),
                                                       model: HookPayload.claudeModel(stdinJSON: stdin), env: env, onError: { log("\(a[0]): \($0)") })
            // h4: the harness's pre-check goes in by UserPromptSubmit (SessionStart fails with EPERM in the sandbox)
            let harness = isPrompt ? await HarnessHookClient.reply(event: .prompt, payload: stdin, env: env, timeout: 8,
                                                                   onError: { log("claude-prompt: \($0)") }) : .none
            if let out = HarnessHookClient.mergePrompt(harness, memory: memory) { print(out) }
            return
        case "cursor-session-start":
            // Cursor's plugin sessionStart (AgentLaunch.cursorPlugin): the same text as Claude's SessionStart
            let stdin = FileHandle.standardInput.readDataToEndOfFile(), env = ProcessInfo.processInfo.environment
            let memory = await MemoryHookClient.output(event: .sessionStart, prompt: nil, transcript: HookPayload.transcriptPath(stdinJSON: stdin),
                                                       session: HookPayload.sessionId(stdinJSON: stdin), cursor: true, env: env, onError: { log("\(a[0]): \($0)") })
            // h6: the harness's pre-check goes in here (Cursor's sessionStart works in the sandbox); never blocks
            let harness = await HarnessHookClient.reply(event: .cursorStart, payload: stdin, env: env, timeout: 8, onError: { log("cursor-session-start: \($0)") })
            if let out = HarnessHook.mergeCursorStart(harness, memory: memory) { print(out) }
            return
        case "cursor-pretool":
            // h6: preToolUse against the committed harness; prints `{"permission":"deny","user_message":…}` only (exit 0)
            // hb6 m1: its wait and fail-closed come in argv (`HarnessHook.PretoolPolicy`, from the harness at launch)
            let data = try pretoolPayload("cursor-pretool"), o = HarnessHook.PretoolPolicy.parse(a)
            if let out = HarnessHook.cursorPretoolJSON(await HarnessHookClient.reply(event: .cursorPretool, payload: data, env: ProcessInfo.processInfo.environment,
                                                                                     timeout: o.timeout, failClosed: o.failClosed,
                                                                                     onError: { log("cursor-pretool: \($0)") })) { print(out) }
            return
        case "claude-tool", "claude-subagent-stop", "claude-precompact", "claude-session-end", "claude-notification":
            // the work registry and approvals: the raw payload goes to the daemon, which parses it (WorkHookParser, HookPayload)
            let stdin = FileHandle.standardInput
            let data = try stdin.read(upToCount: WorkHookParser.maxBytes + 1) ?? Data()
            guard data.count <= WorkHookParser.maxBytes else {
                while let more = try stdin.read(upToCount: 1 << 16), !more.isEmpty {}   // drained: the agent's write never breaks
                log("\(a[0]): payload over 64 KiB, dropped"); return
            }
            // work.hook always goes out; claude-tool then asks the plug-ins (fail open, prints their verdict only)
            if let out = await PluginHookClient.toolOutput(hook: a[0], payload: data, env: ProcessInfo.processInfo.environment,
                                                           onError: { log("\(a[0]): \($0)") }) {
                print(out)
            }
            return
        case "cursor-tool":
            // preToolUse / postToolUse: the daemon marks the turn and asks the plug-ins; prints context on a write (fail open)
            let stdin = FileHandle.standardInput
            let data = try stdin.read(upToCount: WorkHookParser.maxBytes + 1) ?? Data()
            guard data.count <= WorkHookParser.maxBytes else {
                while let more = try stdin.read(upToCount: 1 << 16), !more.isEmpty {}
                log("cursor-tool: payload over 64 KiB, dropped"); return
            }
            if let out = await PluginHookClient.cursorToolOutput(payload: data, env: ProcessInfo.processInfo.environment,
                                                                 onError: { log("cursor-tool: \($0)") }) { print(out) }
            return
        case "claude-statusline":
            statusline()
            return
        case "claude-stop":
            // prints the block reply only when the harness, a plug-in or the daemon asks for one; every failure is just a log line (fail open)
            let stdin = FileHandle.standardInput.readDataToEndOfFile(), env = ProcessInfo.processInfo.environment
            // h4: the harness first, it reads the turn's files before plugin.hook (`stop`) takes them
            let harness = await HarnessHookClient.reply(event: .stop, payload: stdin, env: env, timeout: Double(HarnessConfig.timeoutRange.upperBound + 5), onError: { log("claude-stop: \($0)") })
            let other = await PluginHookClient.stopOutput(stdin: stdin, env: env, onError: { log("claude-stop: \($0)") })
            if let out = HarnessHookClient.mergeStop(harness, other: other) { print(out) }
            return
        case "claude-pretool":
            // h4: PreToolUse (Bash|Edit|Write|MultiEdit|NotebookEdit): the daemon decides with the committed harness; prints deny/context only
            let data = try pretoolPayload("claude-pretool"), o = HarnessHook.PretoolPolicy.parse(a)
            if let out = await HarnessHookClient.reply(event: .pretool, payload: data, env: ProcessInfo.processInfo.environment,
                                                       timeout: o.timeout, failClosed: o.failClosed, onError: { log("claude-pretool: \($0)") }).json(.pretool) { print(out) }
            return
        case "codex-notify":
            if a.count > 1, HookPayload.codexIsTitleTurn(argJSON: a[1]) { return }
            source = "codex"
            message = a.count > 1 ? HookPayload.codexNotifyMessage(argJSON: a[1]) : nil
            session = a.count > 1 ? HookPayload.codexThreadId(argJSON: a[1]) : nil
        case "generic-stop":
            if let i = a.firstIndex(of: "--message"), i + 1 < a.count { message = a[i + 1] }
        default:
            throw ProtocolError(code: .invalidArgs, message: "unknown hook '\(a.first ?? "")'")
        }
        var args: [String: JSONValue] = ["source": .string(source)]
        if let message { args["message"] = .string(message) }
        if let session { args["session"] = .string(session) }
        try await send("turn.completed", args, timeout: 5)
    }

    /// Claude's statusLine feed: record the rate limits, then run the user's own statusLine with the same stdin and forward its stdout.
    /// Never throws, always exits 0 (the caller's bar must not break). Env: COLLIE_USAGE_DIR / COLLIE_SOCKET (where), COLLIE_CLAUDE_SETTINGS (tests).
    private static func statusline() {
        let env = ProcessInfo.processInfo.environment
        let data = (try? FileHandle.standardInput.read(upToCount: 1 << 20)) ?? Data()
        if let limits = ClaudeRateLimits.extract(data), let dir = ClaudeRateLimits.usageDir(env: env) {
            do { try ClaudeRateLimits.write(limits, to: dir) } catch { log("claude-statusline: \(error)") }
        }
        let settings = env["COLLIE_CLAUDE_SETTINGS"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
        guard env["COLLIE_STATUSLINE_CHILD"] == nil,   // recursion guard: we are already inside a user statusLine
              let sd = try? Data(contentsOf: settings), let cmd = ClaudeRateLimits.userStatusLineCommand(settings: sd),
              !ClaudeRateLimits.invokesOurHook(cmd) else { return }
        if let out = ClaudeRateLimits.runUserCommand(cmd, stdin: data, env: env.merging(["COLLIE_STATUSLINE_CHILD": "1"]) { $1 }) {
            FileHandle.standardOutput.write(out)
        }
    }

    /// hb4: a pretool payload up to `HarnessHook.maxPayload`; above it, drained and cut to what decides it (`HarnessHook.oversized`).
    private static func pretoolPayload(_ hook: String) throws -> Data {
        let stdin = FileHandle.standardInput
        let data = try stdin.read(upToCount: HarnessHook.maxPayload + 1) ?? Data()
        guard data.count > HarnessHook.maxPayload else { return data }
        while let more = try stdin.read(upToCount: 1 << 16), !more.isEmpty {}   // drained: the agent's write never breaks
        log("\(hook): payload over 1 MiB, cut to its tool and path")
        return HarnessHook.oversized(head: data.prefix(HarnessHook.maxPayload))
    }

    /// `command` with the terminal's credentials (COLLIE_SOCKET/COLLIE_TERMINAL_ID/COLLIE_TOKEN).
    private static func send(_ command: String, _ args: [String: JSONValue], timeout: Double) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let sock = env["COLLIE_SOCKET"], let tid = env["COLLIE_TERMINAL_ID"], let tok = env["COLLIE_TOKEN"] else {
            throw ProtocolError(code: .invalidArgs, message: "COLLIE_SOCKET/COLLIE_TERMINAL_ID/COLLIE_TOKEN missing")
        }
        let r = try await UnixSocketClient.send(
            Request(id: UUID().uuidString, terminalId: tid, token: tok, command: command, args: args),
            to: URL(fileURLWithPath: sock), timeoutSeconds: timeout)
        if !r.ok { throw r.error ?? ProtocolError(code: .internal, message: "\(command) failed") }
    }

    private static func log(_ line: String) {
        let dir = ProcessInfo.processInfo.environment["COLLIE_LOG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Collie")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("hooks.log")
        if !FileManager.default.fileExists(atPath: f.path) { FileManager.default.createFile(atPath: f.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: f) else { return }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data("\(ISO8601DateFormatter().string(from: Date())) \(line)\n".utf8))
        try? h.close()
    }
}
