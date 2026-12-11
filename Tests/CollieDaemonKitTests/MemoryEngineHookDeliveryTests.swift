import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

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
        func pretool(_ path: String) async -> String {
            let payload = #"{"session_id":"s1","tool_name":"Edit","tool_input":{"file_path":"\#(path)"}}"#
            return await HarnessHookClient.reply(event: .pretool, payload: Data(payload.utf8), env: env, timeout: 30).json(.pretool) ?? ""
        }
        func tool(_ payload: String) async -> String {
            await PluginHookClient.toolOutput(hook: "claude-tool", payload: Data(payload.utf8), env: env, timeout: 30) ?? ""
        }
    }

    private func withRig(_ body: (Rig) async throws -> Void) async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try "let queue = 1\n".write(to: repo.appendingPathComponent("Sources/Queue.swift"), atomically: true, encoding: .utf8)
        // a stand-in named `claude`: both hooks answer only a claude terminal, and no real agent runs in a test
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("meh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: bin) }
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appendingPathComponent("claude")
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
            #expect(await rig.pretool(file) == "")
        }
    }

    @Test func failedCommandBringsThePitfallOnce() async throws {
        try await withRig { rig in
            _ = try await rig.save("sigpipe", "head fecha o pipe e o sort morre com Broken pipe")
            try await rig.mode("on")
            let payload = #"{"session_id":"s1","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"sort a | head"},"error":"sort: write failed: Broken pipe"}"#
            let out = await rig.tool(payload)
            #expect(out.contains("Broken pipe") && out.contains("PostToolUseFailure"), "\(out)")
            #expect(await rig.tool(payload) == "")
        }
    }

    /// `shadow` hands the agent nothing at these moments and logs what it would have.
    @Test func shadowOnlyLogs() async throws {
        try await withRig { rig in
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
}
