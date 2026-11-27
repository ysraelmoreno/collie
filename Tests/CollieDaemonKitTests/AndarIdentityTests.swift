import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func idAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func idInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func idAndar(_ name: String) -> Andar? { ws.andares.first { $0.name == name } }
    func idPaddock(_ name: String) -> Paddock? { ws.paddocks.first { $0.name == name } }
    func idAddAndar(_ a: Andar) { ws.andares.append(a) }
    func idDropAndars() { ws.andares.removeAll() }
    func idWorkspace() -> Workspace { ws }
}

/// The `AndarTerminalTests` rig: a sandboxing daemon over a fake home with a real repository, paddock `p` and its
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
    func summon(_ name: String, andar: String) async -> Response {
        await call("summon", ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat"), "andar": .string(andar)])
    }
    func new(_ name: String) async throws -> Andar {
        let out = await call("andar.new", ["name": .string(name)])
        #expect(out.ok, "\(out)")
        return try #require(await d.router.idAndar(name))
    }
    /// Major 2: the agent removes `andar-x` and puts `andar-x → ../field-z` (a worktree of the same repository) there.
    func swapForField(_ a: Andar) throws -> URL {
        let field = LaneWorktree.paddocksDir(f.repo).appendingPathComponent(LaneWorktree.fieldDirPrefix + "z")
        try FakeHome.git(["worktree", "add", "-q", "-b", LaneWorktree.fieldBranchPrefix + "z", field.path], in: f.repo)
        try FileManager.default.removeItem(atPath: a.path)
        try FileManager.default.createSymbolicLink(atPath: a.path, withDestinationPath: field.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: a.path), "the link resolves to the field")
        return URL(fileURLWithPath: SignedAppCheck.realPath(field))
    }
    func row(_ name: String) async -> [String: JSONValue]? {
        guard case .object(let o)? = await call("andar.list").result, case .array(let rows)? = o["andares"] else { return nil }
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

/// Andares-fix x2: the andar's terminal never leaves its worktree through a symlink, and paddock names never collide
/// with the andares', fields' and lanes'.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarIdentityTests {
    @Test func summonRefusesAnAndarSwappedForASymlinkToAField() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            _ = try r.swapForField(a)
            let out = await r.summon("w1", andar: "x")
            #expect(!out.ok && out.error?.message.contains("inválido") == true, "\(out)")
        }
    }

    @Test func swappedAndarMapsNoMemoryToTheField() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            let field = try r.swapForField(a)
            let homes = AndarHomes(await r.d.router.idWorkspace())
            #expect(homes.home(of: field.path) == nil, "the field's memory stays its own")
            #expect(homes.home(of: a.path) == nil)
        }
    }

    @Test func listShowsTheSwappedAndarAsInvalid() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            _ = try await r.new("y")
            _ = try r.swapForField(a)
            let x = await r.row("x"), l = await r.call("andar.list")
            #expect(x?["invalid"] == .bool(true), "\(String(describing: x)) \(l)")
            let y = await r.row("y")
            #expect(y != nil && y?["invalid"] == nil && y?["missing"] == nil, "\(String(describing: y))")
        }
    }

    @Test func aNormalAndarStillSummonsAndMapsItsMemory() async throws {
        try await withRig { r in
            let a = try await r.new("y")
            #expect(LaneWorktree.andarIntact(a))
            let out = await r.summon("w1", andar: "y")
            #expect(out.ok, "\(out)")
            let homes = AndarHomes(await r.d.router.idWorkspace())
            #expect(homes.home(of: a.path) == SignedAppCheck.realPath(r.f.paddock))
        }
    }

    @Test func andarIntactWantsItsOwnNameAndRealPath() throws {
        let dir = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory))
            .appendingPathComponent("ai-\(UUID().uuidString)/paddocks")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let real = dir.appendingPathComponent("andar-x"), other = dir.appendingPathComponent("field-z")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        func andar(_ name: String, _ path: String) -> Andar { Andar(name: name, paddockId: UUID(), branch: "b", base: "main", path: path, createdAt: Date()) }
        #expect(LaneWorktree.andarIntact(andar("x", real.path)))
        #expect(!LaneWorktree.andarIntact(andar("y", real.path)), "named another andar's folder")
        #expect(!LaneWorktree.andarIntact(andar("z", other.path)), "a field's folder")
        let link = dir.appendingPathComponent("andar-l")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "field-z")
        #expect(!LaneWorktree.andarIntact(andar("l", link.path)), "a symlink")
    }

    @Test func paddockDeleteWithAnAndarRefusesAndListsIt() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            #expect(try await admin(d, p, "paddock.create", ["name": .string("feat"), "repo": .string(repo.path)]).ok)
            let f = try #require(await d.router.idPaddock("feat"))
            for n in ["x", "y"] {
                await d.router.idAddAndar(Andar(name: n, paddockId: f.id, branch: "collie/andar/\(n)", base: "main", path: "/nowhere/andar-\(n)", createdAt: Date()))
            }
            let out = try await admin(d, p, "paddock.delete", ["name": .string("feat"), "force": .bool(true)])
            #expect(!out.ok && out.error?.message.contains("x, y") == true, "\(out)")
            #expect(await d.router.idPaddock("feat") != nil)
        }
    }

    @Test func paddockDeleteWithoutAndaresDeletes() async throws {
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
            for n in ["andar", "andar-foo", "field", "field-z", "lane", "lane-x"] {
                let out = try await admin(d, p, "paddock.create", ["name": .string(n), "repo": .string(repo.path)])
                #expect(out.error?.code == .invalidArgs && out.error?.message.contains("reserved") == true, "\(n): \(out)")
                #expect(await d.router.idPaddock(n) == nil)
            }
        }
    }

    @Test func validateKeepsNamesThatOnlyLookAlike() throws {
        for n in ["android", "fields", "lanes", "my-andar", "p"] { try PaddockManager.validate(name: n) }
        for n in ["andar", "andar-x", "field-", "lane-1"] { #expect(throws: ProtocolError.self) { try PaddockManager.validate(name: n) } }
    }
}
