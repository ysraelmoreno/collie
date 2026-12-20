#if COLLIE_INTERNAL   // Debug Mode is internal: COLLIE_INTERNAL=1 scripts/dev/test-filter.sh DebugTypesTests
import Testing
import Foundation
@testable import CollieCore

/// Debug Mode (#27), the pure parts: the gate, the bounded ring, span queries and trees, the sampler's CPU rule.
@Suite struct DebugTypesTests {
    @Test func gateNeedsTheVariable() {
        #expect(DebugGate.isEnabled(environment: ["COLLIE_DEBUG": "1"]))
        #expect(!DebugGate.isEnabled(environment: [:]))
        #expect(!DebugGate.isEnabled(environment: ["COLLIE_DEBUG": "yes"]))
    }

    @Test func ringDropsTheOldestByCountAndCountsTheDrops() {
        var r = DebugRing<Int>(maxCount: 3, maxBytes: 1_000)
        for i in 1...5 { r.append(i, cost: 10) }
        #expect(Array(r.elements) == [3, 4, 5])
        #expect(r.dropped == 2 && r.bytes == 30 && r.count == 3)
    }

    @Test func ringDropsTheOldestByBytes() {
        var r = DebugRing<Int>(maxCount: 100, maxBytes: 25)
        r.append(1, cost: 10); r.append(2, cost: 10); r.append(3, cost: 10)
        #expect(Array(r.elements) == [2, 3] && r.bytes == 20 && r.dropped == 1)
        r.append(4, cost: 26)   // bigger than the whole ring: dropped, the ring untouched
        #expect(Array(r.elements) == [2, 3] && r.dropped == 2)
    }

    @Test func ringStaysBoundedOverManyAppends() {
        var r = DebugRing<Int>(maxCount: 10, maxBytes: 1_000)
        for i in 0..<5_000 { r.append(i, cost: 1) }
        #expect(Array(r.elements) == Array(4_990..<5_000) && r.dropped == 4_990 && r.bytes == 10)
    }

    @Test func durationsParse() {
        #expect(DebugQuery.duration("500ms") == 500_000_000)
        #expect(DebugQuery.duration("5s") == 5_000_000_000)
        #expect(DebugQuery.duration("5m") == 300_000_000_000)
        #expect(DebugQuery.duration("2h") == 7_200_000_000_000)
        #expect(DebugQuery.duration("30", unit: 1_000_000) == 30_000_000)   // a bare number: the caller's unit
        #expect(DebugQuery.duration("soon") == nil && DebugQuery.duration("-5s") == nil)
    }

    private func span(_ id: UInt64, _ parent: UInt64?, _ name: String, start: UInt64, ms: UInt64) -> DebugSpan {
        DebugSpan(id: id, parent: parent, name: name, start: start, duration: ms * 1_000_000, fields: [:])
    }

    @Test func filterBySinceNameAndSlow() {
        let spans = [span(1, nil, "cmd.list", start: 1_000_000_000, ms: 5), span(2, nil, "loop.effect", start: 9_000_000_000, ms: 800),
                     span(3, nil, "cmd.work.status", start: 9_500_000_000, ms: 600)]
        let now: UInt64 = 10_000_000_000
        #expect(DebugQuery.filter(spans, now: now, since: 2_000_000_000).map(\.id) == [2, 3])
        #expect(DebugQuery.filter(spans, now: now, name: "cmd.*").map(\.id) == [1, 3])
        #expect(DebugQuery.filter(spans, now: now, slowerThan: 500_000_000).map(\.id) == [2, 3])
        #expect(DebugQuery.filter(spans, now: now, name: "loop.*", slowerThan: 500_000_000).map(\.id) == [2])
    }

    @Test func treeNestsChildrenInStartOrder() throws {
        let spans = [span(1, nil, "cmd.x", start: 0, ms: 10), span(3, 1, "ctx.wrap", start: 8, ms: 1), span(2, 1, "loop.effect", start: 2, ms: 3),
                     span(4, 2, "ctx.packet", start: 3, ms: 1), span(5, nil, "other", start: 1, ms: 1)]
        let t = try #require(DebugQuery.tree(1, in: spans))
        #expect(t.span.id == 1 && t.children.map(\.span.id) == [2, 3] && t.children[0].children.map(\.span.id) == [4])
        #expect(DebugQuery.tree(99, in: spans) == nil)
    }

    @Test func cpuPercentIsCPUTimeOverWallTime() {
        #expect(DebugSample.cpuPercent(cpu: 50_000_000, wall: 1_000_000_000) == 5)
        #expect(DebugSample.cpuPercent(cpu: 2_000_000_000, wall: 1_000_000_000) == 200)   // two cores
        #expect(DebugSample.cpuPercent(cpu: 10, wall: 0) == 0)
    }

    /// What leaves the process (a record file, an export) keeps names, sizes, durations and ids, and nothing else.
    @Test func redactionKeepsIdsAndDropsSecretsEmailsPathsAndTheUser() {
        let user = ["ysrael", "moreno"]
        for keep in ["cmd.paddock.list", "loop.effect", "1234", "ok", "invalidArgs", "PostToolUse", "turnEnded",
                     "8F3C2A1B-3D4E-4F5A-9B8C-7D6E5F4A3B2C", "task-add", "0.25"] {
            #expect(DebugRedact.value(keep, user: user) == keep, "\(keep)")
        }
        for drop in ["sk-ant-api03-AbCdEf0123456789", "cmd.sk-live-123", "ghp_abcdefABCDEF", "xoxb-1-2", "AKIAIOSFODNN7EXAMPLE",
                     "eyJhbGciOiJIUzI1NiJ9", "me@example.com", "/Users/ysrael/notes", "~/x", "hello world", "Bearer abc",
                     "cmd.ysrael", "MORENO", "aGVsbG8gd29ybGQgdGhpcyBpcyBsb25nZXIgdGhhbg", String(repeating: "a", count: 81)] {
            #expect(DebugRedact.value(drop, user: user) == DebugRedact.mask, "\(drop)")
        }
        let s = DebugRedact.span(DebugSpan(id: 1, parent: nil, name: "cmd.me@x.io", start: 0, duration: 5,
                                           fields: ["hook": "sk-ant-1", "bytesIn": "12", "me@x.io": "1"]), user: user)
        #expect(s.name == DebugRedact.mask && s.fields["hook"] == DebugRedact.mask && s.fields["bytesIn"] == "12")
        #expect(!s.fields.keys.contains("me@x.io") && s.duration == 5)
    }
}
#endif
