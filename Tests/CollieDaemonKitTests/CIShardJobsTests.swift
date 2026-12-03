import Testing
import Foundation

/// ci-perf p2-4: four shards side by side on one 3-core macos-26 runner starved the deadline tests (runs 46990377218,
/// 47017451182, 47024801553), so each shard is its own CI job. Read-only shape checks by `#filePath`.
@Suite struct CIShardJobsTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static func read(_ rel: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appendingPathComponent(rel)), as: UTF8.self)
    }

    /// The YAML of the job `name` under `jobs:` in ci.yml: from its "  name:" line to the next job (or the end).
    static func job(_ yml: String, _ name: String) -> String? {
        guard let jobs = yml.range(of: "\njobs:\n") else { return nil }
        let body = String(yml[jobs.upperBound...])
        let re = try! NSRegularExpression(pattern: #"(?m)^  ([A-Za-z0-9_-]+):\n"#)
        let ms = re.matches(in: body, range: NSRange(body.startIndex..., in: body))
        for (k, m) in ms.enumerated() {
            guard let r = Range(m.range(at: 1), in: body), body[r] == name,
                  let start = Range(m.range, in: body)?.lowerBound else { continue }
            let end = k + 1 < ms.count ? Range(ms[k + 1].range, in: body)!.lowerBound : body.endIndex
            return String(body[start..<end])
        }
        return nil
    }
    private static func ci() throws -> String { try read(".github/workflows/ci.yml") }

    @Test func testsJobIsAMatrixOfFourShardsWithoutFailFast() throws {
        let t = try #require(Self.job(try Self.ci(), "tests"))
        #expect(t.contains("matrix:\n        shard: [0, 1, 2, 3]"), "\(t)")
        #expect(t.contains("fail-fast: false"))
        #expect(t.contains("SHARD_INDEX: ${{ matrix.shard }}"))
        #expect(t.contains("SHARDS: 4"))
        #expect(t.contains("CI_SHARD_TIMEOUT: 1800"))
        #expect(t.contains("swift build --build-tests") && t.contains("scripts/build-vizinho-plugin.sh"))
        #expect(t.contains("scripts/ci/run-tests.sh") && !t.contains("CI_LANE"))
        #expect(t.contains("name: test-logs-${{ matrix.shard }}") && t.contains("name: test-durations-${{ matrix.shard }}"))
    }

    @Test func testsJobTimeoutFitsBuildPlusShard() throws {
        let t = try #require(Self.job(try Self.ci(), "tests"))
        let re = try NSRegularExpression(pattern: #"timeout-minutes: ([0-9]+)"#)
        let m = try #require(re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)))
        let mins = try #require(Int(t[Range(m.range(at: 1), in: t)!]))
        // the shard's 1800 s watchdog must fire before the job is cancelled, with time left for the build
        #expect(mins * 60 > 1800 + 10 * 60, "\(mins)")
    }

    @Test func ciJobIsTheVerdictOverChecksAndTests() throws {
        let c = try #require(Self.job(try Self.ci(), "ci"))
        #expect(c.contains("needs: [checks, tests]"))
        #expect(c.contains("if: always()"))
        #expect(c.contains("needs.checks.result") && c.contains("needs.tests.result"))
        #expect(c.contains("= success") && c.contains("exit 1"))
        #expect(!c.contains("flaky"), "the quarantine stays out of the verdict")
    }

    @Test func checksJobIsLightAndRunsTheScriptsTests() throws {
        let k = try #require(Self.job(try Self.ci(), "checks"))
        for s in ["scripts/ci/lint.sh", "scripts/ci/check-architecture.sh", "scripts/ci/test-run-tests.sh"] {
            #expect(k.contains(s), "\(s)")
        }
        #expect(!k.contains("swift build"))
    }

    @Test func flakyLaneIsItsOwnJobAndStaysContinueOnError() throws {
        let yml = try Self.ci()
        let f = try #require(Self.job(yml, "flaky"))
        #expect(f.contains("continue-on-error: true"))
        #expect(f.contains("CI_LANE=flaky scripts/ci/run-tests.sh"))
        #expect(f.contains("swift build --build-tests"))
        #expect(!f.contains("SHARD_INDEX"))
        #expect(!(try #require(Self.job(yml, "tests"))).contains("Testes frageis"))
    }

    @Test func dispatchKeepsParallelAndDropsShards() throws {
        let yml = try Self.ci()
        #expect(yml.contains("workflow_dispatch:") && yml.contains("inputs.parallel"))
        #expect(!yml.contains("inputs.shards }}"), "a fixed matrix: another shard count is a change to ci.yml")
    }

    @Test func runTestsReadsShardIndex() throws {
        let s = try Self.read("scripts/ci/run-tests.sh")
        #expect(s.contains("SHARD_INDEX=\"${SHARD_INDEX:-}\""))
        #expect(s.contains("exit 2"))
        #expect(s.contains("Shard rodado:"))
    }

    @Test func updateDurationsReadsThePerJobArtifacts() throws {
        let s = try Self.read("scripts/ci/update-durations.sh")
        #expect(s.contains("test-logs-*"))
        #expect(s.contains("find \"$DIR\""))
        #expect(s.contains("shard-flaky-"))
    }
}
