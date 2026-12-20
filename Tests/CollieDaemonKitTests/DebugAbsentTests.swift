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
        try await withDaemon(configure: { $0.debug = true }) { d, p in   // even a config that asks for it
            for c in ["debug.status", "debug.top", "debug.spans", "debug.trace", "debug.samples", "debug.record", "debug.export"] {
                let r = try await send(p, Request(id: "c", token: d.adminToken, command: c))
                #expect(!r.ok && r.error?.message == "Unknown command '\(c)'", "\(r)")
            }
        }
    }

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
