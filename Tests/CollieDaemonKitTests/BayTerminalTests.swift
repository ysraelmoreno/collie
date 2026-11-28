import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func bayTermAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func bayTermInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func bayTermAddBay(_ a: Bay) { ws.bays.append(a) }
    func bayTermRecord(_ name: String) -> TerminalRecord? { ws.terminals.first { $0.name == name } }
    func bayTermBay(_ name: String) -> Bay? { ws.bays.first { $0.name == name } }
}

private func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

/// The `FieldCommandsTests` rig: a daemon over a fake home with a real git repository, the paddock `p` on record and a
/// Shepherd S standing in it (a record the router serves directly, no process). `sandbox`: the daemon sandboxes
/// terminals (`--bay` exists only then; a summoned agent's process may die at once here, its record stays).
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
        await d.router.bayTermAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.bayTermInsert(s)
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
    /// S summons `name` running `/bin/cat` (an agent preset) into the bay `bay`, with `extra`.
    func summon(_ name: String, bay: String, _ extra: [String: JSONValue] = [:]) async -> Response {
        var a: [String: JSONValue] = ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat"), "bay": .string(bay)]
        a.merge(extra) { $1 }
        return await call("summon", a)
    }
    func new(_ name: String) async throws -> Bay {
        let out = await call("bay.new", ["name": .string(name)])
        #expect(out.ok, "\(out)")
        return try #require(await d.router.bayTermBay(name))
    }
    func rec(_ name: String) async -> TerminalRecord? { await d.router.bayTermRecord(name) }
    func worktrees() async throws -> Int {
        try await GitRunner.run(["worktree", "list", "--porcelain"], in: f.repo).stdout.components(separatedBy: "\n").filter { $0.hasPrefix("worktree ") }.count
    }
}

