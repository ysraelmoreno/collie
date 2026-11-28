import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@discardableResult
private func git(_ dir: URL, _ args: String...) async throws -> String {
    let r = try await GitRunner.run(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args, in: dir)
    #expect(r.status == 0, "git \(args): \(r.stderr)")
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}
/// A git expected to fail (a conflict): its status only.
private func gitMayFail(_ dir: URL, _ args: String...) async throws -> Int32 {
    try await GitRunner.run(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args, in: dir).status
}

private actor FakeRunner: AndarCheckRunner {
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
    }
}

/// An injected clock: each nap moves it by the nap and runs `after[n]` on the n-th nap.
private final class FakeClock: @unchecked Sendable {
    let t0 = ContinuousClock.now, after: [Int: @Sendable () async throws -> Void]
    private let lock = NSLock()
    private var off: Duration = .zero, count = 0
    init(after: [Int: @Sendable () async throws -> Void] = [:]) { self.after = after }
    func now() -> ContinuousClock.Instant { lock.withLock { t0 + off } }
    func nap(_ d: Duration) async {
        let n = lock.withLock { () -> Int in off += d; count += 1; return count }
        try? await after[n]?()
        await Task.yield()
    }
}

/// A flag set from a probe.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [String] = []
    func add(_ s: String) { lock.withLock { v.append(s) } }
    var all: [String] { lock.withLock { v } }
}

/// A real repository: `main`, the paddock's worktree on `collie/p` (its `collie-work.json` with `factory.land`), an
/// andar cut from the paddock's HEAD on `collie/andar/<name>`, the daemon root under it.
private struct Repo {
    let root: URL, paddockDir: URL, host: LoopFakeHost, paddock: Paddock
    let integrators = PaddockIntegrators()

