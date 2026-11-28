import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func finalAdd(_ p: Paddock, _ a: Andar) async throws { ws.paddocks.append(p); ws.andares.append(a); try await persist() }
    func finalAndar(_ id: UUID) -> Andar? { ws.andares.first { $0.id == id } }
    /// The andar's state written to disk as `f` leaves it (a later `persist()` of a daemon whose settle failed).
    func finalEdit(_ id: UUID, _ f: @Sendable (inout Andar) -> Void) async throws {
        guard let i = ws.andares.firstIndex(where: { $0.id == id }) else { return }
        f(&ws.andares[i]); try await persist()
    }
    func finalRemove(_ id: UUID) async throws { ws.andares.removeAll { $0.id == id }; try await persist() }
}

private struct GreenRunner: AndarCheckRunner {
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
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
        try await d.router.finalAdd(paddock, andar)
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
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(p.terminationStatus == 0, "git \(args)")
        return out
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func tip() throws -> String { try git(f.paddock, "rev-parse", "refs/heads/collie/p") }
    func head() throws -> String { try git(f.paddock, "rev-parse", "HEAD") }
    /// HEAD's branch, nil when detached.
    func headBranch() throws -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", f.paddock.path, "symbolic-ref", "-q", "--short", "HEAD"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var markerFile: URL { AndarLandMarker.file(andar.id, daemonRoot: paths.root) }
    var hasMarker: Bool { FileManager.default.fileExists(atPath: markerFile.path) }
    func state() async -> Andar? { await d.router.finalAndar(andar.id) }

    /// The owner's land concluded (`.landed`) but settle's `persist()` failed: the marker stays with `made`; a later
    /// `persist()` writes `aterrissado`; then a field lands on the same base and the owner leaves HEAD detached at `made`.
    func landedThenFieldOnTop() async throws -> (made: String, field: String) {
        let base = try tip()
        let o = await AndarPrecheckRunner.run(andar: andar, paddock: paddock, rules: LandRules(mode: .merge), baseCommit: base,
                                              runner: GreenRunner(), host: host, now: { Date(timeIntervalSince1970: 1_000) })
        guard case .green(let p, _) = o else { Issue.record("pre-check not green: \(o)"); throw CancellationError() }
        let out = await AndarLand.land(andar: andar, paddock: paddock, precheck: p, rules: LandRules(mode: .merge), daemonRoot: paths.root,
                                       integrators: PaddockIntegrators(), host: host, keepMarker: true, wait: .seconds(1), poll: .seconds(1),
                                       now: { ContinuousClock.now }, nap: { _ in await Task.yield() })
        guard case .landed(let made) = out else { Issue.record("not landed: \(out)"); throw CancellationError() }
        #expect(hasMarker)
        try await d.router.finalEdit(andar.id) { $0.state = .aterrissado; $0.blockedReason = nil }
        try commit("field.txt", "f\n", in: f.paddock)   // a field lands on the same base, over `made`
        let field = try tip()
        try git(f.paddock, "checkout", "-q", "--detach", made)
        return (made, field)
    }

    /// The apply ran on the branch and the marker holds `made` (unproven), the andar `verificando` on disk.
    func crash() async throws -> (base: String, made: String) {
        let base = try tip(), ah = try git(f.repo, "rev-parse", andar.branch)
        guard case .applied(_, let made) = await AndarMergeSim.apply(mode: .merge, in: f.paddock, base: base, andarHead: ah, message: "m", host: host) else {
            Issue.record("not applied"); throw CancellationError()
        }
        #expect(AndarLandMarker(andar: andar.id, paddockPath: paddock.path, branch: "collie/p", baseCommit: base, andarHead: ah, made: made)
            .save(daemonRoot: paths.root))
        try await d.router.finalEdit(andar.id) { $0.state = .verificando }
        return (base, made)
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func hit() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}

