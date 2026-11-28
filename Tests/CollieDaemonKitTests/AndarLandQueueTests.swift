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

private func config(_ mode: LandMode) -> String { #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"\#(mode.rawValue)"}}}"# }

/// The pre-check's test runner: every call counted; `onRun` runs first (a test moves the base there).
private actor FakeRunner: AndarCheckRunner {
    var calls = 0
    let onRun: @Sendable (Int) async throws -> Void
    init(_ onRun: @escaping @Sendable (Int) async throws -> Void = { _ in }) { self.onRun = onRun }
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        calls += 1
        try? await onRun(calls)
        return ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
    }
}

/// An injected clock: each nap moves it by the nap (none when `advances` is false) and runs `after[n]` on the n-th nap.
private final class FakeClock: @unchecked Sendable {
    let t0 = ContinuousClock.now, advances: Bool, after: [Int: @Sendable () async throws -> Void]
    private let lock = NSLock()
    private var off: Duration = .zero, count = 0
    init(advances: Bool = true, after: [Int: @Sendable () async throws -> Void] = [:]) { self.advances = advances; self.after = after }
    var naps: Int { lock.withLock { count } }
    func now() -> ContinuousClock.Instant { lock.withLock { t0 + off } }
    func nap(_ d: Duration) async {
        let n = lock.withLock { () -> Int in if advances { off += d }; count += 1; return count }
        try? await after[n]?()
        await Task.yield()
    }
}

/// A real repository: `main`, the paddock's worktree on `collie/p` (its `collie-work.json` with `factory.land`), andares
/// cut from the paddock's HEAD on `collie/andar/<name>`.
private struct Repo {
    let root: URL, paddockDir: URL, host: LoopFakeHost, paddock: Paddock
    let integrators = PaddockIntegrators()

    static func make(_ mode: LandMode = .merge) async throws -> Repo {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("andar-lq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let root = d.resolvingSymlinksInPath(), pd = root.appendingPathComponent(".collie/paddocks/p")
        let r = Repo(root: root, paddockDir: pd, host: LoopFakeHost(dir: root),
                     paddock: Paddock(id: UUID(), name: "p", repoRoot: root.path, path: pd.path, branch: "collie/p", baseBranch: "main"))
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(root, "add", ".")
        try await git(root, "commit", "-qm", "init")
        try await git(root, "worktree", "add", "-q", "-b", "collie/p", pd.path)
        try await r.commit("collie-work.json", config(mode), in: pd)
        return r
    }
    func andar(_ name: String = "a", file: String? = nil) async throws -> Andar {
        let dir = root.appendingPathComponent(".collie/paddocks/andar-\(name)")
        try await git(paddockDir, "worktree", "add", "-q", "-b", "collie/andar/\(name)", dir.path)
        try await commit(file ?? "\(name).txt", "\(name)\n", in: dir)
        return Andar(name: name, paddockId: paddock.id, branch: "collie/andar/\(name)", base: try await head(paddockDir), path: dir.path, createdAt: Date())
    }
    func commit(_ file: String, _ text: String, in dir: URL) async throws {
        let u = dir.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: u, atomically: true, encoding: .utf8)
        try await git(dir, "add", file)
        try await git(dir, "commit", "-qm", "edit \(file)")
    }
    func head(_ dir: URL) async throws -> String { try await git(dir, "rev-parse", "HEAD") }
    func branchHead(_ a: Andar) async throws -> String { try await git(root, "rev-parse", a.branch) }
    func remove() { try? FileManager.default.removeItem(at: root) }
    /// The daemon root of the gates (its pins): none here, so the gates are free.
    var daemonRoot: URL { root.appendingPathComponent(".daemon") }

