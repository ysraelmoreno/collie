import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func bayTestsAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func bayTestsInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func bayTestsRecord(_ id: UUID) -> TerminalRecord? { ws.terminals.first { $0.id == id } }
    func bayTestsBays() -> [Bay] { ws.bays }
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
        await d.router.bayTestsAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.bayTestsInsert(s)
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
        await call("bay.new", ["name": .string(name)].merging(extra) { $1 })
    }
    func bay(_ name: String) -> URL { f.repo.appendingPathComponent(".collie/paddocks/bay-\(name)") }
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
    func bays() async -> [Bay] { await d.router.bayTestsBays() }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private func row(_ out: Response, _ key: String = "bay") -> [String: JSONValue]? {
    guard case .object(let o)? = out.result, case .object(let a)? = o[key] else { return nil }
    return a
}

/// Bays a1: `bay new|list|get|drop` over a real temporary repository.
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayCommandsTests {
    @Test func newCreatesWorktreeFromHead() async throws {
        try await withRig { r in
            let out = await r.new("x")
            #expect(out.ok, "\(out)")
            let head = try await r.head(r.f.paddock)
            let a = try #require(await r.bays().first)
            #expect(a.name == "x" && a.branch == "collie/bay/x" && a.base == head && a.paddockId == r.paddock.id && a.state == .ativo)
            #expect(a.path == SignedAppCheck.realPath(r.bay("x")) && exists(r.bay("x")))
            #expect(try await r.hasBranch("collie/bay/x"))
            #expect(try await r.head(r.bay("x")) == head)
            let o = try #require(row(out))
            #expect(o["branch"] == .string("collie/bay/x") && o["base"] == .string(head) && o["commits"] == .number(0), "\(o)")
        }
    }

    @Test func newFromRef() async throws {
        try await withRig { r in
            let first = try await r.head(r.f.paddock)
            try r.commit("later.txt", "later\n", in: r.f.paddock)
            #expect(await r.new("old", ["from": .string(first)]).ok)
            #expect(await r.bays().first?.base == first)
            #expect(!exists(r.bay("old").appendingPathComponent("later.txt")))
            for bad in ["nope", "--help"] {
                let out = await r.new("y", ["from": .string(bad)])
                #expect(out.error?.message.contains("--from") == true, "\(out)")
            }
            #expect(!exists(r.bay("y")))
        }
    }

    @Test func duplicateAndFieldNamesRefused() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            let dup = await r.new("x")
            #expect(dup.error?.code == .invalidArgs && dup.error?.message.contains("já existe uma baia") == true, "\(dup)")
            // a field of the repository already holds the name
            let base = try await r.head(r.f.paddock)
            _ = try await LaneWorktree.createField(repoRoot: r.f.repo, base: base, name: "bob", owner: UUID(), host: await r.d.router.fieldGit(r.paddock))
            let field = await r.new("bob")
            #expect(field.error?.message.contains("field") == true, "\(field)")
            #expect(!exists(r.bay("bob")))
            let branch = try await r.hasBranch("collie/bay/bob")
            #expect(!branch)
            #expect(await r.bays().map(\.name) == ["x"])
        }
    }

    @Test func invalidNameRefused() async throws {
        try await withRig { r in
            for bad in ["Bad", "-x", "a/b", "..", String(repeating: "a", count: 41)] {
                let out = await r.new(bad)
                #expect(out.error?.code == .invalidArgs && out.error?.message.contains("nome de baia inválido") == true, "\(bad): \(out)")
            }
            #expect(await r.bays().isEmpty)
        }
    }

    @Test func listAndGetShowCommits() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            try r.commit("a.txt", "a\n", in: r.bay("x"))
            try r.commit("b.txt", "b\n", in: r.bay("x"))
            let list = await r.call("bay.list")
            guard case .object(let lo)? = list.result, case .array(let rows)? = lo["bays"], case .object(let one)? = rows.first else { Issue.record("\(list)"); return }
            #expect(rows.count == 1 && one["name"] == .string("x") && one["commits"] == .number(2) && one["state"] == .string("ativo"), "\(one)")
            #expect(one["missing"] == nil)
            let get = await r.call("bay.get", ["name": .string("x")])
            #expect(row(get)?["commits"] == .number(2) && row(get)?["branch"] == .string("collie/bay/x"), "\(get)")
            let none = await r.call("bay.get", ["name": .string("y")])
            #expect(none.error?.code == .notFound, "\(none)")
        }
    }

    @Test func dropSavesPatchRemovesWorktreeAndBranch() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            let dir = r.bay("x")
            try r.commit("a.txt", "from x\n", in: dir)
            try "dirty\n".write(to: dir.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)
            // a terminal standing in the bay is dismissed with it
            let path = SignedAppCheck.realPath(dir)
            let t = TerminalRecord(id: UUID(), name: "w", preset: .shell, command: nil, cwd: path, isShepherd: false, paddockId: r.paddock.id, projectRoot: path)
            await r.d.router.bayTestsInsert(t)
            let get = await r.call("bay.get", ["name": .string("x")])
            #expect(row(get)?["terminals"] == .array([.string("w")]), "\(get)")
            let out = await r.call("bay.drop", ["name": .string("x")])
            #expect(out.ok, "\(out)")
            #expect(await r.d.router.bayTestsRecord(t.id) == nil)
            let branch = try await r.hasBranch("collie/bay/x")
            #expect(!exists(dir) && !branch)
            #expect(await r.bays().isEmpty)
            let patches = r.f.collie.appendingPathComponent("bays")
            #expect(try String(contentsOf: patches.appendingPathComponent("x-1.patch"), encoding: .utf8).contains("+from x"))
            #expect(try String(contentsOf: patches.appendingPathComponent("x-wip.patch"), encoding: .utf8).contains("+dirty"))
            #expect(await r.call("bay.drop", ["name": .string("x")]).error?.code == .notFound)
        }
    }

    @Test func dropKeepBranch() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            try r.commit("a.txt", "from x\n", in: r.bay("x"))
            let out = await r.call("bay.drop", ["name": .string("x"), "keep-branch": .bool(true)])
            #expect(out.ok, "\(out)")
            let branch = try await r.hasBranch("collie/bay/x")
            #expect(!exists(r.bay("x")) && branch)
            #expect(await r.bays().isEmpty)
        }
    }

    @Test func restartKeepsBay() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            let before = await r.bays()
            try await r.restart()
            #expect(await r.bays() == before && exists(r.bay("x")))
        }
    }

    @Test func missingWorktreeShows() async throws {
        try await withRig { r in
            #expect(await r.new("x").ok)
            try FileManager.default.removeItem(at: r.bay("x"))
            try await r.restart()
            let list = await r.call("bay.list")
            guard case .object(let lo)? = list.result, case .array(let rows)? = lo["bays"], case .object(let one)? = rows.first else { Issue.record("\(list)"); return }
            #expect(one["missing"] == .bool(true) && one["state"] == .string("ativo"), "\(one)")
            // and it still drops: the branch goes, the record too
            let out = await r.call("bay.drop", ["name": .string("x")])
            #expect(out.ok, "\(out)")
            let branch = try await r.hasBranch("collie/bay/x")
            #expect(await r.bays().isEmpty && !branch)
        }
    }
}
