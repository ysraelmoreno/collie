import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func andarTermAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func andarTermInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func andarTermAddAndar(_ a: Andar) { ws.andares.append(a) }
    func andarTermRecord(_ name: String) -> TerminalRecord? { ws.terminals.first { $0.name == name } }
    func andarTermAndar(_ name: String) -> Andar? { ws.andares.first { $0.name == name } }
}

private func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

/// The `FieldCommandsTests` rig: a daemon over a fake home with a real git repository, the paddock `p` on record and a
/// Shepherd S standing in it (a record the router serves directly, no process). `sandbox`: the daemon sandboxes
/// terminals (`--andar` exists only then; a summoned agent's process may die at once here, its record stays).
private final class Rig {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID(), sandbox: Bool
    var d: Daemon
    var s: TerminalRecord!

    init(sandbox: Bool = true) async throws {
        self.sandbox = sandbox
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws); if sandbox { c.sandboxHome = f.home }
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.andarTermAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.andarTermInsert(s)
    }
    func stop() async { await d.stop() }
    func restart() async throws {
        await d.stop()
        var c = testConfig(paths, ws); if sandbox { c.sandboxHome = f.home }
        d = try Daemon(config: c)
        try await d.start()
    }
    func call(_ cmd: String, _ args: [String: JSONValue] = [:]) async -> Response {
        do { return Response(id: "m", ok: true, result: try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: cmd, args: args), from: s.id)) }
        catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    /// S summons `name` running `/bin/cat` (an agent preset) into the andar `andar`, with `extra`.
    func summon(_ name: String, andar: String, _ extra: [String: JSONValue] = [:]) async -> Response {
        var a: [String: JSONValue] = ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat"), "andar": .string(andar)]
        a.merge(extra) { $1 }
        return await call("summon", a)
    }
    func new(_ name: String) async throws -> Andar {
        let out = await call("andar.new", ["name": .string(name)])
        #expect(out.ok, "\(out)")
        return try #require(await d.router.andarTermAndar(name))
    }
    func rec(_ name: String) async -> TerminalRecord? { await d.router.andarTermRecord(name) }
    func worktrees() async throws -> Int {
        try await GitRunner.run(["worktree", "list", "--porcelain"], in: f.repo).stdout.components(separatedBy: "\n").filter { $0.hasPrefix("worktree ") }.count
    }
}

