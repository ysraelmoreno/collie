import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

@Suite struct ContextMetricsTests {
    private func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("ctxm-" + UUID().uuidString) }
    private func entry(budgetOn: Bool = false, model: String? = "composer-2.5") -> ContextMetrics.Entry {
        ContextMetrics.entry(channel: "memory", where: "start", source: "memory.hookContext", agent: "cursor", model: model,
                             paddock: "my-secret-paddock", textIn: "abcdefgh", textOut: "abcd", wrapped: false, budgetOn: budgetOn)
    }
    private func lines(_ root: URL) throws -> [[String: Any]] {
        let s = try String(contentsOf: root.appendingPathComponent("metrics/context.jsonl"), encoding: .utf8)
        return try s.split(separator: "\n").map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    }

    @Test func oneValidLinePerCallWithCountsOnly() throws {
        let root = tmp()
        ContextMetrics.record(entry(), root: root)
        ContextMetrics.record(entry(budgetOn: true), root: root)
        let ls = try lines(root)
        #expect(ls.count == 2)
        let l = ls[0]
        #expect(l["bytesIn"] as? Int == 8 && l["bytesOut"] as? Int == 4)
        #expect(l["tokensIn"] as? Int == 2 && l["tokensOut"] as? Int == 1)
        #expect(l["agent"] as? String == "cursor" && l["model"] as? String == "composer-2.5")
        #expect(l["budgetOn"] as? Bool == false && ls[1]["budgetOn"] as? Bool == true)
        #expect(l["channel"] as? String == "memory" && l["where"] as? String == "start")
        let raw = try String(contentsOf: root.appendingPathComponent("metrics/context.jsonl"), encoding: .utf8)
        #expect(!raw.contains("my-secret-paddock") && !raw.contains("abcdefgh"))
        #expect((l["paddock"] as? String)?.count == 8)
    }

    @Test func fileIs0600AndDirIs0700() throws {
        let root = tmp()
        ContextMetrics.record(entry(), root: root)
        let f = root.appendingPathComponent("metrics/context.jsonl")
        #expect(try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: f.deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
    }

    @Test func diskFailureDoesNotThrow() {
        let blocker = tmp(); FileManager.default.createFile(atPath: blocker.path, contents: Data())
        ContextMetrics.record(entry(), root: blocker)   // `metrics` can't be made under a file
    }

    @Test func nilModelIsOmitted() throws {
        let root = tmp()
        ContextMetrics.record(entry(model: nil), root: root)
        #expect(try lines(root)[0]["model"] == nil)
    }
}
