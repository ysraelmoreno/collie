import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func rbAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func rbInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func rbAndar(_ name: String) -> Andar? { ws.andares.first { $0.name == name } }
    func rbWorkspace() -> Workspace { ws }
    func rbPersist() async throws { try await persist() }
}

private func send(_ router: CommandRouter, _ s: UUID, _ cmd: String, _ args: [String: JSONValue]) async -> Response {
    do { return Response(id: "m", ok: true, result: try await router.shepherd(Request(id: "m", terminalId: s.uuidString, command: cmd, args: args), from: s)) }
    catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
    catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
}

/// The `AndarIdentityGitTests` rig: a sandboxed daemon over a fake home with a real repository, paddock `p`, Shepherd S.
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
        await d.router.rbAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.rbInsert(s)
    }
    func call(_ cmd: String, _ args: [String: JSONValue] = [:]) async -> Response { await send(d.router, s.id, cmd, args) }
    func summon(_ name: String, andar: String) async -> Response {
        await call("summon", ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat"), "andar": .string(andar)])
    }
    func new(_ name: String) async throws -> Andar {
        let out = await call("andar.new", ["name": .string(name)])
        #expect(out.ok, "\(out)")
        return try #require(await d.router.rbAndar(name))
    }
    func row(_ name: String) async -> [String: JSONValue]? {
        guard case .object(let o)? = await call("andar.list").result, case .array(let rows)? = o["andares"] else { return nil }
        for case .object(let r) in rows where r["name"] == .string(name) { return r }
        return nil
    }
    /// The router's live memory map after a `persist()` (the one `memory save` reads).
    func mapped(_ a: Andar) async throws -> String? {
        try await d.router.rbPersist()
        return d.router.andarHomes.home(of: a.path)
    }
    func field(_ name: String) async throws -> Lane {
        let base = try await GitRunner.run(["rev-parse", "HEAD"], in: f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await LaneWorktree.createField(repoRoot: f.repo, base: base, name: name, owner: UUID(), host: await d.router.fieldGit(paddock))
    }
    func repoint(_ dir: URL, at other: String) throws {
        let dotgit = dir.appendingPathComponent(".git")
        let text = try String(contentsOf: dotgit, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let gitdir = URL(fileURLWithPath: String(text.dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespaces))
        try "gitdir: \(gitdir.deletingLastPathComponent().appendingPathComponent(other).path)\n".write(to: dotgit, atomically: true, encoding: .utf8)
    }
    func gitDir(_ a: Andar) throws -> URL { try #require(SandboxInput.gitDirs(of: URL(fileURLWithPath: a.path)).worktree) }
    /// A real `git rebase` stopped on a conflict: the andar and the paddock both change `conflito.txt`.
    func stopRebaseOnConflict(_ a: Andar) async throws {
        let wt = URL(fileURLWithPath: a.path)
        try "andar\n".write(to: wt.appendingPathComponent("conflito.txt"), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "-A"], in: wt); try FakeHome.git(["commit", "-qm", "andar"], in: wt)
        try "cercado\n".write(to: f.paddock.appendingPathComponent("conflito.txt"), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "-A"], in: f.paddock); try FakeHome.git(["commit", "-qm", "cercado"], in: f.paddock)
        let onto = try await GitRunner.run(["rev-parse", "HEAD"], in: f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect((try? FakeHome.git(["rebase", onto], in: wt)) == nil, "the rebase stops on the conflict")
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.d.stop(); throw error }
    await r.d.stop()
}

private func ok(_ status: Int32 = 0) -> ProcessResult { ProcessResult(status: status, stdout: "", stderr: "", truncated: false) }
private func git(_ a: [String], _ d: URL) async throws(ProtocolError) -> ProcessResult { try await GitRunner.run(a, in: d, timeout: .seconds(60)) }
private final class Count: @unchecked Sendable { var n = 0 }

/// A committed repository for `bait run` (gate `bash gate.sh`, bait `isca` changing src.txt to "ruim") and a Collie root.
private struct BaitRig {
    let root: URL, collie: URL
    static func with(_ body: (BaitRig) async throws -> Void) async throws {
        let tmp = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory)).appendingPathComponent("arb-\(UUID().uuidString.prefix(8))")
        let rig = BaitRig(root: tmp.appendingPathComponent("repo"), collie: tmp.appendingPathComponent("collie"))
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: rig.root.appendingPathComponent("docs/fabrica/iscas/patches"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rig.collie, withIntermediateDirectories: true)
        func put(_ rel: String, _ s: String) throws { try Data(s.utf8).write(to: rig.root.appendingPathComponent(rel)) }
        try put("collie-work.json", #"{"gate": "bash gate.sh"}"#); try put("src.txt", "ok\n"); try put("gate.sh", "exit 0\n")
        try put("docs/fabrica/iscas/patches/isca.patch", "diff --git a/src.txt b/src.txt\n--- a/src.txt\n+++ b/src.txt\n@@ -1 +1 @@\n-ok\n+ruim\n")
        try put(FactoryBait.catalogPath, #"{"version": 1, "baits": [{"id": "isca", "stack": "any", "layer": "static", "expect": "check-fail", "description": "x", "patch": "docs/fabrica/iscas/patches/isca.patch"}]}"#)
        for a in [["init", "-q"], ["add", "-A"], ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-qm", "base"]] {
            let r = try await git(a, rig.root)
            guard r.status == 0 else { Issue.record("git \(a): \(r.stderr)"); return }
        }
        try await body(rig)
    }
    /// `status(patched)`: the fake gate's exit code, given whether the copy has the bait's defect.
    func run(count: Count = Count(), _ status: @escaping @Sendable (Bool) -> Int32) async throws(ProtocolError) -> FactoryBaitRun.Outcome {
        try await FactoryBaitRun.run(id: "isca", root: root, collieRoot: collie, timeout: 30, now: { Date() }, git: git,
                                     gate: { (_, d, _) async throws(ProtocolError) in
            count.n += 1
            let bad = (try? String(contentsOf: d.appendingPathComponent("src.txt"), encoding: .utf8))?.contains("ruim") == true
            return ok(status(bad))
        })
    }
}

/// x5 (rev-x4): the HEAD is checked at the summon only (a rebase or a detached HEAD keeps the andar in `list` and in the
/// memory map); `bait run` is inconclusive when the gate already fails on the clean copy.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarRebaseTests {
    @Test func rebaseStoppedOnAConflictKeepsTheAndar() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            try await r.stopRebaseOnConflict(a)
            let gd = try r.gitDir(a)
            #expect(FileManager.default.fileExists(atPath: gd.appendingPathComponent("rebase-merge").path)
                    || FileManager.default.fileExists(atPath: gd.appendingPathComponent("rebase-apply").path))
            #expect(LaneWorktree.andarIntact(a) && LaneWorktree.andarIntact(a, head: true))
            #expect(await r.row("x")?["invalid"] == nil)
            #expect(try await r.mapped(a) == SignedAppCheck.realPath(r.f.paddock), "the memory stays the andar's")
            let out = await r.summon("w1", andar: "x")
            #expect(out.ok, "\(out)")
        }
    }

    @Test func detachedHeadKeepsTheAndar() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            try FakeHome.git(["checkout", "-q", "--detach", "HEAD"], in: URL(fileURLWithPath: a.path))
            let head = try String(contentsOf: try r.gitDir(a).appendingPathComponent("HEAD"), encoding: .utf8)
            #expect(!head.hasPrefix("ref:"))
            #expect(LaneWorktree.andarIntact(a, head: true))
            #expect(await r.row("x")?["invalid"] == nil)
            #expect(try await r.mapped(a) != nil)
            let out = await r.summon("w1", andar: "x")
            #expect(out.ok, "\(out)")
        }
    }

    @Test func rebaseInProgressWithHeadOnAnotherRefIsAccepted() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            let gd = try r.gitDir(a)
            try "ref: refs/heads/outra\n".write(to: gd.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
            #expect(!LaneWorktree.andarIntact(a, head: true))
            try FileManager.default.createDirectory(at: gd.appendingPathComponent("rebase-apply"), withIntermediateDirectories: true)
            #expect(LaneWorktree.andarIntact(a, head: true))
        }
    }

    @Test func headOnAnotherBranchRefusesTheSummonOnly() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            try FakeHome.git(["checkout", "-q", "-b", "outra"], in: URL(fileURLWithPath: a.path))
            #expect(LaneWorktree.andarIntact(a) && !LaneWorktree.andarIntact(a, head: true))
            #expect(await r.row("x")?["invalid"] == nil, "list does not change")
            #expect(try await r.mapped(a) == SignedAppCheck.realPath(r.f.paddock), "nor the memory")
            let out = await r.summon("w1", andar: "x")
            #expect(!out.ok && out.error?.message.contains("inválido") == true, "\(out)")
        }
    }

    @Test func andarPointingAtAnotherAndarsGitDirIsInvalidEverywhere() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            _ = try await r.new("y")
            try r.repoint(URL(fileURLWithPath: a.path), at: "andar-y")
            #expect(!LaneWorktree.andarIntact(a) && !LaneWorktree.andarIntact(a, head: true))
            #expect(await r.row("x")?["invalid"] == .bool(true))
            #expect(try await r.mapped(a) == nil)
            let out = await r.summon("w1", andar: "x")
            #expect(!out.ok && out.error?.message.contains("inválido") == true, "\(out)")
        }
    }

    @Test func andarPointingAtAFieldsGitDirIsInvalidEverywhere() async throws {
        try await withRig { r in
            let a = try await r.new("x")
            _ = try await r.field("z")
            try r.repoint(URL(fileURLWithPath: a.path), at: "field-z")
            #expect(!LaneWorktree.andarIntact(a))
            #expect(await r.row("x")?["invalid"] == .bool(true))
            #expect(try await r.mapped(a) == nil)
            let out = await r.summon("w1", andar: "x")
            #expect(!out.ok && out.error?.message.contains("inválido") == true, "\(out)")
        }
    }

    // MARK: bait run

    @Test func gateFailingOnTheCleanCopyIsInconclusiveAndRecordsNothing() async throws {
        try await BaitRig.with { rig in
            let count = Count()
            do { _ = try await rig.run(count: count) { _ in 3 }; Issue.record("recorded a false catch") }
            catch let error as ProtocolError { #expect(error.message.contains("inconclusivo: o gate falha sem o defeito (código 3)"), "\(error.message)") }
            #expect(count.n == 1, "the patch is never applied nor measured")
            #expect(!FileManager.default.fileExists(atPath: rig.root.appendingPathComponent(FactoryBait.resultsPath).path))
            guard case .success(let r) = FactoryDoctorReader.baitResults(root: rig.root) else { Issue.record("results"); return }
            #expect(FactoryBaitRun.doctorSummary(r ?? BaitResults()).json == .object(["runs": .number(0), "escaped": .number(0), "layersWithoutBait": .array([.string("static"), .string("judge")])]))
        }
    }

    @Test func gateTimingOutOnTheCleanCopyIsInconclusive() async throws {
        try await BaitRig.with { rig in
            do {
                _ = try await FactoryBaitRun.run(id: "isca", root: rig.root, collieRoot: rig.collie, timeout: 30, now: { Date() }, git: git,
                                                 gate: { _, _, _ async throws(ProtocolError) in throw ProtocolError(code: .timeout, message: "late") })
                Issue.record("recorded")
            } catch let error as ProtocolError { #expect(error.message.contains("inconclusivo"), "\(error.message)") }
        }
    }

    @Test func cleanPassesPatchedFailsIsCaught() async throws {
        try await BaitRig.with { rig in
            let count = Count()
            let o = try await rig.run(count: count) { $0 ? 1 : 0 }
            #expect(o.caught == true && o.newResults?.runs.count == 1 && count.n == 2)
        }
    }

    @Test func cleanAndPatchedBothPassGetsPastTheJudge() async throws {
        try await BaitRig.with { rig in
            let o = try await rig.run { _ in 0 }
            #expect(o.caught == false && o.output.contains("passou pelo juiz") && o.newResults?.runs.count == 1)
        }
    }
}
