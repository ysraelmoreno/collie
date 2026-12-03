import Testing
import Foundation

/// ci-perf p2-3: the slowest shard took 1428 s against a 1500 s limit, and the quarantine's systemTokensShareTheExportDeadline
/// failed every time (its snapshot alone passed the 6 s cap on the runner). Read-only checks by `#filePath`.
@Suite struct CIShardRoomTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static func read(_ rel: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appendingPathComponent(rel)), as: UTF8.self)
    }
    /// The lines of the ci.yml step named `name`, up to the next step.
    private static func step(_ name: String) throws -> String {
        let s = try read(".github/workflows/ci.yml")
        guard let r = s.range(of: "- name: \(name)\n") else { return "" }
        let rest = s[r.upperBound...]
        return String(rest[..<(rest.range(of: "- name: ")?.lowerBound ?? rest.endIndex)])
    }
    /// The body of systemTokensShareTheExportDeadline up to the next `@Test`.
    private static func tokensTest() throws -> String {
        let s = try read("Tests/CollieDaemonKitTests/ArtifactTests.swift")
        guard let r = s.range(of: "func systemTokensShareTheExportDeadline(") else { return "" }
        let rest = s[r.upperBound...]
        return String(rest[..<(rest.range(of: "@Test")?.lowerBound ?? rest.endIndex)])
    }
    /// The first number captured by `pattern` in `s`.
    private static func number(_ s: String, _ pattern: String) -> Double? {
        let re = try! NSRegularExpression(pattern: pattern)
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return Double(s[r])
    }

    @Test func testsStepHasRoomAndTheJobKeepsItsCap() throws {
        #expect(try Self.step("Testes").contains("CI_SHARD_TIMEOUT: 1800"))
        // p2-4: one shard per job; the tests job's cap fits the build plus the 1800 s shard (CIShardJobsTests)
        let t = try #require(CIShardJobsTests.job(try Self.read(".github/workflows/ci.yml"), "tests"))
        #expect(t.contains("timeout-minutes: 50"))
    }

    @Test func quarantineStepKeepsItsOwnTimeout() throws {
        let q = try Self.step("Testes frageis (informativo)")
        #expect(q.contains("CI_SHARD_TIMEOUT: 300") && !q.contains("CI_SHARD_TIMEOUT: 1800"), "\(q)")
    }

    @Test func scriptDefaultStays1500() throws {
        #expect(try Self.read("scripts/ci/run-tests.sh").contains("CI_SHARD_TIMEOUT:-1500"))
    }

    @Test func tokensTestCapHasRoom() throws {
        let cap = try #require(Self.number(try Self.tokensTest(), #"timeoutCap: \.seconds\(([0-9.]+)\)"#))
        #expect(cap >= 20)
    }

    @Test func tokensTestSeparatesByRatio() throws {
        let b = try Self.tokensTest()
        let cap = try #require(Self.number(b, #"timeoutCap: \.seconds\(([0-9.]+)\)"#))
        let list = try #require(Self.number(b, #"fx\.set\("slow-variable\.list@Brand", "([0-9.]+)"\)"#))
        let limit = try #require(Self.number(b, #"ContinuousClock\.now - t0 < \.seconds\(([0-9.]+)\)"#))
        #expect(list / cap >= 2, "list \(list) cap \(cap)")
        #expect(limit < 2 * cap && limit > cap, "limit \(limit) cap \(cap)")
        #expect(b.contains("design system tokens unavailable") && b.contains("out(r) != nil"))
    }

    @Test func quarantineStillListsTheTokensTest() throws {
        // the ratchet only shrinks: it leaves ci-flaky.txt once a real run shows it passing on the 1st try
        #expect(try Self.read("scripts/ci/ci-flaky.txt").contains("systemTokensShareTheExportDeadline"))
    }
}
