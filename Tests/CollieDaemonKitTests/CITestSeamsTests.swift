import Testing
import Foundation
import Synchronization
import CollieCore
@testable import CollieDaemonKit

/// p1-4: the two product seams that let tests isolate CI load (spec docs/superpowers/specs/ci-perf/p1-4.md):
/// the design engine's base port per daemon (`DaemonConfig.figcraftPort`) and `MemoryService`'s `refreshEvery`.
@Suite struct CITestSeamsTests {
    /// A private stored property, read without widening its access (only the config and the router change in Sources).
    private func stored<T>(_ name: String, of x: Any, as: T.Type) -> T? {
        Mirror(reflecting: x).children.first { $0.label == name }?.value as? T
    }
    private func basePort(_ d: Daemon) -> UInt16? { stored("basePort", of: d.router.figcraft, as: UInt16.self) }
    private func root() -> Paths { Paths(root: URL(fileURLWithPath: "/tmp/collie-seam-\(UUID().uuidString.prefix(8))")) }

    @Test func figcraftPortDefaultsToNil() {
        let c = DaemonConfig(paths: root(), collieExecutable: URL(fileURLWithPath: "/tmp/collie"), workspaceId: UUID())
        #expect(c.figcraftPort == nil)
    }

    @Test func routerWithoutPortUsesTheBasePort() throws {
        let p = root(); defer { try? FileManager.default.removeItem(at: p.root) }
        var c = testConfig(p); c.figcraftPort = nil
        #expect(basePort(try Daemon(config: c)) == 47900)   // the router's server, never started
    }

    @Test func routerUsesTheConfiguredPort() throws {
        let p = root(); defer { try? FileManager.default.removeItem(at: p.root) }
        var c = testConfig(p); c.figcraftPort = 54321
        #expect(basePort(try Daemon(config: c)) == 54321)
    }

    @Test func twoTestDaemonsGetDifferentPorts() async throws {
        try await withDaemon { a, _ in
            try await withDaemon { b, _ in
                let pa = basePort(a), pb = basePort(b)
                #expect(pa != nil && pb != nil && pa != 47900 && pa != pb, "\(String(describing: pa)) \(String(describing: pb))")
            }
        }
    }

    /// `n` refreshes after two prompts `gap` apart on a fake clock (the store unchanged in between).
    private func refreshes(every: Duration?, gap: TimeInterval) async throws -> Int {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-seam-\(UUID().uuidString)/memory")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let clock = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        let mem = every.map { MemoryService(globalDir: dir, refreshEvery: $0, now: { clock.withLock { $0 } }) }
            ?? MemoryService(globalDir: dir, now: { clock.withLock { $0 } })
        try await mem.global.run { m in
            try m.store.write(MemoryRecord(kind: .decision, scope: .project, subject: "Rodar testes", title: "Rodar testes", body: ""))
        }
        _ = await mem.relevant(for: UUID(), cwd: dir.path, prompt: "rodar testes")
        clock.withLock { $0 = $0.addingTimeInterval(gap) }
        _ = await mem.relevant(for: UUID(), cwd: dir.path, prompt: "rodar testes")
        return try await mem.global.run { $0.refreshes }
    }

    @Test func refreshEveryDefaultsToFiveSeconds() async throws {
        let mem = MemoryService(globalDir: FileManager.default.temporaryDirectory.appendingPathComponent("collie-seam-\(UUID().uuidString)"))
        let g = await mem.global
        #expect(stored("refreshEvery", of: g, as: TimeInterval.self) == 5)
        #expect(try await refreshes(every: nil, gap: 4.9) == 1)
        #expect(try await refreshes(every: nil, gap: 5.1) == 2)
    }

    @Test func hugeRefreshEveryNeverRefreshesAnUnchangedStore() async throws {
        #expect(try await refreshes(every: .seconds(1_000_000), gap: 6) == 1)
    }

    @Test func fiveSecondsRefreshesTheSecondPrompt() async throws {
        #expect(try await refreshes(every: .seconds(5), gap: 6) == 2)
    }
}
