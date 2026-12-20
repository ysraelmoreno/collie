#if COLLIE_INTERNAL   // COLLIE_INTERNAL=1 scripts/dev/test-filter.sh DebugWhyTests
import Testing
import Foundation
@testable import CollieCore

private func span(_ id: String, _ name: String, _ ms: Double, parent: String? = nil, ago: Double = 1_000, _ f: [String: String] = [:]) -> DebugBottleneck.Span {
    DebugBottleneck.Span(id: id, parent: parent, name: name, ms: ms, agoMs: ago, fields: f)
}
private func sample(rss: Int, fds: Int) -> DebugSample {
    DebugSample(at: 0, cpuPercent: 1, residentBytes: rss, threads: 4, fds: fds, children: [:], dirBytes: [:])
}

@Suite struct DebugWhyTests {
    /// The panel's rule, once: the slowest command's longest leaf is the bottleneck; the agent's turn is a wait, apart;
    /// `work.wait` is never the slowest; every item carries its span id.
    @Test func bottleneckWaitSlowestAndAbnormalWaits() {
        let spans = [
            span("1", "cmd.memory.stats", 2_400), span("2", "ctx.packet", 2_000, parent: "1"),
            span("3", "cmd.work.wait", 900_000),
            span("10", "loop.attempt", 200_000), span("11", "loop.effect", 90_000, parent: "10", ["effect": "ask"]),
            span("12", "loop.effect", 40, parent: "10", ["effect": "summon"]),
            span("20", "session.turnGitWait", 2_500), span("21", "loop.shellWaited", 0),
            span("30", "cmd.list", 3),
        ]
        let r = DebugWhy.report(spans: spans, samples: [sample(rss: 100 << 20, fds: 40), sample(rss: 160 << 20, fds: 41)],
                                gauges: ["terminals": 50, "ask.queue": 12, "pending.small": 2], windowS: 300)
        #expect(r.bottleneck?.span == "ctx.packet" && r.bottleneck?.id == "2" && r.bottleneck?.commandId == "1" && r.bottleneck?.workMs == 400)
        #expect(r.wait?.id == "11" && r.wait?.ms == 90_000 && r.wait?.workMs == 40)
        #expect(r.slowest.map(\.id) == ["20", "1", "2"], "\(r.slowest)")   // the agent's waits and work.wait left out
        #expect(r.waits.map(\.kind).sorted() == ["gitWait", "shell", "turn"], "\(r.waits)")
        #expect(r.queues == [DebugWhy.Queue(name: "ask.queue", value: 12)])
        #expect(r.resources?.growing == ["rss"])
        let text = r.output ?? ""
        #expect(text.split(separator: "\n").count <= DebugWhy.maxLines, "\(text)")
        for id in ["[2]", "[11]", "[20]", "[1]"] { #expect(text.contains(id), "\(id): \(text)") }
        #expect(text.contains("bottleneck: ctx.packet") && text.contains("the agent's time"), "\(text)")
    }

    /// Nothing slow: no bottleneck, the slowest command named anyway; no samples, no resources line.
    @Test func quietDaemon() {
        let r = DebugWhy.report(spans: [span("5", "cmd.list", 12)], samples: [], gauges: [:], windowS: 300)
        #expect(r.bottleneck == nil && r.slowestCommand?.id == "5" && r.wait == nil && r.resources == nil)
        #expect(r.output?.contains("bottleneck: none (slowest command cmd.list 12ms [5])") == true, "\(r.output ?? "")")
        let many = (0..<500).map { span("\($0)", "loop.shellWaited", 0) }
        let flood = DebugWhy.report(spans: many, samples: [], gauges: Dictionary(uniqueKeysWithValues: (0..<50).map { ("q\($0).queue", 99) }), windowS: 300)
        #expect(flood.waits.count == 10 && (flood.output ?? "").split(separator: "\n").count <= DebugWhy.maxLines)
    }

    /// The `--json` schema (DebugWhy's doc comment): these keys, always, nulls included; version 1.
    @Test func jsonSchemaIsStable() throws {
        let r = DebugWhy.report(spans: [], samples: [], gauges: [:], windowS: 300)
        let o = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as? [String: Any])
        #expect(Set(o.keys) == ["schema", "version", "windowS", "spans", "bottleneck", "slowestCommand", "wait", "slowest", "waits",
                                "queues", "resources", "output"], "\(o.keys.sorted())")
        #expect(o["schema"] as? String == "collie.debug.why" && o["version"] as? Int == 1 && o["bottleneck"] is NSNull)
        let full = DebugWhy.report(spans: [span("1", "cmd.a", 900), span("2", "ctx.x", 800, parent: "1")], samples: [sample(rss: 1, fds: 1), sample(rss: 1, fds: 1)],
                                   gauges: [:], windowS: 60)
        let f = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(full)) as? [String: Any])
        #expect(Set((f["bottleneck"] as? [String: Any] ?? [:]).keys) == ["span", "id", "command", "commandId", "ms", "totalMs", "workMs", "engine", "unbroken"])
        #expect(Set((f["resources"] as? [String: Any] ?? [:]).keys) == ["rssFrom", "rssTo", "fdsFrom", "fdsTo", "growing"])
        #expect(try JSONDecoder().decode(DebugWhy.Report.self, from: JSONEncoder().encode(full)) == full)
    }
}
#endif
