import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func tmpRoot() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-watch-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}
private func at(_ s: Double) -> Date { Date(timeIntervalSince1970: s) }

/// P1 (watch 2026-12-19): `context.jsonl` has a reader, the `context` block of `memory stats`.
@Suite struct ContextStatsTests {
    private func line(_ root: URL, _ t: Double, source: String = "check", channel: String = "commandOutput", in i: String = "x", out o: String = "x",
                      wrapped: Bool = false, ref: String? = nil, paddock: String = "P", model: String? = "opus") {
        ContextMetrics.record(ContextMetrics.entry(channel: channel, where: "output", source: source, agent: "claude", model: model, paddock: paddock,
                                                   textIn: i, textOut: o, wrapped: wrapped, budgetOn: true, ref: ref, at: at(t)), root: root)
    }

    @Test func wrapsReadsBackInjectionsAndDropsAreSummed() {
        let root = tmpRoot(), big = String(repeating: "a", count: 4_000)
        line(root, 10, wrapped: true, ref: "r-00000000")                        // before the period
        line(root, 1_000, in: big, out: "s", wrapped: true, ref: "r-aaaaaaaa")
        line(root, 1_100, source: "memory.search", in: big, out: "s", wrapped: true, ref: "r-bbbbbbbb")
        line(root, 1_300, source: "result.get", ref: "r-aaaaaaaa")              // within 10 min of its wrap
        line(root, 1_400, source: "result.get", ref: "r-aaaaaaaa")
        line(root, 2_000, source: "result.get", ref: "r-bbbbbbbb")              // 15 min after: not a read back
        line(root, 1_500, channel: "memory", in: big, out: String(repeating: "m", count: 400))   // the budget cut it
        line(root, 1_600, channel: "memory", paddock: "Other")
        let s = ContextMetrics.stats(root: root, since: at(500))
        #expect(s.wraps == 2 && s.wrapsBySource == ["check": 1, "memory.search": 1])
        #expect(s.readBack == 1 && s.gets == ["r-aaaaaaaa": 2])
        #expect(s.budgetDrops == 1 && s.budgetDroppedTokens == 900)
        #expect(s.injectedTokens["memory·claude·opus"] == 101 && s.bytesIn == 4_000 * 3 + 1)
        #expect(!s.partial && s.entries == 7)
        #expect(ContextMetrics.stats(root: root, since: at(500), paddock: "Other").entries == 1)
    }
    @Test func theReadIsBoundedToTheNewestBytes() {
        let root = tmpRoot()
        for i in 0..<2_000 { line(root, 1_000 + Double(i)) }
        let s = ContextMetrics.stats(root: root, since: at(0), maxBytes: 4_096)
        #expect(s.partial && s.entries > 0 && s.entries < 40, "\(s.entries)")
        #expect(ContextMetrics.stats(root: tmpRoot(), since: at(0)) == ContextMetrics.Stats())   // no file: zeros
    }
    @Test func rotationsAreCountedByReason() {
        var e = MemoryEvent(type: .contextRotation, reason: "turns"); e.at = at(1_000)
        var old = e; old.at = at(10)
        var tokens = e; tokens.reason = "tokens"
        let s = CommandRouter.contextStats(root: tmpRoot(), events: [e, e, old, tokens], since: at(500), now: at(5_000), paddock: nil)
        #expect(s.rotations == ["turns": 2, "tokens": 1])
    }
    @Test func memoryStatsCarriesTheContextBlock() async throws {
        try await withDaemon { d, p in
            ContextMetrics.record(ContextMetrics.entry(channel: "commandOutput", where: "output", source: "check", agent: "claude", model: nil,
                                                       paddock: "P", textIn: "a", textOut: "b", wrapped: true, budgetOn: true, ref: "r-cccccccc"), root: p.root)
            let r = try await send(p, Request(id: "m", token: d.adminToken, command: "memory.stats", args: ["since": .string("24h")]), timeoutSeconds: 60)
            guard case .object(let o)? = r.result, case .object(let c)? = o["context"] else { Issue.record("\(r)"); return }
            #expect(c["wraps"] == .number(1), "\(c)")
        }
    }
}

