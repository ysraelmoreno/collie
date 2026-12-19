#if COLLIE_INTERNAL   // Debug Mode is internal: COLLIE_INTERNAL=1 scripts/dev/test-filter.sh DebugRecorderTests
import Testing
import Foundation
import Synchronization
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Debug Mode (#27): the probes' recorder (a local one, never `Debug.shared`) and the sampler, with injected clocks
/// and sources.
private final class FakeClock: Sendable {
    let t = Mutex<UInt64>(1_000)
    func advance(_ ns: UInt64) { t.withLock { $0 += ns } }
    var now: @Sendable () -> UInt64 { { [self] in t.withLock { $0 } } }
}

@Suite struct DebugRecorderTests {
    @Test func offRecordsNothingAndNeverRunsTheFields() async {
        let r = DebugRecorder(now: FakeClock().now)
        let evaluated = Mutex(false)
        let h = r.begin("cmd.x", fields: { evaluated.withLock { $0 = true }; return ["a": "1"] }())
        r.end(h)
        let v = await r.span("loop.effect") { 7 }
        #expect(v == 7 && h == nil && !evaluated.withLock { $0 })
        #expect(r.snapshot().spans.isEmpty && r.snapshot().counters.isEmpty)
    }

    @Test func spansNestThroughTheTaskAndTimeWithTheClock() async {
        let c = FakeClock(), r = DebugRecorder(now: c.now)
        r.setOn(true)
        let out = await r.span("cmd.work.status", fields: ["caller": "admin"]) {
            c.advance(5)
            let inner = await r.span("loop.effect") { c.advance(3); return r.measure("ctx.packet") { c.advance(1); return 2 } }
            r.mark("session.turnEnd", fields: ["terminal": "t1"])
            return inner + 1
        }
        #expect(out == 3)
        let spans = r.snapshot().spans
        let root = spans.first { $0.name == "cmd.work.status" }
        let effect = spans.first { $0.name == "loop.effect" }, packet = spans.first { $0.name == "ctx.packet" }
        let mark = spans.first { $0.name == "session.turnEnd" }
        #expect(root?.parent == nil && root?.duration == 9 && root?.fields == ["caller": "admin"])
        #expect(effect?.parent == root?.id && effect?.duration == 4)
        #expect(packet?.parent == effect?.id && packet?.duration == 1)
        #expect(mark?.parent == root?.id && mark?.duration == 0)
        let tree = DebugQuery.tree(root?.id ?? 0, in: spans)
        #expect(tree?.children.map(\.span.name) == ["loop.effect", "session.turnEnd"])
        #expect(r.snapshot().counters["loop.effect"] == 1)
    }

    @Test func anExplicitParentWinsAndEndAddsFields() {
        let r = DebugRecorder(now: FakeClock().now)
        r.setOn(true)
        let attempt = r.begin("loop.attempt", fields: ["attempt": "2"])
        let h = r.begin("loop.effect", parent: attempt?.id)
        r.end(h, ["event": "turnEnded"])
        r.end(attempt)
        let spans = r.snapshot().spans
        #expect(spans.first { $0.name == "loop.effect" }?.parent == attempt?.id)
        #expect(spans.first { $0.name == "loop.effect" }?.fields == ["event": "turnEnded"])
    }

    @Test func theRingIsBoundedAndCountsDrops() {
        let r = DebugRecorder(now: FakeClock().now, spanCount: 4)
        r.setOn(true)
        for _ in 0..<10 { r.mark("x") }
        let s = r.snapshot()
        #expect(s.spans.count == 4 && s.spanDrops == 6 && s.counters["x"] == 10)
    }

    @Test func typedErrorsPassThrough() async {
        let r = DebugRecorder(now: FakeClock().now)
        r.setOn(true)
        do throws(ProtocolError) {
            try await r.span("cmd.fail") { () async throws(ProtocolError) -> Int in throw ProtocolError(code: .notFound, message: "no") }
            Issue.record("no error")
        } catch { #expect(error.code == .notFound) }
        #expect(r.snapshot().spans.map(\.name) == ["cmd.fail"])
    }

    @Test func samplerComputesCPUFromDeltasAndRefreshesDirsSlowly() async {
        let c = FakeClock(), cpu = Mutex<UInt64>(0), dirReads = Mutex(0)
        let sources = DebugSources(now: c.now, cpuNs: { cpu.withLock { $0 } }, resident: { 4096 }, threads: { 7 }, fds: { 12 },
                                   children: { ["t1": 2] }, dirBytes: { dirReads.withLock { $0 += 1 }; return ["state": 10] })
        let s = DebugSampler(sources: sources, dirEvery: 3)
        let first = await s.sample()
        #expect(first.cpuPercent == 0 && first.residentBytes == 4096 && first.threads == 7 && first.fds == 12)
        #expect(first.children == ["t1": 2] && first.dirBytes == ["state": 10])
        c.advance(1_000_000_000); cpu.withLock { $0 += 250_000_000 }
        let second = await s.sample()
        #expect(second.cpuPercent == 25)
        _ = await s.sample()
        #expect(dirReads.withLock { $0 } == 1)   // ticks 0..2 share the first read
        _ = await s.sample()
        #expect(dirReads.withLock { $0 } == 2)
    }

    @Test func liveSourcesReadThisProcess() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dbg-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("state"), withIntermediateDirectories: true)
        try? Data(count: 100).write(to: root.appendingPathComponent("state/a.json"))
        defer { try? FileManager.default.removeItem(at: root) }
        let live = DebugSources.live(root: root, terminals: { [:] })
        #expect(live.resident() > 0 && live.threads() > 0 && live.fds() > 0 && live.cpuNs() > 0)
        #expect(live.dirBytes()["state"] == 100 && live.dirBytes()["memory"] == 0)
    }
}
#endif
