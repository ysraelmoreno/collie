import Foundation
import CollieCore
import CollieProtocol

/// l4-3: what one pre-check said. The caller (l4-6) writes `Bay.precheck` only on `green` and keeps the one before
/// in every other case.
extension BayPrecheck {
    enum Outcome: Sendable, Equatable {
        /// `uncommittedIgnored`: the bay's worktree had tracked changes not committed; they are not in the result.
        case green(BayPrecheck, uncommittedIgnored: Bool)
        case blocked(BayBlock)
        /// No commit of the bay over the base: nothing to land (not green, not a block; the bay goes back to `pronto`).
        case empty
        case cancelled
        /// git or the runner could not answer (no test result): nothing to record.
        case failed(String)
    }
}

/// l4-3: the seam the pre-check's test command runs through. `priority` is the `CheckGate`'s (`.landing` for a
/// pre-check: the plan's `.landPrecheck` does not exist, wave 3 made `landing` and `loop`).
protocol BayCheckRunner: Sendable {
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult
    /// bl-1: before the tests, under the same profile, a file created and deleted in `dir`; nil: it could, else the cause.
    func probeWrite(in dir: URL) async -> String?
}

extension BayCheckRunner {
    /// A runner that runs no process of its own (a test's fake) has nothing to probe.
    func probeWrite(in dir: URL) async -> String? { nil }
}

/// The daemon's runner: a slot of the machine's `bays.maxChecks` gate at `priority`, then `exec` (l4-6 plugs the
/// sandboxed `RouterLoopHost.runCheck`). The wait for the slot is before `exec`: it never counts in `timeout`.
struct GatedCheckRunner: BayCheckRunner {
    let gate: CheckGate
    let exec: @Sendable (String, URL, Duration) async throws(ProtocolError) -> ProcessResult
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        let exec = exec
        return try await gate.withSlot(priority) { () async throws(ProtocolError) -> ProcessResult in try await exec(command, dir, timeout) }
    }
    /// bl-1: the probe through the same `exec` (the same profile), outside the gate: it is a `touch`, not a check.
    func probeWrite(in dir: URL) async -> String? {
        do {
            let r = try await exec(BayPrecheckRunner.probeCommand, dir, BayPrecheckRunner.probeTimeout)
            guard r.status != 0 else { return nil }
            let err = HarnessHook.clean(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines), 300)
            return err.isEmpty ? "exit \(r.status)" : err
        } catch { return error.message }
    }
}

/// bl-1: the pre-check's profile, one per call: the Shepherd's (the paddock's terminal) and, last (Seatbelt's last
/// matching rule wins), writes in the pre-check's worktree and nothing else. Decision: the Shepherd's rendered profile
/// is extended, not re-rendered: its `SandboxInput` is the terminal's (grants, mode), never rebuilt here; the line is
/// `SandboxProfile`'s own quoting of the resolved path.
enum BayPrecheckProfile {
    static let prefix = "precheck-"

    static func extra(_ dir: URL) -> String { "(allow file-write* (subpath \(SandboxProfile.q(SignedAppCheck.realPath(dir)))))\n" }
    static func text(shepherd: String, precheck dir: URL) -> String {
        (shepherd.isEmpty || shepherd.hasSuffix("\n") ? shepherd : shepherd + "\n") + extra(dir)
    }

    /// `body` with the profile for `dir` written (0600) under `<root>/sandbox/`, removed when it returns, throws or is
    /// cancelled.
    static func with<T>(shepherdProfile: URL, dir: URL, root: URL,
                        _ body: (URL) async throws(ProtocolError) -> T) async throws(ProtocolError) -> T {
        let fm = FileManager.default, folder = root.appendingPathComponent("sandbox")
        guard let shepherd = try? String(contentsOf: shepherdProfile, encoding: .utf8) else {
            throw ProtocolError(code: .unavailable, message: tr("o perfil de sandbox do Pastor não pôde ser lido: o pre-check não roda sem sandbox",
                                                                "the Shepherd's sandbox profile could not be read: the pre-check does not run unsandboxed"))
        }
        let file = folder.appendingPathComponent(prefix + UUID().uuidString + ".sb")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard fm.createFile(atPath: file.path, contents: Data(text(shepherd: shepherd, precheck: dir).utf8), attributes: [.posixPermissions: 0o600]) else {
            throw ProtocolError(code: .unavailable, message: tr("o perfil do pre-check não pôde ser gravado em \(folder.path)",
                                                                "the pre-check's profile could not be written to \(folder.path)"))
        }
        defer { try? fm.removeItem(at: file) }
        return try await body(file)
    }
}

/// l4-3: the pre-check of one bay against the paddock's base commit, in a temporary detached worktree of the daemon
/// (`LaneWorktree.createPrecheck`) that is always removed: the paddock's and the bay's worktrees are never touched.
enum BayPrecheckRunner {
    static let summaryLines = 20
    static let probeFile = ".collie-precheck-probe"
    static let probeCommand = "f=\(probeFile) && : > \"$f\" && rm -f \"$f\""
    static let probeTimeout: Duration = .seconds(30)

    /// bl-1: the probe failed: the environment, never the tests (nothing ran).
    static func environmentFailure(_ dir: URL, _ cause: String) -> String {
        tr("o pre-check não consegue gravar em \(dir.path) sob o perfil de sandbox (\(cause)): falha de ambiente, nenhum teste rodou",
           "the pre-check cannot write to \(dir.path) under the sandbox profile (\(cause)): an environment failure, no test ran")
    }

