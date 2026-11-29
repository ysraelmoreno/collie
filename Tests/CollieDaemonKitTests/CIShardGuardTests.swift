import Testing
import Foundation

/// c10-1: four shards (shard 2 of three started only 1931 of 2243 tests in 1500 s) and no test that needs the git history
/// beyond the current commit (the CI checkout is shallow). Shape checks that read the files by `#filePath`.
@Suite struct CIShardGuardTests {
    private static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private static let root = dir.deletingLastPathComponent().deletingLastPathComponent()
    private static func read(_ rel: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appendingPathComponent(rel)), as: UTF8.self)
    }

    /// Lines that run `git diff`/`git log` with a fixed sha (a quoted hex literal with a digit, 7 to 40 long) in a test
    /// whose `@Test` has no `.enabled(if: …hasCommit(…))`, as "line: text". ponytail: line-based, so a call split over
    /// lines escapes; the c9-4 calls fit on one.
    static func ungatedFixedShas(_ text: String) -> [String] {
        let lines = text.components(separatedBy: "\n")
        var trait = "", hits: [String] = []
        for (i, l) in lines.enumerated() {
            if l.contains("@Test") { trait = l }
            guard l.contains("\"diff\"") || l.contains("\"log\""),
                  l.range(of: #""(?=[0-9a-f]*[0-9])[0-9a-f]{7,40}""#, options: .regularExpression) != nil else { continue }
            if !(trait.contains(".enabled(if:") && trait.contains("hasCommit(")) { hits.append("\(i + 1): \(l)") }
        }
        return hits
    }

    @Test func theShardsDefaultToFour() throws {
        let s = try Self.read("scripts/ci/run-tests.sh")
        #expect(s.contains("SHARDS=\"${SHARDS:-4}\""))
        #expect(!s.contains("SHARDS=3"))
    }

    @Test func theShardTimeoutStays1500() throws {
        #expect(try Self.read("scripts/ci/run-tests.sh").contains("TO=\"${CI_SHARD_TIMEOUT:-1500}\""))
    }

    @Test func theJobTimeoutStays75Minutes() throws {
        #expect(try Self.read(".github/workflows/ci.yml").contains("timeout-minutes: 75"))
    }

    @Test func noTestDiffsAgainstAFixedShaWithoutTheHistoryCheck() throws {
        let tests = Self.root.appendingPathComponent("Tests")
        let files = try #require(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
        var hits: [String] = []
        for case let f as URL in files where f.pathExtension == "swift" && f.lastPathComponent != "CIShardGuardTests.swift" {
            let text = String(decoding: try Data(contentsOf: f), as: UTF8.self)
            hits += Self.ungatedFixedShas(text).map { "\(f.path.replacingOccurrences(of: tests.path + "/", with: "")):\($0)" }
        }
        #expect(hits.isEmpty, "\(hits.joined(separator: "\n"))")
    }

    @Test func theScanFlagsOnlyTheUngatedCall() {
        let ungated = "    @Test func a() throws {\n        _ = try git([\"diff\", \"b29401df\", \"HEAD\"])\n"
        let gated = "    @Test(.enabled(if: X.hasCommit(X.base))) func a() throws {\n        _ = try git([\"log\", \"b29401df\"])\n"
        #expect(Self.ungatedFixedShas(ungated).count == 1)
        #expect(Self.ungatedFixedShas(gated).isEmpty)
        #expect(Self.ungatedFixedShas("    @Test func a() { _ = git([\"diff\", \"HEAD\"]) }").isEmpty)
    }

    /// The shallow checkout, simulated: the same condition the gated tests use is false for a sha that is not there, so
    /// they are disabled instead of red; and true for one that is.
    @Test func withoutTheCommitTheGuardsAreDisabled() {
        #expect(!CIFinalGuardTests.hasCommit("ffffffffffffffffffffffffffffffffffffffff"))
        #expect(CIFinalGuardTests.hasCommit("HEAD"))
    }
}
