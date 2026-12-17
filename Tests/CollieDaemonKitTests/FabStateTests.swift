import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite struct FabStateTests {
    private func tmp() -> URL { URL(fileURLWithPath: "/tmp/collie-flow-\(UUID().uuidString.prefix(8))/flows") }
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private func item(_ id: String, phase: FabItemState.Phase = .waiting, step: String = "plan") -> FabItemState {
        FabItemState(id: id, flow: "feature", step: step, phase: phase, attempts: [:], loops: [:], bayId: nil, workId: nil, note: nil, events: [])
    }
    private func run(items: [FabItemState], status: FabRunState.Status = .running) -> FabRunState {
        FabRunState(flow: "feature", cwd: "/p", status: status, items: items, daily: ["2026-12-17": 2])
    }

    @Test func writesAndReadsBack() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let a = FabState(dir: dir, now: { at })
        await a.load()
        await a.update("feature") { $0 = run(items: [item("1", phase: .passed, step: "build")]) }
        let b = FabState(dir: dir, now: { at })
        await b.load()
        let got = try #require(await b.get("feature"))
        #expect(got.items.first?.step == "build" && got.items.first?.phase == .passed)
        #expect(got.daily == ["2026-12-17": 2] && got.cwd == "/p")
    }

    @Test func filesAreOwnerOnly() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FabState(dir: dir, now: { at })
        await s.load()
        await s.update("feature") { $0 = run(items: []) }
        let file = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("state.json").path)[.posixPermissions] as? Int
        let folder = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        #expect(file == 0o600 && folder == 0o700)
    }

    @Test func eventsAreCappedPerItem() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FabState(dir: dir, now: { at })
        await s.load()
        await s.update("feature") { r in
            r = run(items: [item("1")])
            for n in 0..<(FabState.maxEvents + 100) { r.items[0].events.append(FabEvent(at: at, text: "e\(n)")) }
        }
        let got = try #require(await s.get("feature")).items[0].events
        #expect(got.count == FabState.maxEvents)
        #expect(got.first?.text == "e100" && got.last?.text == "e\(FabState.maxEvents + 99)")
    }

    @Test func changedWakesOnChange() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FabState(dir: dir, now: { at })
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
        let s = FabState(dir: dir, now: { at })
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
        let a = FabState(dir: dir, now: { at })
        await a.load()
        await a.update("feature") { $0 = run(items: [item("1", phase: .running), item("2", phase: .passed, step: "build"), item("3", phase: .human)]) }
        await a.update("paused") { $0 = FabRunState(flow: "paused", cwd: "/p", status: .paused, items: [], daily: [:]) }
        let b = FabState(dir: dir, now: { at })
        await b.load()
        await b.reconcile()
        let got = try #require(await b.get("feature"))
        #expect(got.status == .awaitingAllow)
        #expect(got.items.map(\.phase) == [.waiting, .passed, .human])
        #expect(got.items[0].step == "plan")
        let paused = try #require(await b.get("paused"))
        #expect(paused.status == .awaitingAllow, "\(paused.status)")
    }

    @Test func mesmoIdEmDoisProjetosNaoColide() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FabState(dir: dir, now: { at })
        await s.load()
        let a = FabState.key("/a", "feature"), b = FabState.key("/b", "feature")
        #expect(a != b && FabState.id(of: a) == "feature" && FabState.id(of: "feature") == "feature")
        await s.update(a) { $0.cwd = "/a"; $0.status = .running; $0.items = [item("1", phase: .running)] }
        await s.update(b) { $0.cwd = "/b"; $0.status = .awaitingAllow }
        let ra = try #require(await s.get(a)), rb = try #require(await s.get(b))
        #expect(ra.cwd == "/a" && ra.status == .running && ra.items.count == 1, "\(ra)")
        #expect(rb.cwd == "/b" && rb.status == .awaitingAllow && rb.items.isEmpty, "\(rb)")
        #expect(ra.flow == "feature" && rb.flow == "feature")
        let keys = await s.keys(of: "feature")
        #expect(keys == [a, b].sorted(), "\(keys)")
        let again = FabState(dir: dir, now: { at })
        await again.load()
        let reread = await again.get(a)
        #expect(reread?.cwd == "/a", "\(String(describing: reread))")
    }

    @Test func estadoAntigoAdotadoPeloProjetoCerto() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FabState(dir: dir, now: { at })
        await s.load()
        await s.update("feature") { $0 = FabRunState(flow: "feature", cwd: "/a", status: .awaitingAllow, items: [item("1")], daily: [:]) }
        #expect(await s.adopt(cwd: "/b", flow: "feature") == FabState.key("/b", "feature"))
        #expect(await s.get("feature") != nil)
        let key = await s.adopt(cwd: "/a", flow: "feature")
        #expect(key == FabState.key("/a", "feature"))
        #expect(await s.get("feature") == nil)
        let moved = await s.get(key)
        #expect(moved?.items.map(\.id) == ["1"] && moved?.cwd == "/a", "\(String(describing: moved))")
        await s.update("live") { $0 = FabRunState(flow: "live", cwd: "/a", status: .running, items: [], daily: [:]) }
        #expect(await s.adopt(cwd: "/a", flow: "live") == FabState.key("/a", "live"))
        #expect(await s.get("live") != nil)
    }

    @Test func itensTerminadosSaoPodados() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FabState(dir: dir, now: { at })
        await s.load()
        let extra = 50
        await s.update("feature") { r in
            r = run(items: [item("vivo")])
            for n in 0..<(FabState.maxFinished + extra) { r.items.append(item("d\(n)", phase: n % 2 == 0 ? .done : .failed)) }
            r.seen = ["d0": "v1", "vivo": "v1"]
        }
        let got = try #require(await s.get("feature"))
        let finished = got.items.filter { [.done, .failed].contains($0.phase) }
        #expect(finished.count == FabState.maxFinished, "\(finished.count)")
        #expect(got.items.first?.id == "vivo")
        #expect(finished.first?.id == "d\(extra)" && finished.last?.id == "d\(FabState.maxFinished + extra - 1)")
        #expect(got.closed == (0..<extra).map { "d\($0)" }, "\(String(describing: got.closed))")
        #expect(got.seen == ["d0": "v1", "vivo": "v1"], "\(String(describing: got.seen))")
    }

    @Test func listaDeFechadosTemTetoESoltaOSeen() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let s = FabState(dir: dir, now: { at })
        await s.load()
        await s.update("feature") { r in
            r = run(items: [])
            r.closed = (0..<FabState.maxClosed).map { "old\($0)" }
            r.seen = ["old0": "v", "old1": "v"]
            for n in 0...FabState.maxFinished { r.items.append(item("d\(n)", phase: .done)) }
        }
        let got = try #require(await s.get("feature"))
        #expect(got.closed?.count == FabState.maxClosed, "\(String(describing: got.closed?.count))")
        #expect(got.closed?.first == "old1" && got.closed?.last == "d0", "\(String(describing: got.closed?.suffix(2)))")
        #expect(got.seen == ["old1": "v"], "\(String(describing: got.seen))")
    }

    @Test func reconcileKeepsBayAndWork() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let at = epoch
        let bay = UUID(), work = UUID()
        let a = FabState(dir: dir, now: { at })
        await a.load()
        var it = item("1", phase: .running, step: "build")
        it.bayId = bay; it.workId = work; it.attempts = ["build": 2]; it.loops = ["decide->plan": 1]
        await a.update("feature") { $0 = run(items: [it]) }
        let b = FabState(dir: dir, now: { at })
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
        let s = FabState(dir: dir, now: { at })
        await s.load()
        #expect(await s.get("feature") == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.contains { $0.hasPrefix("state.json.corrupt") })
        #expect(!names.contains("state.json"))
        await s.update("feature") { $0 = run(items: []) }
        #expect(await s.get("feature") != nil)
    }
}
