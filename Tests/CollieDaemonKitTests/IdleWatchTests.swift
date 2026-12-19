import Testing
import Foundation
@testable import CollieDaemonKit

/// A leashed agent outside a loop that ends its turn on a background shell is woken, never left idle for hours.
@Suite struct IdleWatchTests {
    private let a = UUID(), b = UUID()
    private let t0 = ContinuousClock.now

    private func idle(_ id: UUID, shells: Int, inLoop: Bool = false) -> IdleWatch.Seen {
        .init(id: id, working: false, shells: shells, inLoop: inLoop)
    }
    private func at(_ s: Int) -> ContinuousClock.Instant { t0.advanced(by: .seconds(s)) }

    @Test func shellEndsWhileIdleNudgesOnce() {
        var w = IdleWatch()
        #expect(w.tick(now: at(0), agents: [idle(a, shells: 1)]).isEmpty)
        #expect(w.tick(now: at(30), agents: [idle(a, shells: 0)]).isEmpty)   // just ended: it may wake by itself
        #expect(w.tick(now: at(60), agents: [idle(a, shells: 0)]).isEmpty)   // 30 s after: not yet
        #expect(w.tick(now: at(90), agents: [idle(a, shells: 0)]) == [.nudgeDone(a)])
        #expect(w.tick(now: at(120), agents: [idle(a, shells: 0)]).isEmpty)
        #expect(w.tick(now: at(600), agents: [idle(a, shells: 0)]).isEmpty)
    }

    @Test func shellEndsAndAgentWakesNoNudge() {
        var w = IdleWatch()
        _ = w.tick(now: at(0), agents: [idle(a, shells: 1)])
        _ = w.tick(now: at(30), agents: [idle(a, shells: 0)])
        #expect(w.tick(now: at(60), agents: [.init(id: a, working: true, shells: 0, inLoop: false)]).isEmpty)
        #expect(w.tick(now: at(200), agents: [idle(a, shells: 0)]).isEmpty)
    }

    @Test func stuckTwentyMinutesNudges() {
        var w = IdleWatch()
        #expect(w.tick(now: at(0), agents: [idle(a, shells: 1)]).isEmpty)
        #expect(w.tick(now: at(1199), agents: [idle(a, shells: 1)]).isEmpty)
        #expect(w.tick(now: at(1200), agents: [idle(a, shells: 1)]) == [.nudgeStuck(a)])
        #expect(w.tick(now: at(1230), agents: [idle(a, shells: 1)]).isEmpty)
    }

    @Test func secondStuckThenShepherdOnce() {
        var w = IdleWatch()
        _ = w.tick(now: at(0), agents: [idle(a, shells: 1)])
        #expect(w.tick(now: at(1200), agents: [idle(a, shells: 1)]) == [.nudgeStuck(a)])
        #expect(w.tick(now: at(2400), agents: [idle(a, shells: 1)]) == [.nudgeStuck(a), .tellShepherd(a, minutes: 40)])
        #expect(w.tick(now: at(3600), agents: [idle(a, shells: 1)]).isEmpty)   // two nudges at most, one report
        #expect(w.tick(now: at(7200), agents: [idle(a, shells: 1)]).isEmpty)
    }

    @Test func workingNeverNudged() {
        var w = IdleWatch()
        let busy = IdleWatch.Seen(id: a, working: true, shells: 1, inLoop: false)
        for s in stride(from: 0, through: 7200, by: 600) { #expect(w.tick(now: at(s), agents: [busy]).isEmpty) }
    }

    @Test func workingAgainResetsTheEpisode() {
        var w = IdleWatch()
        _ = w.tick(now: at(0), agents: [idle(a, shells: 1)])
        _ = w.tick(now: at(1000), agents: [.init(id: a, working: true, shells: 1, inLoop: false)])
        #expect(w.tick(now: at(1300), agents: [idle(a, shells: 1)]).isEmpty)   // 20 min counted from going idle again
        #expect(w.tick(now: at(2500), agents: [idle(a, shells: 1)]) == [.nudgeStuck(a)])
    }

    @Test func inLoopSkipped() {
        var w = IdleWatch()
        #expect(w.tick(now: at(0), agents: [idle(a, shells: 1, inLoop: true)]).isEmpty)
        #expect(w.tick(now: at(3000), agents: [idle(a, shells: 1, inLoop: true)]).isEmpty)
        _ = w.tick(now: at(3010), agents: [idle(b, shells: 1, inLoop: true)])
        #expect(w.tick(now: at(3100), agents: [idle(b, shells: 0, inLoop: true)]).isEmpty)
        #expect(w.tick(now: at(3200), agents: [idle(b, shells: 0, inLoop: true)]).isEmpty)
    }

    @Test func goneAgentDropped() {
        var w = IdleWatch()
        _ = w.tick(now: at(0), agents: [idle(a, shells: 1)])
        #expect(w.tick(now: at(1000), agents: []).isEmpty)   // dismissed: no entry, no notice
        #expect(w.tick(now: at(1300), agents: [idle(a, shells: 1)]).isEmpty)   // a new episode: counted from here
        #expect(w.tick(now: at(2400), agents: [idle(a, shells: 1)]).isEmpty)
        #expect(w.tick(now: at(2500), agents: [idle(a, shells: 1)]) == [.nudgeStuck(a)])
    }
}
