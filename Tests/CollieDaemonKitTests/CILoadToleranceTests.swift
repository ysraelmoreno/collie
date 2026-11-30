import Testing
import Foundation

/// ci-perf p1-3: tests that assumed a deadline or an order load breaks. `expectLinear` itself (linear passes, quadratic
/// fails, the floor keeps an instant run from dividing by noise), plus shape checks by `#filePath` of the tests it fixed.
@Suite struct CILoadToleranceTests {
    private static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private static func read(_ file: String) throws -> String {
        String(decoding: try Data(contentsOf: dir.appendingPathComponent(file)), as: UTF8.self)
    }
    /// The body of `func <name>` up to the next `@Test` (or the end).
    private static func body(_ file: String, _ name: String) throws -> String {
        let text = try read(file)
        guard let r = text.range(of: "func \(name)(") else { return "" }
        let rest = text[r.upperBound...]
        return String(rest[..<(rest.range(of: "@Test")?.lowerBound ?? rest.endIndex)])
    }
    /// Work that costs `n` steps (not a clock: load slows both sizes alike).
    private static func work(_ n: Int) -> Int {
        var acc = 0
        for i in 0..<n { acc = acc &+ (i ^ (acc >> 3)) }
        return acc
    }

    @Test func linearRunPasses() async {
        await expectLinear(small: 50_000) { n in _ = Self.work(n) }
    }

    @Test func quadraticRunFails() async {
        await withKnownIssue("n² steps: 8x the size is ~64x the time") {
            await expectLinear(small: 300) { n in _ = Self.work(n * n) }
        }
    }

    @Test func instantRunPassesByTheFloor() async {
        await expectLinear(small: 1) { _ in }
    }

    @Test func perfTestsMeasureGrowthNotSpeed() throws {
        let tests = [("MemoryCaptureTests.swift", "scrubIsLinearOnBigText"), ("ClaudeImportTests.swift", "unclosedTagsStayLinear"),
                     ("PushOutputPerfTests.swift", "hostileInputStaysLinear"), ("HybridSearchTests.swift", "hybridSearchFast")]
        for (file, name) in tests {
            let b = try Self.body(file, name)
            #expect(b.contains("expectLinear(small:"), "\(name) does not use expectLinear")
            #expect(!b.contains("took / max(") && !b.contains("< .milliseconds(300)"), "\(name) keeps its own ratio or budget")
        }
        for name in ["scrubIsLinearOnBigText", "unclosedTagsStayLinear"] {
            let file = name.hasPrefix("scrub") ? "MemoryCaptureTests.swift" : "ClaudeImportTests.swift"
            #expect(!(try Self.body(file, name)).contains("< .seconds("), "\(name) keeps an absolute bound")
        }
    }

    @Test func hybridBudgetOnlyWhenMeasuring() throws {
        let s = try Self.read("HybridSearchTests.swift")
        #expect(s.contains(#"@Test(.enabled(if: ProcessInfo.processInfo.environment["COLLIE_PERF"] == "1"))"#))
        #expect(try Self.body("HybridSearchTests.swift", "hybridSearchBudget").contains("< .milliseconds(300)"))
    }

    @Test func pastingTerminalWaitsForBracketedPaste() throws {
        let s = try Self.read("WorkChatCommandTests.swift")
        let term = s[s.range(of: "private func term(")!.lowerBound...]
        let helper = term[..<term.range(of: "\n}\n")!.lowerBound]
        #expect(helper.contains("if command == pasting") && helper.contains("waitFor(10) { await d.router.asks.pasteEnabled(t.uuid) }"))
    }

    @Test func designSetupRunsUncapped() throws {
        for (file, name, cap) in [("DesignSystemTests.swift", "newFileWarnsWhenScopeLockIsHeld", ".seconds(2)"),
                                  ("DesignSystemTests.swift", "createAndPublishKeepOneDeadline", ".seconds(4)"),
                                  ("DesignCommandTests.swift", "timedOutEditDropsItsClient", ".milliseconds(1500)")] {
            let b = try Self.body(file, name)
            #expect(!b.isEmpty && !b.contains("timeoutCap:"), "\(name) caps its setup")
            #expect(b.contains("d.router.design.setTimeoutCap(\(cap))"), "\(name)")
        }
        #expect(try Self.body("DesignCommandTests.swift", "timedOutEditDropsItsClient").contains("setTimeoutCap(nil)"))
    }

    @Test func backgroundVectorsProvedByAGateNotAClock() throws {
        let b = try Self.body("HybridSearchTests.swift", "vectorsFillInBackground")
        #expect(!b.contains("< .seconds(1)") && !b.contains("Thread.sleep") && b.contains("gate.wait()"))
        #expect(b.contains("relevant waited for the embeddings"))
    }

    @Test func importWaitsForTheProductDeadline() throws {
        let s = try Self.read("ArtifactImportTests.swift")
        #expect(s.contains("waitFor(120)") && s.contains(#"!= .string("importing")"#))
        #expect(try Self.body("ArtifactImportTests.swift", "agentHTMLBecomesScreen").contains("try await settled(p, m, id)"))
    }

    @Test func tokenDeadlineScenariosAreFarApart() throws {
        let b = try Self.body("ArtifactTests.swift", "systemTokensShareTheExportDeadline")
        #expect(b.contains(#"fx.set("slow-variable.list@Brand", "60")"#) && b.contains("< .seconds(40)") && b.contains("design system tokens unavailable"))
    }
}
