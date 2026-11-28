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

private actor FakeRunner: AndarCheckRunner {
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
    }
}

/// A real repository: `main`, the paddock's worktree on `collie/p` (its `factory.land` in `mode`), an andar cut from
/// the paddock's HEAD, the daemon root under it. `crash()` leaves what a daemon dying after the apply leaves.
private struct Repo {
    let root: URL, paddockDir: URL, host: LoopFakeHost, paddock: Paddock, mode: LandMode
    let integrators = PaddockIntegrators()

    static func make(_ mode: LandMode) async throws -> Repo {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("andar-lr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let root = d.resolvingSymlinksInPath(), pd = root.appendingPathComponent(".collie/paddocks/p")
        let r = Repo(root: root, paddockDir: pd, host: LoopFakeHost(dir: root),
                     paddock: Paddock(id: UUID(), name: "p", repoRoot: root.path, path: pd.path, branch: "collie/p", baseBranch: "main"), mode: mode)
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(root, "add", ".")
        try await git(root, "commit", "-qm", "init")
        try await git(root, "worktree", "add", "-q", "-b", "collie/p", pd.path)
        try await r.commit("collie-work.json", #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"\#(mode.rawValue)"}}}"#, in: pd)
        return r
    }
    func andar() async throws -> Andar {
        let dir = root.appendingPathComponent(".collie/paddocks/andar-a")
        try await git(paddockDir, "worktree", "add", "-q", "-b", "collie/andar/a", dir.path)
        try await commit("a.txt", "a\n", in: dir)
        return Andar(name: "a", paddockId: paddock.id, branch: "collie/andar/a", base: try await head(paddockDir), path: dir.path, createdAt: Date())
    }
    func commit(_ file: String, _ text: String, in dir: URL) async throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try await git(dir, "add", file)
        try await git(dir, "commit", "-qm", "edit \(file)")
    }
    func head(_ dir: URL) async throws -> String { try await git(dir, "rev-parse", "HEAD") }
    func tip() async throws -> String { try await git(paddockDir, "rev-parse", "refs/heads/collie/p") }
    func remove() { try? FileManager.default.removeItem(at: root) }
    var daemonRoot: URL { root.appendingPathComponent(".daemon") }
    func markers() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: AndarLandMarker.dir(daemonRoot: daemonRoot).path)) ?? [] }
    func onBranch() async throws -> String? {
        let r = try await GitRunner.run(["symbolic-ref", "-q", "--short", "HEAD"], in: paddockDir)
        return r.status == 0 ? r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
    func status() async throws -> String { try await git(paddockDir, "status", "--porcelain", "--untracked-files=no") }

    /// The apply ran and the marker holds `made`, then the daemon died before the tree guard (rebase: after the
    /// `update-ref`, before the `checkout`). Returns the base and `made`.
    func crash(_ a: Andar) async throws -> (base: String, made: String) {
        let base = try await head(paddockDir), ah = try await git(root, "rev-parse", a.branch)
        guard case .applied(_, let made) = await AndarMergeSim.apply(mode: mode, in: paddockDir, base: base, andarHead: ah, message: "m", host: host) else {
            Issue.record("not applied"); throw CancellationError()
        }
        if mode == .rebase { try await git(paddockDir, "update-ref", "refs/heads/collie/p", made, base) }
        #expect(AndarLandMarker(andar: a.id, paddockPath: paddockDir.path, branch: "collie/p", baseCommit: base, andarHead: ah, made: made)
            .save(daemonRoot: daemonRoot))
        #expect(try await tip() == made)
        return (base, made)
    }
    func repair() async -> [(andar: UUID, block: AndarBlock)] { await AndarLandMarker.repair(daemonRoot: daemonRoot, log: { _ in }) }

    /// The start's reset of the andar the dead flow left `verificando` (`resetAndaresLeftChecking`): blocked, or `pronto`.
    func afterStart(_ a: Andar, _ out: [(andar: UUID, block: AndarBlock)]) -> Andar {
        var x = a; x.state = .verificando
        if let b = out.first(where: { $0.andar == a.id })?.block { AndarLand.block(b, on: &x) } else { _ = x.go(.pronto) }
        return x
    }
    func landAgain(_ a: Andar) async throws -> AndarLand.Outcome {
        let o = await AndarPrecheckRunner.run(andar: a, paddock: paddock, rules: LandRules(mode: mode), baseCommit: try await head(paddockDir),
                                              runner: FakeRunner(), host: host, now: { Date(timeIntervalSince1970: 1_000) })
        guard case .green(let p, _) = o else { Issue.record("pre-check not green: \(o)"); throw CancellationError() }
        return await AndarLand.land(andar: a, paddock: paddock, precheck: p, rules: LandRules(mode: mode), daemonRoot: daemonRoot, integrators: integrators,
                                    host: host, wait: .seconds(1), poll: .seconds(1), now: { ContinuousClock.now }, nap: { _ in await Task.yield() })
    }
}

/// l4-11: a landing cut off with its commit already on the paddock's branch (before the tree guard) is undone at the
/// daemon's start, or the andar is blocked `land-interrompido`; never a commit left on the base without the tree's proof.
@Suite struct AndarLandRepairTests {
    /// The paddock on its branch at `sha`, HEAD and tip, a clean tree, no marker.
    private func clean(_ r: Repo, at sha: String) async throws {
        #expect(try await r.tip() == sha)
        #expect(try await r.head(r.paddockDir) == sha)
        #expect(try await r.status() == "")
        #expect(try await r.onBranch() == "collie/p")
        #expect(r.markers().isEmpty)
    }

