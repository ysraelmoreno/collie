import Foundation
import Testing
import CollieDevice
@testable import ColliePlugins

// de-1b: the iOS panel sends its touch live (down, at most one move per 16 ms, up). Named like the daemon's suite so
// `--filter SimHIDSessionTests` runs both.
struct SimHIDSessionTests {
    @Test func panelSendsDownMoveUpLive() {
        var t = SimLiveTouch()
        #expect(t.event(.down, CGPoint(x: 10, y: 20), at: 0) == [.touch(phase: .down, x: 10, y: 20)])
        #expect(t.event(.move, CGPoint(x: 10, y: 40), at: 0.02) == [.touch(phase: .move, x: 10, y: 40)])
        #expect(t.event(.up, CGPoint(x: 10, y: 50), at: 0.05) == [.touch(phase: .up, x: 10, y: 50)])
    }

    @Test func panelHoldsFastMovesAndSendsTheLastBeforeTheUp() {
        var t = SimLiveTouch()
        _ = t.event(.down, CGPoint(x: 0, y: 0), at: 0)
        #expect(t.event(.move, CGPoint(x: 0, y: 1), at: 0.005).isEmpty)
        #expect(t.event(.move, CGPoint(x: 0, y: 2), at: 0.010).isEmpty, "closer than 16 ms: held, the last wins")
        #expect(t.event(.up, CGPoint(x: 0, y: 3), at: 0.012) == [.touch(phase: .move, x: 0, y: 2), .touch(phase: .up, x: 0, y: 3)])
    }
}
