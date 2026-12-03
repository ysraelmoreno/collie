import Testing
import Foundation

/// p2-1: back to 4 shards and a quarantine lane (scripts/ci/ci-flaky.txt) that runs the known-flaky tests in an
/// informative step. Read-only shape checks by `#filePath`. No fixed list of entries here: the list only shrinks, so
/// the check is "every entry is valid", and the history lives in git and in docs/ci-quarantine.md.
@Suite struct CIQuarantineTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static func read(_ rel: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appendingPathComponent(rel)), as: UTF8.self)
    }

    /// (pattern, reason) per useful line of a ci-skip.txt-style list; nil for a line with no "  # " reason.
    static func entries(_ text: String) -> [(String, String)?] {
        text.components(separatedBy: "\n").compactMap { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") { return nil }
            guard let r = l.range(of: " # ") else { return .some(nil) }
            return (l[..<r.lowerBound].trimmingCharacters(in: .whitespaces),
                    l[r.upperBound...].trimmingCharacters(in: .whitespaces))
        }
    }

    /// The YAML of the step named `name` in ci.yml: from its "- name:" line to the next one.
    static func step(_ yml: String, _ name: String) -> String? {
        let parts = yml.components(separatedBy: "      - name: ")
        return parts.first { $0.hasPrefix(name + "\n") }
    }

    private static func flaky() throws -> [(String, String)?] { entries(try read("scripts/ci/ci-flaky.txt")) }

    @Test func theListHasEntriesEachWithAPatternAndAReason() throws {
        let e = try Self.flaky()
        #expect(!e.isEmpty)
        for x in e {
            let x = try #require(x, "a line without \"  # reason\"")
            #expect(!x.0.isEmpty && !x.1.isEmpty, "\(x)")
            #expect(!x.0.hasSuffix("$"), "no trailing $: \(x.0)")
        }
    }

    @Test func everyReasonNamesTheRunWhereItFailed() throws {
        for x in try Self.flaky().compactMap({ $0 }) {
            #expect(x.1.range(of: #"^run [0-9]{8,}"#, options: .regularExpression) != nil, "\(x.1)")
        }
    }

    @Test func noEntryIsDuplicated() throws {
        let p = try Self.flaky().compactMap { $0?.0 }
        #expect(Set(p).count == p.count, "\(p)")
    }

    @Test func everyEntryIsOneTestNotAWholeSuite() throws {
        for p in try Self.flaky().compactMap({ $0?.0 }) {
            // a parameterized test ends in its labels, "name\(_:\)" (c0731b63 quarantined hostileInputStaysLinear(_:))
            #expect(p.contains("/") && p.range(of: #"\\\([A-Za-z0-9_:]*\\\)$"#, options: .regularExpression) != nil,
                    "one test, Suite/name() or Suite/name(_:): \(p)")
        }
    }

    @Test func noEntryIsAlsoSkipped() throws {
        let skip = Set(Self.entries(try Self.read("scripts/ci/ci-skip.txt")).compactMap { $0?.0 })
        for p in try Self.flaky().compactMap({ $0?.0 }) { #expect(!skip.contains(p), "\(p)") }
    }

    @Test func runTestsHasTheTwoLanesAndFourShards() throws {
        let s = try Self.read("scripts/ci/run-tests.sh")
        #expect(s.contains("SHARDS=\"${SHARDS:-4}\""))
        #expect(s.contains("CI_LANE"))
        #expect(s.contains("flaky-summary.md"))
        #expect(s.contains("scripts/ci/ci-flaky.txt"))
        for v in ["passou na 1a", "passou na repeticao", "falhou sempre"] { #expect(s.contains(v), "\(v)") }
    }

    @Test func ciHasTheInformativeStepAndItsArtifact() throws {
        let yml = try Self.read(".github/workflows/ci.yml")
        let s = try #require(Self.step(yml, "Testes frageis (informativo)"))
        #expect(s.contains("if: always()"))
        #expect(s.contains("continue-on-error: true"))
        #expect(s.contains("CI_LANE=flaky scripts/ci/run-tests.sh"))
        #expect(s.contains("${{ runner.temp }}/tests-flaky"))
        #expect(s.contains("flaky-summary.md") && s.contains("GITHUB_STEP_SUMMARY"))
        let a = try #require(Self.step(yml, "Logs dos testes frageis"))
        for k in ["name: tests-flaky", "if: always()", "retention-days: 14", "if-no-files-found: ignore"] {
            #expect(a.contains(k), "\(k)")
        }
    }

    @Test func theRequiredTestsStepCanStillFailTheJob() throws {
        let s = try #require(Self.step(try Self.read(".github/workflows/ci.yml"), "Testes"))
        #expect(s.contains("scripts/ci/run-tests.sh"))
        #expect(!s.contains("continue-on-error"))
        #expect(!s.contains("CI_LANE"))
    }

    @Test func thePolicyIsWritten() throws {
        let d = try Self.read("docs/ci-quarantine.md").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        #expect(d.contains("so entra"))
        #expect(d.contains("so encolhe"))
        #expect(d.contains("scripts/ci/ci-flaky.txt"))
    }
}
