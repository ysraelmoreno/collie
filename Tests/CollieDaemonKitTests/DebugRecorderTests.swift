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

    /// Per child process: CPU % from its own CPU-time deltas, pids that left are forgotten, at most `maxProcs` kept.
    @Test func samplerComputesPerProcessCPUAndStaysBounded() async {
        let c = FakeClock()
        func r(_ pid: pid_t, _ ns: UInt64, rss: Int = 100) -> DebugProcReading {
            DebugProcReading(pid: pid, name: "p\(pid)", terminal: pid == 10 ? "t1" : nil, cpuNs: ns, resident: rss, threads: 1, fds: 3)
        }
        let readings = Mutex<[DebugProcReading]>([r(10, 0), r(11, 0)])
        let sources = DebugSources(now: c.now, cpuNs: { 0 }, resident: { 1 }, threads: { 1 }, fds: { 1 }, children: { [:] },
                                   dirBytes: { [:] }, processes: { readings.withLock { $0 } })
        let s = DebugSampler(sources: sources)
        let first = await s.sample()
        #expect(first.procs.map(\.cpuPercent) == [0, 0] && first.procs.first { $0.pid == 10 }?.terminal == "t1")
        c.advance(1_000_000_000)
        readings.withLock { $0 = [r(10, 500_000_000), r(12, 9_000_000_000)] }   // 11 left, 12 is new: no baseline yet
        let second = await s.sample()
        #expect(second.procs.first { $0.pid == 10 }?.cpuPercent == 50)
        #expect(second.procs.first { $0.pid == 12 }?.cpuPercent == 0 && !second.procs.contains { $0.pid == 11 })
        readings.withLock { $0 = (0..<200).map { r(pid_t(100 + $0), 0, rss: $0) } }
        let many = await s.sample()
        #expect(many.procs.count == DebugSampler.maxProcs && many.procs.contains { $0.pid == 299 })   // the biggest kept
    }

    /// The live source walks this process's children with the kernel's calls: a child `sleep` shows with its name.
    @Test func liveProcessesSeeAChild() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["5"]
        try p.run()
        defer { p.terminate() }
        let pid = p.processIdentifier
        let live = DebugSources.live(root: FileManager.default.temporaryDirectory, terminals: { ["t9": pid] })
        let mine = await live.processes().first { $0.pid == pid }
        #expect(mine?.name == "sleep" && mine?.terminal == "t9" && (mine?.resident ?? 0) > 0 && (mine?.threads ?? 0) > 0, "\(String(describing: mine))")
    }

    /// The record file: private (0600, its folder 0700), redacted at write time, split in segments, stopped at the cap.
    @Test func recordFileIsPrivateRedactedRotatedAndCapped() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dbg-\(UUID().uuidString)/debug")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let c = FakeClock(), r = DebugRecorder(now: c.now)
        r.setOn(true)
        let sink = try DebugFileSink(dir: dir, out: nil, maxBytes: 8_192, ttl: 3_600_000_000_000, now: c.now, user: ["ysrael"])
        #expect(r.record(to: sink) == nil)
        for i in 0..<400 { r.mark("cmd.x", fields: ["hook": "sk-ant-api03-\(i)", "who": "me@example.com", "n": String(i)]) }
        r.add(DebugSample(at: 1, cpuPercent: 1, residentBytes: 2, threads: 3, fds: 4, children: [:], dirBytes: [:]))
        let st = sink.status()
        #expect(st.stopped == "cap" && st.bytes <= 8_192 && st.files.count > 1 && st.files.count <= 5, "\(st)")
        let text = try st.files.map { try String(contentsOfFile: $0, encoding: .utf8) }.joined()
        #expect(text.contains("\"cmd.x\"") && text.contains("\"header\""))
        #expect(!text.contains("sk-ant") && !text.contains("example.com"))
        let mode = { (p: String) in ((try? FileManager.default.attributesOfItem(atPath: p))?[.posixPermissions] as? Int) ?? -1 }
        #expect(st.files.allSatisfy { mode($0) == 0o600 } && mode(dir.path) == 0o700)
    }

    /// A record stops by itself after its TTL, and never writes over a file that exists.
    @Test func recordStopsAtItsTTLAndRefusesAnExistingFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dbg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = FakeClock()
        let sink = try DebugFileSink(dir: dir, out: nil, maxBytes: 1 << 20, ttl: 1_000, now: c.now, user: [])
        #expect(sink.tick())
        c.advance(2_000)
        #expect(!sink.tick() && sink.status().stopped == "ttl")
        let taken = dir.appendingPathComponent("taken.jsonl")
        try Data("x".utf8).write(to: taken)
        #expect(throws: ProtocolError.self) { try DebugFileSink(dir: dir, out: taken.path, maxBytes: 1 << 20, ttl: 1_000, now: c.now, user: []) }
        #expect(throws: ProtocolError.self) { try DebugFileSink(dir: dir, out: "rel.jsonl", maxBytes: 1, ttl: 1, now: c.now, user: []) }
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
