import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func idAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func idInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func idBay(_ name: String) -> Bay? { ws.bays.first { $0.name == name } }
    func idPaddock(_ name: String) -> Paddock? { ws.paddocks.first { $0.name == name } }
    func idAddBay(_ a: Bay) { ws.bays.append(a) }
    func idDropBays() { ws.bays.removeAll() }
    func idWorkspace() -> Workspace { ws }
}

/// The `BayTerminalTests` rig: a sandboxing daemon over a fake home with a real repository, paddock `p` and its
/// Shepherd S (served by the router directly, no process).
private final class Rig {
    let f: FakeHome, d: Daemon, paddock: Paddock, s: TerminalRecord

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        var c = testConfig(Paths(root: f.collie), UUID()); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.idAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.idInsert(s)
    }
    func call(_ cmd: String, _ args: [String: JSONValue] = [:]) async -> Response {
        do { return Response(id: "m", ok: true, result: try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: cmd, args: args), from: s.id)) }
        catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    func summon(_ name: String, bay: String) async -> Response {
        await call("summon", ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat"), "bay": .string(bay)])
    }
    func new(_ name: String) async throws -> Bay {
        let out = await call("bay.new", ["name": .string(name)])
        #expect(out.ok, "\(out)")
        return try #require(await d.router.idBay(name))
    }
    /// Major 2: the agent removes `bay-x` and puts `bay-x → ../field-z` (a worktree of the same repository) there.
    func swapForField(_ a: Bay) throws -> URL {
        let field = LaneWorktree.paddocksDir(f.repo).appendingPathComponent(LaneWorktree.fieldDirPrefix + "z")
        try FakeHome.git(["worktree", "add", "-q", "-b", LaneWorktree.fieldBranchPrefix + "z", field.path], in: f.repo)
        try FileManager.default.removeItem(atPath: a.path)
        try FileManager.default.createSymbolicLink(atPath: a.path, withDestinationPath: field.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: a.path), "the link resolves to the field")
        return URL(fileURLWithPath: SignedAppCheck.realPath(field))
    }
    func row(_ name: String) async -> [String: JSONValue]? {
        guard case .object(let o)? = await call("bay.list").result, case .array(let rows)? = o["bays"] else { return nil }
        for case .object(let r) in rows where r["name"] == .string(name) { return r }
        return nil
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.d.stop(); throw error }
    await r.d.stop()
}

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
    try await UnixSocketClient.send(Request(id: "x", token: d.adminToken, command: cmd, args: args), to: p.socket, timeoutSeconds: 60)
}

/// Bays-fix x2: the bay's terminal never leaves its worktree through a symlink, and paddock names never collide
/// with the bays', fields' and lanes'.
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayIdentityTests {
    @Test func summonRefusesAnBaySwappedForASymlinkToAField() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            _ = try r.swapForField(a)
            let out = await r.summon("w1", bay: "x")
            #expect(!out.ok && out.error?.message.contains("inválido") == true, "\(out)")
        }
    }

    @Test func swappedBayMapsNoMemoryToTheField() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            let field = try r.swapForField(a)
            let homes = BayHomes(await r.d.router.idWorkspace())
            #expect(homes.home(of: field.path) == nil, "the field's memory stays its own")
            #expect(homes.home(of: a.path) == nil)
        }
    }

    @Test func listShowsTheSwappedBayAsInvalid() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            _ = try await r.new("y")
            _ = try r.swapForField(a)
            let x = await r.row("x"), l = await r.call("bay.list")
            #expect(x?["invalid"] == .bool(true), "\(String(describing: x)) \(l)")
            let y = await r.row("y")
            #expect(y != nil && y?["invalid"] == nil && y?["missing"] == nil, "\(String(describing: y))")
        }
    }

    @Test func aNormalBayStillSummonsAndMapsItsMemory() async throws {
        try await withRig { r in
            let a = try await r.new("y")
            #expect(LaneWorktree.bayIntact(a))
            let out = await r.summon("w1", bay: "y")
            #expect(out.ok, "\(out)")
            let homes = BayHomes(await r.d.router.idWorkspace())
            #expect(homes.home(of: a.path) == SignedAppCheck.realPath(r.f.paddock))
        }
    }

    @Test func bayIntactWantsItsOwnNameAndRealPath() throws {
        let dir = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory))
            .appendingPathComponent("ai-\(UUID().uuidString)/paddocks")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let real = dir.appendingPathComponent("bay-x"), other = dir.appendingPathComponent("field-z")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        func bay(_ name: String, _ path: String) -> Bay { Bay(name: name, paddockId: UUID(), branch: "b", base: "main", path: path, createdAt: Date()) }
        #expect(LaneWorktree.bayIntact(bay("x", real.path)))
        #expect(!LaneWorktree.bayIntact(bay("y", real.path)), "named another bay's folder")
        #expect(!LaneWorktree.bayIntact(bay("z", other.path)), "a field's folder")
        let link = dir.appendingPathComponent("bay-l")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "field-z")
        #expect(!LaneWorktree.bayIntact(bay("l", link.path)), "a symlink")
    }

    @Test func paddockDeleteWithAnBayRefusesAndListsIt() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            #expect(try await admin(d, p, "paddock.create", ["name": .string("feat"), "repo": .string(repo.path)]).ok)
            let f = try #require(await d.router.idPaddock("feat"))
            for n in ["x", "y"] {
                await d.router.idAddBay(Bay(name: n, paddockId: f.id, branch: "collie/bay/\(n)", base: "main", path: "/nowhere/bay-\(n)", createdAt: Date()))
            }
            let out = try await admin(d, p, "paddock.delete", ["name": .string("feat"), "force": .bool(true)])
            #expect(!out.ok && out.error?.message.contains("x, y") == true, "\(out)")
            #expect(await d.router.idPaddock("feat") != nil)
        }
    }

    @Test func paddockDeleteWithoutBaysDeletes() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            #expect(try await admin(d, p, "paddock.create", ["name": .string("feat"), "repo": .string(repo.path)]).ok)
            let out = try await admin(d, p, "paddock.delete", ["name": .string("feat"), "force": .bool(true)])
            #expect(out.ok, "\(out)")
            #expect(await d.router.idPaddock("feat") == nil)
        }
    }

    @Test func reservedPaddockNamesAreRefusedAtCreation() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            for n in ["bay", "bay-foo", "field", "field-z", "lane", "lane-x"] {
                let out = try await admin(d, p, "paddock.create", ["name": .string(n), "repo": .string(repo.path)])
                #expect(out.error?.code == .invalidArgs && out.error?.message.contains("reserved") == true, "\(n): \(out)")
                #expect(await d.router.idPaddock(n) == nil)
            }
        }
    }

    @Test func validateKeepsNamesThatOnlyLookAlike() throws {
        for n in ["android", "fields", "lanes", "my-bay", "p"] { try PaddockManager.validate(name: n) }
        for n in ["bay", "bay-x", "field-", "lane-1"] { #expect(throws: ProtocolError.self) { try PaddockManager.validate(name: n) } }
    }
}
