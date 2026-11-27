import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieDaemonKit   // UnixSocketServer: a fake daemon that refuses
@testable import CollieClient

/// w2-1: the app's mirror of the andares (`apply` fed directly, as `DaemonClientTests`) and `AndarInfo`.
@MainActor @Suite struct AndarClientTests {
    private let none = Paths(root: URL(fileURLWithPath: "/tmp/collie-none"))
    private func andar(_ n: String, _ state: Andar.State = .ativo) -> Andar {
        Andar(name: n, paddockId: UUID(), branch: "collie/andar/\(n)", base: "abc", path: "/r/andar-\(n)", createdAt: Date(timeIntervalSince1970: 0), state: state)
    }

    @Test func andarEventInsertsAndUpdatesById() {
        let c = DaemonClient(paths: none)
        var a = andar("x")
        c.apply(.andar(a)); c.apply(.andar(andar("y")))
        #expect(c.andares.map(\.name) == ["x", "y"])
        a.state = .pronto
        c.apply(.andar(a))
        #expect(c.andares.count == 2 && c.andares[0].state == .pronto)
    }

    @Test func andarRemovedRemoves() {
        let c = DaemonClient(paths: none)
        let a = andar("x"), b = andar("y")
        c.apply(.andar(a)); c.apply(.andar(b))
        c.apply(.andarRemoved(a.id))
        #expect(c.andares.map(\.name) == ["y"])
        c.apply(.andarRemoved(UUID()))   // unknown: nothing
        #expect(c.andares.map(\.name) == ["y"])
    }

    @Test func snapshotReplacesTheList() {
        let c = DaemonClient(paths: none)
        c.apply(.andar(andar("x")))
        let b = andar("y")
        c.apply(snapshot: WorkspaceSnapshot(terminals: [], connections: [], badges: [:], andares: [b]))
        #expect(c.andares == [b], "a reconnect's list is the snapshot's")
        c.apply(snapshot: WorkspaceSnapshot(terminals: [], connections: [], badges: [:]))   // an older daemon: no andares
        #expect(c.andares.isEmpty)
    }

    @Test func andarInfoDecodesRows() {
        let reply: JSONValue = .object(["andares": .array([
            .object(["name": .string("x"), "branch": .string("collie/andar/x"), "state": .string("ativo"), "commits": .number(2),
                     "terminals": .array([.string("w1")])]),
            .object(["name": .string("gone"), "branch": .string("collie/andar/gone"), "state": .string("novoEstado"), "commits": .null,
                     "terminals": .array([]), "missing": .bool(true)]),
            .object(["nope": .bool(true)]),   // unreadable: skipped
        ])])
        let rows = AndarInfo.rows(reply)
        #expect(rows == [
            AndarInfo(name: "x", branch: "collie/andar/x", state: .ativo, commits: 2, terminals: ["w1"], missing: false),
            AndarInfo(name: "gone", branch: "collie/andar/gone", state: .ativo, commits: nil, terminals: [], missing: true),
        ])
        #expect(AndarInfo.rows(nil).isEmpty && AndarInfo.rows(.object([:])).isEmpty)
    }

    @Test func daemonErrorPropagates() async throws {
        let root = URL(fileURLWithPath: "/tmp/collie-\(UUID().uuidString.prefix(8))"), paths = Paths(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "fake-token".write(to: paths.adminTokenFile, atomically: true, encoding: .utf8)
        let server = UnixSocketServer(path: paths.socket) { req in
            Response(id: req.id, ok: false, error: ProtocolError(code: .notFound, message: "\(req.command) \(req.args["paddock"].map { "\($0)" } ?? "")"))
        }
        try server.start(); defer { server.stop() }
        let c = DaemonClient(paths: paths), p = UUID()
        do { _ = try await c.andarInfo(paddock: p); Issue.record("no error") }
        catch let e as ProtocolError { #expect(e.code == .notFound && e.message.contains("admin.andar.list")) }
        do { _ = try await c.newAndar(paddock: p, name: "x"); Issue.record("no error") }
        catch let e as ProtocolError { #expect(e.code == .notFound && e.message.contains("admin.andar.new")) }
        do { try await c.dropAndar(paddock: p, name: "x"); Issue.record("no error") }
        catch let e as ProtocolError { #expect(e.code == .notFound && e.message.contains("admin.andar.drop")) }
    }
}