    static func run(bay: Bay, paddock: Paddock, rules: LandRules, baseCommit: String, runner: some BayCheckRunner,
                    host: some LoopHost, timeout: Duration = WorkLoop.defaultCheckTimeout, now: () -> Date) async -> BayPrecheck.Outcome {
        let repo = URL(fileURLWithPath: paddock.repoRoot)
        func out(_ args: [String], in dir: URL) async -> String? {
            guard let r = try? await host.laneGit(args, in: dir), r.status == 0 else { return nil }
            return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let head = await out(["rev-parse", "--verify", "\(bay.branch)^{commit}"], in: repo) else {
            return .failed(tr("a branch da baia \(bay.branch) não pôde ser lida", "the bay's branch \(bay.branch) could not be read"))
        }
        let dirty = !((await out(["status", "--porcelain", "--untracked-files=no"], in: URL(fileURLWithPath: bay.path))) ?? "").isEmpty
        let wt: Lane
        do { wt = try await LaneWorktree.createPrecheck(repoRoot: repo, base: baseCommit, bay: bay.id, host: host) }
        catch { return .failed(error.message) }
        let outcome = await body(wt.path, bay: bay, paddock: paddock, rules: rules, base: baseCommit, head: head, dirty: dirty,
                                 runner: runner, host: host, timeout: timeout, now: now)
        // always, a cancelled task included: detached, so its git is never the cancelled task's
        _ = await Task.detached { try? await LaneWorktree.remove(wt, host: host) }.value
        return outcome
    }

    private static func body(_ dir: URL, bay: Bay, paddock: Paddock, rules: LandRules, base: String, head: String, dirty: Bool,
                             runner: some BayCheckRunner, host: some LoopHost, timeout: Duration, now: () -> Date) async -> BayPrecheck.Outcome {
        let msg = tr("baia \(bay.name): pre-check", "bay \(bay.name): pre-check")
        let tree: String
        switch await BayMergeSim.apply(mode: rules.mode, in: dir, base: base, bayHead: head, message: msg, host: host) {
        case .nothing: return .empty
        case .conflict(let files): return .blocked(BayBlock(.conflito, detail: files))
        case .failed(let m): return .failed(m)
        case .applied(let t, _): tree = t
        }
        if Task.isCancelled { return .cancelled }
        let command: String
        switch await Self.command(rules, base: base, head: head, paddock: paddock, host: host) {
        case .success(let c): command = c
        case .failure(let e): return .failed(e.message)
        }
        // bl-1: a worktree the profile cannot write is the environment's failure (`.failed`: the bay back to `pronto`)
        if let cause = await runner.probeWrite(in: dir) {
            return Task.isCancelled ? .cancelled : .failed(environmentFailure(dir, cause))
        }
        if Task.isCancelled { return .cancelled }
        let r: ProcessResult
        do { r = try await runner.run(command: command, in: dir, timeout: timeout, priority: .landing) }
        catch {
            if Task.isCancelled { return .cancelled }
            if error.code == .timeout { return .blocked(BayBlock(.testes, detail: [tr("o teste passou do tempo (\(command))", "the test timed out (\(command))")])) }
            return .failed(error.message)
        }
        if Task.isCancelled { return .cancelled }
        guard r.status == 0 else { return .blocked(BayBlock(.testes, detail: [summary(r)])) }
        return .green(BayPrecheck(baseCommit: base, bayHead: head, treeHash: tree, mode: rules.mode, tests: command, at: now()),
                      uncommittedIgnored: dirty)
    }

    /// The effective test command: the base's `smoke`, the areas the changed files touch plus `smoke` (the harness's
    /// rule, `HarnessHook.turnEndCommand`; `rules.areas` when listed), or the one `command`.
    static func command(_ rules: LandRules, base: String, head: String, paddock: Paddock, host: some LoopHost) async -> Result<String, ProtocolError> {
        func bad(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }
        if case .command(let c) = rules.tests { return .success(c) }
        let config: ProjectWorkConfig
        switch await WorkConfigFile.config(base: base, dir: URL(fileURLWithPath: paddock.path)) {
        case .success(let c?): config = c
        case .success(nil): return .failure(bad(tr("sem collie-work.json na base", "no collie-work.json at the base")))
        case .failure(let e): return .failure(e)
        }
        guard let smoke = config.smoke else { return .failure(bad(tr("o collie-work.json da base não tem smoke", "the base's collie-work.json has no smoke"))) }
        guard rules.tests == .areas else { return .success(smoke) }
        var names = rules.areas ?? []
        if rules.areas == nil {
            guard let r = try? await host.laneGit(["diff", "--name-only", "\(base)..\(head)"], in: URL(fileURLWithPath: paddock.repoRoot)), r.status == 0 else {
                return .failure(bad(tr("os arquivos mudados não puderam ser lidos", "the changed files could not be read")))
            }
            let files = r.stdout.split(separator: "\n").map { $0.lowercased() }
            names = config.areas.keys.sorted().filter { a in files.contains { $0.split(separator: "/").contains(Substring(a)) } }
        }
        guard !names.isEmpty else { return .success(smoke) }
        return config.composeCheck(areas: names).mapError { bad($0.message) }
    }

    /// The last useful lines of the check's output, cleaned.
    static func summary(_ r: ProcessResult) -> String {
        let lines = (r.stdout + "\n" + r.stderr).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return HarnessHook.clean(lines.suffix(summaryLines).joined(separator: "\n"), 2000)
    }
}