    private func undoneThenLands(_ mode: LandMode) async throws {
        let r = try await Repo.make(mode); defer { r.remove() }
        let a = try await r.andar()
        let (base, _) = try await r.crash(a)
        let out = await r.repair()
        #expect(out.isEmpty, "\(out)")
        try await clean(r, at: base)
        let x = r.afterStart(a, out)
        #expect(x.state == .pronto)
        guard case .landed(let sha) = try await r.landAgain(x) else { Issue.record("the next land did not land"); return }
        #expect(try await r.tip() == sha && sha != base)
        #expect(try await git(r.paddockDir, "cat-file", "-e", "\(sha):a.txt") == "")
    }

    @Test func mergeCutOffBeforeTheTreeGuardIsUndoneAndTheNextLandLands() async throws { try await undoneThenLands(.merge) }
    @Test func squashCutOffBeforeTheTreeGuardIsUndoneAndTheNextLandLands() async throws { try await undoneThenLands(.squash) }
    @Test func rebaseCutOffBetweenUpdateRefAndCheckoutIsUndoneAndTheNextLandLands() async throws { try await undoneThenLands(.rebase) }

    @Test func aBaseBuiltOnTheCommitIsLeftAndTheAndarBlocked() async throws {
        for mode in [LandMode.merge, .rebase] {
            let r = try await Repo.make(mode); defer { r.remove() }
            let a = try await r.andar()
            let (_, made) = try await r.crash(a)
            if mode == .rebase { try await git(r.paddockDir, "checkout", "-q", "collie/p") }
            try await r.commit("owner.txt", "o\n", in: r.paddockDir)   // someone built on `made`
            let owner = try await r.tip()
            let out = await r.repair()
            #expect(out.map(\.andar) == [a.id] && out.first?.block.kind == .landInterrompido, "\(mode) \(out)")
            #expect(try await r.tip() == owner, "\(mode)")
            #expect(try await r.head(r.paddockDir) == owner, "\(mode)")
            #expect(try await r.status() == "", "\(mode)")
            #expect(try await git(r.paddockDir, "merge-base", "--is-ancestor", made, owner) == "")
            #expect(r.markers() == ["\(a.id.uuidString).json"], "l4-12: kept until the owner resolves it")
            let x = r.afterStart(a, out)
            #expect(x.state == .bloqueado && x.blockedReason?.kind == .landInterrompido)
            #expect(x.blockedReason?.message.contains("git log") == true && x.blockedReason?.message.contains(String(made.prefix(12))) == true,
                    "\(x.blockedReason?.message ?? "")")
        }
    }

    @Test func aDirtyTreeWithTheCommitOnTheBaseIsLeftAndBlocked() async throws {
        let r = try await Repo.make(.merge); defer { r.remove() }
        let a = try await r.andar()
        let (_, made) = try await r.crash(a)
        try "owner's edit\n".write(to: r.paddockDir.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        let out = await r.repair()
        #expect(out.first?.block.kind == .landInterrompido, "\(out)")
        #expect(try await r.tip() == made)
        #expect(try String(contentsOf: r.paddockDir.appendingPathComponent("f.txt"), encoding: .utf8) == "owner's edit\n")
    }

    @Test func aMarkerWithoutItsCommitOnTheBranchOnlyCleans() async throws {
        let r = try await Repo.make(.merge); defer { r.remove() }
        let a = try await r.andar()
        let base = try await r.head(r.paddockDir), ah = try await git(r.root, "rev-parse", a.branch)
        // died before the apply: no `made`
        #expect(AndarLandMarker(andar: a.id, paddockPath: r.paddockDir.path, branch: "collie/p", baseCommit: base, andarHead: ah, made: nil)
            .save(daemonRoot: r.daemonRoot))
        let out = await r.repair()
        #expect(out.isEmpty)
        try await clean(r, at: base)
        #expect(r.afterStart(a, out).state == .pronto)
    }

    @Test func theRepairRunTwiceGivesTheSameState() async throws {
        let r = try await Repo.make(.squash); defer { r.remove() }
        let a = try await r.andar()
        let (base, made) = try await r.crash(a)
        // the marker written again (a second start that found it): `made` is no longer on the branch, nothing more is undone
        let first = await r.repair()
        #expect(AndarLandMarker(andar: a.id, paddockPath: r.paddockDir.path, branch: "collie/p", baseCommit: base,
                                andarHead: try await git(r.root, "rev-parse", a.branch), made: made).save(daemonRoot: r.daemonRoot))
        let second = await r.repair()
        #expect(first.isEmpty && second.isEmpty)
        try await clean(r, at: base)
        #expect(await r.repair().isEmpty)
        #expect(try await r.tip() == base)
    }

    @Test func theBlockedRepairRunTwiceGivesTheSameState() async throws {
        let r = try await Repo.make(.merge); defer { r.remove() }
        let a = try await r.andar()
        _ = try await r.crash(a)
        try await r.commit("owner.txt", "o\n", in: r.paddockDir)
        let owner = try await r.tip()
        let first = await r.repair(), second = await r.repair()
        // l4-12: the marker stays, so the second repair finds the same block, nothing touched
        #expect(first.first?.block.kind == .landInterrompido && second.first?.block == first.first?.block)
        #expect(try await r.tip() == owner)
        #expect(try await r.status() == "")
        #expect(r.markers().count == 1)
    }

    @Test func theNewReasonKeepsItsDiskForm() throws {
        let b = AndarBlock(.landInterrompido, detail: ["x"])
        let json = String(decoding: try JSONEncoder().encode(b), as: UTF8.self)
        #expect(json.contains(#""land-interrompido""#))
        #expect(try JSONDecoder().decode(AndarBlock.self, from: Data(json.utf8)) == b)
    }
}
