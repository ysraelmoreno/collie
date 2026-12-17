import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite struct FlowStateTests {
    private func tmp() -> URL { URL(fileURLWithPath: "/tmp/collie-flow-\(UUID().uuidString.prefix(8))/flows") }
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private func item(_ id: String, phase: FlowItemState.Phase = .waiting, step: String = "plan") -> FlowItemState {
        FlowItemState(id: id, flow: "feature", step: step, phase: phase, attempts: [:], loops: [:], bayId: nil, workId: nil, note: nil, events: [])
    }
    private func run(items: [FlowItemState], status: FlowRunState.Status = .running) -> FlowRunState {
        FlowRunState(flow: "feature", cwd: "/p", status: status, items: items, daily: ["2026-12-17": 2])
    }

    @Test func writesAndReadsBack() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let a = FlowState(dir: dir, now: { at })
        await a.load()
        await a.update("feature") { $0 = run(items: [item("1", phase: .passed, step: "build")]) }
        let b = FlowState(dir: dir, now: { at })
        await b.load()
        let got = try #require(await b.get("feature"))
        #expect(got.items.first?.step == "build" && got.items.first?.phase == .passed)
        #expect(got.daily == ["2026-12-17": 2] && got.cwd == "/p")
    }

    @Test func filesAreOwnerOnly() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FlowState(dir: dir, now: { at })
        await s.load()
        await s.update("feature") { $0 = run(items: []) }
        let file = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("state.json").path)[.posixPermissions] as? Int
        let folder = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        #expect(file == 0o600 && folder == 0o700)
    }

    @Test func eventsAreCappedPerItem() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FlowState(dir: dir, now: { at })
        await s.load()
        await s.update("feature") { r in
            r = run(items: [item("1")])
            for n in 0..<(FlowState.maxEvents + 100) { r.items[0].events.append(FlowEvent(at: at, text: "e\(n)")) }
        }
        let got = try #require(await s.get("feature")).items[0].events
        #expect(got.count == FlowState.maxEvents)
        #expect(got.first?.text == "e100" && got.last?.text == "e\(FlowState.maxEvents + 99)")
    }

    @Test func changedWakesOnChange() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FlowState(dir: dir, now: { at })
        await s.load()
        let before = await s.version("feature")
        async let seen = s.changed("feature", since: before)
        await s.update("feature") { $0 = run(items: []) }
        #expect(await seen > before)
        #expect(await s.changed("feature", since: before) > before)
    }

    @Test func changedEndsWhenCancelled() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FlowState(dir: dir, now: { at })
        await s.load()
        let before = await s.version("feature")
        let wait = Task { await s.changed("feature", since: before) }
        wait.cancel()
        #expect(await wait.value == before)
        #expect(await s.waiterCount == 0)
    }

    @Test func reconcileAsksForAllowAgain() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let a = FlowState(dir: dir, now: { at })
        await a.load()
        await a.update("feature") { $0 = run(items: [item("1", phase: .running), item("2", phase: .passed, step: "build"), item("3", phase: .human)]) }
        await a.update("paused") { $0 = FlowRunState(flow: "paused", cwd: "/p", status: .paused, items: [], daily: [:]) }
        let b = FlowState(dir: dir, now: { at })
        await b.load()
        await b.reconcile()
        let got = try #require(await b.get("feature"))
        #expect(got.status == .awaitingAllow)
        #expect(got.items.map(\.phase) == [.waiting, .passed, .human])
        #expect(got.items[0].step == "plan")
        #expect(try #require(await b.get("paused")).status == .paused)
    }

    @Test func reconcileKeepsBayAndWork() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let bay = UUID(), work = UUID()
        let a = FlowState(dir: dir, now: { at })
        await a.load()
        var it = item("1", phase: .running, step: "build")
        it.bayId = bay; it.workId = work; it.attempts = ["build": 2]; it.loops = ["decide->plan": 1]
        await a.update("feature") { $0 = run(items: [it]) }
        let b = FlowState(dir: dir, now: { at })
        await b.load()
        await b.reconcile()
        let got = try #require(await b.get("feature")).items[0]
        #expect(got.bayId == bay && got.workId == work && got.step == "build")
        #expect(got.attempts == ["build": 2] && got.loops == ["decide->plan": 1])
        #expect(got.events.last?.text == "restart")
    }

    @Test func corruptFileGoesToBackupAndStartsEmpty() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("state.json"))
        let at = epoch
        let s = FlowState(dir: dir, now: { at })
        await s.load()
        #expect(await s.get("feature") == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.contains { $0.hasPrefix("state.json.corrupt") })
        #expect(!names.contains("state.json"))
        await s.update("feature") { $0 = run(items: []) }
        #expect(await s.get("feature") != nil)
    }
}
