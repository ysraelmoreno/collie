import Foundation
import Testing
@testable import CollieTerminal

/// c10-2: the PTY retry also covers XNU's negative internal codes (-6, EREDRIVEOPEN), and two test races wait for the
/// real property instead of a task that may not have started. Shape checks read the tests by `#filePath`.
/// No git guard over `Sources/`: c10-4's `noTestProvesImmutabilityWithGit` forbids it (fails on the next commit).
@Suite struct CIRaceFixesTests {
    private static let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    /// From `func name(` to the next `@Test` (or the end).
    private static func body(_ rel: String, _ name: String) throws -> String {
        let t = String(decoding: try Data(contentsOf: tests.appendingPathComponent(rel)), as: UTF8.self)
        let s = try #require(t.range(of: "func \(name)("), "\(name) not in \(rel)")
        let rest = t[s.upperBound...]
        return String(rest[..<(rest.range(of: "@Test")?.lowerBound ?? rest.endIndex)])
    }

    @Test func negativeErrnoTwiceThenPasses() throws {
        var calls = 0
        let v = try PTYProcess.retryingTransient { () throws -> Int in
            calls += 1
            if calls < 3 { throw PTYError.spawnFailed(errno: -6) }
            return 7
        }
        #expect(v == 7 && calls == 3)
    }

    @Test func negativeErrnoAlwaysFailsAfterEightTries() {
        var calls = 0
        #expect(throws: PTYError.spawnFailed(errno: -6)) {
            try PTYProcess.retryingTransient { () throws -> Int in calls += 1; throw PTYError.spawnFailed(errno: -6) }
        }
        #expect(calls == 8)
    }

    @Test func eaccesFailsAtOnce() {
        var calls = 0
        #expect(throws: PTYError.spawnFailed(errno: EACCES)) {
            try PTYProcess.retryingTransient { () throws -> Int in calls += 1; throw PTYError.spawnFailed(errno: EACCES) }
        }
        #expect(calls == 1)
    }

    @Test func detachKeychainOrderReadsFromTheDetach() throws {
        let b = try Self.body("CollieDaemonKitTests/NetworkHostMigrationTests.swift", "detachHostWithABlockedKeychainReturnsWithTheProxyRestored")
        #expect(b.contains("let n0 = mac.log.count") && b.contains("log[n0..<restore]"))
        #expect(!b.contains("restore! < kc!") && !b.contains("lastIndex"))
    }

    @Test func correctionWaitsForTheCuratorQueueBeforeRelevant() throws {
        let b = try Self.body("CollieDaemonKitTests/CorrectionTests.swift", "correct")
        let wait = try #require(b.range(of: "queued(kind: .correction).isEmpty"))
        let guarded = try #require(b.range(of: "guard drained else"))
        let next = try #require(b.range(of: "relevant(p, a, \"ok\")"))
        #expect(wait.lowerBound < guarded.lowerBound && guarded.lowerBound < next.lowerBound)
    }
}
