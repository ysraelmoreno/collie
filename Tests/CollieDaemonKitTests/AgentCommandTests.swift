import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// ob-2: `agents.*` over the socket, with an installer on a fake PATH (only `claude`) and a runner that never spawns.
private func fakeInstaller() -> AgentInstaller {
    AgentInstaller(env: { ["PATH": "/fake/bin"] }, home: "/Users/x",
                   locate: { name, _ in name == "claude" ? "/fake/bin/claude" : nil },
                   runner: { _, args, _, _ in args == ["--version"] ? (0, "2.4.1 (Claude Code)\n") : (0, "ok") })
}

@Suite struct AgentCommandTests {
    @Test func statusAsAdminListsTheThreeAgents() async throws {
        try await withDaemon(configure: { $0.agentInstaller = fakeInstaller() }) { d, p in
            let r = try await send(p, Request(id: "a", token: d.adminToken, command: "agents.status"), timeoutSeconds: 30)
            guard case .object(let o)? = r.result, case .array(let items)? = o["items"] else { Issue.record("shape: \(r)"); return }
            #expect(items.count == 3)
            guard case .object(let first) = items[0] else { return }
            #expect(first["id"] == .string("claude") && first["state"] == .string("ok") && first["version"] == .string("2.4.1"))
            #expect(o["brew"] == .bool(false) && o["job"] == nil)
        }
    }

    @Test func installWithATerminalTokenIsRefused() async throws {
        try await withDaemon(configure: { $0.agentInstaller = fakeInstaller() }) { d, p in
            let t = try await spawn(d, p, "W")
            let tok = try await tokenOf(d, t.id)
            for c in ["agents.status", "agents.install", "agents.cancel", "agents.which"] {
                let asTerminal = try await send(p, Request(id: "t", terminalId: t.id, token: tok, command: c,
                                                           args: ["id": .string("codex"), "bin": .string("codex")]))
                #expect(asTerminal.error?.code == .unauthorized, "\(c)")
            }
        }
    }

    @Test func whichAndBadArgsAsAdmin() async throws {
        try await withDaemon(configure: { $0.agentInstaller = fakeInstaller() }) { d, p in
            let ok = try await send(p, Request(id: "w", token: d.adminToken, command: "agents.which", args: ["bin": .string("claude")]))
            guard case .object(let o)? = ok.result else { Issue.record("shape: \(ok)"); return }
            #expect(o["found"] == .bool(true) && o["path"] == .string("/fake/bin/claude"))
            let bad = try await send(p, Request(id: "b", token: d.adminToken, command: "agents.which", args: ["bin": .string("../x")]))
            #expect(bad.error?.code == .invalidArgs)
            let unknown = try await send(p, Request(id: "u", token: d.adminToken, command: "agents.install", args: ["id": .string("rm -rf /")]))
            #expect(unknown.error?.code == .invalidArgs)
        }
    }
}
