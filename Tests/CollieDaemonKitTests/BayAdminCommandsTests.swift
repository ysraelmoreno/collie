import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func bayAdmAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func bayAdmInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func bayAdmRecord(_ name: String) -> TerminalRecord? { ws.terminals.first { $0.name == name } }
    func bayAdmBays() -> [Bay] { ws.bays }
    func bayAdmInsertBay(_ a: Bay) { ws.bays.append(a) }
    func bayAdmToken(_ id: UUID) async -> String { await auth.issue(for: id) }
    func bayAdmSentinel(_ id: UUID) async { await hub.emit(.bayRemoved(id)) }
}

/// The `BayCommandsTests` rig (a real temporary git repository, the paddock `p`, a Shepherd S in it), with the
/// terminals' sandbox on (`admin.spawn --bay` exists only then) and the daemon's socket: the app's channel.
private final class Rig {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    let d: Daemon
    var s: TerminalRecord!

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.bayAdmAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.bayAdmInsert(s)
    }
    /// The app: the admin token over the socket, from outside any Collie terminal.
    func admin(_ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await UnixSocketClient.send(Request(id: "a", token: d.adminToken, command: cmd, args: args), to: paths.socket, timeoutSeconds: 120)
    }
    func bayCmd(_ cmd: String, _ name: String? = nil, paddock: UUID? = nil, _ extra: [String: JSONValue] = [:]) async throws -> Response {
        var a: [String: JSONValue] = ["paddock": .string((paddock ?? self.paddock.id).uuidString)]
        if let name { a["name"] = .string(name) }
        return try await admin(cmd, a.merging(extra) { $1 })
    }
    /// S's own channel: its terminal token.
    func asTerminal(_ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
        let tok = await d.router.bayAdmToken(s.id)
        return try await UnixSocketClient.send(Request(id: "t", terminalId: s.id.uuidString, token: tok, command: cmd, args: args), to: paths.socket, timeoutSeconds: 60)
    }
    func shepherd(_ cmd: String, _ args: [String: JSONValue]) async -> Response {
        do { return Response(id: "m", ok: true, result: try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: cmd, args: args), from: s.id)) }
        catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    func events() async throws -> StreamClient {
        try await StreamClient.open(Request(id: "e", token: d.adminToken, command: "ui.events"), path: paths.socket)
    }
    /// The bay events up to a sentinel the test emits now: what the commands before it emitted, nothing waited for.
    func bayEvents(_ ev: StreamClient) async throws -> [WorkspaceEvent] {
        let mark = UUID()
        await d.router.bayAdmSentinel(mark)
        var out: [WorkspaceEvent] = []
        while case .event(let e)? = try await ev.next(timeoutSeconds: 30) {
            if e == .bayRemoved(mark) { return out }
            switch e { case .bay, .bayRemoved: out.append(e); default: break }
        }
        Issue.record("events stream ended"); return out
    }
    func bay(_ name: String) -> URL { f.repo.appendingPathComponent(".collie/paddocks/bay-\(name)") }
    func bays() async -> [Bay] { await d.router.bayAdmBays() }
    func onFile() async throws -> [Bay] { try await WorkspaceStore(paths: paths).load(ws).bays }
    func hasBranch(_ b: String) async throws -> Bool {
        try await GitRunner.run(["show-ref", "--verify", "--quiet", "refs/heads/\(b)"], in: f.repo).status == 0
    }
    func commit(_ file: String, in dir: URL) throws {
        try "\(file)\n".write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func spawn(_ name: String, _ extra: [String: JSONValue]) async throws -> Response {
        try await admin("admin.spawn", ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat")].merging(extra) { $1 })
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.d.stop(); throw error }
    await r.d.stop()
}

private func rows(_ out: Response) -> [[String: JSONValue]] {
    guard case .object(let o)? = out.result, case .array(let rs)? = o["bays"] else { return [] }
    return rs.compactMap { if case .object(let x) = $0 { return x }; return nil }
}

/// Bays w2-1: the app's `admin.bay.list|new|drop --paddock`, their events, and `admin.spawn --bay`.
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayAdminCommandsTests {
    @Test func newCreatesWorktreeAndEmitsAfterSaving() async throws {
        try await withRig { r in
            let ev = try await r.events(); defer { ev.close() }
            let out = try await r.bayCmd("admin.bay.new", "x")
            #expect(out.ok, "\(out)")
            let a = try #require(await r.bays().first)
            #expect(FileManager.default.fileExists(atPath: r.bay("x").path) && a.paddockId == r.paddock.id)
            #expect(try await r.hasBranch("collie/bay/x"))
            guard case .object(let o)? = out.result, let rec = o["record"] else { Issue.record("\(out)"); return }
            #expect(try JSONDecoder().decode(Bay.self, from: JSONEncoder().encode(rec)) == a, "the reply carries the record")
            #expect(try await r.bayEvents(ev) == [.bay(a)])
            #expect(try await r.onFile() == [a], "the event is of a bay on file")
        }
    }

    @Test func refusedNewEmitsNothing() async throws {
        try await withRig { r in
            #expect(try await r.bayCmd("admin.bay.new", "x").ok)
            let ev = try await r.events(); defer { ev.close() }
            // the same refusals as the Shepherd's `bay.new`: duplicate, invalid, a field's name
            let dup = try await r.bayCmd("admin.bay.new", "x")
            #expect(dup.error?.code == .invalidArgs && dup.error?.message.contains("já existe uma baia") == true, "\(dup)")
            let bad = try await r.bayCmd("admin.bay.new", "Bad")
            #expect(bad.error?.code == .invalidArgs && bad.error?.message.contains("nome de baia inválido") == true, "\(bad)")
            let base = try await GitRunner.run(["rev-parse", "HEAD"], in: r.f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await LaneWorktree.createField(repoRoot: r.f.repo, base: base, name: "bob", owner: UUID(), host: await r.d.router.fieldGit(r.paddock))
            let field = try await r.bayCmd("admin.bay.new", "bob")
            #expect(field.error?.message.contains("field") == true, "\(field)")
            #expect(try await r.bayEvents(ev).isEmpty, "a refused new emits nothing")
            #expect(await r.bays().map(\.name) == ["x"])
        }
    }

    @Test func listShowsCommitsAndMissing() async throws {
        try await withRig { r in
            #expect(try await r.bayCmd("admin.bay.new", "x").ok)
            #expect(try await r.bayCmd("admin.bay.new", "y").ok)
            try r.commit("a.txt", in: r.bay("x"))
            try r.commit("b.txt", in: r.bay("x"))
            try FileManager.default.removeItem(at: r.bay("y"))
            let list = try await r.bayCmd("admin.bay.list")
            let byName = Dictionary(uniqueKeysWithValues: rows(list).compactMap { o -> (String, [String: JSONValue])? in
                if case .string(let n)? = o["name"] { return (n, o) }; return nil
            })
            #expect(byName["x"]?["commits"] == .number(2) && byName["x"]?["missing"] == nil, "\(list)")
            #expect(byName["y"]?["missing"] == .bool(true), "\(list)")
        }
    }

    @Test func dropKeepsPatchRemovesAndEmits() async throws {
        try await withRig { r in
            #expect(try await r.bayCmd("admin.bay.new", "x").ok)
            let a = try #require(await r.bays().first)
            try r.commit("a.txt", in: r.bay("x"))
            let ev = try await r.events(); defer { ev.close() }
            let out = try await r.bayCmd("admin.bay.drop", "x")
            #expect(out.ok, "\(out)")
            guard case .object(let o)? = out.result, case .string(let patch)? = o["patch"] else { Issue.record("\(out)"); return }
            #expect(FileManager.default.fileExists(atPath: patch))
            #expect(!FileManager.default.fileExists(atPath: r.bay("x").path))
            let branch = try await r.hasBranch("collie/bay/x")
            #expect(!branch)
            let onFile = try await r.onFile()
            #expect(await r.bays().isEmpty && onFile.isEmpty)
            #expect(try await r.bayEvents(ev) == [.bayRemoved(a.id)])
        }
    }

    @Test func refusedFromATerminalsChannel() async throws {
        try await withRig { r in
            #expect(try await r.bayCmd("admin.bay.new", "x").ok)
            let p: JSONValue = .string(r.paddock.id.uuidString)
            for (cmd, args) in [("admin.bay.new", ["paddock": p, "name": .string("y")]), ("admin.bay.list", ["paddock": p]),
                                ("admin.bay.drop", ["paddock": p, "name": .string("x")])] as [(String, [String: JSONValue])] {
                let out = try await r.asTerminal(cmd, args)
                #expect(out.error?.code == .unauthorized, "\(cmd): \(out)")
            }
            #expect(await r.bays().map(\.name) == ["x"])
            #expect(!FileManager.default.fileExists(atPath: r.bay("y").path))
        }
    }

    @Test func unknownOrFolderPaddockRefused() async throws {
        try await withRig { r in
            let none = try await r.bayCmd("admin.bay.new", "x", paddock: UUID())
            #expect(none.error?.code == .notFound, "\(none)")
            var folder = Paddock(id: UUID(), name: "pasta", repoRoot: r.f.other.path, path: r.f.other.path, branch: "", baseBranch: "")
            folder.kind = .folder
            await r.d.router.bayAdmAdd(folder)
            let f = try await r.bayCmd("admin.bay.list", paddock: folder.id)
            #expect(f.error?.code == .invalidArgs && f.error?.message.contains("pasta") == true, "\(f)")
            #expect(await r.bays().isEmpty)
        }
    }

    @Test func spawnIntoBayAcceptsShepherd() async throws {
        try await withRig { r in
            #expect(try await r.bayCmd("admin.bay.new", "x").ok)
            let a = try #require(await r.bays().first)
            let out = try await r.spawn("pastor-x", ["bay": .string("x"), "shepherd": .bool(true)])
            #expect(out.ok, "\(out)")
            let t = try #require(await r.d.router.bayAdmRecord("pastor-x"))
            #expect(t.cwd == a.path && t.projectRoot == a.path, "the bay's worktree")
            #expect(t.bayId == a.id && t.paddockId == r.paddock.id && t.isShepherd)
            #expect(t.startMode == .strict && t.sandbox == .sandboxed, "the bays' strict sandbox")
        }
    }

    @Test func spawnIntoBayRefusesCwdPaddockFieldAndFree() async throws {
        try await withRig { r in
            #expect(try await r.bayCmd("admin.bay.new", "x").ok)
            for extra: [String: JSONValue] in [["cwd": .string(r.f.paddock.path)], ["field": .bool(true)], ["sandbox": .string("free")]] {
                let out = try await r.spawn("w", ["bay": .string("x")].merging(extra) { $1 })
                #expect(out.error?.code == .invalidArgs, "\(extra): \(out)")
                #expect(await r.d.router.bayAdmRecord("w") == nil, "\(extra)")
            }
            let none = try await r.spawn("w", ["bay": .string("nope")])
            #expect(none.error?.code == .notFound, "\(none)")
        }
    }

    @Test func shepherdSummonIntoBayStillRefusesShepherd() async throws {
        try await withRig { r in
            let made = try await r.bayCmd("admin.bay.new", "x")
            #expect(made.ok, "\(made)")
            let out = await r.shepherd("summon", ["name": .string("w"), "preset": .string("custom"), "command": .string("/bin/cat"),
                                                  "bay": .string("x"), "shepherd": .bool(true)])
            #expect(out.error?.code == .invalidArgs && out.error?.message.contains("--shepherd") == true, "\(out)")
            #expect(await r.d.router.bayAdmRecord("w") == nil)
        }
    }
}

/// w2-7 (daemon side): `admin.spawn --bay <name> --paddock <id>`, the paddock only telling apart one bay name in
/// two repositories. P1 is the rig's paddock (a real bay `api`); P2 another repository's (a recorded `api`).
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayWave2FixTests {
    private func twoRepos(_ r: Rig) async throws -> (real: Bay, p2: Paddock) {
        #expect(try await r.bayCmd("admin.bay.new", "api").ok)
        let real = try #require(await r.bays().first)
        let p2 = Paddock(id: UUID(), name: "q", repoRoot: "/outro", path: "/outro/.collie/paddocks/q", branch: "collie/q", baseBranch: "main")
        await r.d.router.bayAdmAdd(p2)
        await r.d.router.bayAdmInsertBay(Bay(name: "api", paddockId: p2.id, branch: "collie/bay/api", base: "abc",
                                                   path: "/outro/.collie/paddocks/bay-api", createdAt: Date()))
        return (real, p2)
    }

    @Test func paddockPicksTheBayOfThatRepository() async throws {
        try await withRig { r in
            let (real, _) = try await twoRepos(r)
            let out = try await r.spawn("w", ["bay": .string("api"), "paddock": .string(r.paddock.id.uuidString)])
            #expect(out.ok, "\(out)")
            let t = try #require(await r.d.router.bayAdmRecord("w"))
            #expect(t.bayId == real.id && t.paddockId == r.paddock.id && t.cwd == real.path)
        }
    }

    @Test func noPaddockWithTwoRepositoriesIsAmbiguous() async throws {
        try await withRig { r in
            _ = try await twoRepos(r)
            let out = try await r.spawn("w", ["bay": .string("api")])
            #expect(out.error?.code == .ambiguous && out.error?.message.contains("--paddock") == true, "\(out)")
            #expect(await r.d.router.bayAdmRecord("w") == nil)
        }
    }

    @Test func paddockWithoutThatBayIsNotFound() async throws {
        try await withRig { r in
            #expect(try await r.bayCmd("admin.bay.new", "api").ok)
            let p2 = Paddock(id: UUID(), name: "q", repoRoot: "/outro", path: "/outro/.collie/paddocks/q", branch: "collie/q", baseBranch: "main")
            await r.d.router.bayAdmAdd(p2)
            let out = try await r.spawn("w", ["bay": .string("api"), "paddock": .string(p2.id.uuidString)])
            #expect(out.error?.code == .notFound, "\(out)")
            #expect(await r.d.router.bayAdmRecord("w") == nil)
        }
    }

    @Test func cwdStaysRefusedWithOrWithoutPaddock() async throws {
        try await withRig { r in
            #expect(try await r.bayCmd("admin.bay.new", "api").ok)
            for extra: [String: JSONValue] in [["cwd": .string(r.f.paddock.path)],
                                               ["cwd": .string(r.f.paddock.path), "paddock": .string(r.paddock.id.uuidString)]] {
                let out = try await r.spawn("w", ["bay": .string("api")].merging(extra) { $1 })
                #expect(out.error?.code == .invalidArgs && out.error?.message.contains("--cwd") == true, "\(extra): \(out)")
                #expect(await r.d.router.bayAdmRecord("w") == nil)
            }
        }
    }

    @Test func oneRepositoryTheNameAloneOpens() async throws {
        try await withRig { r in
            #expect(try await r.bayCmd("admin.bay.new", "api").ok)
            let a = try #require(await r.bays().first)
            let out = try await r.spawn("w", ["bay": .string("api")])
            #expect(out.ok, "\(out)")
            #expect(await r.d.router.bayAdmRecord("w")?.bayId == a.id)
        }
    }
}
