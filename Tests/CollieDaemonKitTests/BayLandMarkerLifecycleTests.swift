import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func lifecycleAdd(_ p: Paddock, _ a: Bay) async throws { ws.paddocks.append(p); ws.bays.append(a); try await persist() }
    func lifecycleBay(_ id: UUID) -> Bay? { ws.bays.first { $0.id == id } }
    func lifecycleRunner(_ r: any BayCheckRunner) { bayCheckRunner = r }
    /// The bay's state written to disk as `f` leaves it (a daemon that died before a later `persist()` left this).
    func lifecycleEdit(_ id: UUID, _ f: @Sendable (inout Bay) -> Void) async throws {
        guard let i = ws.bays.firstIndex(where: { $0.id == id }) else { return }
        f(&ws.bays[i]); try await persist()
    }
}

private struct GreenRunner: BayCheckRunner {
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
    }
}

/// A real repository and daemon: the paddock `p` on `collie/p` (its `factory.land` in merge), the bay `x` with one
/// commit over the base, both in the workspace on disk; `restart()` is the daemon's start (its repair) again.
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var bay: Bay!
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
        let dir = f.repo.appendingPathComponent(".collie/paddocks/bay-x")
        try FakeHome.git(["worktree", "add", "-q", "-b", "collie/bay/x", dir.path], in: f.paddock)
        try commit("x.txt", "x\n", in: dir)
        bay = Bay(name: "x", paddockId: paddock.id, branch: "collie/bay/x", base: try git(f.paddock, "rev-parse", "HEAD"), path: dir.path, createdAt: Date())
        try await d.router.lifecycleAdd(paddock, bay)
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
        try p.run(); try waitBounded(p)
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
    var markerFile: URL { BayLandMarker.file(bay.id, daemonRoot: paths.root) }
    var hasMarker: Bool { FileManager.default.fileExists(atPath: markerFile.path) }
    func state() async -> Bay? { await d.router.lifecycleBay(bay.id) }

    /// The apply ran on the paddock's branch (merge) and the marker holds `made` (and `tree`, the pre-check's when
    /// `proven`), the bay `verificando` on disk: what a daemon dying after the apply leaves.
    func crash(proven: Bool) async throws -> (base: String, made: String, tree: String) {
        let base = try tip(), ah = try git(f.repo, "rev-parse", bay.branch)
        guard case .applied(let tree, let made) = await BayMergeSim.apply(mode: .merge, in: f.paddock, base: base, bayHead: ah, message: "m", host: host) else {
            Issue.record("not applied"); throw CancellationError()
        }
        #expect(BayLandMarker(bay: bay.id, paddockPath: paddock.path, branch: "collie/p", baseCommit: base, bayHead: ah, made: made,
                                tree: proven ? tree : nil).save(daemonRoot: paths.root))
        try await d.router.lifecycleEdit(bay.id) { $0.state = .verificando }
        #expect(try tip() == made)
        return (base, made, tree)
    }
    func repair(persist: @escaping @Sendable ([(bay: UUID, result: BayLandMarker.Repaired)]) async -> Bool = { _ in true })
        async -> [(bay: UUID, result: BayLandMarker.Repaired)] {
        let seen = Box()
        await BayLandMarker.repair(daemonRoot: paths.root, log: { _ in }, persist: { found in seen.set(found); return await persist(found) })
        return seen.value
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [(bay: UUID, result: BayLandMarker.Repaired)] = []
    func set(_ x: [(bay: UUID, result: BayLandMarker.Repaired)]) { lock.withLock { v = x } }
    var value: [(bay: UUID, result: BayLandMarker.Repaired)] { lock.withLock { v } }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// l4-12: the landing's marker goes only once the bay's final state is on disk; a daemon dying in between finds it.
@Suite struct BayLandMarkerLifecycleTests {
    @Test func landInterruptedKeepsItsMarkerThroughAStartThatDiedBeforePersisting() async throws {
        try await withRig { r in
            let (_, made, _) = try await r.crash(proven: false)
            try r.commit("owner.txt", "o\n", in: r.f.paddock)   // the base moved on over `made`
            let owner = try r.tip()
            try await r.restart()
            #expect(await r.state()?.blockedReason?.kind == .landInterrompido)
            #expect(r.hasMarker)
            // the start died before its `persist()`: the bay on disk is still `verificando`, the marker still there
            try await r.d.router.lifecycleEdit(r.bay.id) { $0.state = .verificando; $0.blockedReason = nil }
            try await r.restart()
            let a = await r.state()
            #expect(a?.state == .bloqueado && a?.blockedReason?.kind == .landInterrompido, "\(String(describing: a))")
            #expect(a?.blockedReason?.message.contains(String(made.prefix(12))) == true, "the card: \(a?.blockedReason?.message ?? "")")
            #expect(r.hasMarker)
            #expect(try r.tip() == owner)
            // the owner resolves it: the marker goes, after the state is written
            _ = try await r.d.router.bayLandCommand("bay.ready", try #require(a), paddock: r.paddock, by: nil, owner: true)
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
            let out = try await r.d.router.bayLandCommand("bay.land", r.bay, paddock: r.paddock, by: nil, owner: true)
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
            let o = await BayPrecheckRunner.run(bay: r.bay, paddock: r.paddock, rules: LandRules(mode: .merge), baseCommit: base,
                                                  runner: GreenRunner(), host: r.host, now: { Date(timeIntervalSince1970: 1_000) })
            guard case .green(let p, _) = o else { Issue.record("pre-check not green: \(o)"); return }
            let out = await BayLand.land(bay: r.bay, paddock: r.paddock, precheck: p, rules: LandRules(mode: .merge), daemonRoot: r.paths.root,
                                           integrators: PaddockIntegrators(), host: r.host, keepMarker: true, wait: .seconds(1), poll: .seconds(1),
                                           now: { ContinuousClock.now }, nap: { _ in await Task.yield() })
            guard case .landed(let sha) = out else { Issue.record("not landed: \(out)"); return }
            let m = try JSONDecoder().decode(BayLandMarker.self, from: Data(contentsOf: r.markerFile))
            #expect(m.made == sha && m.tree == p.treeHash)
            // a start now (the state never written) keeps the landing, not undone
            #expect(await r.repair().map(\.result) == [.landed(sha)])
            #expect(try r.tip() == sha && !r.hasMarker)
        }
    }

    @Test func anBayAlreadyBlockedIsNotRepairedAgain() async throws {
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
            var m = try JSONDecoder().decode(BayLandMarker.self, from: Data(contentsOf: r.markerFile))
            m.tree = String(repeating: "0", count: 40)
            #expect(m.save(daemonRoot: r.paths.root))
            #expect(await r.repair().map(\.result) == [.undone], "l4-18: an undo that ran is told apart")
            #expect(try r.tip() == base && base != made)
            #expect(!r.hasMarker)
        }
    }
}
