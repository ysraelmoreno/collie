import Testing
import Foundation
@testable import CollieCore

/// Fix plan FIX-A, state S5: what an attempt's prompt gets of the work's state.
@Suite struct AgentStateForTaskTests {
    @Test func keepsOnlyTheTasksFailuresAndDropsNext() {
        let s = AgentState(goal: "W — Task a", done: ["✓ Task c"],
                           failed: [.init(what: "Task a, attempt 1/3", why: "check failed"), .init(what: "Task ab, attempt 1/3", why: "other"),
                                    .init(what: "Task b, tentativa 2/3", why: "gate")],
                           next: "Task b", updatedAt: Date(timeIntervalSince1970: 1))
        let t = s.forTask("Task a")
        #expect(t.failed == [.init(what: "Task a, attempt 1/3", why: "check failed")])
        #expect(t.next.isEmpty && t.goal == s.goal && t.done == s.done)
        let text = t.render(lang: .en)
        #expect(!text.contains("Next:") && !text.contains("Task b") && text.contains("Task a, attempt 1/3"))
    }
}
