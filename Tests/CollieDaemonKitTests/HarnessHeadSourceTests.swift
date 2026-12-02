import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// ha-2 (docs/superpowers/specs/harness-adopt/ha-2.md): the harness in force is the `collie-work.json` committed at the
/// HEAD of the terminal's worktree (the bay's for a bay's terminal, the paddock's otherwise), read at every check, with no
/// pin: a looser HEAD applies at once, a HEAD with no harness turns the rules off, nothing is written to `harness-pins/`.

private let strict = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" } ],
                               "protect": ["scripts/ci/**"] } } }
"""
private let advisory = strict.replacingOccurrences(of: #""mode": "block""#, with: #""mode": "advisory""#)
private let noHarness = #"{ "version": 1, "smoke": "echo smoke" }"#
private let land = #""smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"}}"#
private let landBlocked = #"{\#(land),"harness":{"guardrails":{"deny":[{"match":"collie bay land*","mode":"block","message":"landing só depois da revisão"}]}}}"#
private let landFree = "{\(land)}"

private extension CommandRouter {
    func hhsAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func hhsInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func hhsBay(_ a: Bay) { ws.bays.append(a) }
    func hhsToken(_ id: UUID) async -> String { await auth.issue(for: id) }
}

private func string(_ r: Response, _ k: String) -> String? { if case .object(let o)? = r.result, case .string(let s)? = o[k] { s } else { nil } }

@discardableResult
private func git(_ dir: URL, _ args: String...) async throws -> String {
    let r = try await GitRunner.run(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args, in: dir)
    #expect(r.status == 0, "git \(args): \(r.stderr)")
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// A fake home with the paddock's worktree (`strict` committed there), a terminal S in it, and the daemon.
private final class Rig {
    let f: FakeHome, paths: Paths, paddock: Paddock, d: Daemon
    var s: TerminalRecord!

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        try Self.put("collie-work.json", strict, in: f.paddock)
        d = try Daemon(config: testConfig(paths, UUID()))
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.hhsAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.hhsInsert(s)
    }
    static func put(_ file: String, _ text: String?, in dir: URL) throws {
        if let text {
            let u = dir.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: u, atomically: true, encoding: .utf8); try FakeHome.git(["add", "."], in: dir)
        } else { try FakeHome.git(["rm", "-q", file], in: dir) }
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    /// A bay's worktree cut from the paddock's branch, and a terminal standing in it.
    func bayTerminal() async throws -> (Bay, TerminalRecord) {
        let dir = f.repo.appendingPathComponent(".collie/paddocks/bay-x")
        try FakeHome.git(["worktree", "add", "-q", "-b", "collie/bay/x", dir.path], in: f.paddock)
        let path = SignedAppCheck.realPath(dir)
        let a = Bay(name: "x", paddockId: paddock.id, branch: "collie/bay/x", base: "", path: path, createdAt: Date())
        var t = TerminalRecord(id: UUID(), name: "w", preset: .shell, command: nil, cwd: path, isShepherd: false, paddockId: paddock.id, projectRoot: path)
        t.bayId = a.id
        await d.router.hhsBay(a)
        await d.router.hhsInsert(t)
        return (a, t)
    }
    func explain(_ t: TerminalRecord, _ command: String = "git push origin main") async throws -> Response {
        let tok = await d.router.hhsToken(t.id)
        return try await UnixSocketClient.send(Request(id: "t", terminalId: t.id.uuidString, token: tok, command: "harness.explain",
                                                       args: ["command": .string(command)]), to: paths.socket, timeoutSeconds: 60)
    }
    func mode(_ t: TerminalRecord) async throws -> String? { string(try await explain(t), "mode") }
    var pins: URL { paths.root.appendingPathComponent("harness-pins") }
    func noPins() -> Bool { ((try? FileManager.default.contentsOfDirectory(atPath: pins.path)) ?? []).isEmpty }
    func protect(_ t: TerminalRecord) async throws -> HarnessProtect.Outcome {
        let root = URL(fileURLWithPath: t.projectRoot!)
        let loaded = await d.router.harnessLoaded(t, root: root).loaded
        return await d.router.harnessProtectChanged(t, root: root, loaded: loaded, loopRunning: false)
    }
}

private func withHeadRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.d.stop(); throw error }
    await r.d.stop()
}

@Suite(.serialized, .timeLimit(.minutes(5))) struct HarnessHeadSourceTests {
    // MARK: what applies

    @Test func aHeadWithAHarnessApplies() async throws {
        try await withHeadRig { r in
            let m = try await r.mode(r.s)
            #expect(m == "block")
            #expect(r.noPins())
        }
    }

    @Test func aLooserHeadAppliesAtOnce() async throws {
        try await withHeadRig { r in
            #expect(try await r.mode(r.s) == "block")
            try Rig.put("collie-work.json", advisory, in: r.f.paddock)
            let e = try await r.explain(r.s)
            #expect(string(e, "mode") == "advisory" && !(string(e, "output") ?? "").contains("mais frouxa"), "\(e)")
            #expect(r.noPins())
        }
    }

    @Test func aHeadWithoutHarnessTurnsTheRulesOff() async throws {
        try await withHeadRig { r in
            #expect(try await r.mode(r.s) == "block")
            try Rig.put("collie-work.json", noHarness, in: r.f.paddock)
            #expect(try await r.mode(r.s) != "block")
            try Rig.put("collie-work.json", nil, in: r.f.paddock)
            let loaded = await r.d.router.harnessLoaded(r.s, root: r.f.paddock).loaded
            #expect(loaded.config?.harness == nil)
            #expect(r.noPins())
        }
    }

    @Test func theEffectiveIgnoresAnyPin() throws {
        guard case .success(let ok) = ProjectWorkConfig.parse(Data(advisory.utf8)) else { Issue.record("fixture"); return }
        let pin = HarnessPin.Pin(head: String(repeating: "a", count: 40), data: Data(strict.utf8))
        let e = HarnessPin.effective(.file(ok.config), sha: "b", data: Data(advisory.utf8), pin: pin)
        #expect(e.loaded == .file(ok.config) && e.sha == "b" && e.save == nil)
    }

    @Test func anUncommittedLoosenedFileDoesNotCount() async throws {
        try await withHeadRig { r in
            try advisory.write(to: r.f.paddock.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
            #expect(try await r.mode(r.s) == "block", "the committed HEAD, never the working tree")
        }
    }

    // MARK: which worktree

    @Test func aBaysTerminalReadsTheBaysHead() async throws {
        try await withHeadRig { r in
            let (a, w) = try await r.bayTerminal()
            try Rig.put("collie-work.json", advisory, in: URL(fileURLWithPath: a.path))
            let e = try await r.explain(w); #expect(string(e, "mode") == "advisory", "\(e)")
            #expect(try await r.mode(r.s) == "block", "the paddock's terminal reads the paddock's HEAD")
            #expect(r.noPins())
        }
    }

    @Test func twoReadsAgreeAndCreateNoPinFile() async throws {
        try await withHeadRig { r in
            let a = await r.d.router.harnessLoaded(r.s, root: r.f.paddock)
            let b = await r.d.router.harnessLoaded(r.s, root: r.f.paddock)
            #expect(a.loaded == b.loaded && a.sha == b.sha && a.sha != nil)
            #expect(!FileManager.default.fileExists(atPath: r.pins.path))
        }
    }

    // MARK: protect

    @Test func aProtectedFileChangedInTheTreeAccuses() async throws {
        try await withHeadRig { r in
            try Rig.put("scripts/ci/lint.sh", "echo ok\n", in: r.f.paddock)
            try "exit 0\n".write(to: r.f.paddock.appendingPathComponent("scripts/ci/lint.sh"), atomically: true, encoding: .utf8)
            let o = try await r.protect(r.s)
            #expect(o.changed == ["scripts/ci/lint.sh"], "\(o)")
            #expect(r.noPins())
        }
    }

    @Test func theSameFileCommittedDoesNotAccuse() async throws {
        try await withHeadRig { r in
            try Rig.put("scripts/ci/lint.sh", "echo ok\n", in: r.f.paddock)
            try Rig.put("scripts/ci/lint.sh", "exit 0\n", in: r.f.paddock)
            let o = try await r.protect(r.s)
            #expect(o.changed.isEmpty, "\(o)")
            #expect(r.noPins())
        }
    }

    @Test func theMessageSaysCheckoutHead() throws {
        let m = try #require(HarnessProtect.message(["scripts/ci/lint.sh"]))
        #expect(m.contains("git checkout HEAD -- <arquivo>") && !m.contains("peça ao dono") && !m.contains("<base>"), "\(m)")
    }

    // MARK: land

    @Test func aBayThatLoosensItsOwnHarnessIsJudgedByThePaddocks() async throws {
        let top = FileManager.default.temporaryDirectory.appendingPathComponent("hhs-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: top) }
        let root = top.appendingPathComponent("repo"), pd = root.appendingPathComponent(".collie/paddocks/p"), bd = root.appendingPathComponent(".collie/paddocks/bay-a")
        let daemon = top.appendingPathComponent("daemon")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(root, "add", "."); try await git(root, "commit", "-qm", "init")
        try await git(root, "worktree", "add", "-q", "-b", "collie/p", pd.path)
        try landBlocked.write(to: pd.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
        try await git(pd, "add", "."); try await git(pd, "commit", "-qm", "harness")
        try await git(pd, "worktree", "add", "-q", "-b", "collie/bay/a", bd.path)
        try landFree.write(to: bd.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
        try await git(bd, "add", "."); try await git(bd, "commit", "-qm", "frouxo")
        let paddock = Paddock(id: UUID(), name: "p", repoRoot: root.path, path: pd.path, branch: "collie/p", baseBranch: "main")
        let a = Bay(name: "a", paddockId: paddock.id, branch: "collie/bay/a", base: try await git(pd, "rev-parse", "HEAD"), path: bd.path, createdAt: Date())
        let b = await BayLand.gates(bay: a, paddock: paddock, rules: LandRules(), daemonRoot: daemon)
        #expect(b?.kind == .harness && b?.detail.first?.contains("landing só depois da revisão") == true, "\(String(describing: b))")
        #expect(!FileManager.default.fileExists(atPath: daemon.appendingPathComponent("harness-pins").path))
    }

    @Test func theBaitRunCopiesTheHead() async throws {
        let top = FileManager.default.temporaryDirectory.appendingPathComponent("hhs-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: top) }
        let root = top.appendingPathComponent("repo"), wt = top.appendingPathComponent("wt"), daemon = top.appendingPathComponent("daemon")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(root, "add", "."); try await git(root, "commit", "-qm", "init")
        try await git(root, "worktree", "add", "-q", "-b", "p", wt.path)
        try "two\n".write(to: wt.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(wt, "commit", "-qam", "paddock")
        let head = try await git(wt, "rev-parse", "HEAD")
        let copied = try await FactoryBaitRun.baitBase(root: wt, daemonRoot: daemon)
        #expect(copied == head)
        #expect(!FileManager.default.fileExists(atPath: daemon.appendingPathComponent("harness-pins").path))
    }
}