private func withRig(sandbox: Bool = true, _ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig(sandbox: sandbox)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// Andares a2: `summon --andar <name>`, terminals sharing the andar's worktree and branch.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarTerminalTests {
    @Test func summonIntoAndarSharesItsWorktree() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            let before = try await r.worktrees()
            let out = await r.summon("w1", andar: "x")
            #expect(out.ok, "\(out)")
            let w1 = try #require(await r.rec("w1"))
            #expect(w1.cwd == a.path && w1.projectRoot == a.path, "the terminal's folder and project are the andar's")
            #expect(w1.andarId == a.id && w1.paddockId == r.paddock.id && w1.field == nil)
            #expect(w1.startMode == .strict, "an andar's terminal is strict, as a field's")
            guard case .object(let o)? = out.result, case .object(let ao)? = o["andar"] else { Issue.record("\(out)"); return }
            #expect(ao["branch"] == .string("collie/andar/x"))
            // a second terminal: the same worktree and branch, nothing new cut
            #expect(await r.summon("w2", andar: "x").ok)
            let w2 = try #require(await r.rec("w2"))
            #expect(w2.cwd == a.path && w2.andarId == a.id)
            #expect(try await r.worktrees() == before)
        }
    }

    @Test func missingAndarIsNotFound() async throws {
        try await withRig { r in
            let out = await r.summon("w", andar: "nope")
            #expect(out.error?.code == .notFound && out.error?.message.contains("andar new") == true, "\(out)")
            #expect(await r.rec("w") == nil)
        }
    }

    @Test func refusedWithFieldPaddockOrCwd() async throws {
        try await withRig { r in
            _ = try await r.new("x")
            for extra: [String: JSONValue] in [["field": .bool(true)], ["paddock": .string("p")], ["cwd": .string(r.f.paddock.path)], ["no-field": .bool(true)]] {
                let out = await r.summon("w", andar: "x", extra)
                #expect(out.error?.code == .invalidArgs, "\(extra): \(out)")
                #expect(await r.rec("w") == nil, "\(extra)")
            }
            #expect(!exists(r.f.repo.appendingPathComponent(".collie/paddocks/field-w")), "no field cut")
        }
    }

    @Test func refusedWithoutSandbox() async throws {
        try await withRig(sandbox: false) { r in
            _ = try await r.new("x")
            let out = await r.summon("w", andar: "x")
            #expect(out.error?.code == .invalidArgs && out.error?.message.contains("sandbox") == true, "\(out)")
            #expect(await r.rec("w") == nil)
        }
    }

    @Test func andarOfAnotherPaddockRefused() async throws {
        try await withRig { r in
            let q = UUID()
            await r.d.router.andarTermAdd(Paddock(id: q, name: "q", repoRoot: r.f.repo.path, path: r.f.repo.appendingPathComponent(".collie/paddocks/q").path,
                                                  branch: "collie/q", baseBranch: "main"))
            await r.d.router.andarTermAddAndar(Andar(name: "y", paddockId: q, branch: "collie/andar/y", base: "",
                                                     path: r.f.repo.appendingPathComponent(".collie/paddocks/andar-y").path, createdAt: Date()))
            let out = await r.summon("w", andar: "y")
            #expect(out.error?.code == .invalidArgs && out.error?.message.contains("'q'") == true, "\(out)")
            #expect(await r.rec("w") == nil)
        }
    }

    /// The andar's terminal writes its worktree, objects and its own `collie/andar/<name>`; never its paddock's worktree,
    /// another andar, a field, nor another branch.
    @Test func andarProfileWritesOnlyItsOwnWorktreeAndBranch() throws {
        let f = try FakeHome(git: true, socket: false)
        let paddocks = f.repo.appendingPathComponent(".collie/paddocks")
        let a = paddocks.appendingPathComponent("andar-a"), b = paddocks.appendingPathComponent("andar-b"), fld = paddocks.appendingPathComponent("field-z")
        for (branch, path) in [("collie/andar/a", a), ("collie/andar/b", b), ("collie/field/z", fld)] {
            try FakeHome.git(["worktree", "add", "-q", "-b", branch, path.path], in: f.repo)
        }
        #expect(LaneWorktree.isLane(a), "an andar is lane-shaped: lanePaddock(of:) makes its profile strict")
        var i = f.input(project: a)
        i.paddockWorktrees = []; i.lanePaddock = f.paddock
        let p = ProfileRules(SandboxProfile.render(i))
        let git = f.repo.appendingPathComponent(".git")
        for rel in ["objects/ab/cdef", "refs/heads/collie/andar/a", "refs/heads/collie/andar/a.lock", "logs/refs/heads/collie/andar/a", "worktrees/andar-a/index"] {
            #expect(p.writes(git.appendingPathComponent(rel)), "writes \(rel)")
        }
        for rel in ["refs/heads/main", "refs/heads/collie/p", "refs/heads/collie/andar/b", "refs/heads/collie/field/z", "packed-refs", "worktrees/andar-b/HEAD", "config"] {
            #expect(!p.writes(git.appendingPathComponent(rel)), "writes \(rel)")
        }
        #expect(p.writes(a.appendingPathComponent("x.swift")))
        for other in [b, fld, f.paddock] {
            #expect(!p.writes(other.appendingPathComponent("x")) && !p.reads(other.appendingPathComponent("README")), "\(other.lastPathComponent)")
        }
    }

    @Test func restartKeepsAndarId() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            #expect(await r.summon("w", andar: "x").ok)
            try await r.restart()
            #expect(await r.rec("w")?.andarId == a.id)
        }
    }

    @Test func recordWithoutAndarIdDecodes() throws {
        let old = #"{"id":"\#(UUID().uuidString)","name":"w","preset":"claude","cwd":"/tmp","isShepherd":false}"#
        let t = try JSONDecoder().decode(TerminalRecord.self, from: Data(old.utf8))
        #expect(t.andarId == nil && t.name == "w")
        var n = t; n.andarId = UUID()
        #expect(try JSONDecoder().decode(TerminalRecord.self, from: JSONEncoder().encode(n)).andarId == n.andarId)
        let bad = #"{"id":"\#(UUID().uuidString)","name":"w","preset":"claude","cwd":"/tmp","isShepherd":false,"andarId":7}"#
        #expect(try JSONDecoder().decode(TerminalRecord.self, from: Data(bad.utf8)).andarId == nil, "lenient: an unreadable andarId opens the record")
    }

    @Test func listsShowTheAndar() async throws {
        try await withRig { r in
            _ = try await r.new("x")
            #expect(await r.summon("w", andar: "x").ok)
            guard case .array(let rows) = await r.d.router.list(from: r.s.id) else { Issue.record("list"); return }
            #expect(rows.contains { if case .object(let o) = $0 { o["name"] == .string("w") && o["andar"] == .string("x") } else { false } }, "\(rows)")
            guard case .object(let o)? = await r.call("andar.get", ["name": .string("x")]).result, case .object(let a)? = o["andar"] else { Issue.record("get"); return }
            #expect(a["terminals"] == .array([.string("w")]))
        }
    }

    @Test func dropDismissesTheAndarsTerminals() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            #expect(await r.summon("w1", andar: "x").ok)
            #expect(await r.summon("w2", andar: "x").ok)
            let out = await r.call("andar.drop", ["name": .string("x")])
            #expect(out.ok, "\(out)")
            guard case .object(let o)? = out.result, case .array(let gone)? = o["dismissed"] else { Issue.record("\(out)"); return }
            #expect(gone.count == 2 && gone.contains(.string("w1")) && gone.contains(.string("w2")))
            let w1 = await r.rec("w1"), w2 = await r.rec("w2")
            #expect(w1 == nil && w2 == nil)
            #expect(!exists(URL(fileURLWithPath: a.path)))
        }
    }

    @Test func orientationCarriesTheAndar() {
        let t = CollieOrientation.text(terminal: "w", isShepherd: false, paddock: "p", peers: [], panels: [], andar: "x")
        #expect(t.contains(CollieOrientation.andarLine("x")) && t.contains("collie/andar/x"))
    }
}
