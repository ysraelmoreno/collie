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

/// bl-1: the pre-check's runner, its probe and its test runs counted apart. `probe`: nil passes, else the cause;
/// `cancel`: the test run cancels its own task.
final class EnvFakeRunner: BayCheckRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var probed: [URL] = [], ran = 0
    let probe: String?, status: Int32, cancel: Bool
    init(probe: String? = nil, status: Int32 = 0, cancel: Bool = false) { self.probe = probe; self.status = status; self.cancel = cancel }
    var probes: [URL] { lock.withLock { probed } }
    var runs: Int { lock.withLock { ran } }
    func probeWrite(in dir: URL) async -> String? {
        lock.withLock { probed.append(dir) }
        return probe
    }
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        lock.withLock { ran += 1 }
        if cancel { withUnsafeCurrentTask { $0?.cancel() } }
        return ProcessResult(status: status, stdout: status == 0 ? "ok" : "FAIL: test_x", stderr: "", truncated: false)
    }
}

/// A real repository: `main`, the paddock's worktree on `collie/p` (`collie-work.json` committed), one bay with a commit.
private struct Repo {
    let root: URL, paddockDir: URL, host: LoopFakeHost
    var paddock: Paddock { Paddock(id: UUID(), name: "p", repoRoot: root.path, path: paddockDir.path, branch: "collie/p", baseBranch: "main") }

    static func make() async throws -> Repo {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("bay-env-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let root = d.resolvingSymlinksInPath()
        let r = Repo(root: root, paddockDir: root.appendingPathComponent(".collie/paddocks/p"), host: LoopFakeHost(dir: root))
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(root, "add", ".")
        try await git(root, "commit", "-qm", "init")
        try await git(root, "worktree", "add", "-q", "-b", "collie/p", r.paddockDir.path)
        try await r.commit("collie-work.json", #"{"smoke":"echo smoke"}"#, in: r.paddockDir)
        return r
    }
    func bay() async throws -> Bay {
        let dir = root.appendingPathComponent(".collie/paddocks/bay-a")
        try await git(paddockDir, "worktree", "add", "-q", "-b", "collie/bay/a", dir.path)
        let b = Bay(name: "a", paddockId: UUID(), branch: "collie/bay/a", base: try await git(paddockDir, "rev-parse", "HEAD"), path: dir.path, createdAt: Date())
        try await commit("new.txt", "n\n", in: dir)
        return b
    }
    func commit(_ file: String, _ text: String, in dir: URL) async throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try await git(dir, "add", file)
        try await git(dir, "commit", "-qm", "edit \(file)")
    }
    func run(_ a: Bay, runner: some BayCheckRunner) async throws -> BayPrecheck.Outcome {
        await BayPrecheckRunner.run(bay: a, paddock: paddock, rules: LandRules(), baseCommit: try await git(paddockDir, "rev-parse", "HEAD"),
                                    runner: runner, host: host, now: { Date(timeIntervalSince1970: 1_000) })
    }
    /// No `precheck-*` left in git or on disk.
    func noPrecheckLeft() async throws -> Bool {
        let listed = try await git(root, "worktree", "list")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: LaneWorktree.paddocksDir(root).path)) ?? []
        return !listed.contains(LaneWorktree.precheckDirPrefix) && !left.contains { $0.hasPrefix(LaneWorktree.precheckDirPrefix) }
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func environment(_ o: BayPrecheck.Outcome) -> String? {
    if case .failed(let m) = o, m.contains(LaneWorktree.precheckDirPrefix) { return m }
    return nil
}

/// bl-1: the pre-check's sandbox can write its own worktree, and a worktree it cannot write is an environment failure,
/// never "the tests failed". No sandbox-exec here: the profile is read as text, the runner is a fake.
@Suite struct BayPrecheckEnvTests {
    /// The Shepherd's real profile, rendered as the daemon does, and the pre-check's: the one difference is the line
    /// allowing writes under the pre-check's worktree.
    @Test func profileAddsOnlyThePrecheckWorktreeWrite() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bay-env-p-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let project = tmp.appendingPathComponent("repo/.collie/paddocks/p"), precheck = tmp.appendingPathComponent("repo/.collie/paddocks/precheck-1234abcd")
        let collie = tmp.appendingPathComponent("collie"), id = UUID()
        for d in [project, precheck, collie] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let shepherd = SandboxProfile.render(SandboxInput(terminal: id, project: project, mainGitDir: nil, home: tmp.appendingPathComponent("home"),
                                                          collieRoot: collie, terminalDir: SandboxLaunch.dir(id, root: collie),
                                                          socket: collie.appendingPathComponent("s.sock"), agent: .shell))
        let text = BayPrecheckProfile.text(shepherd: shepherd, precheck: precheck)
        #expect(text.hasPrefix(shepherd))
        let added = String(text.dropFirst(shepherd.count))
        #expect(added == "(allow file-write* (subpath \"\(SignedAppCheck.realPath(precheck))\"))\n", "\(added)")
        #expect(added.components(separatedBy: "(subpath").count == 2)   // one path, no other
        #expect(!shepherd.contains(SignedAppCheck.realPath(precheck)))   // the Shepherd's alone never wrote there
    }

