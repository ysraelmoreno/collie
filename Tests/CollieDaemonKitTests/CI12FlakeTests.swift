import Testing
@testable import CollieDaemonKit

/// c12-2 (docs/superpowers/specs/ci-12/c12-2.md): the waits of `WorkAssistantTests.assistantQueueBounded` are bounded,
/// so a condition that never comes records the failure and ends the test instead of holding the CI shard for 1800 s.
@Suite struct CI12FlakeTests {
    @Test func queueWaitEndsWhenNothingIsQueued() async {
        let clock = ManualClock(), m = FakeModel(.slow, clock: clock)
        let a = WorkAssistant(model: m, clock: clock)   // nobody asks: the queue never fills
        var ok = true
        await withKnownIssue { ok = await waitQueued(3, a, m, clock, limit: 1_000) }
        #expect(!ok)
    }

    @Test func runningWaitEndsWhenTheCallNeverComes() async {
        let clock = ManualClock(), m = FakeModel(.slow, clock: clock)
        let a = WorkAssistant(model: m, clock: clock)
        var ok = true
        await withKnownIssue { ok = await waitRunning(2, a, m, clock, limit: 1_000) }
        #expect(!ok)
    }

    @Test func sleeperWaitEndsWhenNobodySleeps() async {
        let clock = ManualClock()
        var ok = true
        await withKnownIssue { ok = await clock.waitForSleepers(1, limit: 1_000) }
        #expect(!ok)
    }

    @Test func boundedSpinPassesWhenTheConditionComes() async {
        var n = 0
        #expect(await spinBounded("n >= 3", limit: 10) { n += 1; return n >= 3 })
    }
}
