import Testing
import Foundation

/// c9-1: the deterministic CI failures of run 46215398537 (the bay branch in the word sweep) and the shard time budget.
@Suite struct CIGreenFixesTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static func read(_ rel: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appendingPathComponent(rel)), as: UTF8.self)
    }
    // ponytail: the glued words in pieces, so this file passes the sweep it tests
    private static let bay = "bay"

    @Test func theBayBranchIsAnIdentifier() {
        #expect(BayWordSweepTests.flagged("branch collie/\(Self.bay)/login").isEmpty)
        #expect(BayWordSweepTests.flagged("source_branch%5D=collie%2F\(Self.bay)%2Flogin").isEmpty)
        #expect(BayWordSweepTests.flagged("source_branch%5D=collie%2f\(Self.bay)%2flogin").isEmpty)
    }

    @Test func aGluedBayOutsideTheBranchStillFails() {
        #expect(BayWordSweepTests.flagged("m" + Self.bay) == [Self.bay])
        #expect(BayWordSweepTests.flagged("x%2F" + Self.bay + "%2Flogin") == [Self.bay])
        #expect(BayWordSweepTests.flagged("other/" + Self.bay + "ment") == [Self.bay + "ment"])
        #expect(BayWordSweepTests.flagged("collie/\(Self.bay)/login e m" + Self.bay) == [Self.bay])
    }

    @Test func theKnownBrokenWordsStillFail() {
        for w in BayWordSweepTests.broken { #expect(!BayWordSweepTests.flagged("Nada para \(w) depois").isEmpty, "\(w)") }
    }

    @Test func theShardTimeoutIs1500() throws {
        let s = try Self.read("scripts/ci/run-tests.sh")
        #expect(s.contains("CI_SHARD_TIMEOUT:-1500"))
        #expect(s.contains("default 1500"))
    }

    @Test func theTestsJobTimeoutIs50Minutes() throws {
        let ci = try Self.read(".github/workflows/ci.yml")
        // ci-perf p2-4: one shard per job (build + one 1800 s shard), no longer one 75-minute job running all four
        #expect(try #require(CIShardJobsTests.job(ci, "tests")).contains("timeout-minutes: 50"))
        #expect(ci.contains("CI_SHARD_TIMEOUT (1800 s here, the"))   // ci-perf p2-3: the job gives 1800, the script default stays 1500
    }

    @Test func no900LeftInTheCIFiles() throws {
        for f in ["scripts/ci/run-tests.sh", ".github/workflows/ci.yml"] {
            #expect(!(try Self.read(f)).contains("900"), "\(f)")
        }
    }

    @Test func theShardsAreFourAndSerialByDefault() throws {
        let s = try Self.read("scripts/ci/run-tests.sh")
        #expect(s.contains("SHARDS=\"${SHARDS:-4}\""))
        #expect(s.contains("--no-parallel"))
    }
}