    static func make(_ mode: LandMode = .merge) async throws -> Repo {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("andar-ls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let root = d.resolvingSymlinksInPath(), pd = root.appendingPathComponent(".collie/paddocks/p")
        let r = Repo(root: root, paddockDir: pd, host: LoopFakeHost(dir: root),
                     paddock: Paddock(id: UUID(), name: "p", repoRoot: root.path, path: pd.path, branch: "collie/p", baseBranch: "main"))
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(root, "add", ".")
        try await git(root, "commit", "-qm", "init")
        try await git(root, "worktree", "add", "-q", "-b", "collie/p", pd.path)
        try await r.commit("collie-work.json", #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"\#(mode.rawValue)"}}}"#, in: pd)
        return r
    }
    func andar(_ name: String = "a", file: String? = nil, text: String? = nil) async throws -> Andar {
        let dir = root.appendingPathComponent(".collie/paddocks/andar-\(name)")
        try await git(paddockDir, "worktree", "add", "-q", "-b", "collie/andar/\(name)", dir.path)
        try await commit(file ?? "\(name).txt", text ?? "\(name)\n", in: dir)
        return Andar(name: name, paddockId: paddock.id, branch: "collie/andar/\(name)", base: try await head(paddockDir), path: dir.path, createdAt: Date())
    }
    func commit(_ file: String, _ text: String, in dir: URL) async throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try await git(dir, "add", file)
        try await git(dir, "commit", "-qm", "edit \(file)")
    }
    func head(_ dir: URL) async throws -> String { try await git(dir, "rev-parse", "HEAD") }
    func branchHead(_ a: Andar) async throws -> String { try await git(root, "rev-parse", a.branch) }
    func remove() { try? FileManager.default.removeItem(at: root) }
    var daemonRoot: URL { root.appendingPathComponent(".daemon") }
    var integrator: LaneIntegrator {
        get async { await integrators.landingIntegrator(paddock: paddock.id) { LaneIntegrator(host: host, dir: paddockDir) } }
    }
    func markers() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: AndarLandMarker.dir(daemonRoot: daemonRoot).path)) ?? [] }

    func precheck(_ a: Andar, _ mode: LandMode = .merge) async throws -> AndarPrecheck {
        let o = await AndarPrecheckRunner.run(andar: a, paddock: paddock, rules: LandRules(mode: mode), baseCommit: try await head(paddockDir),
                                              runner: FakeRunner(), host: host, now: { Date(timeIntervalSince1970: 1_000) })
        guard case .green(let p, _) = o else { Issue.record("pre-check not green: \(o)"); throw CancellationError() }
        return p
    }
    func land(_ a: Andar, _ p: AndarPrecheck, clock: FakeClock = FakeClock(), wait: Duration = .seconds(10),
              busy: (@Sendable () async -> String?)? = nil) async -> AndarLand.Outcome {
        await AndarLand.land(andar: a, paddock: paddock, precheck: p, rules: LandRules(mode: p.mode), daemonRoot: daemonRoot, integrators: integrators,
                             host: host, busy: busy, wait: wait, poll: .seconds(2), now: { clock.now() }, nap: { await clock.nap($0) })
    }
    func undo(made: String?, base: String, andarHead: String) async {
        await AndarLand.undo(made: made, branch: "collie/p", base: base, andarHead: andarHead, in: paddockDir, host: host)
    }
    func marker(_ a: Andar, base: String, andarHead: String, made: String? = nil) -> AndarLandMarker {
        AndarLandMarker(andar: a.id, paddockPath: paddockDir.path, branch: "collie/p", baseCommit: base, andarHead: andarHead, made: made)
    }
    func repair(live: (AndarLandMarker) -> Bool = { _ in false }) async -> (stuck: [UUID], log: [String], blocks: [AndarBlock]) {
        let log = Flag()
        let stuck = await AndarLandMarker.repair(daemonRoot: daemonRoot, live: live, log: { log.add($0) })
        return (stuck.map(\.andar), log.all, stuck.map(\.block))
    }

    func onBranch() async throws -> String? {
        let r = try await GitRunner.run(["symbolic-ref", "-q", "--short", "HEAD"], in: paddockDir)
        return r.status == 0 ? r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
    func status() async throws -> String { try await git(paddockDir, "status", "--porcelain", "--untracked-files=no") }
    func gitDir() async throws -> URL { URL(fileURLWithPath: try await git(paddockDir, "rev-parse", "--absolute-git-dir")) }
    /// The paddock clean, on its branch, no merge or rebase in progress, at `sha`.
    func expectPaddock(at sha: String) async throws {
        #expect(try await head(paddockDir) == sha)
        #expect(try await status() == "")
        #expect(try await onBranch() == "collie/p")
        #expect((try? await GitRunner.run(["rev-parse", "-q", "--verify", "MERGE_HEAD"], in: paddockDir))?.status != 0)
        #expect(!AndarLandMarker.inProgress(gitDir: try await gitDir().path))
    }
}

/// l4-8: the andar's landing in the paddock's integrator queue, an undo that only undoes its own, the owner's land that
/// waits for the Shepherd's turn, and the in-progress marker with its repair at the daemon's start.
@Suite struct AndarLandSafetyTests {
    // MARK: one queue with the fields and the loop

