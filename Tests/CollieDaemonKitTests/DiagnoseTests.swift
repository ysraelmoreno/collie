import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieScreen
import CollieTerminal
@testable import CollieDaemonKit

/// `collie diagnose`: the ask coordinator's part says why a terminal looks busy (tools running, in flight, queued).
@Suite struct DiagnoseTests {
    private func cursor(_ asks: AskCoordinator) async throws -> UUID {
        let rec = TerminalRecord(id: UUID(), name: "c", preset: .cursor, command: nil, cwd: "/tmp", isShepherd: false, paddockId: nil, projectRoot: nil)
        let sb = ScrollbackBuffer(spillURL: nil)
        let p = try PTYProcess(spec: LaunchSpec(executable: "/bin/sh", arguments: ["-c", "exec sleep 999"], environment: [:], cwd: "/tmp"), scrollback: sb)
        await asks.attach(rec, process: p, scrollback: sb)
        return rec.id
    }

    @Test func anIdleCursorShowsNothingInFlightAndNoTools() async throws {
        let asks = AskCoordinator(idleQuietSeconds: 1)
        let l = await asks.diagnosis(try await cursor(asks))
        #expect(l.contains { $0.hasPrefix("kind: cursor TUI") }, "\(l)")
        #expect(l.contains("in flight: none, queued: 0"), "\(l)")
        #expect(l.contains { $0.hasPrefix("tool running") && $0.contains("): false, started: never") }, "\(l)")
    }

    @Test func aToolWithoutItsPostShowsAsRunningAndAnUnknownTerminalSaysSo() async throws {
        let asks = AskCoordinator(idleQuietSeconds: 1)
        let id = try await cursor(asks)
        await asks.cursorTool(id, running: true)
        #expect(await asks.diagnosis(id).contains { $0.hasPrefix("tool running") && $0.contains("): true, started:") })
        await asks.cursorTool(id, running: false)
        #expect(await asks.diagnosis(id).contains { $0.hasPrefix("tool running") && $0.contains("): false, started: never") })
        #expect(await asks.diagnosis(UUID()).first?.contains("not attached") == true)
    }
}
