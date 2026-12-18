import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func work(_ id: String, needs: [String] = [], check: String? = nil, fail: FabFail? = nil) -> FabStep {
    FabStep(id: id, needs: needs, kind: .task(agent: "claude", spec: "\(id).md", scope: [], check: check, produces: nil, delegate: nil), onFail: fail)
}

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}

private struct Rig {
    let dir: URL, state: FabState, host: FabFakeHost, runner: FabRunner
    init() async {
        dir = URL(fileURLWithPath: "/tmp/collie-fabretry-\(UUID().uuidString.prefix(8))")
        state = FabState(dir: dir, now: { Date() })
        await state.load()
        host = FabFakeHost()
        runner = FabRunner(state: state, host: host, clock: ManualClock())
    }
    func settled(_ flow: String, _ ok: (FabRunState) -> Bool) async -> FabRunState {
        while true {
            let v = await state.version(flow)
            if let r = await state.get(flow), ok(r) { return r }
            _ = await state.changed(flow, since: v)
        }
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
    /// The deferred item of the tests: `plan` passes, `build`'s check fails once and the one-attempt budget defers it.
    func deferred(_ flow: String = "f", item: String = "i1") async -> FabRunState {
        let doc = FabDoc(name: "F", budget: FabBudget(attempts: 1),
                         steps: [work("plan"), work("build", needs: ["plan"], check: "make test", fail: FabFail(goto: "plan", max: .count(3)))])
        await host.checking("make test", [CheckOutcome(passed: false, output: "boom")])
        await runner.start(flow, doc: doc, cwd: "/p")
        await runner.add(flow, FabItem(id: item))
        return await settled(flow) { $0.items.first?.phase == .blocked }
    }
}

@Suite struct FabRetryTests {
    @Test func retryDeferredItemRunsAgainFromCursor() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let stuck = await r.deferred()
        #expect(stuck.items[0].cursor?.phase == .deferred)
        #expect(await r.host.tasks == ["i1/plan", "i1/build"])
        #expect(await r.runner.retry("f", "i1"))
        let s = await r.settled("f") { $0.items.first?.phase == .done }
        #expect(s.items[0].cursor?.phase == .done)
        #expect(await r.host.tasks == ["i1/plan", "i1/build", "i1/build"])
        #expect(s.items[0].events.contains { $0.text == "retry" })
        #expect(s.items[0].note == nil && s.items[0].failure == nil)
    }

    @Test func retryBlockedWithoutCursorStartsFresh() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.runner.start("f", doc: FabDoc(name: "F", steps: [work("plan"), work("build", needs: ["plan"])]), cwd: "/p")
        await r.state.update("f") { run in
            run.items.append(FabItemState(id: "i2", flow: "f", step: "", phase: .blocked, attempts: [:], loops: [:], note: "bay: no", events: [], item: FabItem(id: "i2")))
        }
        #expect(await r.runner.retry("f", "i2"))
        let s = await r.settled("f") { $0.items.first?.phase == .done }
        #expect(await r.host.tasks == ["i2/plan", "i2/build"])
        #expect(s.items[0].note == nil)
    }

    @Test func retryRefusesRunningAndDone() async throws {
        let r = await Rig(); defer { r.cleanup() }
        await r.runner.start("f", doc: FabDoc(name: "F", steps: [work("plan")]), cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        _ = await r.settled("f") { $0.items.first?.phase == .done }
        await r.state.update("f") { run in
            run.items.append(FabItemState(id: "i2", flow: "f", step: "", phase: .running, attempts: [:], loops: [:], events: [], item: FabItem(id: "i2")))
        }
        let before = await r.state.get("f")
        #expect(await r.runner.retry("f", "i1") == false)
        #expect(await r.runner.retry("f", "i2") == false)
        #expect(await r.runner.retry("f", "nobody") == false)
        #expect(await r.state.get("f") == before)
    }

    @Test func retryWhilePausedWaits() async throws {
        let r = await Rig(); defer { r.cleanup() }
        _ = await r.deferred()
        #expect(await r.runner.pause("f"))
        #expect(await r.runner.retry("f", "i1"))
        let waiting = await r.state.get("f")
        #expect(waiting?.items[0].phase == .waiting)
        #expect(await r.host.tasks == ["i1/plan", "i1/build"])
        #expect(await r.runner.resume(flow: "f"))
        let s = await r.settled("f") { $0.items.first?.phase == .done }
        #expect(s.items[0].cursor?.phase == .done)
        #expect(await r.host.tasks == ["i1/plan", "i1/build", "i1/build"])
    }

    @Test func commandRetryUnknownItemIsInvalidArgs() async throws {
        try await withDaemon { d, p in
            await d.router.fabEngine().start("g", doc: FabDoc(name: "G"), cwd: "/p")
            let r = try await admin(d, p, "fab.item.retry", ["id": .string("g"), "item": .string("nobody")])
            #expect(r.error?.code == .invalidArgs, "\(r)")
        }
    }

    @Test func commandRetryPutsAStuckItemBackAndSaysSo() async throws {
        try await withDaemon { d, p in
            await d.router.fabEngine().start("g", doc: FabDoc(name: "G"), cwd: "/p")
            await d.router.fabState.update("g") { run in
                run.status = .paused
                run.items.append(FabItemState(id: "i1", flow: "g", step: "", phase: .blocked, attempts: [:], loops: [:], events: [], item: FabItem(id: "i1")))
            }
            let r = try await admin(d, p, "fab.item.retry", ["id": .string("g"), "item": .string("i1")])
            #expect(r.ok, "\(r)")
            guard case .object(let o)? = r.result else { Issue.record("\(r)"); return }
            #expect(o["item"] == .string("i1") && o["phase"] == .string("waiting"), "\(o)")
            let again = try await admin(d, p, "fab.item.retry", ["id": .string("g"), "item": .string("i1")])
            #expect(again.error?.code == .invalidArgs, "\(again)")
        }
    }
}
