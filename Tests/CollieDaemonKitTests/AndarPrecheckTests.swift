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

private let config = #"{"smoke":"echo smoke","areas":{"colliecore":"echo core","docs":"echo docs"}}"#

/// The runner the pre-check calls: every call recorded; answers `status`, or throws, or cancels its own task.
private actor FakeRunner: AndarCheckRunner {
    enum Act: Sendable { case answer(Int32, String), fail, cancelSelf }
    var act: Act
    var calls: [(command: String, dir: URL, priority: CheckGate.Priority)] = []
    init(_ act: Act = .answer(0, "ok")) { self.act = act }
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        calls.append((command, dir, priority))
        switch act {
        case .answer(let s, let o): return ProcessResult(status: s, stdout: o, stderr: "", truncated: false)
        case .fail: throw ProtocolError(code: .internal, message: "runner broke")
        case .cancelSelf:
            withUnsafeCurrentTask { $0?.cancel() }
            return ProcessResult(status: 0, stdout: "", stderr: "", truncated: false)
        }
    }
}

/// A real repository: `main`, the paddock's worktree on `collie/p` (with `collie-work.json` committed), andares cut
/// from the paddock's HEAD on `collie/andar/<name>`.
private struct Repo {
    let root: URL, paddockDir: URL
    let host: LoopFakeHost
    var paddock: Paddock { Paddock(id: UUID(), name: "p", repoRoot: root.path, path: paddockDir.path, branch: "collie/p", baseBranch: "main") }

    static func make() async throws -> Repo {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("andar-precheck-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let root = d.resolvingSymlinksInPath()
        let r = Repo(root: root, paddockDir: root.appendingPathComponent(".collie/paddocks/p"), host: LoopFakeHost(dir: root))
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(root, "add", ".")
        try await git(root, "commit", "-qm", "init")
        try await git(root, "worktree", "add", "-q", "-b", "collie/p", r.paddockDir.path)
        try await r.commit("collie-work.json", config, in: r.paddockDir)
        return r
    }
    func andar(_ name: String = "a") async throws -> Andar {
        let dir = root.appendingPathComponent(".collie/paddocks/andar-\(name)")
        try await git(paddockDir, "worktree", "add", "-q", "-b", "collie/andar/\(name)", dir.path)
        return Andar(name: name, paddockId: UUID(), branch: "collie/andar/\(name)", base: try await head(paddockDir), path: dir.path, createdAt: Date())
    }
    func commit(_ file: String, _ text: String, in dir: URL) async throws {
        let u = dir.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: u, atomically: true, encoding: .utf8)
        try await git(dir, "add", file)
        try await git(dir, "commit", "-qm", "edit \(file)")
    }
    func head(_ dir: URL) async throws -> String { try await git(dir, "rev-parse", "HEAD") }
    func remove() { try? FileManager.default.removeItem(at: root) }

    func run(_ a: Andar, _ rules: LandRules = LandRules(), runner: FakeRunner = FakeRunner()) async throws -> AndarPrecheck.Outcome {
        await AndarPrecheckRunner.run(andar: a, paddock: paddock, rules: rules, baseCommit: try await head(paddockDir),
                                      runner: runner, host: host, now: { Date(timeIntervalSince1970: 1_000) })
    }

    /// The tree of `mode` applied by hand, in a scratch worktree outside the paddocks folder.
    func handTree(_ mode: LandMode, base: String, andarHead: String) async throws -> String {
        let tmp = root.appendingPathComponent("hand-\(UUID().uuidString.prefix(6))")
        try await git(root, "worktree", "add", "-q", "--detach", tmp.path, base)
        switch mode {
        case .merge: try await git(tmp, "merge", "--no-ff", "--no-edit", "-m", "m", andarHead)
        case .squash: try await git(tmp, "merge", "--squash", andarHead); try await git(tmp, "commit", "-qm", "s")
        case .rebase, .pr: try await git(tmp, "checkout", "-q", "--detach", andarHead); try await git(tmp, "rebase", "-q", base)
        }
        let tree = try await git(tmp, "rev-parse", "HEAD^{tree}")
        try await git(root, "worktree", "remove", "--force", tmp.path)
        return tree
    }

