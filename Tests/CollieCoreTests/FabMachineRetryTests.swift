import Testing
import Foundation
@testable import CollieCore

private func task(_ id: String, needs: [String] = [], fail: FabFail? = nil) -> FabStep {
    FabStep(id: id, needs: needs, kind: .task(agent: "x", spec: "", scope: [], check: nil, produces: nil, delegate: nil), onFail: fail)
}

private func machine(_ steps: [FabStep], budget: FabBudget = FabBudget()) -> FabMachine {
    FabMachine(doc: FabDoc(name: "t", budget: budget, lanes: [], steps: steps))
}

private let input = FabItemInput(id: "i1")

@Suite struct FabMachineRetryTests {
    @Test func retryDeferredKeepsPassedAndRestartsNext() throws {
        let m = machine([task("plan"), task("build", needs: ["plan"])], budget: FabBudget(attempts: nil, minutes: 10))
        var (c, _) = m.start(item: input)
        (c, _) = m.step(c, .passed("plan"))
        #expect(c.stage["build"] == .run)
        (c, _) = m.step(c, .elapsed(10))
        #expect(c.phase == .deferred)
        let (r, fx) = try #require(m.retry(c))
        #expect(r.phase == .running)
        #expect(r.passed.contains("plan"))
        #expect(r.stage["build"] == .run)
        #expect(r.minutes == 0)
        #expect(r.blocked == nil)
        #expect(fx.contains(.runTask("build")))
        #expect(!fx.contains(.runTask("plan")))
    }

    @Test func retryFailedResetsLoops() throws {
        let fail = FabFail(goto: "a", max: .count(1), then: .stop)
        let m = machine([task("a"), task("b", needs: ["a"], fail: fail)])
        var (c, _) = m.start(item: input)
        (c, _) = m.step(c, .passed("a"))
        (c, _) = m.step(c, .failed("b", "x"))
        (c, _) = m.step(c, .passed("a"))
        (c, _) = m.step(c, .failed("b", "x"))
        #expect(c.phase == .failed)
        #expect(c.failures > 0)
        #expect(!c.loops.isEmpty)
        let (r, fx) = try #require(m.retry(c))
        #expect(r.phase == .running)
        #expect(r.loops.isEmpty)
        #expect(r.failures == 0)
        #expect(r.retries == nil)
        #expect(r.passed.contains("a"))
        #expect(fx.contains(.runTask("b")))
    }

    @Test func retryRunningIsNil() {
        let m = machine([task("a")])
        let (c, _) = m.start(item: input)
        #expect(m.retry(c) == nil)
    }

    @Test func retryDoneIsNil() {
        let m = machine([task("a")])
        var (c, _) = m.start(item: input)
        (c, _) = m.step(c, .passed("a"))
        #expect(c.phase == .done)
        #expect(m.retry(c) == nil)
    }
}
