import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func droppedAdd(_ p: Paddock, _ a: Andar) async throws { ws.paddocks.append(p); ws.andares.append(a); try await persist() }
    func droppedAndar(_ id: UUID) -> Andar? { ws.andares.first { $0.id == id } }
    /// l4-18: as `andar drop` leaves it: the record gone, on disk.
    func droppedRemove(_ id: UUID) async throws { ws.andares.removeAll { $0.id == id }; try await persist() }
    /// The andar's state written to disk as `f` leaves it.
    func droppedEdit(_ id: UUID, _ f: @Sendable (inout Andar) -> Void) async throws {
        guard let i = ws.andares.firstIndex(where: { $0.id == id }) else { return }
        f(&ws.andares[i]); try await persist()
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func add(_ s: String) { lock.withLock { all.append(s) } }
    var text: String { lock.withLock { all.joined(separator: "\n") } }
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
        try await d.router.droppedAdd(paddock, andar)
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
    func state() async -> Andar? { await d.router.droppedAndar(andar.id) }
    func drop() async throws { try await d.router.droppedRemove(andar.id) }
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
        try await d.router.droppedEdit(andar.id) { $0.state = .verificando }
        return (base, made)
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// l4-14: a dropped andar's landing marker runs the repair; only `aterrissado` skips git. l4-18: dropped = its record gone.
@Suite struct AndarLandDroppedRepairTests {
    @Test func aCutOffLandThenDropIsUndoneAtRestart() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            #expect(try r.tip() == made)
            try await r.drop()   // the land already ended: no flow to cancel, the record removed
            try await r.restart()
            #expect(try r.tip() == base, "the unproven `made` undone on the base")
            #expect(try r.headBranch() == "collie/p" && r.clean())
            #expect(!r.hasMarker)
            #expect(await r.state() == nil && r.orphanWarning?.motivo == "base-desfeita")
        }
    }

    @Test func aMovedBaseIsLeftAndTheOwnerIsToldBeforeTheMarkerGoes() async throws {
        try await withRig { r in
            _ = try await r.cutOff()
            try r.commit("owner.txt", "o\n", in: r.f.paddock)
            let owner = try r.tip()
            try await r.drop()
            // the warning with its reason is logged before `persist` (so before the marker can go)
            let lines = Lines(), file = r.markerFile
            let told = Lines()
            await AndarLandMarker.repair(daemonRoot: r.paths.root, log: { lines.add($0) }, persist: { _ in
                if FileManager.default.fileExists(atPath: file.path) { told.add(lines.text) }
                return false
            })
            #expect(told.text.contains("a base andou depois dele") || told.text.contains("the base moved on after it"), "\(told.text)")
            #expect(r.hasMarker)
            try await r.restart()
            #expect(try r.tip() == owner, "a base built on `made` is never touched")
            #expect(!r.hasMarker, "the block the andar cannot take goes as an orphan")
            let a = await r.state(), w = r.orphanWarning
            // l4-18: the warning stays on its own channel (the andar is gone), no longer only a stderr line
            #expect(a == nil && w?.motivo == "base-andou" && w?.markerKept == false, "\(String(describing: w))")
        }
    }

    @Test func aMergeInProgressIsAbortedAndTheTreeLeftClean() async throws {
        try await withRig { r in
            let base = try r.tip(), ah = try r.git(r.f.repo, "rev-parse", r.andar.branch)
            #expect(AndarLandMarker(andar: r.andar.id, paddockPath: r.paddock.path, branch: "collie/p", baseCommit: base, andarHead: ah, made: nil)
                .save(daemonRoot: r.paths.root))
            try r.git(r.f.paddock, "merge", "-q", "--no-ff", "--no-commit", ah)   // the land's own merge, cut off mid-way
            #expect(try r.merging())
            try await r.drop()
            try await r.restart()
            #expect(try !r.merging() && r.clean())
            #expect(try r.tip() == base && r.headBranch() == "collie/p")
            #expect(!r.hasMarker)
            #expect(await r.state() == nil && r.orphanWarning == nil, "nothing undone: nothing to tell")
        }
    }

    @Test func aLandedAndarRunsNoGitAndTheOwnersHeadStays() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            try await r.d.router.droppedEdit(r.andar.id) { $0.state = .aterrissado }
            try r.git(r.f.paddock, "checkout", "-q", "--detach", base)
            try await r.restart()
            #expect(!r.hasMarker)
            #expect(await r.state()?.state == .aterrissado)
            #expect(try r.head() == base && r.headBranch() == nil, "no checkout for `aterrissado` (l4-13)")
            #expect(try r.tip() == made, "nothing undone")
        }
    }

    @Test func aSecondRestartHasNoMarkerAndRunsNothing() async throws {
        try await withRig { r in
            let (base, _) = try await r.cutOff()
            try await r.drop()
            try await r.restart()
            #expect(try !r.hasMarker && r.tip() == base)
            try r.git(r.f.paddock, "checkout", "-q", "--detach", base)
            try await r.restart()
            #expect(!r.hasMarker)
            #expect(try r.head() == base && r.headBranch() == nil, "no repair ran: the owner's detached HEAD stays")
            #expect(await r.state() == nil && r.orphanWarning?.motivo == "base-desfeita", "the first start's warning stays")
        }
    }

    @Test func aProvenMadeOfADroppedAndarIsKeptAndItsMarkerGoes() async throws {
        try await withRig { r in
            let (_, made) = try await r.cutOff(tree: true)
            try await r.drop()
            try await r.restart()
            #expect(try r.tip() == made, "`.landed`: the tree guard's proof holds, nothing undone")
            #expect(!r.hasMarker)
            #expect(await r.state() == nil && r.orphanWarning == nil)
        }
    }
}