    @Test func probeEPERMIsAnEnvironmentFailureAndNoTestRuns() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.bay()
        let runner = EnvFakeRunner(probe: "Operation not permitted")
        let out = try await r.run(a, runner: runner)
        let m = try #require(environment(out), "\(out)")
        #expect(m.contains("Operation not permitted"))
        #expect(runner.runs == 0 && runner.probes.count == 1)
        #expect(runner.probes.first?.lastPathComponent.hasPrefix(LaneWorktree.precheckDirPrefix) == true)   // the pre-check's worktree
        #expect(try await r.noPrecheckLeft())
    }

    @Test func probeOkTestsFailStillBlocks() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.bay()
        let runner = EnvFakeRunner(status: 1)
        guard case .blocked(let b) = try await r.run(a, runner: runner) else { Issue.record("not blocked"); return }
        #expect(b.kind == .testes && runner.runs == 1 && runner.probes.count == 1)
        #expect(try await r.noPrecheckLeft())
    }

    @Test func probeOkTestsPassIsGreen() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.bay()
        let runner = EnvFakeRunner()
        guard case .green(let p, _) = try await r.run(a, runner: runner) else { Issue.record("not green"); return }
        #expect(p.tests == "echo smoke" && runner.runs == 1 && runner.probes.count == 1)
        #expect(try await r.noPrecheckLeft())
    }

    @Test func worktreeRemovedWhenCancelled() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.bay()
        let out = try await r.run(a, runner: EnvFakeRunner(cancel: true))
        #expect(out == .cancelled, "\(out)")
        #expect(try await r.noPrecheckLeft())
    }

    /// The per-call profile file exists while its body runs and is gone after a return, a throw and a cancellation.
    @Test func temporaryProfileRemovedInEveryCase() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bay-env-r-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sandbox"), withIntermediateDirectories: true)
        let shepherd = root.appendingPathComponent("sandbox/s.sb"), dir = root.appendingPathComponent("precheck-x")
        try "(version 1)\n(allow default)\n".write(to: shepherd, atomically: true, encoding: .utf8)
        func temps() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("sandbox").path)) ?? []).filter { $0.hasPrefix(BayPrecheckProfile.prefix) }
        }
        let seen = try await BayPrecheckProfile.with(shepherdProfile: shepherd, dir: dir, root: root) { (p: URL) async throws(ProtocolError) -> String in
            (try? String(contentsOf: p, encoding: .utf8)) ?? ""
        }
        #expect(seen.hasSuffix(BayPrecheckProfile.extra(dir)) && temps().isEmpty)
        await #expect(throws: ProtocolError.self) {
            try await BayPrecheckProfile.with(shepherdProfile: shepherd, dir: dir, root: root) { (_: URL) async throws(ProtocolError) -> Int in
                throw ProtocolError(code: .internal, message: "boom")
            }
        }
        #expect(temps().isEmpty)
        let t = Task {
            try await BayPrecheckProfile.with(shepherdProfile: shepherd, dir: dir, root: root) { (_: URL) async throws(ProtocolError) -> Int in
                withUnsafeCurrentTask { $0?.cancel() }
                if Task.isCancelled { throw ProtocolError(code: .internal, message: "cancelled") }
                return 0
            }
        }
        _ = await t.result
        #expect(temps().isEmpty)
    }

    /// The daemon's runner shape (`GatedCheckRunner`, the exec under the per-call profile) with an exec that plays the
    /// sandbox from the profile's text: a write in the worktree needs the extra line. The Shepherd's profile alone fails
    /// the probe (`.failed`, no test); the generated one lands green.
    @Test func sandboxedRunnerDoesNotFailByEPERM() async throws {
        let r = try await Repo.make(); defer { r.remove() }
        let a = try await r.bay()
        let collie = r.root.appendingPathComponent("collie-root")
        try FileManager.default.createDirectory(at: collie.appendingPathComponent("sandbox"), withIntermediateDirectories: true)
        let shepherd = collie.appendingPathComponent("sandbox/s.sb")
        try "(version 1)\n(allow default)\n(deny file-write*)\n".write(to: shepherd, atomically: true, encoding: .utf8)
        let tests = EnvCounter()
        @Sendable func seatbelt(_ c: String, _ d: URL, profile: URL) -> ProcessResult {
            let text = (try? String(contentsOf: profile, encoding: .utf8)) ?? ""
            guard text.contains(BayPrecheckProfile.extra(d)) else {
                return ProcessResult(status: 1, stdout: "", stderr: "\(d.path)/.build: Operation not permitted", truncated: false)
            }
            if c != BayPrecheckRunner.probeCommand { tests.bump() }
            return ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
        }
        let generated = GatedCheckRunner(gate: CheckGate()) { (c: String, d: URL, _: Duration) async throws(ProtocolError) -> ProcessResult in
            try await BayPrecheckProfile.with(shepherdProfile: shepherd, dir: d, root: collie) { (p: URL) async throws(ProtocolError) -> ProcessResult in
                seatbelt(c, d, profile: p)
            }
        }
        guard case .green = try await r.run(a, runner: generated) else { Issue.record("not green"); return }
        #expect(tests.value == 1)
        let bare = GatedCheckRunner(gate: CheckGate()) { (c: String, d: URL, _: Duration) async throws(ProtocolError) -> ProcessResult in
            seatbelt(c, d, profile: shepherd)
        }
        let out = try await r.run(a, runner: bare)
        #expect(environment(out)?.contains("Operation not permitted") == true, "\(out)")
        #expect(tests.value == 1)   // no test ran under the bare profile
        #expect(try await r.noPrecheckLeft())
    }
}

final class EnvCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