    /// Paddock and andar clean, shas unchanged, no `precheck-*` left in git or on disk.
    func expectIntact(_ a: Andar, base: String, andarHead: String) async throws {
        #expect(try await git(paddockDir, "status", "--porcelain") == "")
        #expect(try await git(URL(fileURLWithPath: a.path), "status", "--porcelain", "--untracked-files=no") == "")
        #expect(try await head(paddockDir) == base)
        #expect(try await git(root, "rev-parse", a.branch) == andarHead)
        #expect(!(try await git(root, "worktree", "list")).contains("precheck-"))
        let left = (try? FileManager.default.contentsOfDirectory(atPath: LaneWorktree.paddocksDir(root).path)) ?? []
        #expect(!left.contains { $0.hasPrefix("precheck-") })
    }
}

private func green(_ o: AndarPrecheck.Outcome) -> AndarPrecheck? {
    if case .green(let p, _) = o { return p }
    return nil
}

/// l4-3: the pre-check in a temporary detached worktree, simulating the landing's `mode`.
@Suite struct AndarPrecheckTests {
    private func greenTreeMatchesByHand(_ mode: LandMode) async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("new.txt", "n\n", in: URL(fileURLWithPath: a.path))
        try await r.commit("base.txt", "b\n", in: r.paddockDir)
        let base = try await r.head(r.paddockDir), ah = try await r.head(URL(fileURLWithPath: a.path))
        let runner = FakeRunner()
        let p = try #require(green(try await r.run(a, LandRules(mode: mode), runner: runner)))
        #expect(p.treeHash == (try await r.handTree(mode, base: base, andarHead: ah)))
        #expect(p.baseCommit == base && p.andarHead == ah && p.mode == mode && p.tests == "echo smoke")
        #expect(p.at == Date(timeIntervalSince1970: 1_000))
        #expect(await runner.calls.count == 1)
        try await r.expectIntact(a, base: base, andarHead: ah)
    }
    @Test func mergeIsGreenWithTheTreeByHand() async throws { try await greenTreeMatchesByHand(.merge) }
    @Test func squashIsGreenWithTheTreeByHand() async throws { try await greenTreeMatchesByHand(.squash) }
    @Test func rebaseIsGreenWithTheTreeByHand() async throws { try await greenTreeMatchesByHand(.rebase) }

    @Test func theThreeModesGiveTheSameTreeWhenTheBaseDidNotMove() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("new.txt", "n\n", in: URL(fileURLWithPath: a.path))
        let ah = try await r.head(URL(fileURLWithPath: a.path)), want = try await git(r.root, "rev-parse", "\(ah)^{tree}")
        for mode in [LandMode.merge, .squash, .rebase] {
            #expect(green(try await r.run(a, LandRules(mode: mode)))?.treeHash == want, "\(mode)")
        }
    }

    @Test func movedBaseWithDisjointFilesGivesTheSameContentInEveryMode() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("docs/a.txt", "a\n", in: URL(fileURLWithPath: a.path))
        try await r.commit("docs/b.txt", "b\n", in: r.paddockDir)
        let trees = try await [LandMode.merge, .squash, .rebase].asyncMap { try #require(green(try await r.run(a, LandRules(mode: $0)))).treeHash }
        #expect(Set(trees).count == 1, "disjoint files: the same content, so the same tree")
        let ls = try await git(r.root, "ls-tree", "-r", "--name-only", trees[0])
        #expect(ls.contains("docs/a.txt") && ls.contains("docs/b.txt"))
    }

    private func conflictIsBlocked(_ mode: LandMode) async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), ad = URL(fileURLWithPath: a.path)
        try await r.commit("f.txt", "andar\n", in: ad)
        try await r.commit("z.txt", "andar z\n", in: ad)
        try await r.commit("g.txt", "andar\n", in: ad)
        try await r.commit("z.txt", "base z\n", in: r.paddockDir)
        try await r.commit("f.txt", "base\n", in: r.paddockDir)
        let base = try await r.head(r.paddockDir), ah = try await r.head(ad)
        let runner = FakeRunner()
        let o = try await r.run(a, LandRules(mode: mode), runner: runner)
        guard case .blocked(let b) = o else { Issue.record("\(mode): \(o)"); return }
        #expect(b.kind == .conflito)
        // a rebase stops at the first commit that conflicts
        #expect(b.detail == (mode == .rebase ? ["f.txt"] : ["f.txt", "z.txt"]), "\(mode)")
        #expect(await runner.calls.isEmpty, "no test ran")
        #expect(try String(contentsOf: ad.appendingPathComponent("f.txt"), encoding: .utf8) == "andar\n")
        #expect(try String(contentsOf: r.paddockDir.appendingPathComponent("f.txt"), encoding: .utf8) == "base\n")
        try await r.expectIntact(a, base: base, andarHead: ah)
    }
    @Test func mergeConflictIsBlockedWithTheFiles() async throws { try await conflictIsBlocked(.merge) }
    @Test func squashConflictIsBlockedWithTheFiles() async throws { try await conflictIsBlocked(.squash) }
    @Test func rebaseConflictIsBlockedWithTheFiles() async throws { try await conflictIsBlocked(.rebase) }

    @Test func manyConflictsAreCutAtFiftyPlusTheRest() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), ad = URL(fileURLWithPath: a.path)
        let names = (0..<53).map { String(format: "c%02d.txt", $0) }
        for (dir, text) in [(r.paddockDir, "base\n"), (ad, "andar\n")] {
            for n in names { try text.write(to: dir.appendingPathComponent(n), atomically: true, encoding: .utf8) }
            try await git(dir, "add", ".")
            try await git(dir, "commit", "-qm", "many")
        }
        guard case .blocked(let b) = try await r.run(a) else { Issue.record("not blocked"); return }
        #expect(b.detail.count == 51 && Array(b.detail.prefix(50)) == Array(names.prefix(50)))
        #expect(b.detail.last?.contains("3") == true)
    }

    @Test func anAndarWithNothingNewIsEmptyAndNothingRuns() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("base.txt", "b\n", in: r.paddockDir)
        let runner = FakeRunner()
        #expect(try await r.run(a, runner: runner) == .empty)
        #expect(await runner.calls.isEmpty)
        try await r.expectIntact(a, base: try await r.head(r.paddockDir), andarHead: try await r.head(URL(fileURLWithPath: a.path)))
    }

    @Test func redTestsAreBlockedWithTheSummaryAndRanInTheTemporaryWorktree() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("new.txt", "n\n", in: URL(fileURLWithPath: a.path))
        let out = (1...30).map { "line \($0)" }.joined(separator: "\n") + "\nFAILED: 2 tests\n"
        let runner = FakeRunner(.answer(1, out))
        guard case .blocked(let b) = try await r.run(a, runner: runner) else { Issue.record("not blocked"); return }
        #expect(b.kind == .testes)
        let lines = b.detail.first?.split(separator: "\n") ?? []
        #expect(lines.count == AndarPrecheckRunner.summaryLines && lines.last == "FAILED: 2 tests" && !lines.contains("line 1"))
        let call = try #require(await runner.calls.first)
        #expect(call.command == "echo smoke" && call.priority == .landing)
        let a8 = String(a.id.uuidString.lowercased().prefix(8))
        #expect(call.dir.path == LaneWorktree.paddocksDir(r.root).appendingPathComponent("precheck-\(a8)").path)
        try await r.expectIntact(a, base: try await r.head(r.paddockDir), andarHead: try await r.head(URL(fileURLWithPath: a.path)))
    }

    @Test func areasRunTheAreasOfTheChangedPathsPlusSmoke() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("Sources/CollieCore/x.swift", "x\n", in: URL(fileURLWithPath: a.path))
        let runner = FakeRunner()
        _ = try #require(green(try await r.run(a, LandRules(tests: .areas), runner: runner)))
        #expect(await runner.calls.map(\.command) == ["echo core && echo smoke"])
        // listed areas win over the changed paths
        let listed = FakeRunner()
        _ = try #require(green(try await r.run(a, LandRules(tests: .areas, areas: ["docs"]), runner: listed)))
        #expect(await listed.calls.map(\.command) == ["echo docs && echo smoke"])
    }

    @Test func aCommandRunsAsIs() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("new.txt", "n\n", in: URL(fileURLWithPath: a.path))
        let runner = FakeRunner()
        let p = try #require(green(try await r.run(a, LandRules(tests: .command("make check")), runner: runner)))
        #expect(await runner.calls.map(\.command) == ["make check"] && p.tests == "make check")
    }

    @Test func aRunnerErrorFailsAndRemovesTheWorktree() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar()
        try await r.commit("new.txt", "n\n", in: URL(fileURLWithPath: a.path))
        #expect(try await r.run(a, runner: FakeRunner(.fail)) == .failed("runner broke"))
        try await r.expectIntact(a, base: try await r.head(r.paddockDir), andarHead: try await r.head(URL(fileURLWithPath: a.path)))
    }

    @Test func cancelledMidRunnerIsCancelledAndTheWorktreeGoes() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        var a = try await r.andar()
        try await r.commit("new.txt", "n\n", in: URL(fileURLWithPath: a.path))
        let before = AndarPrecheck(baseCommit: "b", andarHead: "h", treeHash: String(repeating: "a", count: 40), mode: .merge, tests: "t", at: Date(timeIntervalSince1970: 1))
        a.precheck = before
        let andar = a
        let o = try await Task { try await r.run(andar, runner: FakeRunner(.cancelSelf)) }.value
        #expect(o == .cancelled)
        #expect(andar.precheck == before)
        try await r.expectIntact(a, base: try await r.head(r.paddockDir), andarHead: try await r.head(URL(fileURLWithPath: a.path)))
    }

    @Test func uncommittedWorkInTheAndarIsIgnoredAndSaid() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar(), ad = URL(fileURLWithPath: a.path)
        try await r.commit("new.txt", "n\n", in: ad)
        try "not committed\n".write(to: ad.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        guard case .green(let p, let ignored) = try await r.run(a) else { Issue.record("not green"); return }
        #expect(ignored)
        let blob = try await git(r.root, "rev-parse", "\(p.treeHash):new.txt")
        #expect(try await git(r.root, "cat-file", "-p", blob) == "n")
        // a clean andar says nothing
        try await git(ad, "checkout", "--", "new.txt")
        guard case .green(_, let clean) = try await r.run(a) else { Issue.record("not green"); return }
        #expect(!clean)
    }

    @Test func twoPrechecksInParallelNeverRaceOnCommondir() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.andar("a"), b = try await r.andar("b")
        try await r.commit("a.txt", "a\n", in: URL(fileURLWithPath: a.path))
        try await r.commit("b.txt", "b\n", in: URL(fileURLWithPath: b.path))
        for _ in 0..<3 {
            async let x = r.run(a), y = r.run(b)
            let (ox, oy) = try await (x, y)
            #expect(green(ox) != nil, "\(ox)")
            #expect(green(oy) != nil, "\(oy)")
        }
    }

    @Test func createPrecheckIsDetachedMarkedAndRefusesAnExistingPath() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let base = try await r.head(r.paddockDir), id = UUID()
        let wt = try await LaneWorktree.createPrecheck(repoRoot: r.root, base: base, andar: id, host: r.host)
        #expect(wt.isPrecheck && wt.branch.isEmpty && LaneWorktree.isLane(wt.path))
        #expect(try await git(wt.path, "rev-parse", "HEAD") == base)
        #expect(try await GitRunner.run(["symbolic-ref", "-q", "HEAD"], in: wt.path).status != 0, "detached")
        await #expect(throws: ProtocolError.self) {
            _ = try await LaneWorktree.createPrecheck(repoRoot: r.root, base: base, andar: id, host: r.host)
        }
        try await LaneWorktree.remove(wt, host: r.host)
        #expect(!FileManager.default.fileExists(atPath: wt.path.path))
        #expect(!(try await git(r.root, "worktree", "list")).contains("precheck-"))
    }

    @Test func theSweepRemovesALeftoverPrecheckOnlyWithTheDaemonsMark() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let base = try await r.head(r.paddockDir)
        let left = try await LaneWorktree.createPrecheck(repoRoot: r.root, base: base, andar: UUID(), host: r.host)
        let them = LoopFakeHost(dir: r.root)
        await them.setOwner("other-daemon")
        let theirs = try await LaneWorktree.createPrecheck(repoRoot: r.root, base: base, andar: UUID(), host: them)
        let unmarked = LaneWorktree.paddocksDir(r.root).appendingPathComponent("precheck-zzzzzzzz")
        try await git(r.root, "worktree", "add", "-q", "--detach", unmarked.path, base)
        let s = await LaneWorktree.sweep(await LaneWorktree.prechecks(repoRoot: r.root, host: r.host), host: r.host)
        #expect(s.removed.map(\.path.lastPathComponent) == [left.path.lastPathComponent])
        #expect(!FileManager.default.fileExists(atPath: left.path.path))
        #expect(FileManager.default.fileExists(atPath: theirs.path.appendingPathComponent("f.txt").path))
        #expect(FileManager.default.fileExists(atPath: unmarked.appendingPathComponent("f.txt").path))
    }
}

private extension Array {
    func asyncMap<T>(_ f: (Element) async throws -> T) async rethrows -> [T] {
        var out: [T] = []
        for x in self { out.append(try await f(x)) }
        return out
    }
}
