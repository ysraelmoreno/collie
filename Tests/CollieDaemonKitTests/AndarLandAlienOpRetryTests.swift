import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func alienAdd(_ p: Paddock, _ a: Andar) async throws { ws.paddocks.append(p); ws.andares.append(a); try await persist() }
    func alienAndar(_ id: UUID) -> Andar? { ws.andares.first { $0.id == id } }
    /// l4-18: as `andar drop` leaves it: the record gone, on disk.
    func alienRemove(_ id: UUID) async throws { ws.andares.removeAll { $0.id == id }; try await persist() }
    /// The andar's state written to disk as `f` leaves it.
    func alienEdit(_ id: UUID, _ f: @Sendable (inout Andar) -> Void) async throws {
        guard let i = ws.andares.firstIndex(where: { $0.id == id }) else { return }
        f(&ws.andares[i]); try await persist()
    }
}

/// A real repository and daemon: the paddock `p` on `collie/p` (`factory.land` in merge), the andar `x` with one commit.
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var andar: Andar!
    let host: LoopFakeHost

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        host = LoopFakeHost(dir: f.repo)
        try await d.start()
        try commit("collie-work.json", #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"}}}"#, in: f.paddock)
        let dir = f.repo.appendingPathComponent(".collie/paddocks/andar-x")
        try FakeHome.git(["worktree", "add", "-q", "-b", "collie/andar/x", dir.path], in: f.paddock)
        try commit("x.txt", "x\n", in: dir)
        andar = Andar(name: "x", paddockId: paddock.id, branch: "collie/andar/x", base: try git(f.paddock, "rev-parse", "HEAD"), path: dir.path, createdAt: Date())
        try await d.router.alienAdd(paddock, andar)
    }
    func stop() async { await d.stop() }
    func restart() async throws {
        await d.stop()
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        try await d.start()
    }

    @discardableResult
    func git(_ dir: URL, _ args: String...) throws -> String {
        let (s, out) = try run(dir, args)
        #expect(s == 0, "git \(args)")
        return out
    }
    func run(_ dir: URL, _ args: [String]) throws -> (Int32, String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (p.terminationStatus, out)
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func tip() throws -> String { try git(f.paddock, "rev-parse", "refs/heads/collie/p") }
    func head() throws -> String { try git(f.paddock, "rev-parse", "HEAD") }
    func headBranch() throws -> String? {
        let (s, out) = try run(f.paddock, ["symbolic-ref", "-q", "--short", "HEAD"])
        return s == 0 ? out : nil
    }
    func clean() throws -> Bool { try git(f.paddock, "status", "--porcelain", "--untracked-files=no") == "" }
    func merging() throws -> Bool { try run(f.paddock, ["rev-parse", "-q", "--verify", "MERGE_HEAD"]).0 == 0 }
    var markerFile: URL { AndarLandMarker.file(andar.id, daemonRoot: paths.root) }
    var hasMarker: Bool { FileManager.default.fileExists(atPath: markerFile.path) }
    func state() async -> Andar? { await d.router.alienAndar(andar.id) }
    func drop() async throws { try await d.router.alienRemove(andar.id) }
    var orphanWarning: AndarOrphanWarning? { AndarOrphanWarning.load(andar.id, daemonRoot: paths.root) }

    /// The owner's land cut off after its apply: the merge commit `made` is the branch's tip, the marker holds it (no
    /// `tree`: unproven, as when the tree guard never ran), the land's own undo failed (nothing undone) and settle's
    /// `persist()` threw, so the andar is `verificando` on disk.
    func cutOff(tree: Bool = false) async throws -> (base: String, made: String) {
        let base = try tip(), ah = try git(f.repo, "rev-parse", andar.branch)
        guard case .applied(let t, let made) = await AndarMergeSim.apply(mode: .merge, in: f.paddock, base: base, andarHead: ah, message: "m", host: host) else {
            Issue.record("not applied"); throw CancellationError()
        }
        #expect(AndarLandMarker(andar: andar.id, paddockPath: paddock.path, branch: "collie/p", baseCommit: base, andarHead: ah, made: made,
                                tree: tree ? t : nil).save(daemonRoot: paths.root))
        try await d.router.alienEdit(andar.id) { $0.state = .verificando }
        return (base, made)
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// l4-16: an alien git operation, or a paddock git cannot read, with the base's tip at `made`: the repair puts the undo
/// off (`.retry`), the marker stays and the owner is warned; with nothing to undo the marker goes, no git.
@Suite struct AndarLandAlienOpRetryTests {
    /// l4-18: a dropped andar's warning is on its own channel, not on a record.
    private func warning(_ r: Rig) async -> AndarOrphanWarning? { r.orphanWarning }

    /// The owner's own rebase in the paddock, stopped on a conflict: its branch `own` from `base`, rebased onto `made`.
    private func ownersRebase(_ r: Rig, base: String, onto made: String) throws {
        try r.git(r.f.paddock, "checkout", "-q", "-b", "own", base)
        try r.commit("x.txt", "owner\n", in: r.f.paddock)
        #expect(try r.run(r.f.paddock, ["rebase", "-q", made]).0 != 0)
    }
    /// The owner done with it: the rebase dropped, the paddock back on its branch, the tree clean.
    private func ownerDone(_ r: Rig) throws {
        try r.git(r.f.paddock, "rebase", "--abort")
        try r.git(r.f.paddock, "checkout", "-q", "collie/p")
    }
    private func rebasing(_ r: Rig) throws -> Bool {
        let g = URL(fileURLWithPath: try r.git(r.f.paddock, "rev-parse", "--absolute-git-dir"))
        return AndarLandMarker.inProgress(gitDir: g.path)
    }
    private func says(_ b: AndarBlock?, _ code: String) -> Bool { b?.kind == .landInterrompido && b?.message.contains(code) == true }
    private func says(_ w: AndarOrphanWarning?, _ code: String) -> Bool { w?.motivo == code && w?.markerKept == true && w?.message.contains(code) == true }
    /// Each git call goes to the real git, except `rev-parse --absolute-git-dir` while `down`.
    private func flaky(down: Bool) -> @Sendable ([String], URL) async -> ProcessResult? {
        { args, d in
            if down, args.contains("--absolute-git-dir") { return ProcessResult(status: 128, stdout: "", stderr: "not a git repository", truncated: false) }
            return try? await RouterLoopHost.loopGit(args, in: d, profile: nil)
        }
    }

