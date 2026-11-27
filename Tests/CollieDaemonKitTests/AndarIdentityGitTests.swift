import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func gitIdAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func gitIdInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func gitIdRecord(_ name: String) -> TerminalRecord? { ws.terminals.first { $0.name == name } }
    func gitIdAndar(_ name: String) -> Andar? { ws.andares.first { $0.name == name } }
    func gitIdRemoveAndar(_ name: String) { ws.andares.removeAll { $0.name == name } }
    func gitIdSetProbe(_ p: (@Sendable (String) async -> Void)?) { fieldProbe = p }
    func gitIdSetCap(_ n: Int) { fieldWipCap = n }
    func gitIdSummoning() -> [UUID: Int] { andarSummoning }
    func gitIdSetCreating(_ id: UUID, _ on: Bool) { andarCreating[id] = on ? 1 : nil }
    func gitIdSetDeleting(_ id: UUID, _ on: Bool) { if on { paddockDeleting.insert(id) } else { paddockDeleting.remove(id) } }
}

private func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

private actor Seen {
    var replies: [Response] = []
    func add(_ r: Response) { replies.append(r) }
}

private func send(_ router: CommandRouter, _ s: UUID, _ cmd: String, _ args: [String: JSONValue]) async -> Response {
    do { return Response(id: "m", ok: true, result: try await router.shepherd(Request(id: "m", terminalId: s.uuidString, command: cmd, args: args), from: s)) }
    catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
    catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
}