    @Test func aFieldMergingFirstMakesTheAndarWaitAndItsCommitStays() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), p = try await r.precheck(a)
        let integ = await r.integrator
        let (entered, enteredC) = AsyncStream<Void>.makeStream(), (release, releaseC) = AsyncStream<Void>.makeStream()
        let field = Task {
            await integ.exclusive {   // a field's merge in the paddock's integrator: commits on the paddock's branch
                try? await r.commit("field.txt", "field\n", in: r.paddockDir)
                enteredC.yield()
                for await _ in release { break }
            }
        }
        for await _ in entered { break }
        let fieldSha = try await r.head(r.paddockDir)
        let land = Task { await r.land(a, p) }
        await integ.untilWaiting(1)   // the andar's landing waits for its turn
        #expect(try await r.head(r.paddockDir) == fieldSha)
        releaseC.yield(); releaseC.finish()
        await field.value
        #expect(await land.value == .redo, "its turn checks again: the base moved")
        try await r.expectPaddock(at: fieldSha)
        #expect(r.markers().isEmpty)
    }

    @Test func noOtherIntegrationRunsBetweenTheChecksAndTheApply() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), p = try await r.precheck(a)
        let integ = await r.integrator, seen = Flag()
        let other = OtherBox()
        await r.host.setGitProbe { args in
            // right after the landing's checks: a field asks to integrate; it must wait for the landing's turn
            guard args.contains("symbolic-ref"), other.task == nil else { return }
            other.task = Task { await integ.exclusive { seen.add("field ran") } }
            await integ.untilWaiting(1)
            seen.add("field waiting")
        }
        guard case .landed(let sha) = await r.land(a, p) else { Issue.record("not landed"); return }
        await other.task?.value
        #expect(seen.all == ["field waiting", "field ran"], "the field ran only after the landing's turn")
        try await r.expectPaddock(at: sha)
    }

    // MARK: the undo never removes what it did not make

    @Test func undoWithoutItsCommitNeverResetsAFieldCommitOnTheBase() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), base = try await r.head(r.paddockDir)
        try await r.commit("field.txt", "field\n", in: r.paddockDir)   // HEAD^ == base
        let field = try await r.head(r.paddockDir)
        #expect(try await git(r.paddockDir, "rev-parse", "HEAD^") == base)
        await r.undo(made: nil, base: base, andarHead: try await r.branchHead(a))
        try await r.expectPaddock(at: field)
    }

    @Test func undoWithAnotherCommitKeepsTheOwnersCommit() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), base = try await r.head(r.paddockDir)
        try await r.commit("owner.txt", "o\n", in: r.paddockDir)
        let owner = try await r.head(r.paddockDir)
        await r.undo(made: String(repeating: "e", count: 40), base: base, andarHead: try await r.branchHead(a))
        try await r.expectPaddock(at: owner)
    }

    @Test func undoWithItsOwnCommitUndoesOnlyIt() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        guard case .applied(_, let made) = await AndarMergeSim.apply(mode: .merge, in: r.paddockDir, base: base, andarHead: ah, message: "m", host: r.host) else {
            Issue.record("not applied"); return
        }
        await r.undo(made: made, base: base, andarHead: ah)
        try await r.expectPaddock(at: base)
        #expect(try await r.branchHead(a) == ah)
    }

    @Test func undoLeavesARebasesDetachedHeadForTheBranch() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        try await git(r.paddockDir, "checkout", "-q", "--detach", ah)
        await r.undo(made: nil, base: base, andarHead: ah)
        try await r.expectPaddock(at: base)
    }

    @Test func undoNeverLeavesAnUnknownDetachedHead() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), base = try await r.head(r.paddockDir)
        try await git(r.paddockDir, "checkout", "-q", "--detach", base)
        try await r.commit("owner.txt", "o\n", in: r.paddockDir)   // the owner committing on the detached HEAD
        let owner = try await r.head(r.paddockDir)
        await r.undo(made: nil, base: base, andarHead: try await r.branchHead(a))
        #expect(try await r.head(r.paddockDir) == owner)
        #expect(try await r.onBranch() == nil)
    }

    // MARK: the owner's land waits for the Shepherd's turn

    @Test func theLandWaitsForTheShepherdsTurnWithoutTouchingTheTree() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), p = try await r.precheck(a), host = r.host, dir = r.paddockDir
        await host.setBusy("S")
        let during = Flag(), before = await host.gits.count   // the pre-check's own merges ran in its worktree
        let clock = FakeClock(after: [2: {
            during.add(try await git(dir, "rev-parse", "HEAD"))
            if !(await host.gits.dropFirst(before).contains { $0.contains("merge") }) { during.add("no merge") }
            await host.setBusy(nil)
        }])
        guard case .landed(let sha) = await r.land(a, p, clock: clock) else { Issue.record("not landed"); return }
        #expect(during.all == [p.baseCommit, "no merge"])
        try await r.expectPaddock(at: sha)
    }

    @Test func theLandIsBlockedWhenTheShepherdsTurnOutlastsTheWait() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), p = try await r.precheck(a)
        await r.host.setBusy("S")
        guard case .blocked(let b) = await r.land(a, p, wait: .seconds(6)) else { Issue.record("not blocked"); return }
        #expect(b.kind == .integradorOcupado && b.detail.first?.contains("S") == true)
        try await r.expectPaddock(at: p.baseCommit)
        #expect(r.markers().isEmpty)
    }

    @Test func theOwnersLandHostSeesThePaddocksShepherd() {
        let paddock = UUID(), dir = URL(fileURLWithPath: "/tmp/collie-ls-paddock")
        let s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: dir.path, isShepherd: true, paddockId: paddock, projectRoot: dir.path)
        let owner = CommandRouter.andarLandStarter(shepherd: s.id, owner: true)
        #expect(owner != s.id)
        #expect(CommandRouter.loopReaching([s], paddock: paddock, starter: owner, dir: dir).map(\.id) == [s.id])
        let verify = CommandRouter.andarLandStarter(shepherd: s.id, owner: false)
        #expect(verify == s.id && CommandRouter.loopReaching([s], paddock: paddock, starter: verify, dir: dir).isEmpty)
    }

    // MARK: the marker

    @Test func theMarkerIsWrittenBeforeTheDetachAndRemovedAfter() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("base.txt", "b\n", in: r.paddockDir)
        let p = try await r.precheck(a, .rebase), seen = Flag(), file = AndarLandMarker.file(a.id, daemonRoot: r.daemonRoot)
        await r.host.setGitProbe { args in
            guard args.contains("--detach") else { return }
            let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
            if let perm = attrs?[.posixPermissions] as? Int { seen.add(String(perm, radix: 8)) }
            if let m = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(AndarLandMarker.self, from: $0) }) {
                seen.add(m.branch + " " + (m.baseCommit == p.baseCommit && m.andarHead == p.andarHead ? "pair" : "other"))
            }
        }
        guard case .landed(let sha) = await r.land(a, p) else { Issue.record("not landed"); return }
        #expect(seen.all == ["600", "collie/p pair"])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try await r.expectPaddock(at: sha)
    }

    @Test func theMarkerIsRemovedAfterAnUndo() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar(file: "f.txt", text: "andar\n")
        try await r.commit("f.txt", "base\n", in: r.paddockDir)
        // a pair that conflicts at the landing (its pre-check made green by hand)
        let base = try await r.head(r.paddockDir)
        let p = AndarPrecheck(baseCommit: base, andarHead: try await r.branchHead(a), treeHash: String(repeating: "a", count: 40), mode: .rebase, tests: "", at: Date())
        guard case .blocked(let b) = await r.land(a, p) else { Issue.record("not blocked"); return }
        #expect(b.kind == .conflito)
        try await r.expectPaddock(at: base)
        #expect(r.markers().isEmpty)
    }

    @Test func aFailedApplyStepNeverResetsTheOwnersCommitOnTheBase() async throws {
        let r = try await Repo.make(.squash); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a, .squash), dir = r.paddockDir
        let once = Flag()
        // the apply's commit ran; meanwhile the owner's commit took its place (parent: the base); then git said it failed
        await r.host.setGitProbe { args in
            guard args.starts(with: AndarMergeSim.identity + ["commit"]), once.all.isEmpty else { return }
            once.add("x")
            _ = try? await git(dir, "reset", "-q", "--hard", "HEAD^")
            _ = try? await r.commit("owner.txt", "o\n", in: dir)
        }
        await r.host.setFault(AndarMergeSim.identity + ["commit"], "hook refused")
        guard case .failed = await r.land(a, p) else { Issue.record("not failed"); return }
        let owner = try await r.head(dir)
        #expect(owner != p.baseCommit)
        #expect(try await git(dir, "rev-parse", "HEAD^") == p.baseCommit)
        #expect(try await git(dir, "log", "-1", "--format=%ae") == "t@t")
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("owner.txt").path))
        #expect(r.markers().isEmpty)
    }

    @Test func theOwnersLandingDoesNotMakeThePaddocksIntegratorWithItsFreshStarter() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a)
        let own = LoopFakeHost(dir: r.root)
        // the owner's land runs first, its `host` (`r.host`) not the paddock's: the integrator keeps `own`
        guard case .landed = await AndarLand.land(andar: a, paddock: r.paddock, precheck: p, rules: LandRules(mode: .merge), daemonRoot: r.daemonRoot,
                                                  integrators: r.integrators, host: r.host, paddockHost: own) else { Issue.record("not landed"); return }
        let i = await r.integrator
        let before = await own.gits.count
        let lane = Lane(repoRoot: r.root, path: r.root.appendingPathComponent(".collie/paddocks/field-z"), branch: "collie/field/z",
                        base: try await r.head(r.paddockDir))
        _ = try? await i.integrate(lane, title: "field z", attempt: 1, tries: 1, gate: nil, gateTimeout: .seconds(5))
        #expect(await own.gits.count > before, "the integrator's own host is the paddock's")
    }

    // MARK: the repair at the daemon's start

    @Test func repairBringsADetachedPaddockBackToItsBranch() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar(), base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        #expect(r.marker(a, base: base, andarHead: ah).save(daemonRoot: r.daemonRoot))
        try await git(r.paddockDir, "checkout", "-q", "--detach", ah)   // the daemon died after the apply's detach
        let out = await r.repair()
        #expect(out.stuck.isEmpty && out.log.count == 1)
        try await r.expectPaddock(at: base)
        #expect(r.markers().isEmpty)
    }

    @Test func repairAbortsAHalfRebase() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar(file: "f.txt", text: "andar\n")
        try await r.commit("f.txt", "base\n", in: r.paddockDir)
        let base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        #expect(r.marker(a, base: base, andarHead: ah).save(daemonRoot: r.daemonRoot))
        try await git(r.paddockDir, "checkout", "-q", "--detach", ah)
        #expect(try await gitMayFail(r.paddockDir, "rebase", "-q", base) != 0)
        #expect(AndarLandMarker.inProgress(gitDir: try await r.gitDir().path), "rebase-merge/ left")
        let out = await r.repair()
        #expect(out.stuck.isEmpty)
        try await r.expectPaddock(at: base)
        #expect(r.markers().isEmpty)
    }

    @Test func repairAbortsAHalfMerge() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(file: "f.txt", text: "andar\n")
        try await r.commit("f.txt", "base\n", in: r.paddockDir)
        let base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        #expect(r.marker(a, base: base, andarHead: ah).save(daemonRoot: r.daemonRoot))
        #expect(try await gitMayFail(r.paddockDir, "merge", "--no-ff", "--no-edit", ah) != 0)
        #expect(try await gitMayFail(r.paddockDir, "rev-parse", "-q", "--verify", "MERGE_HEAD") == 0)
        let out = await r.repair()
        #expect(out.stuck.isEmpty)
        try await r.expectPaddock(at: base)
        #expect(r.markers().isEmpty)
    }

    @Test func repairLeavesADirtyTreeAndBlocksTheAndar() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar(), base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        #expect(r.marker(a, base: base, andarHead: ah).save(daemonRoot: r.daemonRoot))
        try await git(r.paddockDir, "checkout", "-q", "--detach", ah)
        try "owner's edit\n".write(to: r.paddockDir.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        let out = await r.repair()
        #expect(out.stuck == [a.id])
        let (here, at) = (try await r.onBranch(), try await r.head(r.paddockDir))
        #expect(here == nil && at == ah)
        #expect(try String(contentsOf: r.paddockDir.appendingPathComponent("f.txt"), encoding: .utf8) == "owner's edit\n")
        #expect(r.markers().isEmpty)
        // the andar, left `verificando` by the dead flow, is `bloqueado` with what to do
        var x = a; x.state = .verificando
        #expect(AndarLand.block(AndarLandMarker.stuck, on: &x))
        #expect(x.state == .bloqueado && x.blockedReason?.message.contains("git status") == true)
    }

    @Test func repairLeavesAnUnknownCommitAndBlocksTheAndar() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar(), base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        #expect(r.marker(a, base: base, andarHead: ah).save(daemonRoot: r.daemonRoot))
        try await git(r.paddockDir, "checkout", "-q", "--detach", ah)
        try await r.commit("owner.txt", "o\n", in: r.paddockDir)   // the owner committed on the detached HEAD
        let owner = try await r.head(r.paddockDir)
        let out = await r.repair()
        #expect(out.stuck == [a.id] && out.log.first?.contains("git status") == true)
        let (here, at) = (try await r.onBranch(), try await r.head(r.paddockDir))
        #expect(here == nil && at == owner)
        #expect(try await r.status() == "")
        #expect(r.markers().isEmpty)
    }

    @Test func repairKnowsTheCommitTheApplyMade() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("base.txt", "b\n", in: r.paddockDir)
        let base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        guard case .applied(_, let made) = await AndarMergeSim.apply(mode: .rebase, in: r.paddockDir, base: base, andarHead: ah, message: "m", host: r.host) else {
            Issue.record("not applied"); return
        }
        #expect(r.marker(a, base: base, andarHead: ah, made: made).save(daemonRoot: r.daemonRoot))   // died before update-ref
        let out = await r.repair()
        #expect(out.stuck.isEmpty)
        try await r.expectPaddock(at: base)
    }

    // MARK: l4-9: the wait for a free tree never holds the integrator's turn

    @Test func aShepherdOnlyWaitingOnAQueuedFieldLandLetsTheFieldIn() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), p = try await r.precheck(a)
        let integ = await r.integrator, field = Flag(), other = OtherBox(), looks = Counter()
        // free at the look off the turn; in the turn, the Shepherd's `field land` is queued behind it and reads as busy
        // until that field has merged (what the old turn-holding wait would never let happen)
        let busy: @Sendable () async -> String? = {
            let n = looks.next()
            if n == 1 { return nil }
            if n == 2 {
                other.task = Task { await integ.exclusive { try? await r.commit("field.txt", "field\n", in: r.paddockDir); field.add("merged") } }
                await integ.untilWaiting(1)
            }
            return field.all.isEmpty ? "S" : nil
        }
        let clock = FakeClock(after: [1: { await other.task?.value }])
        let out = await r.land(a, p, clock: clock, busy: busy)
        #expect(field.all == ["merged"], "the field got the turn the landing gave back")
        #expect(out == .redo, "its next turn checks again: the field moved the base")
        #expect(FileManager.default.fileExists(atPath: r.paddockDir.appendingPathComponent("field.txt").path))
        #expect(r.markers().isEmpty)
    }

    @Test func aShepherdOnlyWaitingOffTheTurnIsWaitedForOutsideIt() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), p = try await r.precheck(a)
        let integ = await r.integrator, field = Flag()
        let busy: @Sendable () async -> String? = { field.all.isEmpty ? "S" : nil }
        // the first nap is off the turn: a field asking for the integrator then enters at once
        let clock = FakeClock(after: [1: { await integ.exclusive { try? await r.commit("field.txt", "field\n", in: r.paddockDir); field.add("merged") } }])
        #expect(await r.land(a, p, clock: clock, busy: busy) == .redo)
        #expect(field.all == ["merged"])
        try await r.expectPaddock(at: try await r.head(r.paddockDir))
    }

    @Test func aRealTurnBlocksAtTheDeadlineOnlyAndNeverHoldsTheTurn() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), p = try await r.precheck(a)
        await r.host.setBusy("S")
        let integ = await r.integrator, entered = Flag()
        let clock = FakeClock(after: [1: { await integ.exclusive { entered.add("field") } }])
        guard case .blocked(let b) = await r.land(a, p, clock: clock, wait: .seconds(10)) else { Issue.record("not blocked"); return }
        #expect(b.kind == .integradorOcupado && b.detail.first?.contains("S") == true)
        #expect(entered.all == ["field"], "the integrator stayed free while the landing waited")
        #expect(clock.now() - clock.t0 >= .seconds(10), "blocked only at the deadline")
        try await r.expectPaddock(at: p.baseCommit)
        #expect(r.markers().isEmpty)
    }

    // MARK: l4-9: the repair aborts only the landing's own operation

    @Test func repairLeavesTheOwnersRebaseOntoAnotherCommitAndBlocks() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar(file: "f.txt", text: "andar\n")
        try await r.commit("f.txt", "base\n", in: r.paddockDir)
        let base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        #expect(r.marker(a, base: base, andarHead: ah).save(daemonRoot: r.daemonRoot))
        // the owner's own rebase with the daemon down: its commit onto the andar's head, a conflict it is resolving
        try await git(r.paddockDir, "checkout", "-q", "-b", "own", "HEAD^")
        try await r.commit("f.txt", "owner\n", in: r.paddockDir)
        #expect(try await gitMayFail(r.paddockDir, "rebase", "-q", ah) != 0)
        try "owner's resolution\n".write(to: r.paddockDir.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        let out = await r.repair()
        #expect(out.stuck == [a.id] && out.blocks.first?.message.contains("não é do Collie") == true, "\(out)")
        let g = try await r.gitDir()
        #expect(AndarLandMarker.inProgress(gitDir: g.path), "the owner's rebase is still there")
        #expect(try String(contentsOf: g.appendingPathComponent("rebase-merge/onto"), encoding: .utf8).hasPrefix(ah))
        #expect(try String(contentsOf: r.paddockDir.appendingPathComponent("f.txt"), encoding: .utf8) == "owner's resolution\n")
        #expect(r.markers().isEmpty)
    }

    @Test func repairLeavesTheOwnersRebaseOfItsOwnCommitOntoTheBase() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar(file: "f.txt", text: "andar\n")
        try await r.commit("f.txt", "base\n", in: r.paddockDir)
        let base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        #expect(r.marker(a, base: base, andarHead: ah).save(daemonRoot: r.daemonRoot))
        // onto is the marker's base, but what is rebased is the owner's commit, not the andar's head
        try await git(r.paddockDir, "checkout", "-q", "-b", "own", "HEAD^")
        try await r.commit("f.txt", "owner\n", in: r.paddockDir)
        #expect(try await gitMayFail(r.paddockDir, "rebase", "-q", base) != 0)
        let out = await r.repair()
        #expect(out.stuck == [a.id] && out.blocks.first?.message.contains("não é do Collie") == true, "\(out)")
        #expect(AndarLandMarker.inProgress(gitDir: try await r.gitDir().path))
    }

    @Test func repairLeavesTheOwnersMergeOfAnotherCommitAndBlocks() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("f.txt", "base\n", in: r.paddockDir)
        let base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        #expect(r.marker(a, base: base, andarHead: ah).save(daemonRoot: r.daemonRoot))
        try await git(r.paddockDir, "checkout", "-q", "-b", "side", "HEAD^")
        try await r.commit("f.txt", "owner\n", in: r.paddockDir)
        let side = try await r.head(r.paddockDir)
        try await git(r.paddockDir, "checkout", "-q", "collie/p")
        #expect(try await gitMayFail(r.paddockDir, "merge", "--no-edit", "side") != 0)
        let out = await r.repair()
        #expect(out.stuck == [a.id] && out.blocks.first?.message.contains("git status") == true, "\(out)")
        #expect(try await git(r.paddockDir, "rev-parse", "-q", "--verify", "MERGE_HEAD") == side, "the owner's merge is still there")
        let (here, at) = (try await r.onBranch(), try await r.head(r.paddockDir))
        #expect(here == "collie/p" && at == base)
        #expect(r.markers().isEmpty)
    }

    @Test func repairLeavesALiveLandingsMarkerAndTree() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar(), base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        let run = UUID()
        var m = r.marker(a, base: base, andarHead: ah); m.daemon = run
        #expect(m.save(daemonRoot: r.daemonRoot))
        try await git(r.paddockDir, "checkout", "-q", "--detach", ah)   // a live apply, mid-way
        let out = await r.repair(live: { $0.daemon == run })
        #expect(out.stuck.isEmpty && out.log.isEmpty)
        #expect(r.markers() == ["\(a.id.uuidString).json"])
        let (here, at) = (try await r.onBranch(), try await r.head(r.paddockDir))
        #expect(here == nil && at == ah)
        // another run's marker (a dead daemon's) is repaired
        #expect(await r.repair(live: { $0.daemon == UUID() }).stuck.isEmpty)
        try await r.expectPaddock(at: base)
    }

    @Test func repairWithoutAMarkerDoesNothing() async throws {
        let r = try await Repo.make(.rebase); defer { r.remove() }
        let a = try await r.andar(), ah = try await r.branchHead(a)
        try await git(r.paddockDir, "checkout", "-q", "--detach", ah)
        let out = await r.repair()
        #expect(out.stuck.isEmpty && out.log.isEmpty)
        let (here, at) = (try await r.onBranch(), try await r.head(r.paddockDir))
        #expect(here == nil && at == ah)
    }
}

/// The other integration a probe starts (set once, read after the landing).
private final class OtherBox: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Task<Void, Never>?
    var task: Task<Void, Never>? {
        get { lock.withLock { t } }
        set { lock.withLock { t = newValue } }
    }
}

/// A thread-safe count of calls.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}