/// l4-13: a landing marker whose andar is already final (`aterrissado`, `descartado`) never sticks.
@Suite struct AndarLandFinalStateMarkerTests {
    @Test func aLandedAndarsMarkerGoesAtStartAndTheOwnersDetachedHeadStays() async throws {
        try await withRig { r in
            let (made, field) = try await r.landedThenFieldOnTop()
            try await r.restart()
            let a = await r.state()
            #expect(a?.state == .aterrissado && a?.blockedReason == nil, "\(String(describing: a))")
            #expect(!r.hasMarker)
            #expect(try r.head() == made && r.headBranch() == nil, "the owner's detached HEAD untouched")
            #expect(try r.tip() == field)
        }
    }

    @Test func aSecondStartHasNoMarkerAndRunsNothing() async throws {
        try await withRig { r in
            let (made, field) = try await r.landedThenFieldOnTop()
            try await r.restart()
            #expect(!r.hasMarker)
            try await r.restart()
            #expect(!r.hasMarker)
            #expect(await r.state()?.state == .aterrissado)
            #expect(try r.head() == made && r.headBranch() == nil)
            #expect(try r.tip() == field)
        }
    }

    @Test func aLiveAndarOverAMovedBaseIsStillLandInterrupted() async throws {
        try await withRig { r in
            _ = try await r.crash()
            try r.commit("owner.txt", "o\n", in: r.f.paddock)
            let owner = try r.tip()
            try await r.restart()
            let a = await r.state()
            #expect(a?.state == .bloqueado && a?.blockedReason?.kind == .landInterrompido, "\(String(describing: a))")
            #expect(r.hasMarker)
            #expect(try r.tip() == owner)
        }
    }

    /// l4-14: a `descartado` record's (old data) marker still runs the repair (only `aterrissado` skips git): its unproven `made` is undone.
    @Test func aDiscardedAndarsMarkerGoes() async throws {
        try await withRig { r in
            let (base, _) = try await r.crash()
            try await r.d.router.finalEdit(r.andar.id) { $0.state = .descartado }
            try r.git(r.f.paddock, "checkout", "-q", "--detach", base)
            try await r.restart()
            #expect(!r.hasMarker)
            // l4-18: a `descartado` record is old data: read as gone, never written to; the warning on its own channel
            let a = await r.state()
            #expect(a?.state == .descartado && a?.blockedReason == nil)
            #expect(AndarOrphanWarning.load(r.andar.id, daemonRoot: r.paths.root)?.motivo == "base-desfeita")
            #expect(try r.tip() == base && r.headBranch() == "collie/p", "the unproven `made` undone")
        }
    }

    @Test func aGoneAndarsMarkerStillGoesAsAnOrphan() async throws {
        try await withRig { r in
            _ = try await r.crash()
            try r.commit("owner.txt", "o\n", in: r.f.paddock)
            let owner = try r.tip()
            // the andar removed from the workspace: the repair runs, its result has no one to show, the marker goes
            try await r.d.router.finalRemove(r.andar.id)
            try await r.restart()
            #expect(!r.hasMarker)
            #expect(try r.tip() == owner)
        }
    }

    @Test func aStateThatRefusesTheBlockDropsTheMarker() async throws {
        try await withRig { r in
            _ = try await r.crash()
            try r.commit("owner.txt", "o\n", in: r.f.paddock)
            let owner = try r.tip()
            try await r.d.router.finalEdit(r.andar.id) { $0.state = .ativo }   // `ativo` cannot become `bloqueado`
            try await r.restart()
            #expect(await r.state()?.state == .ativo)
            #expect(!r.hasMarker, "a block that cannot be written leaves no marker behind")
            #expect(try r.tip() == owner)
        }
    }

    @Test func aSettledMarkerRunsNoGitAndGoesOnlyAfterPersist() async throws {
        try await withRig { r in
            _ = try await r.crash()
            let calls = Calls()
            let git: @Sendable ([String], URL) async -> ProcessResult? = { _, _ in calls.hit(); return nil }
            var out = await AndarLandMarker.repair(daemonRoot: r.paths.root, settled: { _ in true }, log: { _ in }, git: git, persist: { _ in false })
            #expect(out.isEmpty && r.hasMarker, "kept until persist returns true")
            out = await AndarLandMarker.repair(daemonRoot: r.paths.root, settled: { _ in true }, log: { _ in }, git: git)
            #expect(out.isEmpty && !r.hasMarker)
            #expect(calls.count == 0, "no git for a final andar")
        }
    }
}