    func precheck(_ a: Andar, _ mode: LandMode = .merge, runner: FakeRunner = FakeRunner()) async throws -> AndarPrecheck {
        let o = await AndarPrecheckRunner.run(andar: a, paddock: paddock, rules: LandRules(mode: mode), baseCommit: try await head(paddockDir),
                                              runner: runner, host: host, now: { Date(timeIntervalSince1970: 1_000) })
        guard case .green(let p, _) = o else { Issue.record("pre-check not green: \(o)"); throw CancellationError() }
        return p
    }
    func land(_ a: Andar, _ p: AndarPrecheck, mode: LandMode? = nil, clock: FakeClock = FakeClock(), wait: Duration = .seconds(10)) async -> AndarLand.Outcome {
        await AndarLand.land(andar: a, paddock: paddock, precheck: p, rules: LandRules(mode: mode ?? p.mode), daemonRoot: daemonRoot, integrators: integrators,
                             host: host, wait: wait, poll: .seconds(2), now: { clock.now() }, nap: { await clock.nap($0) })
    }
    func flow(_ a: Andar, runner: FakeRunner, clock: FakeClock = FakeClock()) async -> AndarLandFlow.Outcome {
        await AndarLandFlow.run(andar: a, paddock: paddock, daemonRoot: daemonRoot, integrators: integrators, runner: runner, host: host, wait: .seconds(10),
                                poll: .seconds(2), now: { clock.now() }, nap: { await clock.nap($0) }, date: { Date(timeIntervalSince1970: 1_000) })
    }

    /// The paddock clean, on its branch, no merge in progress, at `sha`.
    func expectPaddock(at sha: String) async throws {
        #expect(try await head(paddockDir) == sha)
        #expect(try await git(paddockDir, "status", "--porcelain", "--untracked-files=no") == "")
        #expect(try await git(paddockDir, "symbolic-ref", "--short", "HEAD") == "collie/p")
        #expect((try? await GitRunner.run(["rev-parse", "-q", "--verify", "MERGE_HEAD"], in: paddockDir))?.status != 0)
    }
    /// The andar's branch at `sha`, its worktree there and clean.
    func expectAndarIntact(_ a: Andar, _ sha: String) async throws {
        #expect(try await branchHead(a) == sha)
        #expect(FileManager.default.fileExists(atPath: a.path))
        #expect(try await git(URL(fileURLWithPath: a.path), "status", "--porcelain") == "")
    }
}

/// l4-4: the validated pair's landing in the paddock's andar slot, the tree hash, and the `base-mudou` redo.
@Suite struct AndarLandQueueTests {
    private func landsThePair(_ mode: LandMode) async throws {
        let r = try await Repo.make(mode); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("base.txt", "b\n", in: r.paddockDir)
        let p = try await r.precheck(a, mode), ah = try await r.branchHead(a)
        guard case .landed(let sha) = await r.land(a, p) else { Issue.record("not landed"); return }
        try await r.expectPaddock(at: sha)
        #expect(sha != p.baseCommit)
        #expect(try await git(r.paddockDir, "rev-parse", "HEAD^{tree}") == p.treeHash)
        #expect(try await git(r.paddockDir, "merge-base", "--is-ancestor", p.baseCommit, "HEAD") == "")
        try await r.expectAndarIntact(a, ah)
    }
    @Test func mergeLandsThePair() async throws { try await landsThePair(.merge) }
    @Test func squashLandsThePair() async throws { try await landsThePair(.squash) }
    @Test func rebaseLandsThePair() async throws { try await landsThePair(.rebase) }

