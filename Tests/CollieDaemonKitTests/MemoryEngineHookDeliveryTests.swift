import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

extension CommandRouter {
    fileprivate func markLoopReviewer(_ id: UUID) { loopReviewers.insert(id) }
}

/// Memory engine §7 at the hooks: a file's first edit and a failed command, through the hook clients.
@Suite(.serialized, .memoryPT) struct MemoryEngineHookDeliveryTests {
    private struct Rig {
        var d: Daemon, p: Paths, repo: URL, terminal: String, env: [String: String]

        func admin(_ command: String, _ args: [String: JSONValue]) async throws -> JSONValue? {
            var a = args; a["cwd"] = .string(repo.path)
            let r = try await send(p, Request(id: "a", token: d.adminToken, command: command, args: a), timeoutSeconds: 60)
            #expect(r.ok, "\(r)")
            return r.result
        }
        func mode(_ m: String) async throws { _ = try await admin("memory.engine", ["action": .string("mode"), "mode": .string(m)]) }
        func save(_ subject: String, _ title: String, body: String = "") async throws -> String {
            let r = try await send(p, Request(id: "s", terminalId: terminal, token: env["COLLIE_TOKEN"]!, command: "memory.save",
                                              args: ["kind": .string("pitfall"), "subject": .string(subject), "title": .string(title),
                                                     "body": .string(body)]), timeoutSeconds: 60)
            guard r.ok, case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
            return id.lowercased()
        }
        func pretool(_ path: String, session: String = "s1") async -> String {
            let payload = #"{"session_id":"\#(session)","tool_name":"Edit","tool_input":{"file_path":"\#(path)"}}"#
            return await HarnessHookClient.reply(event: .pretool, payload: Data(payload.utf8), env: env, timeout: 30).json(.pretool) ?? ""
        }
        func tool(_ payload: String) async -> String {
            await PluginHookClient.toolOutput(hook: "claude-tool", payload: Data(payload.utf8), env: env, timeout: 30) ?? ""
        }
        func prompt(_ text: String) async -> String {
            await MemoryHookClient.output(event: .userPromptSubmit, prompt: text, env: env) ?? ""
        }
        func file(_ name: String) throws -> String {
            let url = repo.appendingPathComponent("Sources/\(name)")
            try "let x = 1\n".write(to: url, atomically: true, encoding: .utf8)
            return url.path
        }
        func engineEvents() async -> [MemoryEvent] {
            await d.router.memory.shadowRun?.value
            await d.router.memory.events.flush()
            return d.router.memory.events.read(since: .distantPast).filter { $0.type == .engine }
        }
    }

    /// `agent`: the stand-in's name (`claude`, `cursor-agent`): which agent the daemon takes the terminal for.
    private func withRig(agent: String = "claude", _ body: (Rig) async throws -> Void) async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try "let queue = 1\n".write(to: repo.appendingPathComponent("Sources/Queue.swift"), atomically: true, encoding: .utf8)
        // a stand-in named `claude`: both hooks answer only a claude terminal, and no real agent runs in a test
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("meh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: bin) }
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appendingPathComponent(agent)
        try "#!/bin/sh\nexec /bin/sh -i\n".write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        try await withDaemon { d, p in
            let r = try await send(p, Request(id: "a", token: d.adminToken, command: "admin.spawn",
                args: ["name": .string("E"), "preset": .string("custom"), "command": .string(claude.path), "cwd": .string(repo.path)]))
            guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
            let env = ["COLLIE_SOCKET": p.socket.path, "COLLIE_TERMINAL_ID": id, "COLLIE_TOKEN": try await tokenOf(d, id)]
            try await body(Rig(d: d, p: p, repo: repo, terminal: id, env: env))
        }
    }

