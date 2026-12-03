import Testing
import Foundation

/// c10-4: what the two static audits of `Tests/` left. No guard proves "nothing changed" with git (it fails on the first
/// commit that touches the code), the clock races wait for their condition, and the rename's last names are gone.
/// Shape checks that read the tests by `#filePath`.
@Suite struct CIAuditFixesTests {
    private static let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private static func text(_ rel: String) throws -> String {
        String(decoding: try Data(contentsOf: tests.appendingPathComponent(rel)), as: UTF8.self)
    }
    /// From `func name(` to the next `@Test` (or the end).
    private static func body(_ rel: String, _ name: String) throws -> String {
        let t = try text(rel)
        let s = try #require(t.range(of: "func \(name)("), "\(name) not in \(rel)")
        let rest = t[s.upperBound...]
        return String(rest[..<(rest.range(of: "@Test")?.lowerBound ?? rest.endIndex)])
    }
    private static let sha = try! NSRegularExpression(pattern: #""(?=[0-9a-f]*[0-9])[0-9a-f]{7,40}""#)

    /// Lines that run git diff/log over `Sources` or against a fixed sha, as "line: text". ponytail: line-based, the
    /// calls it replaced fit on one line.
    static func immutabilityGuards(_ text: String) -> [String] {
        text.components(separatedBy: "\n").enumerated().compactMap { i, l in
            guard l.contains("\"diff\"") || l.contains("\"log\"") || l.contains("git diff") || l.contains("git log") else { return nil }
            let fixed = sha.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)) != nil
            return l.contains("Sources") || fixed ? "\(i + 1): \(l)" : nil
        }
    }

    @Test func noTestProvesImmutabilityWithGit() throws {
        let files = try #require(FileManager.default.enumerator(at: Self.tests, includingPropertiesForKeys: nil))
        var hits: [String] = [], n = 0
        // the two scanners hold the shapes they look for as fixtures
        for case let f as URL in files where f.pathExtension == "swift"
            && !["CIAuditFixesTests.swift", "CIShardGuardTests.swift"].contains(f.lastPathComponent) {
            n += 1
            hits += Self.immutabilityGuards(String(decoding: try Data(contentsOf: f), as: UTF8.self))
                .map { "\(f.path.replacingOccurrences(of: Self.tests.path + "/", with: "")):\($0)" }
        }
        #expect(n > 300, "walked \(n) files")
        #expect(hits.isEmpty, "\(hits.joined(separator: "\n"))")
    }

    @Test func theScanFlagsSourcesAndFixedShas() {
        #expect(Self.immutabilityGuards(#"p.arguments = ["-C", root.path, "diff", "--stat", "HEAD", "--", "Sources"]"#).count == 1)
        #expect(Self.immutabilityGuards("_ = try git([\"log\", \"b29401df\"])").count == 1)   // escaped: the shard scan reads this file
        #expect(Self.immutabilityGuards(#"let r = try await git(repo, "log", "--format=%s")"#).isEmpty)
        #expect(Self.immutabilityGuards(#"x.contains("git log")"#).isEmpty)
    }

    @Test func correctionTestsWaitInsteadOfSleeping() throws {
        for name in ["duplicateLeavesOneProposal", "detectorBoundsAndRate"] {
            let b = try Self.body("CollieDaemonKitTests/CorrectionTests.swift", name)
            let wait = try #require(b.range(of: "guard await waitFor("), "\(name): no waitFor")
            #expect(!b.contains(".milliseconds(500)"), "\(name) still sleeps 500 ms")
            let pause = try #require(b.range(of: "Task.sleep("), "\(name): no re-check after the wait")
            #expect(pause.lowerBound > wait.lowerBound, "\(name): the short pause comes after the wait")
        }
    }

    @Test func askTestsWaitForBsBootBeforeTheShortAsk() throws {
        for (file, name) in [("AskClockTests.swift", "injectedHeldCapFreesTheSlot"), ("AskTests.swift", "timedOutTurnHoldsSlotForNextQueued")] {
            let b = try Self.body("CollieDaemonKitTests/" + file, name)
            // waitFor (AskClockTests) or onChange(d.changed, ...) since p3-2 (AskTests): the boot condition itself is what counts
            let boot = try #require(b.range(of: #"{ await d.scrollbackText(bid).contains("up") }"#), "\(name): no boot wait")
            let ask = try #require(b.range(of: #"ask(p, a, "B", "first-prompt""#))
            #expect(boot.lowerBound < ask.lowerBound, "\(name): the boot wait comes before the ask")
        }
        let lost = try Self.body("CollieDaemonKitTests/AskClockTests.swift", "injectedCapRecoversFromALostHook")
        #expect(lost.contains(#""q\(n)", timeout: 10)"#) && !lost.contains(#""q\(n)", timeout: 2)"#), "q3..q5 keep a short budget")
    }

    @Test func remoteAttachMeasuresTheTotal() throws {
        let b = try Self.body("CollieDaemonKitTests/RemoteAttachTests.swift", "outputIsCoalescedNothingDropped")
        #expect(b.contains("Double(frames) <= elapsed * 10 + 5"), "\(b)")
        #expect(!b.contains("timeIntervalSince") && !b.contains("Date()"), "a per-second window on arrival is back")
    }

    @Test func theRenamedTestsSayBay() throws {
        let old = "And" + "ar"   // ponytail: in pieces, so the bay sweep does not flag this file
        let canvas = try Self.text("CollieAppTests/CanvasScopeTests.swift"), wave = try Self.text("CollieAppTests/BayWave2FixTests.swift")
        #expect(canvas.contains("func tabViewportRestoresEachTabAndFitsOnFirstBayVisit("))
        #expect(wave.contains("func lastBayDroppedInFullscreenStillAlertsThePatch(") && wave.contains("func firstBayRefusedWithNoBayIsAnAlert("))
        #expect(!canvas.contains(old) && !wave.contains(old))
        let catalog = try Self.text("CollieCoreTests/PluginCatalogTests.swift")
        #expect(!catalog.contains("shipped placeholder"))
    }
}
