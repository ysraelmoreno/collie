import Testing
import Foundation

/// p1-1: shards balanced by measured duration (LPT over scripts/ci/test-durations.tsv), 4 shards (p2-1), a permanent duration
/// report and the (off) parallelism switch. Read-only shape checks by `#filePath`, plus the LPT simulated on the baseline.
@Suite struct CIShardBalanceTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static func read(_ rel: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appendingPathComponent(rel)), as: UTF8.self)
    }

    /// (suite, seconds, tests) per non-comment line; nil when a line does not have 3 columns with numbers.
    static func baseline(_ text: String) -> [(String, Double, Int)]? {
        var rows: [(String, Double, Int)] = []
        for l in text.split(separator: "\n") where !l.hasPrefix("#") {
            let f = l.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 3, !f[0].isEmpty, let s = Double(f[1]), let n = Int(f[2]) else { return nil }
            rows.append((String(f[0]), s, n))
        }
        return rows
    }

    /// The run-tests.sh LPT: heaviest first (ties by name), each to the lightest shard (ties to the lowest index).
    static func lpt(_ weights: [(String, Double)], shards: Int) -> [Double] {
        var load = Array(repeating: 0.0, count: shards)
        for (_, w) in weights.sorted(by: { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }) {
            load[load.indices.min(by: { load[$0] < load[$1] })!] += w
        }
        return load
    }

    @Test func theBaselineIsWellFormedAndBig() throws {
        let rows = try #require(Self.baseline(try Self.read("scripts/ci/test-durations.tsv")))
        #expect(rows.count > 500)
        #expect(rows.reduce(0) { $0 + $1.1 } > 3000)
    }

    @Test func theBaselineIsSortedBySecondsDescending() throws {
        let rows = try #require(Self.baseline(try Self.read("scripts/ci/test-durations.tsv")))
        #expect(zip(rows, rows.dropFirst()).allSatisfy { $0.1 >= $1.1 })
    }

    @Test func fourShardsOnTheBaselineAreWithin15PercentOfTheMean() throws {
        let rows = try #require(Self.baseline(try Self.read("scripts/ci/test-durations.tsv")))
        let load = Self.lpt(rows.map { ($0.0, $0.1) }, shards: 4)
        let mean = load.reduce(0, +) / 4
        #expect(load.max()! / mean < 1.15, "\(load)")
    }

    @Test func theLptPutsAGiantSuiteAlone() {
        let load = Self.lpt([("big", 100), ("a", 10), ("b", 10), ("c", 10), ("d", 10)], shards: 2)
        #expect(load.sorted() == [40, 100])
    }

    @Test func runTestsDefaultsToFourShardsByDuration() throws {
        let s = try Self.read("scripts/ci/run-tests.sh")
        #expect(s.contains("SHARDS=\"${SHARDS:-4}\""))
        #expect(s.contains("DURATIONS_FILE"))
        #expect(s.contains("SECONDS_PER_UNKNOWN_TEST="))
    }

    @Test func runTestsHasTheParallelSwitchOffByDefault() throws {
        let s = try Self.read("scripts/ci/run-tests.sh")
        #expect(s.contains("CI_TEST_PARALLEL:-0"))
        #expect(s.contains("--no-parallel"))
    }

    @Test func runTestsWritesTheReport() throws {
        let s = try Self.read("scripts/ci/run-tests.sh")
        #expect(s.contains("$OUT/durations.tsv"))
        #expect(s.contains("$OUT/summary.md"))
    }

    @Test func ciUploadsTheLogsAlwaysAndHasTheInputs() throws {
        let y = try Self.read(".github/workflows/ci.yml")
        #expect(y.contains("if: always()"))
        #expect(!y.contains("if: failure()"))
        #expect(y.contains("$GITHUB_STEP_SUMMARY"))
        #expect(y.contains("inputs.parallel"))
        #expect(!y.contains("inputs.shards }}"))   // ci-perf p2-4: the shard count is the tests job's fixed matrix
        #expect(y.contains("name: test-durations-${{ matrix.shard }}"))
        #expect(y.contains("retention-days: 14"))
        #expect(y.contains("timeout-minutes: 50"))
    }

    @Test func updateDurationsIsExecutable() {
        let p = Self.root.appendingPathComponent("scripts/ci/update-durations.sh").path
        #expect(FileManager.default.isExecutableFile(atPath: p))
    }
}
