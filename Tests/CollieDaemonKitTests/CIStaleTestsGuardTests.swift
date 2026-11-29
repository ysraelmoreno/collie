import Testing
import Foundation

/// c9-2: seven tests went stale when the product changed on purpose and only the CI saw it. These shape checks read
/// the fixed tests by `#filePath` and pin the premise each fix depends on, so the next drift shows up here first.
@Suite struct CIStaleTestsGuardTests {
    private static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    /// The body of `@Test func name` in `file`: from its declaration to the next `@Test` (or the end of the file).
    private static func body(_ file: String, _ name: String) throws -> String {
        let text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
        let start = try #require(text.range(of: "func \(name)("), "\(name) not in \(file)")
        let rest = text[start.upperBound...]
        return String(rest[..<(rest.range(of: "@Test")?.lowerBound ?? rest.endIndex)])
    }

    @Test func hooksTestDoesNotDependOnTmpCollie() throws {
        let b = try Self.body("HarnessGitHooksTests.swift", "theDaemonGivesEachTerminalItsHooksAndAnswersTheHook")
        let overrides = b.contains("$0.collieExecutable = URL(fileURLWithPath: \"/usr/bin/true\")")
        #expect(!FileManager.default.isExecutableFile(atPath: "/tmp/collie") || overrides)
        #expect(overrides, "the hooks test must set an executable collieExecutable, not rely on testConfig's /tmp/collie")
    }

    @Test func loopNitsTaskIsGreenOk() throws {
        let b = try Self.body("LoopNitsTests.swift", "cancelLoopsWaitsForTheLoopToWriteCancelled")
        #expect(b.contains("\"green-ok\": .bool(true)"), "without green-ok the loop stops at checkAlreadyGreen")
    }

    @Test func memoryFlagSetupResolvesAUserPrompt() throws {
        let b = try Self.body("MemoryFlagTests.swift", "setup")
        #expect(b.contains("resolvePending(for: t.uuid, correction: false, user: true)"))
    }

    @Test func retractionTestStartsTwoSessions() throws {
        let b = try Self.body("MemoryRetractionTests.swift", "newSessionNoRetraction")
        #expect(b.components(separatedBy: "mem.noteSession(a,").count - 1 == 2)
    }

    @Test func cursorInjectTestReadsTheWriteNotTheConfirmation() throws {
        let b = try Self.body("PromptDeliveryTests.swift", "cursorInjectHasNoInstruction")
        #expect(b.contains("t.cancel()") && b.contains("firstChunk(w)"))
        #expect(!b.contains("\n        try await asks.inject("), "awaiting the inject waits for a confirmation `cat` never gives")
    }

    @Test func askCheckFailureShowsResultAndScrollback() throws {
        let b = try Self.body("AskCheckTests.swift", "daemonRefusesAGreenCheckAndSendsWithGreenOk")
        #expect(b.contains("\"ask.result\"") && b.contains("suffix(400)") && b.contains("scrollback de B"))
    }
}