    @Test func theOwnersRebaseKeepsTheMarkerThenTheNextStartUndoes() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            try await r.drop()
            try self.ownersRebase(r, base: base, onto: made)
            try await r.restart()
            #expect(try r.tip() == made && self.rebasing(r), "nothing touched")
            #expect(r.hasMarker, "the undo can still run: the marker stays")
            let w = await self.warning(r)
            #expect(await r.state() == nil && self.says(w, "operacao-alheia"), "\(String(describing: w))")
            try self.ownerDone(r)
            try await r.restart()
            #expect(try r.tip() == base && r.headBranch() == "collie/p" && r.clean())
            #expect(!r.hasMarker)
            let a = await r.state(), w2 = await self.warning(r)
            #expect(a == nil && w2?.motivo == "base-desfeita" && w2?.markerKept == false, "the undo is told: \(String(describing: w2))")
        }
    }

    @Test func theOwnersMergeKeepsTheMarkerThenTheNextStartUndoes() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            try await r.drop()
            try r.git(r.f.paddock, "checkout", "-q", "-b", "own", base)
            try r.commit("x.txt", "owner\n", in: r.f.paddock)
            try r.git(r.f.paddock, "checkout", "-q", "collie/p")
            #expect(try r.run(r.f.paddock, ["merge", "-q", "--no-edit", "own"]).0 != 0)
            try await r.restart()
            #expect(try r.tip() == made && r.merging())
            #expect(r.hasMarker)
            let w = await self.warning(r)
            #expect(self.says(w, "operacao-alheia"), "\(String(describing: w))")
            try r.git(r.f.paddock, "merge", "--abort")
            try await r.restart()
            #expect(try r.tip() == base && r.clean() && !r.hasMarker)
        }
    }

    @Test func aPaddockGitCannotReadKeepsTheMarkerThenUndoes() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            let out = await AndarLandMarker.repair(daemonRoot: r.paths.root, dropped: { _ in true }, log: { _ in }, git: self.flaky(down: true))
            guard case .landInterrompido? = out.first?.block.kind else { Issue.record("\(out)"); return }
            #expect(out.first?.block.message.contains("cercado-indisponivel") == true)
            #expect(try r.hasMarker && r.tip() == made)
            let again = await AndarLandMarker.repair(daemonRoot: r.paths.root, dropped: { _ in true }, log: { _ in }, git: self.flaky(down: false))
            #expect(again.isEmpty)
            #expect(try r.tip() == base && !r.hasMarker)
        }
    }

    @Test func aPaddockWhoseRefsCannotBeReadEitherKeepsTheMarker() async throws {
        try await withRig { r in
            let (_, made) = try await r.cutOff()
            let out = await AndarLandMarker.repair(daemonRoot: r.paths.root, dropped: { _ in true }, log: { _ in }, git: { _, _ in nil })
            #expect(out.first?.block.message.contains("cercado-indisponivel") == true, "\(out)")
            #expect(try r.hasMarker && r.tip() == made)
        }
    }

    @Test func aTipOffMadeWithAnAlienOperationGoesWithNoGit() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            try r.git(r.f.paddock, "reset", "-q", "--hard", base)
            try await r.drop()
            try self.ownersRebase(r, base: base, onto: made)
            try await r.restart()
            #expect(try r.tip() == base && self.rebasing(r), "the owner's rebase untouched")
            #expect(!r.hasMarker, "nothing to undo")
            let w = await self.warning(r)
            #expect(w == nil)
        }
    }

    @Test func aTipOffMadeWithAPaddockGitCannotReadGoes() async throws {
        try await withRig { r in
            let (base, _) = try await r.cutOff()
            try r.git(r.f.paddock, "reset", "-q", "--hard", base)
            let out = await AndarLandMarker.repair(daemonRoot: r.paths.root, dropped: { _ in true }, log: { _ in }, git: self.flaky(down: true))
            #expect(try out.isEmpty && !r.hasMarker && r.tip() == base)
        }
    }

    @Test func threeStartsWithTheOwnersRebaseKeepTheMarkerAndTheState() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            try await r.drop()
            try self.ownersRebase(r, base: base, onto: made)
            var seen: [AndarOrphanWarning?] = []
            for _ in 0..<3 {
                try await r.restart()
                #expect(try r.hasMarker && r.tip() == made && self.rebasing(r))
                #expect(await r.state() == nil)
                seen.append(await self.warning(r))
            }
            #expect(self.says(seen[0], "operacao-alheia") && Set(seen.map { $0?.message }).count == 1, "the same warning each start")
        }
    }

    @Test func aLiveAndarWithTheOwnersRebaseKeepsTheMarker() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            try self.ownersRebase(r, base: base, onto: made)
            try await r.restart()
            #expect(try r.hasMarker && r.tip() == made)
            let a = await r.state()
            #expect(a?.state == .bloqueado && self.says(a?.blockedReason, "operacao-alheia"), "\(String(describing: a))")
        }
    }
}
