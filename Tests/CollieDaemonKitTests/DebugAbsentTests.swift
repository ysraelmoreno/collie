#if !COLLIE_INTERNAL
import Testing
import Foundation
import CollieProtocol
@testable import CollieDaemonKit

private let collieBin = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent(".build/debug/collie").path

/// Debug Mode (#27) is internal: a build without COLLIE_INTERNAL (every distributed one) has no `debug.*` command, no
/// `collie debug` help line, and a daemon that knows none of them, whatever its environment says.
@Suite struct DebugAbsentTests {
    @Test func noDebugCommandsWithoutTheInternalFlag() async throws {
        #expect(!Commands.all.contains { $0.name.hasPrefix("debug.") })
        #expect(!Debug.enabledAtStart && Debug.begin("cmd.x") == nil)
        #expect(!MCPSchema.tools(shepherd: true).contains { if case .object(let o) = $0, case .string(let n)? = o["name"] { n.hasPrefix("debug_") } else { false } })
        try await withDaemon(configure: { $0.debug = true }) { d, p in   // even a config that asks for it
            let tid = UUID(), token = await d.router.auth.issue(for: tid)   // and a terminal's call (agent access is internal too)
            for c in Self.commands {
                for (terminal, tok) in [(nil, d.adminToken), (tid.uuidString, token)] as [(String?, String)] {
                    let r = try await send(p, Request(id: "c", terminalId: terminal, token: tok, command: c))
                    #expect(!r.ok && r.error?.message == "Unknown command '\(c)'", "\(r)")
                }
            }
        }
    }

    /// Every internal command name: a new one goes here (and into check-no-internal.sh's markers).
    static let commands = ["debug.status", "debug.top", "debug.spans", "debug.trace", "debug.samples", "debug.record", "debug.export", "debug.why", "debug.baseline"]

    @Test func helpHasNoDebugLines() throws {
        let pr = Process(), out = Pipe()
        pr.executableURL = URL(fileURLWithPath: collieBin); pr.arguments = ["help"]
        pr.environment = ["COLLIE_SOCKET": "/nonexistent"]
        pr.standardOutput = out; pr.standardError = Pipe()
        try pr.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        pr.waitUntilExit()
        #expect(pr.terminationStatus == 0 && text.contains("commands:"), "\(text.prefix(200))")
        #expect(!text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("debug ") })
    }
}
#endif