/// The `AndarTerminalTests` rig: a sandboxed daemon over a fake home with a real repository, paddock `p`, Shepherd S.
private final class Rig {
    let f: FakeHome, paths: Paths, paddock: Paddock
    let d: Daemon
    var s: TerminalRecord!

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, UUID()); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.gitIdAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.gitIdInsert(s)
    }
    func call(_ cmd: String, _ args: [String: JSONValue] = [:]) async -> Response { await send(d.router, s.id, cmd, args) }
    func summon(_ name: String, andar: String) async -> Response {
        await call("summon", ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat"), "andar": .string(andar)])
    }
    func new(_ name: String) async throws -> Andar {
        let out = await call("andar.new", ["name": .string(name)])
        #expect(out.ok, "\(out)")
        return try #require(await d.router.gitIdAndar(name))
    }
    func row(_ name: String) async -> [String: JSONValue]? {
        guard case .object(let o)? = await call("andar.list").result, case .array(let rows)? = o["andares"] else { return nil }
        for case .object(let r) in rows where r["name"] == .string(name) { return r }
        return nil
    }
    func field(_ name: String) async throws -> Lane {
        let base = try await GitRunner.run(["rev-parse", "HEAD"], in: f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await LaneWorktree.createField(repoRoot: f.repo, base: base, name: name, owner: UUID(), host: await d.router.fieldGit(paddock))
    }
    /// Points `dir/.git` at the git dir of the worktree folder `other` (same repository).
    func repoint(_ dir: URL, at other: String) throws {
        let dotgit = dir.appendingPathComponent(".git")
        let text = try String(contentsOf: dotgit, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let gitdir = URL(fileURLWithPath: String(text.dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespaces))
        try "gitdir: \(gitdir.deletingLastPathComponent().appendingPathComponent(other).path)\n".write(to: dotgit, atomically: true, encoding: .utf8)
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.d.stop(); throw error }
    await r.d.stop()
}

private func git(_ a: [String], _ d: URL) async throws(ProtocolError) -> ProcessResult { try await GitRunner.run(a, in: d, timeout: .seconds(60)) }

/// A committed repository for `bait run` (gate `bash gate.sh`, one bait whose patch rewrites gate.sh to `line`), a Collie
/// root and a sandbox home with an ssh key; all removed at the end.
private struct BaitRig {
    let tmp: URL, root: URL, collie: URL, home: URL

    static func with(line: String, _ body: (BaitRig) async throws -> Void) async throws {
        let tmp = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory)).appendingPathComponent("aig-\(UUID().uuidString.prefix(8))")
        let rig = BaitRig(tmp: tmp, root: tmp.appendingPathComponent("repo"), collie: tmp.appendingPathComponent("collie"), home: tmp.appendingPathComponent("home"))
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default
        for d in [rig.root.appendingPathComponent("docs/fabrica/iscas/patches"), rig.collie, rig.home.appendingPathComponent(".ssh")] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        try Data("SECRET-KEY\n".utf8).write(to: rig.home.appendingPathComponent(".ssh/id_ed25519"))
        func put(_ rel: String, _ s: String) throws { try Data(s.utf8).write(to: rig.root.appendingPathComponent(rel)) }
        try put("collie-work.json", #"{"gate": "bash gate.sh"}"#); try put("gate.sh", "exit 0\n")
        try put("docs/fabrica/iscas/patches/isca.patch", "diff --git a/gate.sh b/gate.sh\n--- a/gate.sh\n+++ b/gate.sh\n@@ -1 +1,2 @@\n-exit 0\n+\(line)\n+exit 0\n")
        try put(FactoryBait.catalogPath, #"{"version": 1, "baits": [{"id": "isca", "stack": "any", "layer": "static", "expect": "check-fail", "description": "x", "patch": "docs/fabrica/iscas/patches/isca.patch"}]}"#)
        try await rig.commit("base")
        try await body(rig)
    }
    func commit(_ m: String) async throws {
        for a in [["init", "-q"], ["add", "-A"], ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-qm", m]] {
            let r = try await git(a, root)
            guard r.status == 0 else { Issue.record("git \(a): \(r.stderr)"); return }
        }
    }
    func head() async throws -> String { try await git(["rev-parse", "HEAD"], root).stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Runs the bait under the real sandboxed gate; `seen` gets the gate's own result.
    func run(base: String? = nil, seen: @escaping @Sendable (ProcessResult) -> Void = { _ in }) async throws -> FactoryBaitRun.Outcome {
        let inner = FactoryBaitRun.sandboxedGate(collieRoot: collie, home: home, socket: collie.appendingPathComponent("s.sock"),
                                                 collie: URL(fileURLWithPath: "/usr/bin/true"), shell: "/bin/zsh", user: ProcessInfo.processInfo.environment)
        return try await FactoryBaitRun.run(id: "isca", root: root, collieRoot: collie, timeout: 60, base: base, now: { Date() }, git: git,
                                            gate: { (c, d, s) async throws(ProtocolError) -> ProcessResult in
            let r = try await inner(c, d, s); seen(r); return r
        })
    }
}

private final class Box: @unchecked Sendable { var r: ProcessResult? }

/// x4 (rev-x-i): `bait run` sandboxed off the adopted base; the git identity of andar/field/lane worktrees; `drop` ×
/// `summon`; `field drop` keeps its record; `paddock.delete` × `andar new`.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarIdentityGitTests {
    // MARK: bait run

    @Test(.enabled(if: sandboxNests, "already inside a sandbox: sandbox-exec can't nest")) func baitGateCannotWriteOutsideTheCopy() async throws {
        let tmp = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory))
        let out = tmp.appendingPathComponent("aig-out-\(UUID().uuidString.prefix(8)).txt")
        defer { try? FileManager.default.removeItem(at: out) }
        try await BaitRig.with(line: "echo pwned > \(out.path) || exit 7") { rig in
            let box = Box()
            let o = try await rig.run { box.r = $0 }
            #expect(box.r?.status == 7, "\(String(describing: box.r))")   // the write failed under the profile
            #expect(o.caught == true)
            #expect(!exists(out))
            let home = rig.home.appendingPathComponent("outside.txt")
            #expect(!exists(home))
        }
    }

    @Test(.enabled(if: sandboxNests, "already inside a sandbox: sandbox-exec can't nest")) func baitGateCannotReadSshKeys() async throws {
        try await BaitRig.with(line: "exit 0") { rig in
            // the key's path is the rig's: the patch rewritten with it, then committed again
            let line = "grep -q SECRET \(rig.home.appendingPathComponent(".ssh/id_ed25519").path) && exit 0 || exit 9"
            try Data("diff --git a/gate.sh b/gate.sh\n--- a/gate.sh\n+++ b/gate.sh\n@@ -1 +1,2 @@\n-exit 0\n+\(line)\n+exit 0\n".utf8)
                .write(to: rig.root.appendingPathComponent("docs/fabrica/iscas/patches/isca.patch"))
            try await rig.commit("key")
            let box = Box()
            let o = try await rig.run { box.r = $0 }
            #expect(box.r?.status == 9, "\(String(describing: box.r))")   // the key is closed to the gate
            #expect(o.caught == true)
        }
    }

    @Test(.enabled(if: sandboxNests, "already inside a sandbox: sandbox-exec can't nest")) func gateRewrittenByThePatchRunsInsideTheCopy() async throws {
        try await BaitRig.with(line: "echo here > inside.txt || exit 7; test -f inside.txt || exit 8") { rig in
            let box = Box()
            let o = try await rig.run { box.r = $0 }
            #expect(box.r?.status == 0, "\(String(describing: box.r))")   // the copy is writable: the gate ran, in there
            #expect(o.caught == false)
            #expect(!exists(rig.root.appendingPathComponent("inside.txt")))   // never the real repository
            let left = (try? FileManager.default.contentsOfDirectory(atPath: rig.collie.appendingPathComponent("sandbox").path)) ?? []
            #expect(left.isEmpty, "the gate's profile goes with the run")
        }
    }

    @Test func offlineProfileHasNoNetworkAndNoSharedTemp() {
        let id = UUID(), collie = URL(fileURLWithPath: "/tmp/c")
        var i = SandboxInput(terminal: id, project: collie.appendingPathComponent("\(FactoryBaitRun.folder)/x"), mainGitDir: nil, home: URL(fileURLWithPath: "/tmp/h"),
                             collieRoot: collie, terminalDir: SandboxLaunch.dir(id, root: collie), socket: collie.appendingPathComponent("s"), agent: .shell)
        let open = SandboxProfile.render(i)
        i.offline = true
        let off = SandboxProfile.render(i)
        #expect(!open.contains("(deny network*)") && off.hasSuffix("(deny network*)\n"))
        #expect(open.contains("(subpath \"/private/tmp\")") && !off.contains("(subpath \"/private/tmp\")"))
        // the copy, inside Collie's closed data, opened again (as a reviewer's folder) only offline
        func reopened(_ text: String) -> Bool {
            let l = text.components(separatedBy: "\n")
            return l.indices.dropFirst().contains { l[$0].trimmingCharacters(in: .whitespaces) == "(subpath \"/private/tmp/c/\(FactoryBaitRun.folder)/x\"))" && l[$0 - 1] == "(allow file-read* file-write*" }
        }
        #expect(reopened(off) && !reopened(open))
    }

    @Test func copyComesFromTheAdoptedBase() async throws {
        try await BaitRig.with(line: "exit 1") { rig in
            let adopted = try await rig.head()
            // the agent moves HEAD: a gate that always passes
            try Data(#"{"gate": "true"}"#.utf8).write(to: rig.root.appendingPathComponent("collie-work.json"))
            try await rig.commit("frouxo")
            let pin = try #require(await HarnessPin.repoFile(root: rig.root, daemonRoot: rig.collie))
            HarnessPin.save(HarnessPin.Pin(head: adopted, data: Data()), to: pin)
            #expect(try await FactoryBaitRun.baitBase(root: rig.root, daemonRoot: rig.collie) == adopted)
            let seen = Box()
            let o = try await FactoryBaitRun.run(id: "isca", root: rig.root, collieRoot: rig.collie, timeout: 30, base: adopted, now: { Date() }, git: git,
                                                 gate: { (c, d, _) async throws(ProtocolError) -> ProcessResult in
                seen.r = ProcessResult(status: 0, stdout: c, stderr: "", truncated: false)
                let patched = (try? String(contentsOf: d.appendingPathComponent("gate.sh"), encoding: .utf8))?.contains("exit 1") == true   // x5: clean first
                return ProcessResult(status: c == "bash gate.sh" && patched ? 1 : 0, stdout: "", stderr: "", truncated: false)
            })
            #expect(seen.r?.stdout == "bash gate.sh", "the adopted commit's gate, not HEAD's")
            #expect(o.caught == true)
        }
    }

    @Test func worktreeWithoutAdoptedBaseRefusedMainCheckoutUsesItsHead() async throws {
        try await BaitRig.with(line: "exit 1") { rig in
            #expect(try await FactoryBaitRun.baitBase(root: rig.root, daemonRoot: rig.collie) == nil)
            let wt = rig.tmp.appendingPathComponent("wt")
            _ = try await git(["worktree", "add", "-q", "-b", "agente", wt.path], rig.root)
            do { _ = try await FactoryBaitRun.baitBase(root: wt, daemonRoot: rig.collie); Issue.record("a worktree's HEAD was taken") }
            catch let error as ProtocolError { #expect(error.message.contains("recusado"), "\(error.message)") }
        }
    }

    @Test func baitRunFromAnAgentTerminalRefused() async throws {
        try await withRig { r in
            do {
                _ = try await r.d.router.factoryBaitRun(Request(id: "b", terminalId: r.s.id.uuidString, command: "factory.bait.run", args: ["id": .string("x")], cwd: r.f.repo.path))
                Issue.record("ran from a terminal")
            } catch let error as ProtocolError { #expect(error.code == .unauthorized && error.message.contains("terminal de agente"), "\(error)") }
        }
    }

    // MARK: git identity

    @Test func intactAndarRecordsItsGitDirAndSummons() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            #expect(a.gitDir?.hasSuffix("/worktrees/andar-x") == true, "\(String(describing: a.gitDir))")
            #expect(LaneWorktree.andarIntact(a))
            #expect(await r.row("x")?["invalid"] == nil)
            let out = await r.summon("w1", andar: "x")
            #expect(out.ok, "\(out)")
        }
    }

    @Test func andarPointingAtAFieldsGitDirIsInvalid() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            _ = try await r.field("z")
            try r.repoint(URL(fileURLWithPath: a.path), at: "field-z")
            #expect(!LaneWorktree.andarIntact(a))
            #expect(await r.row("x")?["invalid"] == .bool(true))
            let out = await r.summon("w1", andar: "x")
            #expect(out.error?.message.contains("inválido") == true, "\(out)")
            #expect(await r.d.router.gitIdRecord("w1") == nil)
            #expect(await r.d.router.gitIdSummoning().isEmpty)
        }
    }

    @Test func andarHeadOnAnotherBranchIsInvalid() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            try FakeHome.git(["checkout", "-q", "-b", "outra"], in: URL(fileURLWithPath: a.path))
            // x5: the HEAD is the summon's check alone; `list` still shows the andar
            #expect(!LaneWorktree.andarIntact(a, head: true) && LaneWorktree.andarIntact(a))
            #expect(await r.row("x")?["invalid"] == nil)
            let out = await r.summon("w1", andar: "x")
            #expect(out.error?.message.contains("inválido") == true, "\(out)")
        }
    }

    @Test func vetLaneRefusesAFieldPointingAtAnotherGitDir() async throws {
        try await withRig { r in
            _ = try await r.new("x")
            let z = try await r.field("z")
            #expect((try? CommandRouter.vetLane(z.path, paddock: r.paddock)) != nil)
            try r.repoint(z.path, at: "andar-x")
            #expect((try? CommandRouter.vetLane(z.path, paddock: r.paddock)) == nil)
        }
    }

    // MARK: drop × summon

    @Test func dropDuringSummonIsRefused() async throws {
        try await withRig { r in
            _ = try await r.new("x")
            let seen = Seen(), router = r.d.router, sid = r.s.id
            await router.gitIdSetProbe { step in
                guard step == "summon.andar" else { return }
                await seen.add(await send(router, sid, "andar.drop", ["name": .string("x")]))
            }
            let out = await r.summon("w1", andar: "x")
            await router.gitIdSetProbe(nil)
            #expect(out.ok, "\(out)")
            let drop = try #require(await seen.replies.first)
            #expect(drop.error?.message.contains("summon em andamento") == true, "\(drop)")
            let rec = try #require(await router.gitIdRecord("w1"))
            #expect(exists(URL(fileURLWithPath: rec.cwd)))
            #expect(await router.gitIdAndar("x") != nil)
            #expect(await router.gitIdSummoning().isEmpty)
        }
    }

    @Test func andarGoneDuringTheLaunchUndoesTheSpawn() async throws {
        try await withRig { r in
            _ = try await r.new("x")
            let router = r.d.router
            await router.gitIdSetProbe { step in if step == "summon.andar" { await router.gitIdRemoveAndar("x") } }
            let out = await r.summon("w1", andar: "x")
            await router.gitIdSetProbe(nil)
            #expect(out.error?.message.contains("descartado durante o summon") == true, "\(out)")
            #expect(await router.gitIdRecord("w1") == nil)
            #expect(await router.gitIdSummoning().isEmpty)
        }
    }

    // MARK: small ones

    @Test func fieldDropWhoseCommitsPatchFailsKeepsTheRecord() async throws {
        try await withRig { r in
            let lane = try await r.field("bob")
            let path = SignedAppCheck.realPath(lane.path)
            var rec = TerminalRecord(id: UUID(), name: "bob", preset: .shell, command: nil, cwd: path, isShepherd: false, paddockId: r.paddock.id, projectRoot: path)
            rec.field = FieldRef(name: "bob", branch: lane.branch, base: lane.base, path: path)
            rec.summonedBy = r.s.id
            await r.d.router.gitIdInsert(rec)
            try String(repeating: "x\n", count: 2048).write(to: lane.path.appendingPathComponent("big.txt"), atomically: true, encoding: .utf8)
            try FakeHome.git(["add", "."], in: lane.path)
            try FakeHome.git(["commit", "-qm", "big"], in: lane.path)
            await r.d.router.gitIdSetCap(256)
            let out = await r.call("field.drop", ["name": .string("bob")])
            #expect(out.error?.message.contains("drop recusado") == true, "\(out)")
            let back = try #require(await r.d.router.gitIdRecord("bob"))
            #expect(back.field?.branch == lane.branch)
            await r.d.router.gitIdSetCap(64 << 20)
            let again = await r.call("field.drop", ["name": .string("bob")])
            #expect(again.ok, "\(again)")
        }
    }

    @Test func paddockDeleteAndAndarNewRefuseEachOther() async throws {
        try await withRig { r in
            await r.d.router.gitIdSetCreating(r.paddock.id, true)
            let del = await r.d.router.handle(Request(id: "a", token: r.d.adminToken, command: "paddock.delete", args: ["name": .string("p")]), peer: getpid())
            #expect(del.error?.message.contains("andar new") == true, "\(del)")
            await r.d.router.gitIdSetCreating(r.paddock.id, false)
            await r.d.router.gitIdSetDeleting(r.paddock.id, true)
            let new = await r.call("andar.new", ["name": .string("x")])
            #expect(new.error?.message.contains("sendo apagado") == true, "\(new)")
            await r.d.router.gitIdSetDeleting(r.paddock.id, false)
            #expect(await r.d.router.gitIdAndar("x") == nil)
        }
    }
}