    @Test func firstEditOfAFileBringsItsMemoryOnce() async throws {
        try await withRig { rig in
            _ = try await rig.save("envio", "Nunca bloquear o envio", body: "vale em Sources/Queue.swift")
            try await rig.mode("on")
            let file = rig.repo.appendingPathComponent("Sources/Queue.swift").path
            #expect(await rig.pretool(file).contains("Nunca bloquear o envio"))
            // a new memory for the same file: the file was already asked for in this session
            _ = try await rig.save("fila", "Nunca travar a fila", body: "vale em Sources/Queue.swift")
            #expect(await rig.pretool(file) == "")
            // another session asks again (what the terminal already got stays out), and so does another file
            let again = await rig.pretool(file, session: "s2")
            #expect(again.contains("Nunca travar a fila") && !again.contains("Nunca bloquear o envio"), "\(again)")
            _ = try await rig.save("outro", "Nunca apagar o outro", body: "vale em Sources/Other.swift")
            #expect(await rig.pretool(try rig.file("Other.swift")).contains("Nunca apagar o outro"))
        }
    }

    /// Cursor's first write of a file, through `cursor-tool` (its postToolUse): the memory once.
    @Test func cursorFirstWriteBringsItsMemoryOnce() async throws {
        try await withRig(agent: "cursor-agent") { rig in
            _ = try await rig.save("envio", "Nunca bloquear o envio", body: "vale em Sources/Queue.swift")
            try await rig.mode("on")
            let file = rig.repo.appendingPathComponent("Sources/Queue.swift").path
            let payload = Data(#"{"conversation_id":"c1","hook_event_name":"postToolUse","tool_name":"Write","tool_input":{"file_path":"\#(file)","content":"x"}}"#.utf8)
            let out = await PluginHookClient.cursorToolOutput(payload: payload, env: rig.env, timeout: 30) ?? ""
            #expect(out.contains("Nunca bloquear o envio"), "\(out)")
            #expect(await PluginHookClient.cursorToolOutput(payload: payload, env: rig.env, timeout: 30) ?? "" == "")
        }
    }

    @Test func failedCommandBringsThePitfallOnce() async throws {
        try await withRig { rig in
            _ = try await rig.save("sigpipe", "head fecha o pipe e o sort morre com Broken pipe")
            try await rig.mode("on")
            let payload = #"{"session_id":"s1","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"sort a | head"},"error":"sort: write failed: Broken pipe"}"#
            let out = await rig.tool(payload)
            #expect(out.contains("Broken pipe") && out.contains("PostToolUseFailure"), "\(out)")
            // a new pitfall for the same error: this command was already asked for in this session
            _ = try await rig.save("pipe", "Broken pipe no sort: use sort -o")
            #expect(await rig.tool(payload) == "")
            let other = payload.replacingOccurrences(of: "sort a | head", with: "sort b | head")
            #expect(await rig.tool(other).contains("sort -o"))
        }
    }

    /// Only a command that failed: not one that succeeded, nor one the user interrupted; a non-zero exit does.
    @Test func onlyAFailedCommandBringsMemory() async throws {
        try await withRig { rig in
            _ = try await rig.save("sigpipe", "head fecha o pipe e o sort morre com Broken pipe")
            try await rig.mode("on")
            func bash(_ event: String, _ response: String, interrupt: Bool = false) -> String {
                #"{"session_id":"s1","hook_event_name":"\#(event)","tool_name":"Bash","tool_input":{"command":"sort a | head"},"is_interrupt":\#(interrupt),"tool_response":\#(response)}"#
            }
            #expect(await rig.tool(bash("PostToolUse", #"{"exit_code":0,"stdout":"sort: Broken pipe"}"#)) == "")
            #expect(await rig.tool(bash("PostToolUseFailure", #"{"stderr":"sort: Broken pipe"}"#, interrupt: true)) == "")
            let out = await rig.tool(bash("PostToolUse", #"{"exit_code":1,"stderr":"sort: write failed: Broken pipe"}"#))
            #expect(out.contains("Broken pipe"), "\(out)")
        }
    }

    /// `on` at a prompt and at `memory.task`: the engine's memory reaches the agent, once.
    @Test func onDeliversAtPromptAndPull() async throws {
        try await withRig { rig in
            _ = try await rig.save("envio", "Nunca bloquear o envio da fila", body: "o envio bloqueia a fila")
            try await rig.mode("on")
            let prompt = await rig.prompt("por que o envio bloqueia na fila")
            #expect(prompt.contains("Nunca bloquear o envio da fila"), "\(prompt)")
            _ = try await rig.save("cache", "Nunca limpar o cache do portal", body: "o portal perde o cache")
            func pull() async throws -> String {
                let r = try await send(rig.p, Request(id: "t", terminalId: rig.terminal, token: rig.env["COLLIE_TOKEN"]!, command: "memory.task",
                                                      args: ["task": .string("limpar o cache do portal")]), timeoutSeconds: 60)
                guard r.ok, case .object(let o)? = r.result, case .string(let out)? = o["output"] else { throw ProtocolError(code: .internal, message: "\(r)") }
                return out
            }
            let first = try await pull()
            #expect(first.contains("Nunca limpar o cache do portal") && !first.contains("Nunca bloquear o envio"), "\(first)")
            #expect(try await !pull().contains("Nunca limpar o cache do portal"))
            await rig.d.router.memory.events.flush()
            let places = rig.d.router.memory.events.read(since: .distantPast).compactMap(\.where)
            #expect(places.contains("prompt") && places.contains("pull"), "\(places)")
        }
    }

    /// A loop reviewer gets nothing at an edit or a failure, and `shadow` computes nothing for it.
    @Test func reviewerGetsNothing() async throws {
        try await withRig { rig in
            _ = try await rig.save("envio", "Nunca bloquear o envio no Broken pipe", body: "vale em Sources/Queue.swift")
            await rig.d.router.markLoopReviewer(try #require(UUID(uuidString: rig.terminal)))
            let file = rig.repo.appendingPathComponent("Sources/Queue.swift").path
            let failure = #"{"session_id":"s1","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"x"},"error":"Broken pipe"}"#
            for mode in ["on", "shadow"] {
                try await rig.mode(mode)
                #expect(await !rig.pretool(file).contains("Nunca bloquear"))
                #expect(await !rig.tool(failure).contains("Nunca bloquear"))
            }
            #expect(await rig.engineEvents().isEmpty)
        }
    }

    /// A harness refusal goes as is in `on`: no context in its place, no memory text.
    @Test func harnessDenySurvivesTheEngine() async throws {
        try await withRig { rig in
            _ = try await rig.save("envio", "Nunca bloquear o envio", body: "vale em Sources/Queue.swift")
            try #"{"version":1,"harness":{"guardrails":{"protect":["Sources/**"]}}}"#
                .write(to: rig.repo.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
            for args in [["add", "collie-work.json"], ["commit", "-m", "harness"]] {
                #expect(try await GitRunner.run(args, in: rig.repo).status == 0)
            }
            try await rig.mode("on")
            let out = await rig.pretool(rig.repo.appendingPathComponent("Sources/Queue.swift").path)
            #expect(out.contains("\"deny\"") && !out.contains("Nunca bloquear"), "\(out)")
        }
    }

    /// "Memória no Cursor: Desligada" also silences the engine at a write.
    @Test func cursorMemoryOffGetsNothingAtAWrite() async throws {
        try await withRig(agent: "cursor-agent") { rig in
            _ = try await rig.save("envio", "Nunca bloquear o envio", body: "vale em Sources/Queue.swift")
            try await rig.mode("on")
            var settings = CollieSettings.load(rig.p.root)
            settings.cursorMemory = CursorMemoryMode.off.rawValue
            try settings.save(rig.p.root)
            let file = rig.repo.appendingPathComponent("Sources/Queue.swift").path
            let payload = Data(#"{"conversation_id":"c1","hook_event_name":"postToolUse","tool_name":"Write","tool_input":{"file_path":"\#(file)","content":"x"}}"#.utf8)
            #expect(await PluginHookClient.cursorToolOutput(payload: payload, env: rig.env, timeout: 30) ?? "" == "")
        }
    }

    /// `off` is today's path: nothing from the engine at an edit or a failure, and no `engine` event.
    @Test func offDeliversNothing() async throws {
        try await withRig { rig in
            _ = try await rig.save("envio", "Nunca bloquear o envio no Broken pipe", body: "vale em Sources/Queue.swift")
            try await rig.mode("off")
            #expect(await rig.pretool(rig.repo.appendingPathComponent("Sources/Queue.swift").path) == "")
            #expect(await rig.tool(#"{"session_id":"s1","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"x"},"error":"Broken pipe"}"#) == "")
            #expect(await rig.engineEvents().isEmpty)
        }
    }

    /// `shadow` at a prompt: the agent gets what `off` gives; the engine logs a `start` event with what it would give.
    @Test func shadowPromptGivesOffsTextAndLogsStart() async throws {
        let prompt = "por que o envio bloqueia na fila"
        func run(_ mode: String) async throws -> (out: String, events: [MemoryEvent], id: String) {
            var result: (String, [MemoryEvent], String) = ("", [], "")
            try await withRig { rig in
                let id = try await rig.save("envio", "Nunca bloquear o envio da fila", body: "o envio bloqueia a fila")
                try await rig.mode(mode)
                let json = (try? JSONSerialization.jsonObject(with: Data(await rig.prompt(prompt).utf8))) as? [String: Any]
                let out = (json?["hookSpecificOutput"] as? [String: Any])?["additionalContext"] as? String ?? ""   // keys in no set order
                result = (out.replacingOccurrences(of: String(id.prefix(8)), with: "ID"), await rig.engineEvents(), id)
            }
            return result
        }
        let off = try await run("off"), shadow = try await run("shadow")
        #expect(off.out.contains("Nunca bloquear o envio da fila"), "\(off.out)")
        #expect(shadow.out == off.out)
        #expect(shadow.events.map { $0.where } == ["start"], "\(shadow.events)")
        #expect(shadow.events.first?.ids?.map { $0.uuidString.lowercased() } == [shadow.id])
    }

    /// `shadow` hands the agent nothing at these moments and logs what it would have.
    @Test func shadowOnlyLogs() async throws {
        try await withRig { rig in
            try await rig.mode("shadow")
            let id = try await rig.save("envio", "Nunca bloquear o envio", body: "vale em Sources/Queue.swift")
            #expect(await rig.pretool(rig.repo.appendingPathComponent("Sources/Queue.swift").path) == "")
            await rig.d.router.memory.shadowRun?.value
            await rig.d.router.memory.events.flush()
            let logged = rig.d.router.memory.events.read(since: .distantPast).filter { $0.type == .engine }
            #expect(logged.map { $0.ids?.map { $0.uuidString.lowercased() } } == [[id]], "\(logged)")
        }
    }

    @Test func savedMemoryIsLinkedToTheSessionsLastFiveFiles() async throws {
        try await withRig { rig in
            try await rig.mode("shadow")
            for n in 1...6 {
                let path = rig.repo.appendingPathComponent("Sources/F\(n).swift").path
                _ = await rig.tool(#"{"session_id":"s1","hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"\#(path)"}}"#)
            }
            let id = try await rig.save("fila", "A fila perde ordem")
            _ = try await rig.admin("memory.engine", ["action": .string("sync")])
            let links = "\(try await rig.admin("memory.engine", ["action": .string("links"), "id": .string(id)]) ?? .null)"
            #expect(links.contains("Sources/F6.swift") && links.contains("Sources/F2.swift") && !links.contains("Sources/F1.swift"), "\(links)")
        }
    }

    /// The session's end takes its files along: a memory saved in the next one, before any edit, gets no link to them.
    @Test func savedAfterTheSessionEndsIsNotLinked() async throws {
        try await withRig { rig in
            let path = rig.repo.appendingPathComponent("Sources/Queue.swift").path
            _ = await rig.tool(#"{"session_id":"s1","hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"\#(path)"}}"#)
            let r = try await send(rig.p, Request(id: "w", terminalId: rig.terminal, token: rig.env["COLLIE_TOKEN"]!, command: "work.hook",
                                                  args: ["hook": .string("session-end"), "payload": .string(#"{"session_id":"s1"}"#)]))
            #expect(r.ok, "\(r)")
            let id = try await rig.save("fila", "A fila perde ordem")
            _ = try await rig.admin("memory.engine", ["action": .string("sync")])
            let links = "\(try await rig.admin("memory.engine", ["action": .string("links"), "id": .string(id)]) ?? .null)"
            #expect(!links.contains("Sources/Queue.swift"), "\(links)")
        }
    }
}
