import Testing
import Foundation

/// p2-2: run-tests.sh failed a shard that passed with a known issue (final line starting with ━, run 46311838106) and
/// died with exit 2 on `sort | head` under pipefail while writing summary.md. Read-only checks by `#filePath`; the
/// behaviour itself is covered by scripts/ci/test-run-tests.sh with a fake `swift`.
@Suite struct CIRunnerVerdictTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static func read(_ rel: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appendingPathComponent(rel)), as: UTF8.self)
    }
    private static func script() throws -> String { try read("scripts/ci/run-tests.sh") }
    /// The script's lines without comments.
    private static func code() throws -> [String] {
        try script().components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
    }

    /// The value of SUMMARY_MARK='...' in run-tests.sh.
    static func mark(_ s: String) -> String? {
        guard let r = s.range(of: #"(?m)^SUMMARY_MARK='([^']*)'"#, options: .regularExpression) else { return nil }
        return String(s[r].dropFirst("SUMMARY_MARK='".count).dropLast())
    }

    /// The extractor of run-tests.sh: N from the final line, nil when the line is not one; passed when "passed after".
    static func extract(_ line: String, mark: String) -> (n: Int, passed: Bool)? {
        let re = try! NSRegularExpression(pattern: "^(\(mark)) Test run with ([0-9]+) tests? ")
        guard let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let r = Range(m.range(at: 2), in: line), let n = Int(line[r]) else { return nil }
        return (n, line.contains(" passed after "))
    }

    @Test func theMarkIsOneVariableWithTheKnownIssueSymbol() throws {
        let m = try #require(Self.mark(try Self.script()))
        #expect(Set(m.components(separatedBy: "|")) == ["✔", "✘", "━"])
    }

    @Test func noLooseCheckOrCrossAlternationIsLeft() throws {
        let s = try Self.script()
        #expect(!s.contains("(✔|✘)"))
        #expect(!s.contains("\"✔ Test"), "the quarantine lane reads the mark too")
        let uses = try Self.code().filter { $0.contains("$SUMMARY_MARK") }
        #expect(uses.count >= 3, "final line grep, count sed, quarantine lane: \(uses)")
    }

    @Test func noPipeIntoAReaderThatStopsEarly() throws {
        for l in try Self.code() {
            #expect(l.range(of: #"\|\s*head\b"#, options: .regularExpression) == nil, "\(l)")
            #expect(l.range(of: #"\|\s*sed -n [0-9]+p"#, options: .regularExpression) == nil, "\(l)")
            #expect(l.range(of: #"\|\s*grep -[a-zA-Z]*q"#, options: .regularExpression) == nil, "\(l)")
        }
        #expect(try Self.script().contains("> \"$OUT/tests.sorted\""))
    }

    @Test func theReportComesAfterTheVerdictAndCannotChangeIt() throws {
        let c = try Self.code()
        let verdict = try #require(c.firstIndex { $0.contains("[ \"$bad\" = 0 ] ||") })
        let loop = try #require(c.firstIndex { $0.hasPrefix("bad=0") })
        let call = try #require(c.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("( report ) ||") })
        #expect(loop < call && call < verdict)
        #expect(!c.contains { $0.trimmingCharacters(in: .whitespaces) == "report" }, "a bare call would let its failure exit")
    }

    @Test func theExtractorReadsTheThreeFormsOfTheFinalLine() throws {
        let m = try #require(Self.mark(try Self.script()))
        let ok = Self.extract("✔ Test run with 2622 tests in 324 suites passed after 1070.894 seconds.", mark: m)
        #expect(ok?.n == 2622 && ok?.passed == true)
        let bad = Self.extract("✘ Test run with 3 tests in 1 suite failed after 1.0 seconds with 1 issue.", mark: m)
        #expect(bad?.n == 3 && bad?.passed == false)
        let known = Self.extract("━ Test run with 2622 tests in 324 suites passed after 1070.894 seconds with 1 known issue.", mark: m)
        #expect(known?.n == 2622 && known?.passed == true)
        let knownFail = Self.extract("━ Test run with 3 tests in 1 suite failed after 1.0 seconds with 1 known issue and 2 issues.", mark: m)
        #expect(knownFail?.n == 3 && knownFail?.passed == false)
    }

    @Test func theExtractorRejectsLinesWithoutACount() throws {
        let m = try #require(Self.mark(try Self.script()))
        #expect(Self.extract("━ Test run with tests passed after 1.0 seconds.", mark: m) == nil)
        #expect(Self.extract("◇ Test run started.", mark: m) == nil)
        #expect(Self.extract("  ━ Test run with 3 tests in 1 suite passed after 1.0 seconds.", mark: m) == nil)
    }

    @Test func theHarnessCoversKnownIssuesBigRunsAndAFailedReport() throws {
        let h = try Self.read("scripts/ci/test-run-tests.sh")
        for k in ["━ Test run with", "with 1 known issue", "ran 2 tests, expected 3", "Broken pipe", "5000",
                  "the verdict above stands", "mkdir -p \"$T/o/tests.tsv\""] {
            #expect(h.contains(k), "\(k)")
        }
    }
}
