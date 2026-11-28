import Foundation
import CollieCore
import CollieProtocol

/// l4-3: what one pre-check said. The caller (l4-6) writes `Andar.precheck` only on `green` and keeps the one before
/// in every other case.
extension AndarPrecheck {
    enum Outcome: Sendable, Equatable {
        /// `uncommittedIgnored`: the andar's worktree had tracked changes not committed; they are not in the result.
        case green(AndarPrecheck, uncommittedIgnored: Bool)
        case blocked(AndarBlock)
        /// No commit of the andar over the base: nothing to land (not green, not a block; the andar goes back to `pronto`).
        case empty
        case cancelled
        /// git or the runner could not answer (no test result): nothing to record.
        case failed(String)
    }
}

/// l4-3: the seam the pre-check's test command runs through. `priority` is the `CheckGate`'s (`.landing` for a
/// pre-check: the plan's `.landPrecheck` does not exist, wave 3 made `landing` and `loop`).
protocol AndarCheckRunner: Sendable {
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult
}

/// The daemon's runner: a slot of the machine's `andares.maxChecks` gate at `priority`, then `exec` (l4-6 plugs the
/// sandboxed `RouterLoopHost.runCheck`). The wait for the slot is before `exec`: it never counts in `timeout`.
struct GatedCheckRunner: AndarCheckRunner {
    let gate: CheckGate
    let exec: @Sendable (String, URL, Duration) async throws(ProtocolError) -> ProcessResult
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        let exec = exec
        return try await gate.withSlot(priority) { () async throws(ProtocolError) -> ProcessResult in try await exec(command, dir, timeout) }
    }
}

/// l4-3: the pre-check of one andar against the paddock's base commit, in a temporary detached worktree of the daemon
/// (`LaneWorktree.createPrecheck`) that is always removed: the paddock's and the andar's worktrees are never touched.
enum AndarPrecheckRunner {
    static let summaryLines = 20

    static func run(andar: Andar, paddock: Paddock, rules: LandRules, baseCommit: String, runner: some AndarCheckRunner,
                    host: some LoopHost, timeout: Duration = WorkLoop.defaultCheckTimeout, now: () -> Date) async -> AndarPrecheck.Outcome {
        let repo = URL(fileURLWithPath: paddock.repoRoot)
        func out(_ args: [String], in dir: URL) async -> String? {
            guard let r = try? await host.laneGit(args, in: dir), r.status == 0 else { return nil }
            return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let head = await out(["rev-parse", "--verify", "\(andar.branch)^{commit}"], in: repo) else {
            return .failed(tr("a branch do andar \(andar.branch) não pôde ser lida", "the andar's branch \(andar.branch) could not be read"))
        }
        let dirty = !((await out(["status", "--porcelain", "--untracked-files=no"], in: URL(fileURLWithPath: andar.path))) ?? "").isEmpty
        let wt: Lane
        do { wt = try await LaneWorktree.createPrecheck(repoRoot: repo, base: baseCommit, andar: andar.id, host: host) }
        catch { return .failed(error.message) }
        let outcome = await body(wt.path, andar: andar, paddock: paddock, rules: rules, base: baseCommit, head: head, dirty: dirty,
                                 runner: runner, host: host, timeout: timeout, now: now)
        // always, a cancelled task included: detached, so its git is never the cancelled task's
        _ = await Task.detached { try? await LaneWorktree.remove(wt, host: host) }.value
        return outcome
    }

    private static func body(_ dir: URL, andar: Andar, paddock: Paddock, rules: LandRules, base: String, head: String, dirty: Bool,
                             runner: some AndarCheckRunner, host: some LoopHost, timeout: Duration, now: () -> Date) async -> AndarPrecheck.Outcome {
        let msg = tr("andar \(andar.name): pre-check", "andar \(andar.name): pre-check")
        let tree: String
        switch await AndarMergeSim.apply(mode: rules.mode, in: dir, base: base, andarHead: head, message: msg, host: host) {
        case .nothing: return .empty
        case .conflict(let files): return .blocked(AndarBlock(.conflito, detail: files))
        case .failed(let m): return .failed(m)
        case .applied(let t, _): tree = t
        }
        if Task.isCancelled { return .cancelled }
        let command: String
        switch await Self.command(rules, base: base, head: head, paddock: paddock, host: host) {
        case .success(let c): command = c
        case .failure(let e): return .failed(e.message)
        }
        let r: ProcessResult
        do { r = try await runner.run(command: command, in: dir, timeout: timeout, priority: .landing) }
        catch {
            if Task.isCancelled { return .cancelled }
            if error.code == .timeout { return .blocked(AndarBlock(.testes, detail: [tr("o teste passou do tempo (\(command))", "the test timed out (\(command))")])) }
            return .failed(error.message)
        }
        if Task.isCancelled { return .cancelled }
        guard r.status == 0 else { return .blocked(AndarBlock(.testes, detail: [summary(r)])) }
        return .green(AndarPrecheck(baseCommit: base, andarHead: head, treeHash: tree, mode: rules.mode, tests: command, at: now()),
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
