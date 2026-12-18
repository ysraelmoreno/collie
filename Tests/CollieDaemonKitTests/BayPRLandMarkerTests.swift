import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func prMarkerAdd(_ p: Paddock, _ a: Bay) async throws { ws.paddocks.append(p); ws.bays.append(a); try await persist() }
    func prMarkerBay(_ id: UUID) -> Bay? { ws.bays.first { $0.id == id } }
    func prMarkerEdit(_ id: UUID, _ f: @Sendable (inout Bay) -> Void) async throws {
        guard let i = ws.bays.firstIndex(where: { $0.id == id }) else { return }
        f(&ws.bays[i]); try await persist()
    }
}

/// A real repository and daemon: the paddock `p` on `collie/p`, the bay `x` one commit over the base, and a bare
/// repository on disk as `origin` (no network); `restart()` runs the daemon's start (its marker repair) again.
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var bay: Bay!
    let host: LoopFakeHost
    var bare: URL { f.home.appendingPathComponent("remote.git") }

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
        try await d.router.prMarkerAdd(paddock, bay)
        try FakeHome.git(["init", "-q", "--bare", bare.path], in: f.home)
        try FakeHome.git(["remote", "add", "origin", bare.path], in: f.repo)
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
    func paddockHead() throws -> String { try git(f.paddock, "rev-parse", "HEAD") }
    func status() throws -> String { try git(f.paddock, "status", "--porcelain") }
    func remoteRefs() throws -> String { try git(bare, "for-each-ref", "--format=%(refname)") }
    var markerFile: URL { BayLandMarker.file(bay.id, daemonRoot: paths.root) }
    var hasMarker: Bool { FileManager.default.fileExists(atPath: markerFile.path) }
    func state() async -> Bay? { await d.router.prMarkerBay(bay.id) }
    func edit(_ f: @escaping @Sendable (inout Bay) -> Void) async throws { try await d.router.prMarkerEdit(bay.id, f) }

    /// What a landing cut off after its apply leaves: `made` on the paddock's branch (clean tree, HEAD on it) and an
    /// unproven marker naming it. Without the owner, the start repair would `reset --hard` the branch to `base`.
    func crash() async throws -> (base: String, made: String) {
        let base = try tip(), ah = try git(f.repo, "rev-parse", bay.branch)
        guard case .applied(_, let made) = await BayMergeSim.apply(mode: .merge, in: f.paddock, base: base, bayHead: ah, message: "m", host: host) else {
            Issue.record("not applied"); throw CancellationError()
        }
        #expect(BayLandMarker(bay: bay.id, paddockPath: paddock.path, branch: "collie/p", baseCommit: base, bayHead: ah, made: made)
            .save(daemonRoot: paths.root))
        #expect(try tip() == made)
        return (base, made)
    }

    func pr(_ lang: Lang = .pt) async -> Result<JSONValue, ProtocolError> {
        guard let a = await state() else { return .failure(ProtocolError(code: .notFound, message: "no bay")) }
        return await L10n.$override.withValue(lang) {
            do { return .success(try await d.router.bayPR(a, paddock: paddock)) }
            catch let e as ProtocolError { return .failure(e) }
            catch { return .failure(ProtocolError(code: .internal, message: "\(error)")) }
        }
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// f6-3: publishing a bay's PR never leaves an interrupted landing's marker behind it (spec bays-6/f6-3).
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayPRLandMarkerTests {
    @Test func prRefusesALandInterruptedBayAndPushesNothing() async throws {
        try await withRig { r in
            let (_, made) = try await r.crash()
            try await r.edit { $0.state = .bloqueado; $0.blockedReason = BayBlock(.landInterrompido, detail: ["m"]) }
            guard case .failure(let e) = await r.pr() else { Issue.record("pushed"); return }
            #expect(e.code == .conflict, "\(e)")
            let a = await r.state()
            #expect(a?.state == .bloqueado && a?.blockedReason?.kind == .landInterrompido && a?.pr == nil)
            #expect(r.hasMarker)
            #expect(try r.remoteRefs() == "", "no push")
            #expect(try r.tip() == made)
        }
    }

    @Test func theRefusalIsInPortugueseAndEnglish() async throws {
        try await withRig { r in
            try await r.edit { $0.state = .bloqueado; $0.blockedReason = BayBlock(.landInterrompido) }
            guard case .failure(let pt) = await r.pr(.pt), case .failure(let en) = await r.pr(.en) else { Issue.record("pushed"); return }
            #expect(pt.message.contains("resolva o landing interrompido antes: marque a baia pronta"), "\(pt.message)")
            #expect(en.message.contains("resolve the interrupted landing first: mark the bay ready"), "\(en.message)")
            #expect(try r.remoteRefs() == "")
        }
    }

    @Test func prStillPublishesABayBlockedByAProtectedBase() async throws {
        try await withRig { r in
            try await r.edit { $0.state = .bloqueado; $0.blockedReason = BayBlock(.baseProtegida, detail: ["x"]) }
            guard case .success = await r.pr() else { Issue.record("refused"); return }
            #expect(await r.state()?.state == .aguardandoPR)
            #expect(try r.remoteRefs() == "refs/heads/collie/bay/x")
        }
    }

    // Decision: the spec's `check-falhou` has no kind of its own; a failed check blocks as `testes`.
    @Test func prStillPublishesABayBlockedByAFailedCheck() async throws {
        try await withRig { r in
            try await r.edit { $0.state = .bloqueado; $0.blockedReason = BayBlock(.testes, detail: ["fail"]) }
            guard case .success = await r.pr() else { Issue.record("refused"); return }
            #expect(await r.state()?.state == .aguardandoPR)
            #expect(try r.remoteRefs() == "refs/heads/collie/bay/x")
        }
    }

    @Test func aRestartLeavesABayAwaitingPRAndItsOldMarkerAlone() async throws {
        try await withRig { r in
            let (_, made) = try await r.crash()
            try await r.edit { $0.state = .aguardandoPR; $0.blockedReason = nil }
            let head = try r.paddockHead(), tree = try r.status()
            try await r.restart()
            let a = await r.state()
            #expect(a?.state == .aguardandoPR && a?.blockedReason == nil, "\(String(describing: a))")
            #expect(try r.tip() == made, "no reset --hard to the base")
            #expect(try r.paddockHead() == head && r.status() == tree)
            #expect(r.hasMarker, "ignored, not removed")
            try await r.restart()
            #expect(await r.state()?.state == .aguardandoPR)
            #expect(try r.tip() == made)
        }
    }

    @Test func aRestartStillHoldsALandInterruptedBayForTheOwner() async throws {
        try await withRig { r in
            let (_, made) = try await r.crash()
            try await r.edit { $0.state = .bloqueado; $0.blockedReason = BayBlock(.landInterrompido, detail: ["m"]) }
            try await r.restart()
            let a = await r.state()
            #expect(a?.state == .bloqueado && a?.blockedReason?.kind == .landInterrompido, "\(String(describing: a))")
            #expect(try r.tip() == made, "not repaired without the owner")
            #expect(r.hasMarker)
        }
    }
}
