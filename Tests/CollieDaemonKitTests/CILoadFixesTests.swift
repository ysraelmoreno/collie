import Testing
import Foundation
import CollieProtocol
@testable import CollieDaemonKit

/// p1-2: the four tests the 6-shard CI (6 processes on 3 cores) failed by load are tolerant: the two perf tests prove
/// "linear" by a ratio plus a loose bound, the design engine's start wait is configurable (tests pass 60 s), and the
/// helper test waits for `ready` with the fallback's reason in its messages. Shape checks by `#filePath`, plus one unit.
@Suite struct CILoadFixesTests {
    private static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private static let root = dir.deletingLastPathComponent().deletingLastPathComponent()
    private static func read(_ rel: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appendingPathComponent(rel)), as: UTF8.self)
    }
    /// The body of `func <name>` up to the next `@Test` (or the end).
    private static func body(_ text: String, _ name: String) -> String {
        guard let r = text.range(of: "func \(name)") else { return "" }
        let rest = text[r.upperBound...]
        return String(rest[..<(rest.range(of: "@Test")?.lowerBound ?? rest.endIndex)])
    }

    @Test func pushOutputPerfHasARatioAndLooseBounds() throws {
        let b = Self.body(try Self.read("Tests/CollieDaemonKitTests/PushOutputPerfTests.swift"), "hostileInputStaysLinear")
        #expect(!b.isEmpty, "hostileInputStaysLinear is gone")
        // p1-3: the ratio is `expectLinear`'s (8x, floored at 5 ms); the limit-2000 bound stays
        #expect(!b.contains(".seconds(1)") && b.contains("< .seconds(5)") && b.contains("expectLinear(small:"))
    }

    @Test func scrubPerfHasARatioAndALooseBound() throws {
        let b = Self.body(try Self.read("Tests/CollieDaemonKitTests/MemoryCaptureTests.swift"), "scrubIsLinearOnBigText")
        // p1-3: the ratio is `expectLinear`'s (8x, floored at 5 ms), no absolute bound
        #expect(!b.contains("< .seconds(") && b.contains("expectLinear(small:"))
        #expect(b.contains("hasSuffix(\" [hidden]\")"))   // the content checks stay
    }

    @Test func figcraftServerStartTimeoutDefaultsToTenSeconds() throws {
        let s = try Self.read("Sources/CollieDaemonKit/Design/FigcraftServer.swift")
        #expect(s.contains("startTimeout: Duration = .seconds(10)"))
        #expect(s.contains("healthy(port, within: startTimeout)") && !s.contains("within: .seconds(10)"))
    }

    @Test func figcraftFixturePassesSixtySeconds() throws {
        let s = try Self.read("Tests/CollieDaemonKitTests/FigcraftServerTests.swift")
        #expect(s.contains("static let startTimeout: Duration = .seconds(60)"))
        #expect(s.components(separatedBy: "startTimeout: Self.startTimeout").count - 1 == 2)   // both `server(...)`
    }

    @Test func helperTestWaitsForReadyAndSaysWhy() throws {
        let src = try Self.read("Tests/CollieDaemonKitTests/DeviceHelperTests.swift")
        // c12-3: the wait for `ready` lives in the shared `fx.ready()`, so every DeviceHelper test gets it
        let ready = Self.body(src, "ready")
        #expect(ready.contains("await h.recover(); return await h.state == .ready"))
        #expect(ready.contains("helper never ready: "))
        let b = Self.body(src, "uiAndScreenReadThroughTheHelperWithItsStates")
        let expects = b.components(separatedBy: "\n").filter { $0.contains("#expect(") }
        #expect(expects.count >= 6 && expects.allSatisfy { $0.contains("why") }, "\(expects)")
        // the helper is made ready before the first read of the screen
        #expect((b.range(of: "fx.ready()")?.lowerBound).map { i in b.range(of: "device.ui").map { i < $0.lowerBound } ?? false } == true)
    }

    @Test func aShortStartTimeoutGivesUpQuickly() async throws {
        let fake = Self.root.appendingPathComponent("Tests/Fixtures/fake-figcraft-server.sh")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-cilf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = engineDir(fake, in: dir), port = UInt16.random(in: 52000...58000)
        let s = FigcraftServer(engine: { FigcraftEngine(dir: e, version: nil, source: .env) }, dataDir: dir.appendingPathComponent("data"),
                               runDir: dir.appendingPathComponent("run"), port: port,
                               env: ["COLLIE_FAKE_FIG_SERVER_HANG": "1"], startTimeout: .milliseconds(200))
        let t0 = ContinuousClock.now
        var error: ProtocolError?
        do { _ = try await s.ensureRunning() } catch let err { error = err }
        let took = ContinuousClock.now - t0
        await s.stop()
        #expect(took < .seconds(5), "\(took)")
        #expect(error?.code == .unavailable && error?.message.hasPrefix("design engine did not start (no answer on 127.0.0.1:") == true,
                "\(String(describing: error))")
    }
}
