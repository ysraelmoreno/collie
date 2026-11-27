import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func andarTestsAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func andarTestsInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func andarTestsRecord(_ id: UUID) -> TerminalRecord? { ws.terminals.first { $0.id == id } }
    func andarTestsAndares() -> [Andar] { ws.andares }
}

private func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

/// The `FieldCommandsTests` rig: a daemon over a fake home with a real git repository, the paddock `p` on record and a
/// Shepherd S standing in it (a record the router serves directly, no process).
private final class Rig {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var s: TerminalRecord!

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        d = try Daemon(config: testConfig(paths, ws))
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.andarTestsAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.andarTestsInsert(s)
    }
    func stop() async { await d.stop() }
    func restart() async throws {
        await d.stop()
        d = try Daemon(config: testConfig(paths, ws))
        try await d.start()
    }

    func call(_ cmd: String, _ args: [String: JSONValue] = [:]) async -> Response {
        do { return Response(id: "m", ok: true, result: try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: cmd, args: args), from: s.id)) }
        catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    func new(_ name: String, _ extra: [String: JSONValue] = [:]) async -> Response {
        await call("andar.new", ["name": .string(name)].merging(extra) { $1 })
    }
    func andar(_ name: String) -> URL { f.repo.appendingPathComponent(".collie/paddocks/andar-\(name)") }
    func hasBranch(_ b: String) async throws -> Bool {
        try await GitRunner.run(["show-ref", "--verify", "--quiet", "refs/heads/\(b)"], in: f.repo).status == 0
    }
    func head(_ dir: URL) async throws -> String {
        try await GitRunner.run(["rev-parse", "HEAD"], in: dir).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func andares() async -> [Andar] { await d.router.andarTestsAndares() }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private func row(_ out: Response, _ key: String = "andar") -> [String: JSONValue]? {
    guard case .object(let o)? = out.result, case .object(let a)? = o[key] else { return nil }
    return a
}

/// Andares a1: `andar new|list|get|drop` over a real temporary repository.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarCommandsTests {
    @Test func newCreatesWorktreeFromHead() async throws {
        try await withRig { r in
            let out = await r.new("x")
            #expect(out.ok, "\(out)")
            let head = try await r.head(r.f.paddock)
            let a = try #require(await r.andares().first)
            #expect(a.name == "x" && a.branch == "collie/andar/x" && a.base == head && a.paddockId == r.paddock.id && a.state == .ativo)
            #expect(a.path == SignedAppCheck.realPath(r.andar("x")) && exists(r.andar("x")))
            #expect(try await r.hasBranch("collie/andar/x"))
            #expect(try await r.head(r.andar("x")) == head)
            let o = try #require(row(out))
            #expect(o["branch"] == .string("collie/andar/x") && o["base"] == .string(head) && o["commits"] == .number(0), "\(o)")
        }
    }

    @Test func newFromRef() async throws {
        try await withRig { r in
            let first = try await r.head(r.f.paddock)
            try r.commit("later.txt", "later\n", in: r.f.paddock)
            #expect(await r.new("old", ["from": .string(first)]).ok)
            #expect(await r.andares().first?.base == first)
            #expect(!exists(r.andar("old").appendingPathComponent("later.txt")))
            for bad in ["nope", "--help"] {
                let out = await r.new("y", ["from": .string(bad)])
                #expect(out.error?.message.contains("--from") == true, "\(out)")
            }
            #expect(!exists(r.andar("y")))
        }
    }

    @Test func duplicateAndFieldNamesRefused() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            let dup = await r.new("x")
            #expect(dup.error?.code == .invalidArgs && dup.error?.message.contains("já existe um andar") == true, "\(dup)")
            // a field of the repository already holds the name
            let base = try await r.head(r.f.paddock)
            _ = try await LaneWorktree.createField(repoRoot: r.f.repo, base: base, name: "bob", owner: UUID(), host: await r.d.router.fieldGit(r.paddock))
            let field = await r.new("bob")
            #expect(field.error?.message.contains("field") == true, "\(field)")
            #expect(!exists(r.andar("bob")))
            let branch = try await r.hasBranch("collie/andar/bob")
            #expect(!branch)
            #expect(await r.andares().map(\.name) == ["x"])
        }
    }

    @Test func invalidNameRefused() async throws {
        try await withRig { r in
            for bad in ["Bad", "-x", "a/b", "..", String(repeating: "a", count: 41)] {
                let out = await r.new(bad)
                #expect(out.error?.code == .invalidArgs && out.error?.message.contains("nome de andar inválido") == true, "\(bad): \(out)")
            }
            #expect(await r.andares().isEmpty)
        }
    }

    @Test func listAndGetShowCommits() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            try r.commit("a.txt", "a\n", in: r.andar("x"))
            try r.commit("b.txt", "b\n", in: r.andar("x"))
            let list = await r.call("andar.list")
            guard case .object(let lo)? = list.result, case .array(let rows)? = lo["andares"], case .object(let one)? = rows.first else { Issue.record("\(list)"); return }
            #expect(rows.count == 1 && one["name"] == .string("x") && one["commits"] == .number(2) && one["state"] == .string("ativo"), "\(one)")
            #expect(one["missing"] == nil)
            let get = await r.call("andar.get", ["name": .string("x")])
            #expect(row(get)?["commits"] == .number(2) && row(get)?["branch"] == .string("collie/andar/x"), "\(get)")
            let none = await r.call("andar.get", ["name": .string("y")])
            #expect(none.error?.code == .notFound, "\(none)")
        }
    }

    @Test func dropSavesPatchRemovesWorktreeAndBranch() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            let dir = r.andar("x")
            try r.commit("a.txt", "from x\n", in: dir)
            try "dirty\n".write(to: dir.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)
            // a terminal standing in the andar is dismissed with it
            let path = SignedAppCheck.realPath(dir)
            let t = TerminalRecord(id: UUID(), name: "w", preset: .shell, command: nil, cwd: path, isShepherd: false, paddockId: r.paddock.id, projectRoot: path)
            await r.d.router.andarTestsInsert(t)
            let get = await r.call("andar.get", ["name": .string("x")])
            #expect(row(get)?["terminals"] == .array([.string("w")]), "\(get)")
            let out = await r.call("andar.drop", ["name": .string("x")])
            #expect(out.ok, "\(out)")
            #expect(await r.d.router.andarTestsRecord(t.id) == nil)
            let branch = try await r.hasBranch("collie/andar/x")
            #expect(!exists(dir) && !branch)
            #expect(await r.andares().isEmpty)
            let patches = r.f.collie.appendingPathComponent("andares")
            #expect(try String(contentsOf: patches.appendingPathComponent("x-1.patch"), encoding: .utf8).contains("+from x"))
            #expect(try String(contentsOf: patches.appendingPathComponent("x-wip.patch"), encoding: .utf8).contains("+dirty"))
            #expect(await r.call("andar.drop", ["name": .string("x")]).error?.code == .notFound)
        }
    }

    @Test func dropKeepBranch() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            try r.commit("a.txt", "from x\n", in: r.andar("x"))
            let out = await r.call("andar.drop", ["name": .string("x"), "keep-branch": .bool(true)])
            #expect(out.ok, "\(out)")
            let branch = try await r.hasBranch("collie/andar/x")
            #expect(!exists(r.andar("x")) && branch)
            #expect(await r.andares().isEmpty)
        }
    }

    @Test func restartKeepsAndar() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            let before = await r.andares()
            try await r.restart()
            #expect(await r.andares() == before && exists(r.andar("x")))
        }
    }

    @Test func missingWorktreeShows() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            try FileManager.default.removeItem(at: r.andar("x"))
            try await r.restart()
            let list = await r.call("andar.list")
            guard case .object(let lo)? = list.result, case .array(let rows)? = lo["andares"], case .object(let one)? = rows.first else { Issue.record("\(list)"); return }
            #expect(one["missing"] == .bool(true) && one["state"] == .string("ativo"), "\(one)")
            // and it still drops: the branch goes, the record too
            let out = await r.call("andar.drop", ["name": .string("x")])
            #expect(out.ok, "\(out)")
            let branch = try await r.hasBranch("collie/andar/x")
            #expect(await r.andares().isEmpty && !branch)
        }
    }
}
