import Testing
import Foundation
import Synchronization
import CollieCore
@testable import CollieDaemonKit

private typealias M = AttemptMachine

/// The fakes' rotation: true once for the roots registered here (the root is taken out on the first answer).
let rotateOnceRoots = Mutex<Set<String>>([])
extension LoopFakeHost {
    func rotation(_ agent: UUID, task: String) async -> Bool { rotateOnceRoots.withLock { $0.remove(root.path) != nil } }
}

private func task(_ id: String, _ check: String) -> WorkTask { WorkTask(id: id, title: "Task \(id)", check: check) }

/// D8: a loop agent's turn ended with no commit and its context asks for a rotation: the same attempt goes on with a
/// fresh agent, not counted (the state was written by `loopRotation` first).
@Suite struct LoopRotationTests {
    /// A turn ended by hook with no commit, the agent still there.
    private func waiting() -> M.State {
        var s = M.State(task: "a", n: 1, tries: 3, hasGate: false, before: "c0")
        for e: M.Event in [.started, .summoned(UUID()), .turnEnded(source: .hook)] { s = M.reduce(s, e).0 }
        return s
    }

    @Test func theWaitAsksForTheRotationFirst() {
        let s = waiting(), (next, fx) = M.reduce(s, .waitExpired)
        #expect(fx == [.checkRotation] && next == s)
        #expect(M.Effect.checkRotation.answers)
    }

    @Test func noRotationNudgesAsBefore() {
        let (next, fx) = M.reduce(waiting(), .rotationChecked(false))
        #expect(fx == [.nudge] && next.phase == .turn && next.nudged && !next.nudgeable)
    }

    @Test func aRotationSummonsAFreshAgentForTheSameAttempt() {
        let s = waiting(), (next, fx) = M.reduce(s, .rotationChecked(true))
        #expect(fx == [.journal(.rotated, nil), .dismiss, .journal(.agentDismissed, nil), .summon])
        #expect(next.phase == .summoning && next.agent == nil && !next.nudged && !next.nudgeable)
        #expect(next.promptRetries == s.promptRetries && next.n == s.n && next.facts == s.facts)
    }

    @Test func theLoopRotatesOnceAndTheFreshAgentFinishesTheAttempt() async throws {
        let r = try await LoopRig([task("a", "test -f done.txt")], tries: 2); defer { r.cleanup() }
        rotateOnceRoots.withLock { _ = $0.insert(r.host.root.path) }
        defer { rotateOnceRoots.withLock { _ = $0.remove(r.host.root.path) } }
        let asks = Mutex(0)
        await r.host.set("w-task-a-t1", LoopScript(act: { d in
            // the first agent leaves no commit; the fresh one commits
            if asks.withLock({ $0 += 1; return $0 }) == 2 { try await commit("done.txt", "ok\n", in: d) }
        }))
        #expect(await r.run() == .finished)
        let w = try await r.get()
        #expect(w.tasks[0].state == .done && w.tasks[0].tries == 1)
        let kinds = (w.loop?.events ?? []).map(\.kind)
        #expect(kinds.filter { $0 == .rotated }.count == 1 && !kinds.contains(.promptRetry) && !kinds.contains(.nudged), "\(kinds)")
        #expect(await r.host.dismissed == ["w-task-a-t1", "w-task-a-t1"])
        #expect(w.loop?.used == 1)
    }
}
