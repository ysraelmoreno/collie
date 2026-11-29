import Testing
import Foundation

/// c9-3: what was left of the CI. A typed line wraps on the runner's long prompt (items 1-3, one `flat` helper), the
/// bay tag follows the language (4), the cursor preset gained `--trust` (5), `artifact.list` races its import (6).
/// Shape checks that read the fixed tests by `#filePath`, so the next drift shows up here first.
@Suite struct CIWrapGuardTests {
    private static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private static func text(_ file: String) throws -> String {
        try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
    }
    /// The body of `func name` in `file`: from its declaration to the next `@Test` (or the end of the file).
    private static func body(_ file: String, _ name: String) throws -> String {
        let t = try text(file)
        let start = try #require(t.range(of: "func \(name)("), "\(name) not in \(file)")
        let rest = t[start.upperBound...]
        return String(rest[..<(rest.range(of: "@Test")?.lowerBound ?? rest.endIndex)])
    }
    private static let wrapFiles = ["WorkLoopCommandTests.swift", "AskCheckTests.swift", "ShepherdTests.swift"]

    @Test func flatHelperLivesInOneFileAndTheThreeUseIt() throws {
        let support = try Self.text("TestSupport/ScrollbackFlat.swift")
        #expect(support.contains("func flat(_ s: String) -> String") && support.contains("filter { !$0.isWhitespace }"))
        for f in Self.wrapFiles {
            let t = try Self.text(f)
            #expect(t.contains("flat("), "\(f) must compare the scrollback through flat()")
            #expect(!t.contains("filter { !$0.isWhitespace }"), "\(f) copies flat's closure")
        }
    }

    @Test func expectNoticeComparesFlat() throws {
        let b = try Self.body("WorkLoopCommandTests.swift", "expectNotice")
        #expect(b.contains("flat(await d.scrollbackText(s.uuid)).contains(flat(text))"), "\(b)")
    }

    @Test func askAndShepherdCompareFlat() throws {
        let a = try Self.body("AskCheckTests.swift", "daemonRefusesAGreenCheckAndSendsWithGreenOk")
        #expect(a.components(separatedBy: "flat(\"crie o slugify\")").count - 1 == 2, "the !contains and the waitFor")
        let s = try Self.body("ShepherdTests.swift", "injectedTurnHoldsQueue")
        #expect(s.contains("let f = flat(out)") && s.contains("f.contains(\"ASK-OUT\") && !f.contains(\"INJ-DONE\")"))
    }

    @Test func twoBayLoopsPinsTheLanguage() throws {
        let t = try Self.text("TwoBayLoopsTests.swift")
        #expect(t.contains("L10n.$override.withValue(.pt)"))
        for lit in ["\"bay a\"", "\"bay ?\"", ", bay a, ", ", bay b, "] { #expect(!t.contains(lit), "\(lit): the daemon speaks pt here") }
        #expect(t.contains("\"baia a\"") && t.contains("\"baia ?\"") && t.contains("P-a, baia a, branch"))
    }

    @Test func cursorPrefixCarriesTrust() throws {
        let b = try Self.body("SandboxGrantTests.swift", "commandAgentPastEnv")
        #expect(b.contains("\"env X=1 cursor-agent --sandbox disabled --trust --plugin-dir \""))
    }

    @Test func artifactTestWaitsForTheStatus() throws {
        let b = try Self.body("ArtifactTests.swift", "agentRegistersHTML")
        let wait = try #require(b.range(of: "await waitFor("), "no polling for the status")
        let first = try #require(b.range(of: "rows(p, m)"))
        #expect(first.lowerBound > wait.lowerBound, "the first artifact.list read is inside the waitFor")
        #expect(!b.contains("let row = try #require(try await rows(p, m)"), "status asserted on the first read")
    }

    @Test func sourcesUnchanged() throws {
        let root = Self.dir.deletingLastPathComponent().deletingLastPathComponent()
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", root.path, "diff", "--stat", "HEAD", "--", "Sources"]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(p.terminationStatus != 0 || out.isEmpty, "c9-3 changes tests only: \(out)")
    }
}
