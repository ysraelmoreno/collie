import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// cursor-agent 2026.12.15 loads neither the plugin rule nor sessionStart's `additional_context`; the MCP `instructions`
/// (`memory.mcp-profile`'s orientation) arrive. A Cursor Shepherd's carry the whole delegation; the orientation itself stays
/// under its cap.
@Suite(.serialized) struct CursorShepherdOrientationTests {
    private static let ps = ["design", "browser", "device"].flatMap { id in (1...20).map { (name: "\(id)-" + String(repeating: "x", count: 60) + "\($0)", pluginId: id) } }
    private static let lot = (name: String(repeating: "L", count: 64), goal: String(repeating: "objetivo ", count: 60))

    private func text(shepherd: Bool = true, agent: String = "cursor", paddock: String? = nil, peers: [String] = [], tight: Bool = false) -> String {
        tight ? CollieOrientation.text(terminal: "Ana", isShepherd: shepherd, paddock: String(repeating: "f", count: 80), peers: (1...20).map { "peer\($0)" },
                                       panels: Self.ps, lot: Self.lot, morePanels: true, agent: agent, memoryTask: true)
            : CollieOrientation.text(terminal: "Ana", isShepherd: shepherd, paddock: paddock, peers: peers, panels: [], agent: agent)
    }

    @Test func theBlockKeepsEveryStep() {
        let b = CollieOrientation.cursorDelegate
        for step in ["open a terminal/agent", "collie summon <name> (no --preset)", "the whole task", "collie ask <name> \"<task>\" --no-wait",
                     "Don't do the work yourself", "no shell commands or file reads", "no own subagents", "end your turn",
                     "the reply arrives as a message", "only summon, ask, check, review, report"] {
            #expect(b.contains(step), "\(step)")
        }
    }

    /// The orientation keeps its cap and its forms (the Loop line, the names); the block follows it, once.
    @Test func aCursorShepherdGetsItAfterAnOrientationUnderTheCap() {
        for o in [text(), text(paddock: "collie", peers: ["Bob"]), text(tight: true)] {
            #expect(o.count <= CollieOrientation.limit && !o.contains("open a terminal/agent"), "\(o.count)\n\(o)")
            let mcp = CollieOrientation.mcpOrientation(o, isShepherd: true, agent: "cursor")
            #expect(mcp == o + "\n" + CollieOrientation.cursorDelegate)
        }
    }

    @Test func noOneElseGetsIt() {
        for (o, shepherd, agent) in [(text(shepherd: false), false, "cursor"), (text(agent: "claude"), true, "claude"),
                                     (text(agent: "codex"), true, "codex")] {
            #expect(CollieOrientation.mcpOrientation(o, isShepherd: shepherd, agent: agent) == o)
        }
    }

    /// End to end: `memory.mcp-profile` for a Cursor Shepherd carries the block; for a plain Cursor it does not.
    @Test func theProfileOfACursorShepherdCarriesIt() async throws {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("cur-shep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        let exe = bin.appendingPathComponent("cursor-agent")
        try "#!/bin/sh\necho T=$COLLIE_TOKEN\nexec sleep 120\n".write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        try await withDaemon { d, p in
            func orientation(_ name: String, shepherd: Bool) async throws -> String? {
                let r = try await UnixSocketClient.send(Request(id: "s", token: d.adminToken, command: "admin.spawn", args: [
                    "name": .string(name), "preset": .string("custom"), "command": .string(exe.path), "cwd": .string("/tmp"),
                    "shepherd": .bool(shepherd)]), to: p.socket, timeoutSeconds: 60)
                guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { Issue.record("\(r)"); return nil }
                let token = try await tokenOf(d, id, echo: false)
                let m = try await UnixSocketClient.send(Request(id: "m", terminalId: id, token: token, command: "memory.mcp-profile"),
                                                        to: p.socket, timeoutSeconds: 60)
                guard case .object(let po)? = m.result, case .string(let s)? = po["orientation"] else { Issue.record("\(m)"); return nil }
                return s
            }
            let shep = try #require(try await orientation("S", shepherd: true))
            #expect(shep.hasSuffix("\n" + CollieOrientation.cursorDelegate), "\(shep)")
            let plain = try #require(try await orientation("C", shepherd: false))
            #expect(!plain.contains("open a terminal/agent"), "\(plain)")
        }
    }
}
