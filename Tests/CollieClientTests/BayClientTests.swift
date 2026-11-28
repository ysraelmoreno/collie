import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieDaemonKit   // UnixSocketServer: a fake daemon that refuses
@testable import CollieClient

/// w2-1: the app's mirror of the bays (`apply` fed directly, as `DaemonClientTests`) and `BayInfo`.
@MainActor @Suite struct BayClientTests {
    private let none = Paths(root: URL(fileURLWithPath: "/tmp/collie-none"))
    private func bay(_ n: String, _ state: Bay.State = .ativo) -> Bay {
        Bay(name: n, paddockId: UUID(), branch: "collie/bay/\(n)", base: "abc", path: "/r/bay-\(n)", createdAt: Date(timeIntervalSince1970: 0), state: state)
    }

    @Test func bayEventInsertsAndUpdatesById() {
        let c = DaemonClient(paths: none)
        var a = bay("x")
        c.apply(.bay(a)); c.apply(.bay(bay("y")))
        #expect(c.bays.map(\.name) == ["x", "y"])
        a.state = .pronto
        c.apply(.bay(a))
        #expect(c.bays.count == 2 && c.bays[0].state == .pronto)
    }

    @Test func bayRemovedRemoves() {
        let c = DaemonClient(paths: none)
        let a = bay("x"), b = bay("y")
        c.apply(.bay(a)); c.apply(.bay(b))
        c.apply(.bayRemoved(a.id))
        #expect(c.bays.map(\.name) == ["y"])
        c.apply(.bayRemoved(UUID()))   // unknown: nothing
        #expect(c.bays.map(\.name) == ["y"])
    }

    @Test func snapshotReplacesTheList() {
        let c = DaemonClient(paths: none)
        c.apply(.bay(bay("x")))
        let b = bay("y")
        c.apply(snapshot: WorkspaceSnapshot(terminals: [], connections: [], badges: [:], bays: [b]))
        #expect(c.bays == [b], "a reconnect's list is the snapshot's")
        c.apply(snapshot: WorkspaceSnapshot(terminals: [], connections: [], badges: [:]))   // an older daemon: no bays
        #expect(c.bays.isEmpty)
    }

    @Test func bayInfoDecodesRows() {
        let reply: JSONValue = .object(["bays": .array([
            .object(["name": .string("x"), "branch": .string("collie/bay/x"), "state": .string("ativo"), "commits": .number(2),
                     "terminals": .array([.string("w1")])]),
            .object(["name": .string("gone"), "branch": .string("collie/bay/gone"), "state": .string("novoEstado"), "commits": .null,
                     "terminals": .array([]), "missing": .bool(true)]),
            .object(["nope": .bool(true)]),   // unreadable: skipped
        ])])
        let rows = BayInfo.rows(reply)
        #expect(rows == [
            BayInfo(name: "x", branch: "collie/bay/x", state: .ativo, commits: 2, terminals: ["w1"], missing: false),
            BayInfo(name: "gone", branch: "collie/bay/gone", state: .ativo, commits: nil, terminals: [], missing: true),
        ])
        #expect(BayInfo.rows(nil).isEmpty && BayInfo.rows(.object([:])).isEmpty)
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
        do { _ = try await c.bayInfo(paddock: p); Issue.record("no error") }
        catch let e as ProtocolError { #expect(e.code == .notFound && e.message.contains("admin.bay.list")) }
        do { _ = try await c.newBay(paddock: p, name: "x"); Issue.record("no error") }
        catch let e as ProtocolError { #expect(e.code == .notFound && e.message.contains("admin.bay.new")) }
        do { try await c.dropBay(paddock: p, name: "x"); Issue.record("no error") }
        catch let e as ProtocolError { #expect(e.code == .notFound && e.message.contains("admin.bay.drop")) }
    }
}
