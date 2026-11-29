import Testing
import Foundation
@testable import CollieDaemonKit

/// c10-3: the router's `loopTiming` (tests only) sets the poll and prompt-retry wait of the engines it starts; nil
/// keeps production's 15 s and 20 s. The command tests that ran a `cat` agent slept ~51 s each on those fixed naps.
@Suite(.serialized, .timeLimit(.minutes(2))) struct LoopTimingSeamTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static func source(_ rel: String) throws -> String { try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8) }
    private static let fiveTests = ["aCancelledWorkRunNeverLeavesThePaddockReserved", "stopEndsARunningLoop",
                                    "aCheckThatAlreadyPassesStopsTheLoopInItsPreCheck", "concurrentRunsStartOneLoop", "secondRunIsRefused"]

    @Test func withNoTimingTheEngineHasProductionsWaits() async throws {
        try await withDaemon { d, _ in
            let e = await d.router.loopEngine(host: LoopFakeHost(dir: URL(fileURLWithPath: "/tmp/c10-3-\(UUID().uuidString.prefix(8))")))
            let (poll, w) = (await e.poll, await e.promptRetryWait)
            #expect(poll == .seconds(15) && w == .seconds(20))
        }
    }

    @Test func withATimingTheEngineHasTheGivenWaits() async throws {
        try await withDaemon { d, _ in
            await d.router.setTiming((.milliseconds(50), .zero))
            let e = await d.router.loopEngine(host: LoopFakeHost(dir: URL(fileURLWithPath: "/tmp/c10-3-\(UUID().uuidString.prefix(8))")))
            let (poll, w) = (await e.poll, await e.promptRetryWait)
            #expect(poll == .milliseconds(50) && w == .zero)
        }
    }

    /// The body of one of the five, timed: it slept ~51 s on the engine's naps; generous margin, not 2 s.
    @Test func aCommandTestThatRunsALoopEndsInUnder12Seconds() async throws {
        let clock = ContinuousClock()
        let took = try await clock.measure { try await WorkLoopCommandTests().secondRunIsRefused() }
        #expect(took < .seconds(12), "secondRunIsRefused took \(took)")
    }

    @Test func theRouterHasTheSeamAndItsDefaultIsTheBareEngine() throws {
        let s = try Self.source("Sources/CollieDaemonKit/WorkLoopCommands.swift")
        #expect(s.contains("loopTiming.map { WorkLoop(store: work, host: host, poll: $0.poll, promptRetryWait: $0.promptRetryWait) }"))
        #expect(s.contains("?? WorkLoop(store: work, host: host)\n"), "the default must be the engine with no arguments")
        #expect(try Self.source("Sources/CollieDaemonKit/CommandRouter.swift").contains("var loopTiming: (poll: Duration, promptRetryWait: Duration)?"))
    }

    @Test func theFiveCommandTestsSetTheTiming() throws {
        let s = try Self.source("Tests/CollieDaemonKitTests/WorkLoopCommandTests.swift")
        for name in Self.fiveTests {
            let start = try #require(s.range(of: "@Test func \(name)()"), "\(name) missing")
            let rest = s[start.upperBound...]
            let body = rest[..<(rest.range(of: "@Test func ")?.lowerBound ?? rest.endIndex)]
            #expect(body.contains("set(loopTiming: (.milliseconds(50), .zero))"), "\(name) does not set loopTiming")
        }
    }

    /// No test sets a timing of 1 s or more: the seam exists to cut the naps.
    @Test func noTestSetsATimingOfASecondOrMore() throws {
        let dir = Self.root.appendingPathComponent("Tests")
        let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(!files.isEmpty)
        for f in files where f.lastPathComponent != "LoopTimingSeamTests.swift" {
            for line in try String(contentsOf: f, encoding: .utf8).split(separator: "\n") where line.contains("loopTiming: (") {
                #expect(!line.contains(".seconds(") && !line.contains(".minutes("), "\(f.lastPathComponent): \(line)")
            }
        }
    }

    /// Production: only the router's two files change in Sources (checked only where the repo has history).
    @Test func onlyTheRoutersFilesChangeInSources() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git", "-C", Self.root.path, "diff", "--name-only", "HEAD", "--", "Sources"]
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        guard (try? p.run()) != nil else { return }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return }
        let changed = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        let allowed: Set = ["Sources/CollieDaemonKit/WorkLoopCommands.swift", "Sources/CollieDaemonKit/CommandRouter.swift"]
        #expect(changed.allSatisfy(allowed.contains), "\(changed)")
    }
}

private extension CommandRouter {
    func setTiming(_ t: (poll: Duration, promptRetryWait: Duration)?) { loopTiming = t }
}
