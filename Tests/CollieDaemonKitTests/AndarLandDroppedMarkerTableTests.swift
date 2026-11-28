import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func tableAdd(_ p: Paddock, _ a: Andar) async throws { ws.paddocks.append(p); ws.andares.append(a); try await persist() }
    func tableAndar(_ id: UUID) -> Andar? { ws.andares.first { $0.id == id } }
    /// l4-18: as `andar drop` leaves it: the record gone, on disk.
    func tableRemove(_ id: UUID) async throws { ws.andares.removeAll { $0.id == id }; try await persist() }
    /// The andar's state written to disk as `f` leaves it.
    func tableEdit(_ id: UUID, _ f: @Sendable (inout Andar) -> Void) async throws {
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
        try await d.router.tableAdd(paddock, andar)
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
    func state() async -> Andar? { await d.router.tableAndar(andar.id) }
    func drop() async throws { try await d.router.tableRemove(andar.id) }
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
        try await d.router.tableEdit(andar.id) { $0.state = .verificando }
        return (base, made)
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// l4-15: the repair of a dropped andar's landing marker, one test per row of the spec's table, plus the owner's detached HEAD.
@Suite struct AndarLandDroppedMarkerTableTests {
    /// l4-18: a dropped andar's warning is on its own channel, not on a record.
    private func warning(_ r: Rig) async -> AndarOrphanWarning? { r.orphanWarning }

    /// The branch moved back to `base` after the apply (the land's own reset ran) while the marker still holds `made`.
    private func tipOffMade(_ r: Rig) async throws -> (base: String, made: String) {
        let c = try await r.cutOff()
        try r.git(r.f.paddock, "reset", "-q", "--hard", c.base)
        return c
    }

    /// A marker with no `made`: the apply never ran.
    private func noMade(_ r: Rig) async throws -> String {
        let base = try r.tip(), ah = try r.git(r.f.repo, "rev-parse", r.andar.branch)
        #expect(AndarLandMarker(andar: r.andar.id, paddockPath: r.paddock.path, branch: "collie/p", baseCommit: base, andarHead: ah, made: nil)
            .save(daemonRoot: r.paths.root))
        return base
    }

    @Test func aProvenMadeIsKeptWithNoGit() async throws {
        try await withRig { r in
            let (_, made) = try await r.cutOff(tree: true)
            try await r.drop()
            try await r.restart()
            #expect(try r.tip() == made && r.headBranch() == "collie/p")
            #expect(!r.hasMarker)
            let a = await r.state(), w = await self.warning(r)
            #expect(a == nil && w == nil)
        }
    }

    @Test func aMarkerWithNoMadeGoesWithNoGit() async throws {
        try await withRig { r in
            let base = try await self.noMade(r)
            try await r.drop()
            try await r.restart()
            #expect(try r.tip() == base && r.headBranch() == "collie/p")
            let w = await self.warning(r)
            #expect(!r.hasMarker && w == nil)
        }
    }

    @Test func aTipOffMadeGoesWithNoGit() async throws {
        try await withRig { r in
            let (base, _) = try await self.tipOffMade(r)
            try await r.drop()
            try await r.restart()
            #expect(try r.tip() == base && r.headBranch() == "collie/p")
            let w = await self.warning(r)
            #expect(!r.hasMarker && w == nil)
        }
    }

    @Test func aTipAtMadeIsUndoneThenTheMarkerGoes() async throws {
        try await withRig { r in
            let (base, _) = try await r.cutOff()
            try await r.drop()
            try await r.restart()
            #expect(try r.tip() == base && r.headBranch() == "collie/p" && r.clean())
            let w = await self.warning(r)
            #expect(!r.hasMarker && w?.motivo == "base-desfeita", "l4-18: the undo is told")
        }
    }

    @Test func aDirtyTreeKeepsTheMarkerWarnsAndTheNextStartUndoes() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            try await r.drop()
            try "owner edit\n".write(to: r.f.paddock.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
            try await r.restart()
            #expect(try r.tip() == made, "nothing undone on a dirty tree")
            #expect(r.hasMarker, "a passing failure keeps the marker")
            let w = await self.warning(r)
            #expect(await r.state() == nil)
            #expect(w?.motivo == "arvore-suja" && w?.markerKept == true && (w?.message.contains("não está limpa") == true || w?.message.contains("not clean") == true), "\(String(describing: w))")
            try await r.restart()   // still dirty: the warning is on disk, the marker still there
            let still = await self.warning(r)
            #expect(r.hasMarker && still == w)
            try r.git(r.f.paddock, "checkout", "-q", "--", "x.txt")
            try await r.restart()
            #expect(try r.tip() == base && r.clean())
            #expect(!r.hasMarker)
            let a = await r.state(), done = await self.warning(r)
            #expect(a == nil && done?.motivo == "base-desfeita" && done?.markerKept == false, "the undo replaces the warning")
        }
    }

    @Test func aFailedResetKeepsTheMarker() async throws {
        try await withRig { r in
            let (_, made) = try await r.cutOff()
            let real: @Sendable ([String], URL) async -> ProcessResult? = { try? await RouterLoopHost.loopGit($0, in: $1, profile: nil) }
            let out = await AndarLandMarker.repair(daemonRoot: r.paths.root, dropped: { _ in true }, log: { _ in }, git: { args, d in
                args.first == "reset" ? ProcessResult(status: 1, stdout: "", stderr: "no", truncated: false) : await real(args, d)
            })
            #expect(out.first?.block.kind == .landInterrompido)
            #expect(r.hasMarker)
            #expect(try r.tip() == made)
        }
    }

    @Test func aMovedBaseIsLeftTheMarkerGoesAndTheOwnerIsWarned() async throws {
        try await withRig { r in
            _ = try await r.cutOff()
            try r.commit("owner.txt", "o\n", in: r.f.paddock)
            let owner = try r.tip()
            try await r.drop()
            try await r.restart()
            #expect(try r.tip() == owner)
            #expect(!r.hasMarker)
            let w = await self.warning(r)
            #expect(await r.state() == nil)
            #expect(w?.motivo == "base-andou" && w?.markerKept == false && (w?.message.contains("a base andou") == true || w?.message.contains("moved on") == true), "\(String(describing: w))")
        }
    }

    @Test func theOwnersDetachedHeadIsLeftWhenThereIsNothingToUndo() async throws {
        for row in ["proven", "nil", "off"] {
            for at in ["base", "andarHead", "made"] {
                try await withRig { r in
                    let ah = try r.git(r.f.repo, "rev-parse", r.andar.branch)
                    let base: String, made: String?
                    switch row {
                    case "proven": (base, made) = try await r.cutOff(tree: true)
                    case "nil": base = try await self.noMade(r); made = nil
                    default: (base, made) = try await self.tipOffMade(r)
                    }
                    let target = at == "base" ? base : at == "andarHead" ? ah : (made ?? ah)
                    try await r.drop()
                    try r.git(r.f.paddock, "checkout", "-q", "--detach", target)
                    let tip = try r.tip()
                    try await r.restart()
                    #expect(try r.head() == target && r.headBranch() == nil, "\(row) \(at): HEAD untouched")
                    #expect(try r.tip() == tip, "\(row) \(at)")
                    #expect(!r.hasMarker, "\(row) \(at)")
                }
            }
        }
    }

    @Test func aLandedAndarRunsNoGit() async throws {
        try await withRig { r in
            let (_, made) = try await r.cutOff()
            try await r.d.router.tableEdit(r.andar.id) { $0.state = .aterrissado }
            try r.git(r.f.paddock, "checkout", "-q", "--detach", made)
            try await r.restart()
            #expect(try r.head() == made && r.headBranch() == nil && r.tip() == made)
            #expect(!r.hasMarker)
        }
    }
}
