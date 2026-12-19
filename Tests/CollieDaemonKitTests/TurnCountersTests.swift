import Foundation
import Testing
@testable import CollieDaemonKit

@Suite struct TurnCountersTests {
    @Test func countsTurnsAndToolsPerTerminal() {
        var c = TurnCounters(enabled: true)
        let a = UUID(), b = UUID()
        c.turnEnded(a); c.turnEnded(a); c.toolCalled(a); c.toolCalled(b)
        #expect(c.turns(a) == 2); #expect(c.tools(a) == 1)
        #expect(c.turns(b) == 0); #expect(c.tools(b) == 1)
    }

    @Test func resetZeroesOneTerminal() {
        var c = TurnCounters(enabled: true)
        let a = UUID(), b = UUID()
        c.turnEnded(a); c.toolCalled(a); c.turnEnded(b)
        c.reset(terminal: a)
        #expect(c.turns(a) == 0); #expect(c.tools(a) == 0); #expect(c.turns(b) == 1)
    }

    @Test func cursorCountsPreNotPost() {
        var c = TurnCounters(enabled: true)
        let t = UUID()
        c.cursorTool(t, phase: .pre); c.cursorTool(t, phase: .post)   // one pair = one call
        c.cursorTool(t, phase: .pre)                                  // a pre with no post still counts once
        #expect(c.tools(t) == 2)
    }

    @Test func disabledCountsNothing() {
        var c = TurnCounters(enabled: false)
        let t = UUID()
        c.turnEnded(t); c.toolCalled(t); c.cursorTool(t, phase: .pre)
        #expect(c.turns(t) == 0); #expect(c.tools(t) == 0)
    }
}
