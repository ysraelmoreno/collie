#if COLLIE_INTERNAL   // COLLIE_INTERNAL=1 scripts/dev/test-filter.sh DebugBaselineTests
import Testing
import Foundation
@testable import CollieCore

private func span(_ id: Int, _ name: String, _ ms: Double, _ f: [String: String] = [:]) -> DebugBottleneck.Span {
    DebugBottleneck.Span(id: String(id), parent: nil, name: name, ms: ms, agoMs: 1_000, fields: f)
}
private func sample(rss: Int, fds: Int) -> DebugSample {
    DebugSample(at: 0, cpuPercent: 1, residentBytes: rss, threads: 4, fds: fds, children: [:], dirBytes: [:])
}

@Suite struct DebugBaselineTests {
    /// p95 per command, the last RSS and fds, the slowest spans (agent waits by design left out), names redacted.
    @Test func summaryKeepsP95ResourcesAndSlowest() throws {
        let spans = (1...20).map { span($0, "cmd.list", Double($0)) } + [span(30, "cmd.work.wait", 900_000), span(31, "cmd.nope./Users/someone/x", 5)]
        let s = DebugBaseline.summary(spans: spans, samples: [sample(rss: 1, fds: 1), sample(rss: 100 << 20, fds: 40)], windowS: 600,
                                      at: Date(timeIntervalSince1970: 0))
        #expect(s.commands["cmd.list"] == DebugBaseline.Command(count: 20, p95Ms: 20) && s.rssBytes == 100 << 20 && s.fds == 40)
        #expect(s.slowest.first?.name == "cmd.list" && !s.slowest.contains { $0.name == "cmd.work.wait" })
        #expect(s.commands.keys.contains(DebugRedact.mask) && !s.commands.keys.contains { $0.contains("/Users/") })
        let o = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        #expect(Set(o.keys) == ["schema", "version", "savedAt", "windowS", "commands", "rssBytes", "fds", "slowest"] && o["schema"] as? String == "collie.debug.baseline")
    }

    /// A p95 up by 25 % and 50 ms, or memory or fds that grew, is slower; noise is not. At most 12 lines.
    @Test func diffSaysSlowerOnlyForARealChange() {
        let t0 = Date(timeIntervalSince1970: 0)
        let base = DebugBaseline.summary(spans: (1...20).map { span($0, "cmd.list", 100) }, samples: [sample(rss: 100 << 20, fds: 40)], windowS: 600, at: t0)
        let same = DebugBaseline.summary(spans: (1...20).map { span($0, "cmd.list", 110) }, samples: [sample(rss: 104 << 20, fds: 41)], windowS: 600, at: t0)
        let slow = DebugBaseline.summary(spans: (1...20).map { span($0, "cmd.list", 400) }, samples: [sample(rss: 100 << 20, fds: 40)], windowS: 600, at: t0)
        let fat = DebugBaseline.summary(spans: (1...20).map { span($0, "cmd.list", 100) }, samples: [sample(rss: 200 << 20, fds: 40)], windowS: 600, at: t0)
        #expect(!DebugBaseline.diff(base, same, name: "b").slower)
        let d = DebugBaseline.diff(base, slow, name: "b")
        #expect(d.slower && d.changes.first?.name == "cmd.list" && d.changes.first?.fromMs == 100 && d.changes.first?.toMs == 400)
        #expect(d.text.contains("slower") && d.text.contains("cmd.list 100ms → 400ms") && d.text.split(separator: "\n").count <= 12, "\(d.text)")
        #expect(DebugBaseline.diff(base, fat, name: "b").slower)
        let many = DebugBaseline.summary(spans: (1...60).map { span($0, "cmd.c\($0)", 1_000) }, samples: [], windowS: 600, at: t0)
        let none = DebugBaseline.summary(spans: (1...60).map { span($0, "cmd.c\($0)", 10) }, samples: [], windowS: 600, at: t0)
        #expect(DebugBaseline.diff(none, many, name: "b").text.split(separator: "\n").count <= 12)
    }
}
#endif
