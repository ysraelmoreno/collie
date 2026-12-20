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

    private func settle(_ r: LoopRig, _ agent: UUID, _ clock: HandClock) async throws -> (event: AttemptMachine.Event, note: String?)? {
        try await WorkLoop.settleShells(agent, first: .hook, host: r.host, poll: .seconds(15), stuck: WorkLoop.shellStuck,
                                        timeout: .seconds(900), since: clock.start, clock: clock.shell)
    }

    // #26: a footer that never clears (Claude keeps a finished shell listed) and a quiet screen: one re-ask, then the
    // turn ends, far from the turn's deadline. A clock moved by hand: no real wait.
    @Test func quietFooterReasksOnceThenEnds() async throws {
        let r = try await LoopRig([WorkTask(id: "a", title: "A", check: "true")]); defer { r.cleanup() }
        let agent = await r.host.registerTerminal("w"), clock = HandClock()
        await r.host.setShells("w", Array(repeating: 1, count: 10_000))
        await r.host.setScreen("w", ["done", "\u{1B}[2m  ⏵⏵ auto mode on · 1 shell · ↓ to manage\u{07}"])
        let settled = try await settle(r, agent, clock)
        #expect(settled?.event == .turnEnded(source: .hook))
        #expect(await r.host.shellReasks["w"] == 1)
        #expect(clock.elapsed < .seconds(200))
        let note = try #require(settled?.note)
        #expect(note.contains("footer 1: \"⏵⏵ auto mode on · 1 shell · ↓ to manage\""), "\(note)")
        #expect(note.contains("re-asked once") && !note.contains("\u{1B}") && !note.contains("done"), "\(note)")
    }

    // #26: a long build keeps changing the screen: it stays covered past the quiet window (no re-ask while it runs).
    @Test func changingScreenKeepsWaiting() async throws {
        let r = try await LoopRig([WorkTask(id: "a", title: "A", check: "true")]); defer { r.cleanup() }
        let agent = await r.host.registerTerminal("w"), clock = HandClock()
        await r.host.setShells("w", Array(repeating: 1, count: 15) + [0])
        await r.host.setChangingScreen("w")
        let settled = try await settle(r, agent, clock)
        #expect(settled?.event == .turnEnded(source: .hook))
        #expect(await r.host.shellReasks["w"] == 1)
        #expect(clock.elapsed > WorkLoop.shellQuiet)
        #expect(settled?.note?.contains("footer cleared") == true, "\(settled?.note ?? "")")
    }

    // #26: still changing at `shellStuck`: the cap fires, before the turn's deadline.
    @Test func stuckCapFiresBeforeDeadline() async throws {
        let r = try await LoopRig([WorkTask(id: "a", title: "A", check: "true")]); defer { r.cleanup() }
        let agent = await r.host.registerTerminal("w"), clock = HandClock()
        await r.host.setShells("w", Array(repeating: 1, count: 10_000))
        await r.host.setChangingScreen("w")
        let settled = try await settle(r, agent, clock)
        #expect(settled?.event == .turnTimedOut(WorkLoop.shellTimeoutDetail))
        #expect(await r.host.shellReasks["w"] == nil)
        #expect(clock.elapsed >= WorkLoop.shellStuck && clock.elapsed < .seconds(900))
        #expect(settled?.note?.contains("stuck 300s") == true, "\(settled?.note ?? "")")
    }

    // #26: a shell wait is journaled on every turn of the attempt (the ask's, the nudge's, the pre-check nudge's), not
    // only the first one
    @Test func everyTurnsShellWaitIsJournaled() async throws {
        let r = try await LoopRig([WorkTask(id: "a", title: "A", check: "test -f done.txt")], precheck: "test -f pre.txt"); defer { r.cleanup() }
        await r.host.set("w-a-t1", LoopScript(nudged: { try await commit("done.txt", "ok\n", in: $0) },
                                                   prechecked: { try await commit("pre.txt", "ok\n", in: $0) }))
        await r.host.setShells("w-a-t1", [1, 0, 0, 1, 0, 0, 1, 0, 0])   // each turn: a shell, cleared, none after the re-ask
        #expect(await r.run() == .finished)
        let events = try await r.get().loop?.events ?? [], waits = events.filter { $0.kind == .shellWaited }
        #expect(waits.count == 3 && waits.allSatisfy { $0.attempt == 1 && $0.task == "a" }, "\(events.map { "\($0.kind) \($0.detail ?? "")" })")
        #expect(WorkLoop.shellWaitsMax == 3)
    }

    // #26: the agent's own input box (a line starting with the prompt marker) is no footer: "I typed 1 shell" counts no
    // shell and is never the journal's footer line
    @Test func inputBoxIsNoFooter() {
        let footer = "  ⏵⏵ accept edits on · 1 shell · ↓ to manage"
        #expect(AskCoordinator.backgroundShells(["❯ I typed 1 shell", "  ? for shortcuts"]) == 0)
        #expect(AskCoordinator.backgroundShells(["│ > run 2 shells please            │"]) == 0)
        #expect(AskCoordinator.backgroundShells(["> 3 shells"]) == 0)
        #expect(AskCoordinator.backgroundShells([footer]) == 1)
        #expect(WorkLoop.shellFooter([footer, "❯ I typed 1 shell"]) == footer.trimmingCharacters(in: .whitespaces))
    }

    @Test func constants() {
        #expect(WorkLoop.shellStuck == .seconds(300) && WorkLoop.shellQuiet == .seconds(120))
        #expect(WorkLoop.shellQuiet < WorkLoop.shellStuck && WorkLoop.shellStuck < .seconds(900))   // 900 s: the default turn
    }
}

/// A clock moved by each nap, never by real time.
private final class HandClock: @unchecked Sendable {
    let start = ContinuousClock.now
    private let lock = NSLock()
    private var off = Duration.zero
    var elapsed: Duration { lock.lock(); defer { lock.unlock() }; return off }
    func advance(_ d: Duration) { lock.lock(); off += d; lock.unlock() }
    var shell: WorkLoop.ShellClock {
        WorkLoop.ShellClock(now: { [self] in start.advanced(by: elapsed) }, nap: { [self] d in advance(d) })
    }
}
