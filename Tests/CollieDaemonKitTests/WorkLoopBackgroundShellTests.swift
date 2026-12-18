import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A loop turn that ended while a background shell runs is not judged: the loop waits for the shell, then tells the
/// agent to carry on; a shell stuck too long ends the turn as an environment failure (`timeout…`).
@Suite struct WorkLoopBackgroundShellTests {
    private func talk(_ r: LoopRig, _ name: String, timeout: Duration = .seconds(30)) async -> AttemptMachine.Event {
        let agent = await r.host.registerTerminal(name)
        return await r.loop.talk(agent, "faça a tarefa", timeout, work: r.work)
    }

    @Test func turnWithShellWaitsThenReasks() async throws {
        let r = try await LoopRig([WorkTask(id: "a", title: "A", check: "true")]); defer { r.cleanup() }
        await r.host.setShells("w", [1, 1, 0])
        let e = await talk(r, "w")
        #expect(e == .turnEnded(source: .hook))
        #expect(await r.host.shellReasks["w"] == 1)
    }

    @Test func turnWithoutShellUnchanged() async throws {
        let r = try await LoopRig([WorkTask(id: "a", title: "A", check: "true")]); defer { r.cleanup() }
        let e = await talk(r, "w")
        #expect(e == .turnEnded(source: .hook))
        #expect(await r.host.shellReasks["w"] == nil)
    }

    @Test func stuckShellIsTimeout() async throws {
        let r = try await LoopRig([WorkTask(id: "a", title: "A", check: "true")], shellStuck: .milliseconds(80)); defer { r.cleanup() }
        await r.host.setShells("w", Array(repeating: 1, count: 100_000))
        guard case .turnTimedOut(let detail) = await talk(r, "w") else { Issue.record("not a timeout"); return }
        #expect(detail.hasPrefix("timeout"))
        #expect(await r.host.shellReasks["w"] == nil)
    }

    @Test func waitingNeverPassesTheTurnTimeout() async throws {
        let r = try await LoopRig([WorkTask(id: "a", title: "A", check: "true")]); defer { r.cleanup() }
        await r.host.setShells("w", Array(repeating: 1, count: 100_000))
        guard case .turnTimedOut(let detail) = await talk(r, "w", timeout: .milliseconds(80)) else { Issue.record("not a timeout"); return }
        #expect(detail.hasPrefix("timeout"))
    }

    @Test func reasksCapped() async throws {
        let r = try await LoopRig([WorkTask(id: "a", title: "A", check: "true")]); defer { r.cleanup() }
        // every re-ask ends with a new shell: 1 (turn), 0 (done) / 1, 0 / 1, 0 / 1 (not waited: the cap)
        await r.host.setShells("w", [1, 0, 1, 0, 1, 0, 1, 1, 1])
        let e = await talk(r, "w")
        #expect(e == .turnEnded(source: .hook))
        #expect(await r.host.shellReasks["w"] == WorkLoop.shellReasks)
    }
}