    @Test func baseMovedIsARedoWithNothingTouched() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a)
        try await r.commit("other.txt", "o\n", in: r.paddockDir)
        let base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        #expect(await r.land(a, p) == .redo)
        try await r.expectPaddock(at: base)
        try await r.expectAndarIntact(a, ah)
    }

    @Test func theFlowRedoesOnAMovedBaseAndLandsTheNewTree() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let pd = r.paddockDir
        // the base moves during the first pre-check's test only
        let runner = FakeRunner { n in if n == 1 { try await r.commit("other.txt", "o\n", in: pd) } }
        guard case .landed(let sha, let p) = await r.flow(a, runner: runner) else { Issue.record("not landed"); return }
        #expect(await runner.calls == 2)
        try await r.expectPaddock(at: sha)
        #expect(try await git(pd, "rev-parse", "HEAD^{tree}") == p.treeHash)
        #expect(FileManager.default.fileExists(atPath: pd.appendingPathComponent("other.txt").path))
        #expect(FileManager.default.fileExists(atPath: pd.appendingPathComponent("a.txt").path))
    }

    @Test func anAndarCommitAfterThePrecheckIsARedo() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a), base = try await r.head(r.paddockDir)
        try await r.commit("late.txt", "l\n", in: URL(fileURLWithPath: a.path))
        #expect(await r.land(a, p) == .redo)
        try await r.expectPaddock(at: base)
    }

    @Test func aModeChangedAtTheBaseIsARedo() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a, .merge), base = try await r.head(r.paddockDir)
        #expect(await r.land(a, p, mode: .squash) == .redo)
        try await r.expectPaddock(at: base)
    }

    private func tamperedTreeIsUndone(_ mode: LandMode) async throws {
        let r = try await Repo.make(mode); defer { r.remove() }
        let a = try await r.andar()
        var p = try await r.precheck(a, mode)
        p.treeHash = String(repeating: "0", count: 40)
        let base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        #expect(await r.land(a, p) == .redo)
        try await r.expectPaddock(at: base)
        try await r.expectAndarIntact(a, ah)
    }
    @Test func aTreeOtherThanTheTestedOneIsUndoneByMerge() async throws { try await tamperedTreeIsUndone(.merge) }
    @Test func aTreeOtherThanTheTestedOneIsUndoneByRebase() async throws { try await tamperedTreeIsUndone(.rebase) }

    @Test func aBaseThatMovesThreeTimesIsBaseMudou() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let pd = r.paddockDir
        let runner = FakeRunner { n in try await r.commit("move-\(n).txt", "\(n)\n", in: pd) }
        let before = try await r.head(pd)
        let o = await r.flow(a, runner: runner)
        #expect(o == .blocked(AndarBlock(.baseMudou, detail: ["a base mudou 3 vezes durante o landing"]))
                || o == .blocked(AndarBlock(.baseMudou, detail: ["the base changed 3 times during the landing"])))
        #expect(await runner.calls == 3)
        // only the runner's three commits: no landing
        #expect(try await git(pd, "rev-list", "--count", "\(before)..HEAD") == "3")
        #expect(!FileManager.default.fileExists(atPath: pd.appendingPathComponent("a.txt").path))
    }

    @Test func aDirtyPaddockTreeIsBaseSujaAndLeftAsItWas() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a), base = try await r.head(r.paddockDir)
        let f = r.paddockDir.appendingPathComponent("f.txt")
        try "owner's edit\n".write(to: f, atomically: true, encoding: .utf8)
        let clock = FakeClock()
        guard case .blocked(let b) = await r.land(a, p, clock: clock) else { Issue.record("not blocked"); return }
        #expect(b.kind == .baseSuja)
        #expect(clock.naps == 0)   // l4-10: at once, no wait for the deadline
        #expect(try String(contentsOf: f, encoding: .utf8) == "owner's edit\n")
        #expect(try await r.head(r.paddockDir) == base)
    }

    /// l4-10: a dirty tree is not waited on (it used to be, up to the deadline): cleaning it later does not land this one.
    @Test func aDirtyTreeIsNotWaitedOnEvenIfCleanedBeforeTheDeadline() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a)
        let f = r.paddockDir.appendingPathComponent("f.txt")
        try "owner's edit\n".write(to: f, atomically: true, encoding: .utf8)
        let clock = FakeClock(after: [2: { try "one\n".write(to: f, atomically: true, encoding: .utf8) }])
        guard case .blocked(let b) = await r.land(a, p, clock: clock) else { Issue.record("not blocked"); return }
        #expect(b.kind == .baseSuja && clock.naps == 0)
    }

    @Test func aTerminalInATurnIsIntegradorOcupado() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a), base = try await r.head(r.paddockDir)
        await r.host.setBusy("bob")
        guard case .blocked(let b) = await r.land(a, p) else { Issue.record("not blocked"); return }
        #expect(b.kind == .integradorOcupado)
        try await r.expectPaddock(at: base)
    }

    @Test func aTerminalDoneBeforeTheDeadlineLands() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a)
        await r.host.setBusy("bob")
        let host = r.host
        let clock = FakeClock(after: [3: { await host.setBusy(nil) }])
        guard case .landed = await r.land(a, p, clock: clock) else { Issue.record("not landed"); return }
        #expect(clock.naps == 3)
    }

    @Test func twoAndarsOfOnePaddockLandOneAtATimeAndTheSecondRedoes() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar("a"), b = try await r.andar("b")
        let pa = try await r.precheck(a), pb = try await r.precheck(b)
        // entry (`symbolic-ref`, first git in the slot), the andar read, and the merge, in order
        let log = Log()
        await r.host.setGitProbe { args in
            if args.contains("symbolic-ref") { await log.add("enter") }
            else if let br = args.first(where: { $0.hasPrefix("collie/andar/") }) { await log.add(String(br.dropFirst("collie/andar/".count).prefix(1))) }
            else if args.contains("--no-ff") { await log.add("merge") }
        }
        let clock = FakeClock(advances: false)
        async let oa = r.land(a, pa, clock: clock)
        async let ob = r.land(b, pb, clock: clock)
        let (ra, rb) = await (oa, ob)
        await r.host.setGitProbe { _ in }
        let events = await log.items
        #expect(events.count == 5 && events[0] == "enter" && events[2] == "merge" && events[3] == "enter", "\(events)")
        #expect(Set([events[1], events[4]]) == ["a", "b"])
        #expect(await r.host.maxInFlight == 1)
        let (first, second) = events[1] == "a" ? (ra, rb) : (rb, ra)
        guard case .landed = first else { Issue.record("first not landed: \(first)"); return }
        #expect(second == .redo)
        let late = events[1] == "a" ? b : a
        guard case .landed(let sha, _) = await r.flow(late, runner: FakeRunner()) else { Issue.record("second not landed"); return }
        try await r.expectPaddock(at: sha)
        for f in ["a.txt", "b.txt"] { #expect(FileManager.default.fileExists(atPath: r.paddockDir.appendingPathComponent(f).path)) }
    }

    private func aGitFailureLeavesNoHalfMerge(_ mode: LandMode, fault: String) async throws {
        let r = try await Repo.make(mode); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a, mode), base = try await r.head(r.paddockDir), ah = try await r.branchHead(a)
        await r.host.setFault(AndarMergeSim.identity + [fault], "hook refused")
        guard case .failed(let m) = await r.land(a, p) else { Issue.record("not failed"); return }
        #expect(m.contains("hook refused"))
        try await r.expectPaddock(at: base)
        try await r.expectAndarIntact(a, ah)
    }
    @Test func aFailingMergeHookLeavesNoHalfMerge() async throws { try await aGitFailureLeavesNoHalfMerge(.merge, fault: "merge") }
    @Test func aFailingCommitHookLeavesNoHalfSquash() async throws { try await aGitFailureLeavesNoHalfMerge(.squash, fault: "commit") }

    @Test func modePrIsRefused() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        var p = try await r.precheck(a)
        p.mode = .pr
        guard case .failed = await r.land(a, p) else { Issue.record("pr not refused"); return }
        try await r.expectPaddock(at: p.baseCommit)
    }

    @Test func oneAndarLandingPerPaddock() async {
        let i = PaddockIntegrators(), p = UUID(), q = UUID()
        #expect(await i.beginAndarLanding(paddock: p))
        #expect(await !i.beginAndarLanding(paddock: p))
        #expect(await i.beginAndarLanding(paddock: q))
        #expect(await i.beginLanding("collie/field/x"))   // the field's own set is apart
        await i.endAndarLanding(paddock: p)
        #expect(await i.beginAndarLanding(paddock: p))
    }

    @Test func theSlotTakenPastTheDeadlineIsIntegradorOcupado() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        let p = try await r.precheck(a)
        #expect(await r.integrators.beginAndarLanding(paddock: r.paddock.id))
        guard case .blocked(let b) = await r.land(a, p) else { Issue.record("not blocked"); return }
        #expect(b.kind == .integradorOcupado)
        try await r.expectPaddock(at: p.baseCommit)
    }
}

private actor Log {
    var items: [String] = []
    func add(_ s: String) { items.append(s) }
}