/// P4: `memory dream` takes the `--dry-run` its help wrote, as well as `--dryRun`.
@Suite(.serialized, .daemonPt) struct DreamDryRunFlagTests {
    @Test func bothSpellingsParse() throws {
        #expect(try ArgvParser.parse(["memory", "dream", "--dry-run"]).args["dry-run"] == .bool(true))
        #expect(try ArgvParser.parse(["memory", "dream", "--dryRun"]).args["dryRun"] == .bool(true))
    }
    @Test func aTerminalsKebabDryRunIsTheDryRun() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                              args: ["name": .string("R"), "preset": .string("shell"), "cwd": .string(repo.path)]), timeoutSeconds: 60)
            guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
            let token = try await tokenOf(d, id)
            let got = try await send(p, Request(id: "q", terminalId: id, token: token, command: "memory.dream", args: ["dry-run": .bool(true)]), timeoutSeconds: 60)
            guard case .object(let res)? = got.result else { Issue.record("\(got)"); return }
            #expect(res["dryRun"] == .bool(true) && res["queued"] == nil, "\(res)")
        }
    }
}

/// P5: `memory stats` near the 30 s client timeout. Past day files are decoded once, and the per-agent obedience is
/// linear in the events (it was asks × events).
@Suite struct MemoryStatsCostTests {
    private static let enc: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .sortedKeys; return e }()

    @Test func unchangedDayFilesAreDecodedOnce() throws {
        let dir = tmpRoot()
        for day in 1...30 {
            var text = ""
            for i in 0..<200 {
                var e = MemoryEvent(type: .searched, hits: i); e.at = at(1_700_000_000 + Double(day) * 86_400 + Double(i))
                text += String(decoding: try Self.enc.encode(e), as: UTF8.self) + "\n"
            }
            try text.write(to: dir.appendingPathComponent(String(format: "memory-2026-11-%02d.jsonl", day)), atomically: true, encoding: .utf8)
        }
        let log = MemoryEventLog(dir: dir)
        let first = log.read(since: .distantPast)
        #expect(first.count == 6_000 && log.decodes == 30)
        #expect(log.read(since: .distantPast) == first && log.decodes == 30)   // nothing changed: nothing decoded
        let h = try FileHandle(forWritingTo: dir.appendingPathComponent("memory-2026-11-30.jsonl"))
        try h.seekToEnd(); var e = MemoryEvent(type: .searched); e.at = at(1_800_000_000)
        try h.write(contentsOf: Self.enc.encode(e) + Data([0x0A])); try h.close()
        #expect(log.read(since: .distantPast).count == 6_001 && log.decodes == 31)   // only the day that grew
    }

    @Test func obedienceIsLinearInTheEvents() async {
        func events(_ n: Int) -> [MemoryEvent] {
            var out: [MemoryEvent] = []
            let terms = (0..<8).map { _ in UUID() }
            for i in 0..<n {
                let t = terms[i % terms.count], ask = UUID(), base = 1_000_000 + Double(i) * 10
                var d = MemoryEvent(type: .askDelivered, terminal: t, agent: "cursor", ask: ask); d.at = at(base)
                var pull = MemoryEvent(type: .injected, terminal: t, agent: "cursor", where: "pull"); pull.at = at(base + 1)
                var done = MemoryEvent(type: .askDone, terminal: t, agent: "cursor", ask: ask); done.at = at(base + 2)
                out += [d, pull, pull, pull, done]
            }
            return out
        }
        let small = events(10)
        let r = MemoryObservability.compute(events: small, since: at(0), now: at(2_000_000), records: [], verified: { _ in true }, scores: [:],
                                            openDigest: [], curator: nil)
        #expect(r.byAgent["cursor"]?.obedience == 1)
        await expectLinear(small: 300) { n in
            let es = events(n)
            _ = MemoryObservability.compute(events: es, since: at(0), now: at(2_000_000), records: [], verified: { _ in true }, scores: [:],
                                            openDigest: [], curator: nil)
        }
    }
}
