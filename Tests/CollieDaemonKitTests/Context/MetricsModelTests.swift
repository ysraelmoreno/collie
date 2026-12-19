import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// FIX-F (watch 2 P9): Claude's hook payloads name the model (SessionStart when known, PreToolUse/PostToolUse, Stop); the
/// terminal records it, so the injected-token metrics carry it instead of `?`.
@Suite(.serialized) struct MetricsModelTests {
    @Test func theHookPayloadsModelIsReadAndVetted() {
        #expect(HookPayload.claudeModel(stdinJSON: Data(#"{"model":"claude-opus-5-5[1m]","source":"startup"}"#.utf8)) == "claude-opus-5-5[1m]")
        #expect(HookPayload.claudeModel(stdinJSON: Data(#"{"model":"opus; rm -rf /"}"#.utf8)) == nil)
        #expect(HookPayload.claudeModel(stdinJSON: Data(#"{"model":""}"#.utf8)) == nil)
        #expect(HookPayload.claudeModel(stdinJSON: Data("{}".utf8)) == nil && HookPayload.claudeModel(stdinJSON: Data("x".utf8)) == nil)
    }

    @Test func sessionStartAndToolHooksGiveTheMetricsTheirModel() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let r = try await UnixSocketClient.send(Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                                            args: ["name": .string("S"), "cwd": .string(repo.path), "preset": .string("shell")]),
                                                    to: p.socket, timeoutSeconds: 60)
            guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { Issue.record("\(r)"); return }
            let tok = try await tokenOf(d, id)
            func send(_ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
                try await UnixSocketClient.send(Request(id: "m", terminalId: id, token: tok, command: cmd, args: args), to: p.socket, timeoutSeconds: 60)
            }
            #expect(try await send("memory.hookContext", ["source": .string("startup"), "model": .string("claude-opus-5-5")]).ok)
            let lines = (try? String(contentsOf: p.root.appendingPathComponent("metrics/context.jsonl"), encoding: .utf8)) ?? ""
            let start = lines.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                .filter { $0["where"] as? String == "start" }
            #expect(!start.isEmpty && start.allSatisfy { $0["model"] as? String == "claude-opus-5-5" }, "\(lines)")
            #expect(try await send("work.hook", ["hook": .string("tool"), "payload": .string(#"{"model":"claude-sonnet-5-5","tool_name":"Bash"}"#)]).ok)
            #expect(await d.router.ws.terminals.first { $0.id == UUID(uuidString: id) }?.model == "claude-sonnet-5-5")
        }
    }
}
