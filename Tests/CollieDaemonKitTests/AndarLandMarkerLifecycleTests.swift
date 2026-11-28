import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func lifecycleAdd(_ p: Paddock, _ a: Andar) async throws { ws.paddocks.append(p); ws.andares.append(a); try await persist() }
    func lifecycleAndar(_ id: UUID) -> Andar? { ws.andares.first { $0.id == id } }
    func lifecycleRunner(_ r: any AndarCheckRunner) { andarCheckRunner = r }
    /// The andar's state written to disk as `f` leaves it (a daemon that died before a later `persist()` left this).
    func lifecycleEdit(_ id: UUID, _ f: @Sendable (inout Andar) -> Void) async throws {
        guard let i = ws.andares.firstIndex(where: { $0.id == id }) else { return }
        f(&ws.andares[i]); try await persist()
    }
}

private struct GreenRunner: AndarCheckRunner {
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
    }
}

/// A real repository and daemon: the paddock `p` on `collie/p` (its `factory.land` in merge), the andar `x` with one
/// commit over the base, both in the workspace on disk; `restart()` is the daemon's start (its repair) again.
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
        try await d.router.lifecycleAdd(paddock, andar)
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
    var markerFile: URL { AndarLandMarker.file(andar.id, daemonRoot: paths.root) }
    var hasMarker: Bool { FileManager.default.fileExists(atPath: markerFile.path) }
    func state() async -> Andar? { await d.router.lifecycleAndar(andar.id) }

    /// The apply ran on the paddock's branch (merge) and the marker holds `made` (and `tree`, the pre-check's when
    /// `proven`), the andar `verificando` on disk: what a daemon dying after the apply leaves.
    func crash(proven: Bool) async throws -> (base: String, made: String, tree: String) {
        let base = try tip(), ah = try git(f.repo, "rev-parse", andar.branch)
        guard case .applied(let tree, let made) = await AndarMergeSim.apply(mode: .merge, in: f.paddock, base: base, andarHead: ah, message: "m", host: host) else {
            Issue.record("not applied"); throw CancellationError()
        }
        #expect(AndarLandMarker(andar: andar.id, paddockPath: paddock.path, branch: "collie/p", baseCommit: base, andarHead: ah, made: made,
                                tree: proven ? tree : nil).save(daemonRoot: paths.root))
        try await d.router.lifecycleEdit(andar.id) { $0.state = .verificando }
        #expect(try tip() == made)
        return (base, made, tree)
    }
    func repair(persist: @escaping @Sendable ([(andar: UUID, result: AndarLandMarker.Repaired)]) async -> Bool = { _ in true })
        async -> [(andar: UUID, result: AndarLandMarker.Repaired)] {
        let seen = Box()
        await AndarLandMarker.repair(daemonRoot: paths.root, log: { _ in }, persist: { found in seen.set(found); return await persist(found) })
        return seen.value
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [(andar: UUID, result: AndarLandMarker.Repaired)] = []
    func set(_ x: [(andar: UUID, result: AndarLandMarker.Repaired)]) { lock.withLock { v = x } }
    var value: [(andar: UUID, result: AndarLandMarker.Repaired)] { lock.withLock { v } }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// l4-12: the landing's marker goes only once the andar's final state is on disk; a daemon dying in between finds it.
@Suite struct AndarLandMarkerLifecycleTests {
    @Test func landInterruptedKeepsItsMarkerThroughAStartThatDiedBeforePersisting() async throws {
        try await withRig { r in
            let (_, made, _) = try await r.crash(proven: false)
            try r.commit("owner.txt", "o\n", in: r.f.paddock)   // the base moved on over `made`
            let owner = try r.tip()
            try await r.restart()
            #expect(await r.state()?.blockedReason?.kind == .landInterrompido)
            #expect(r.hasMarker)
            // the start died before its `persist()`: the andar on disk is still `verificando`, the marker still there
            try await r.d.router.lifecycleEdit(r.andar.id) { $0.state = .verificando; $0.blockedReason = nil }
            try await r.restart()
            let a = await r.state()
            #expect(a?.state == .bloqueado && a?.blockedReason?.kind == .landInterrompido, "\(String(describing: a))")
            #expect(a?.blockedReason?.message.contains(String(made.prefix(12))) == true, "the card: \(a?.blockedReason?.message ?? "")")
            #expect(r.hasMarker)
            #expect(try r.tip() == owner)
            // the owner resolves it: the marker goes, after the state is written
            _ = try await r.d.router.andarLandCommand("andar.ready", try #require(a), paddock: r.paddock, by: nil, owner: true)
            #expect(await r.state()?.state == .pronto)
            #expect(!r.hasMarker)
            try await r.restart()
            #expect(await r.state()?.state == .pronto)
        }
    }

    @Test func aLandThatDiedBeforeWritingAterrissadoIsLandedAtStart() async throws {
        try await withRig { r in
            let (base, made, _) = try await r.crash(proven: true)
            try await r.restart()
            #expect(await r.state()?.state == .aterrissado)
            #expect(try r.tip() == made && made != base, "the validated commit is not undone")
            #expect(try r.git(r.f.paddock, "status", "--porcelain", "--untracked-files=no") == "")
            #expect(!r.hasMarker)
            try await r.restart()
            #expect(await r.state()?.state == .aterrissado)
        }
    }

    @Test func theMarkerStaysUntilTheRepairsStateIsWritten() async throws {
        try await withRig { r in
            let (_, made, _) = try await r.crash(proven: true)
            let first = await r.repair(persist: { _ in false })   // the daemon died before the state reached the disk
            #expect(first.map(\.result) == [.landed(made)])
            #expect(r.hasMarker)
            #expect(try r.tip() == made)
            let second = await r.repair()
            #expect(second.map(\.result) == [.landed(made)])
            #expect(!r.hasMarker)
            #expect(try r.tip() == made)
        }
    }

    @Test func aNormalLandLeavesNoMarkerOnceItsStateIsWritten() async throws {
        try await withRig { r in
            await r.d.router.lifecycleRunner(GreenRunner())
            let out = try await r.d.router.andarLandCommand("andar.land", r.andar, paddock: r.paddock, by: nil, owner: true)
            guard case .object(let o) = out, case .string(let sha)? = o["sha"] else { Issue.record("not landed: \(out)"); return }
            #expect(await r.state()?.state == .aterrissado)
            #expect(try r.tip() == sha)
            #expect(!r.hasMarker)
            try await r.restart()
            #expect(await r.state()?.state == .aterrissado)
            #expect(try r.tip() == sha)
        }
    }

    @Test func aKeptMarkerOutlivesTheLandingUntilTheCallerRemovesIt() async throws {
        try await withRig { r in
            let base = try r.tip()
            let o = await AndarPrecheckRunner.run(andar: r.andar, paddock: r.paddock, rules: LandRules(mode: .merge), baseCommit: base,
                                                  runner: GreenRunner(), host: r.host, now: { Date(timeIntervalSince1970: 1_000) })
            guard case .green(let p, _) = o else { Issue.record("pre-check not green: \(o)"); return }
            let out = await AndarLand.land(andar: r.andar, paddock: r.paddock, precheck: p, rules: LandRules(mode: .merge), daemonRoot: r.paths.root,
                                           integrators: PaddockIntegrators(), host: r.host, keepMarker: true, wait: .seconds(1), poll: .seconds(1),
                                           now: { ContinuousClock.now }, nap: { _ in await Task.yield() })
            guard case .landed(let sha) = out else { Issue.record("not landed: \(out)"); return }
            let m = try JSONDecoder().decode(AndarLandMarker.self, from: Data(contentsOf: r.markerFile))
            #expect(m.made == sha && m.tree == p.treeHash)
            // a start now (the state never written) keeps the landing, not undone
            #expect(await r.repair().map(\.result) == [.landed(sha)])
            #expect(try r.tip() == sha && !r.hasMarker)
        }
    }

    @Test func anAndarAlreadyBlockedIsNotRepairedAgain() async throws {
        try await withRig { r in
            let (_, made, _) = try await r.crash(proven: false)
            try r.commit("owner.txt", "o\n", in: r.f.paddock)
            try await r.restart()
            #expect(await r.state()?.blockedReason?.kind == .landInterrompido)
            // the owner takes its own commit back: a repair run again would now reset `made` (an unproven tip) to the base
            try r.git(r.f.paddock, "reset", "-q", "--hard", made)
            try await r.restart()
            #expect(try r.tip() == made, "the second start did not repair again")
            #expect(await r.state()?.blockedReason?.kind == .landInterrompido)
            #expect(r.hasMarker)
        }
    }

    @Test func theBlockedRepairIsIdempotentAndKeepsItsMarker() async throws {
        try await withRig { r in
            _ = try await r.crash(proven: false)
            try r.commit("owner.txt", "o\n", in: r.f.paddock)
            let owner = try r.tip()
            let first = await r.repair(), second = await r.repair()
            for out in [first, second] {
                guard case .blocked(let b)? = out.first?.result else { Issue.record("not blocked: \(out)"); continue }
                #expect(b.kind == .landInterrompido)
            }
            #expect(first.map(\.result) == second.map(\.result))
            #expect(r.hasMarker)
            #expect(try r.tip() == owner)
            #expect(try r.git(r.f.paddock, "status", "--porcelain", "--untracked-files=no") == "")
        }
    }

    @Test func aMadeWhoseTreeIsNotThePrechecksIsStillUndone() async throws {
        try await withRig { r in
            let (base, made, _) = try await r.crash(proven: false)
            var m = try JSONDecoder().decode(AndarLandMarker.self, from: Data(contentsOf: r.markerFile))
            m.tree = String(repeating: "0", count: 40)
            #expect(m.save(daemonRoot: r.paths.root))
            #expect(await r.repair().map(\.result) == [.undone], "l4-18: an undo that ran is told apart")
            #expect(try r.tip() == base && base != made)
            #expect(!r.hasMarker)
        }
    }
}