private func withRig(sandbox: Bool = true, _ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig(sandbox: sandbox)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// Bays a2: `summon --bay <name>`, terminals sharing the bay's worktree and branch.
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayTerminalTests {
    @Test func summonIntoBaySharesItsWorktree() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            let before = try await r.worktrees()
            let out = await r.summon("w1", bay: "x")
            #expect(out.ok, "\(out)")
            let w1 = try #require(await r.rec("w1"))
            #expect(w1.cwd == a.path && w1.projectRoot == a.path, "the terminal's folder and project are the bay's")
            #expect(w1.bayId == a.id && w1.paddockId == r.paddock.id && w1.field == nil)
            #expect(w1.startMode == .strict, "a bay's terminal is strict, as a field's")
            guard case .object(let o)? = out.result, case .object(let ao)? = o["bay"] else { Issue.record("\(out)"); return }
            #expect(ao["branch"] == .string("collie/bay/x"))
            // a second terminal: the same worktree and branch, nothing new cut
            #expect(await r.summon("w2", bay: "x").ok)
            let w2 = try #require(await r.rec("w2"))
            #expect(w2.cwd == a.path && w2.bayId == a.id)
            #expect(try await r.worktrees() == before)
        }
    }

    @Test func missingBayIsNotFound() async throws {
        try await withRig { r in
            let out = await r.summon("w", bay: "nope")
            #expect(out.error?.code == .notFound && out.error?.message.contains("bay new") == true, "\(out)")
            #expect(await r.rec("w") == nil)
        }
    }

    @Test func refusedWithFieldPaddockOrCwd() async throws {
        try await withRig { r in
            _ = try await r.new("x")
            for extra: [String: JSONValue] in [["field": .bool(true)], ["paddock": .string("p")], ["cwd": .string(r.f.paddock.path)], ["no-field": .bool(true)]] {
                let out = await r.summon("w", bay: "x", extra)
                #expect(out.error?.code == .invalidArgs, "\(extra): \(out)")
                #expect(await r.rec("w") == nil, "\(extra)")
            }
            #expect(!exists(r.f.repo.appendingPathComponent(".collie/paddocks/field-w")), "no field cut")
        }
    }

    @Test func refusedWithoutSandbox() async throws {
        try await withRig(sandbox: false) { r in
            _ = try await r.new("x")
            let out = await r.summon("w", bay: "x")
            #expect(out.error?.code == .invalidArgs && out.error?.message.contains("sandbox") == true, "\(out)")
            #expect(await r.rec("w") == nil)
        }
    }

    @Test func bayOfAnotherPaddockRefused() async throws {
        try await withRig { r in
            let q = UUID()
            await r.d.router.bayTermAdd(Paddock(id: q, name: "q", repoRoot: r.f.repo.path, path: r.f.repo.appendingPathComponent(".collie/paddocks/q").path,
                                                  branch: "collie/q", baseBranch: "main"))
            await r.d.router.bayTermAddBay(Bay(name: "y", paddockId: q, branch: "collie/bay/y", base: "",
                                                     path: r.f.repo.appendingPathComponent(".collie/paddocks/bay-y").path, createdAt: Date()))
            let out = await r.summon("w", bay: "y")
            #expect(out.error?.code == .invalidArgs && out.error?.message.contains("'q'") == true, "\(out)")
            #expect(await r.rec("w") == nil)
        }
    }

    /// The bay's terminal writes its worktree, objects and its own `collie/bay/<name>`; never its paddock's worktree,
    /// another bay, a field, nor another branch.
    @Test func bayProfileWritesOnlyItsOwnWorktreeAndBranch() throws {
        let f = try FakeHome(git: true, socket: false)
        let paddocks = f.repo.appendingPathComponent(".collie/paddocks")
        let a = paddocks.appendingPathComponent("bay-a"), b = paddocks.appendingPathComponent("bay-b"), fld = paddocks.appendingPathComponent("field-z")
        for (branch, path) in [("collie/bay/a", a), ("collie/bay/b", b), ("collie/field/z", fld)] {
            try FakeHome.git(["worktree", "add", "-q", "-b", branch, path.path], in: f.repo)
        }
        #expect(LaneWorktree.isLane(a), "a bay is lane-shaped: lanePaddock(of:) makes its profile strict")
        var i = f.input(project: a)
        i.paddockWorktrees = []; i.lanePaddock = f.paddock
        let p = ProfileRules(SandboxProfile.render(i))
        let git = f.repo.appendingPathComponent(".git")
        for rel in ["objects/ab/cdef", "refs/heads/collie/bay/a", "refs/heads/collie/bay/a.lock", "logs/refs/heads/collie/bay/a", "worktrees/bay-a/index"] {
            #expect(p.writes(git.appendingPathComponent(rel)), "writes \(rel)")
        }
        for rel in ["refs/heads/main", "refs/heads/collie/p", "refs/heads/collie/bay/b", "refs/heads/collie/field/z", "packed-refs", "worktrees/bay-b/HEAD", "config"] {
            #expect(!p.writes(git.appendingPathComponent(rel)), "writes \(rel)")
        }
        #expect(p.writes(a.appendingPathComponent("x.swift")))
        for other in [b, fld, f.paddock] {
            #expect(!p.writes(other.appendingPathComponent("x")) && !p.reads(other.appendingPathComponent("README")), "\(other.lastPathComponent)")
        }
    }

    @Test func restartKeepsBayId() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            #expect(await r.summon("w", bay: "x").ok)
            try await r.restart()
            #expect(await r.rec("w")?.bayId == a.id)
        }
    }

    @Test func recordWithoutBayIdDecodes() throws {
        let old = #"{"id":"\#(UUID().uuidString)","name":"w","preset":"claude","cwd":"/tmp","isShepherd":false}"#
        let t = try JSONDecoder().decode(TerminalRecord.self, from: Data(old.utf8))
        #expect(t.bayId == nil && t.name == "w")
        var n = t; n.bayId = UUID()
        #expect(try JSONDecoder().decode(TerminalRecord.self, from: JSONEncoder().encode(n)).bayId == n.bayId)
        let bad = #"{"id":"\#(UUID().uuidString)","name":"w","preset":"claude","cwd":"/tmp","isShepherd":false,"bayId":7}"#
        #expect(try JSONDecoder().decode(TerminalRecord.self, from: Data(bad.utf8)).bayId == nil, "lenient: an unreadable bayId opens the record")
    }

    @Test func listsShowTheBay() async throws {
        try await withRig { r in
            _ = try await r.new("x")
            #expect(await r.summon("w", bay: "x").ok)
            guard case .array(let rows) = await r.d.router.list(from: r.s.id) else { Issue.record("list"); return }
            #expect(rows.contains { if case .object(let o) = $0 { o["name"] == .string("w") && o["bay"] == .string("x") } else { false } }, "\(rows)")
            guard case .object(let o)? = await r.call("bay.get", ["name": .string("x")]).result, case .object(let a)? = o["bay"] else { Issue.record("get"); return }
            #expect(a["terminals"] == .array([.string("w")]))
        }
    }

    @Test func dropDismissesTheBaysTerminals() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            #expect(await r.summon("w1", bay: "x").ok)
            #expect(await r.summon("w2", bay: "x").ok)
            let out = await r.call("bay.drop", ["name": .string("x")])
            #expect(out.ok, "\(out)")
            guard case .object(let o)? = out.result, case .array(let gone)? = o["dismissed"] else { Issue.record("\(out)"); return }
            #expect(gone.count == 2 && gone.contains(.string("w1")) && gone.contains(.string("w2")))
            let w1 = await r.rec("w1"), w2 = await r.rec("w2")
            #expect(w1 == nil && w2 == nil)
            #expect(!exists(URL(fileURLWithPath: a.path)))
        }
    }

    @Test func orientationCarriesTheBay() {
        let t = CollieOrientation.text(terminal: "w", isShepherd: false, paddock: "p", peers: [], panels: [], bay: "x")
        #expect(t.contains(CollieOrientation.bayLine("x")) && t.contains("collie/bay/x"))
    }
}
