import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Ask Collie, ask-5: `admin.spawn` with `prompt` types the first task as `summon` does; a refused injection comes back
/// as `promptError` and the terminal stays open.
@Suite struct AskSpawnTests {
    private func spawn(_ d: Daemon, _ p: Paths, _ args: [String: JSONValue]) async throws -> [String: JSONValue] {
        var a: [String: JSONValue] = ["name": "w", "preset": "custom", "cwd": "/tmp"]
        a.merge(args) { $1 }
        let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: a), timeoutSeconds: 60)
        guard case .object(let o)? = r.result, case .string? = o["id"] else { Issue.record("\(r)"); return [:] }
        return o
    }

    @Test func spawnWithPromptDeliversIt() async throws {
        try await withDaemon { d, p in
            let o = try await spawn(d, p, ["command": "exec cat", "prompt": "task-for-ask-five"])
            guard case .string(let id)? = o["id"], let w = UUID(uuidString: id) else { return }
            #expect(o["promptError"] == nil, "\(o)")
            #expect(await onChange(d.changed) { await d.scrollbackText(w).contains("task-for-ask-five") })
        }
    }

    /// No prompt (or an empty one): nothing is typed, so a terminal that already exited reports no `promptError`.
    @Test func spawnWithoutPromptIsUnchanged() async throws {
        try await withDaemon { d, p in
            let o = try await spawn(d, p, ["command": "exit 3"])
            #expect(o["id"] != nil && o["promptError"] == nil, "\(o)")
            let e = try await spawn(d, p, ["name": "v", "command": "exit 3", "prompt": ""])
            #expect(e["id"] != nil && e["promptError"] == nil, "\(e)")
        }
    }

    @Test func refusedInjectionComesBackAsPromptError() async throws {
        try await withDaemon { d, p in
            let o = try await spawn(d, p, ["command": "exit 3", "prompt": "hi"])
            guard case .string(let e)? = o["promptError"] else { Issue.record("\(o)"); return }
            #expect(e.hasPrefix("notRunning"), "\(e)")
            #expect(o["id"] != nil)   // the spawn stands
        }
    }
}
