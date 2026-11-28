import Foundation
import CollieCore
import CollieProtocol

/// l4-2: the landing rule of an andar, `factory.land` of the `collie-work.json` committed at the paddock's HEAD (the
/// base the owner controls), never the andar's worktree nor its branch: a rule loosened inside an andar only counts once
/// it has landed (decision c48d2762). `baseCommit` is the sha read, so the pre-check runs against that same commit.
struct AndarLandConfig: Sendable, Equatable {
    /// nil: no `collie-work.json` at the base, or one without `factory.land` (validated landing off).
    var rules: LandRules?
    var baseCommit: String

    static func load(paddock: Paddock) async -> Result<AndarLandConfig, ProtocolError> {
        let dir = URL(fileURLWithPath: paddock.path)
        func bad(_ m: String) -> ProtocolError {
            ProtocolError(code: .invalidArgs, message: RerailText.clean(tr("collie-work.json do HEAD do cercado: ", "collie-work.json at the paddock's HEAD: ") + m, max: 300))
        }
        guard let r = try? await GitRunner.run(["rev-parse", "--verify", "HEAD^{commit}"], in: dir, timeout: .seconds(30)), r.status == 0 else {
            return .failure(bad(tr("o HEAD do cercado não pôde ser lido", "the paddock's HEAD could not be read")))
        }
        let head = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        switch await WorkConfigFile.config(base: head, dir: dir) {
        case .success(let c): return .success(AndarLandConfig(rules: c?.factory?.landing, baseCommit: head))
        case .failure(let e): return .failure(bad(e.message))
        }
    }
}

/// l4-4: the landing of an andar's validated pair on the paddock's base: in the paddock's andar slot
/// (`PaddockIntegrators.beginAndarLanding`), on a free tree, only when the base tip, the andar's head and the mode are
/// the pre-check's, by the same `AndarMergeSim.apply`, and kept only when the tree is the one the pre-check tested.
/// The gate is not run again (the tree hash is the proof); the andar's branch and worktree stay (the owner drops it).
enum AndarLand {
    enum Outcome: Sendable, Equatable {
        case landed(sha: String)
        /// The pair or the tree is not the pre-check's: nothing kept; run the pre-check again.
        case redo
        case blocked(AndarBlock)
        /// Decision: git failed without a conflict (or an internal refusal): its output, the paddock back at the base.
        case failed(String)
    }

    /// l4-5/l4-7: the gates in front of a pre-check and of the queue, in this order: `harness` (the paddock's effective
    /// harness, its pin, never the andar's, refuses the synthetic `collie andar land <name>` in `block` or `ask`: the land
    /// cannot ask) and `base-protegida`. `daemonRoot` is where the pins live (`config.paths.root`). nil: free.
    static func gates(andar: Andar, paddock: Paddock, rules: LandRules, daemonRoot: URL) async -> AndarBlock? {
        if let h = await paddockHarness(paddock, daemonRoot: daemonRoot) {
            // ponytail: an advisory verdict lets the land through with no note in the reply; add one when the card shows it
            switch HarnessMatcher.evaluate(command: "collie andar land \(andar.name)", config: h, root: paddock.path, cwd: paddock.path,
                                           checkPassed: { _ in false }) {
            case .block(let m, _), .ask(let m, _): return AndarBlock(.harness, detail: [HarnessHook.clean(m, 300)])
            case .advisory, .allow: break
            }
        }
        if rules.base == .protected { return AndarBlock(.baseProtegida, detail: [tr("esta base exige PR", "this base requires a PR")]) }
        return nil
    }

    /// l4-5: `a` becomes `bloqueado` by `b` (also from `bloqueado`: the new reason replaces the old one); its last green
    /// pre-check kept. false: the state does not allow it, nothing changed.
    @discardableResult
    static func block(_ b: AndarBlock, on a: inout Andar) -> Bool {
        guard a.state == .bloqueado || a.state.canGo(to: .bloqueado) else { return false }
        a.state = .bloqueado
        a.blockedReason = b
        return true
    }

    /// The harness the paddock's terminals apply (`harnessLoaded`, `harness explain`): HEAD's read against the paddock's
    /// pin (else the repository's), read only: the gate never moves a base.
    static func paddockHarness(_ p: Paddock, daemonRoot: URL) async -> HarnessConfig? {
        let dir = URL(fileURLWithPath: p.path)
        let head = await CommandRouter.harnessHead(root: dir)
        var pin = HarnessPin.load(HarnessPin.file(p.id.uuidString, daemonRoot: daemonRoot))
        if pin == nil, let repo = await HarnessPin.repoFile(root: dir, daemonRoot: daemonRoot) { pin = HarnessPin.load(repo) }
        return HarnessPin.effective(head.loaded, sha: head.sha, data: head.data, pin: pin).loaded.config?.harness
    }

    static func land(andar: Andar, paddock: Paddock, precheck: AndarPrecheck, rules: LandRules, daemonRoot: URL, integrators: PaddockIntegrators,
                     host: some LoopHost, wait: Duration = FieldLand.paddockWait, poll: Duration = .seconds(2),
                     now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
                     nap: @escaping @Sendable (Duration) async -> Void = { await WorkLoop.nap($0) }) async -> Outcome {
        guard rules.mode != .pr, precheck.mode != .pr else { return .failed("internal: mode pr does not land here") }
        if let b = await gates(andar: andar, paddock: paddock, rules: rules, daemonRoot: daemonRoot) { return .blocked(b) }
        let deadline = now() + wait
        // ponytail: polled, not a strict FIFO (two contenders behave the same); a queue of tickets if many ever wait
        while !(await integrators.beginAndarLanding(paddock: paddock.id)) {
            if now() >= deadline || Task.isCancelled {
                return .blocked(AndarBlock(.integradorOcupado, detail: [tr("outro andar está aterrissando no cercado", "another andar is landing in the paddock")]))
            }
            await nap(poll)
        }
        let out = await landing(andar: andar, paddock: paddock, precheck: precheck, rules: rules, host: host,
                                deadline: deadline, poll: poll, now: now, nap: nap)
        await integrators.endAndarLanding(paddock: paddock.id)
        return out
    }

    private static func landing(andar: Andar, paddock: Paddock, precheck: AndarPrecheck, rules: LandRules, host: some LoopHost,
                                deadline: ContinuousClock.Instant, poll: Duration,
                                now: @Sendable () -> ContinuousClock.Instant, nap: @Sendable (Duration) async -> Void) async -> Outcome {
        let dir = URL(fileURLWithPath: paddock.path), repo = URL(fileURLWithPath: paddock.repoRoot)
        func raw(_ args: [String], in d: URL = dir) async -> ProcessResult? { try? await host.laneGit(args, in: d) }
        func out(_ args: [String], in d: URL = dir) async -> String? {
            guard let r = await raw(args, in: d), r.status == 0 else { return nil }
            return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // the tree free, as `FieldLand.landing`: never stashed nor reset while it is the owner's
        while true {
            let st = await out(["--literal-pathspecs", "status", "--porcelain", "--untracked-files=no"])
            var block: AndarBlock?
            if st == nil { return .failed(tr("git status falhou no cercado", "git status failed in the paddock")) }
            if st?.isEmpty == false { block = AndarBlock(.baseSuja, detail: st?.split(separator: "\n").prefix(AndarMergeSim.maxFiles).map(String.init) ?? []) }
            else if let who = await host.othersWorking() { block = AndarBlock(.integradorOcupado, detail: [tr("'\(who)' está num turno no cercado", "'\(who)' is in a turn in the paddock")]) }
            guard let block else { break }
            if now() >= deadline || Task.isCancelled { return .blocked(block) }
            await nap(poll)
        }
        // the pair: anything not the pre-check's is a redo, nothing touched
        guard let branch = await out(["symbolic-ref", "-q", "--short", "HEAD"]) else {
            return .failed(tr("o HEAD do cercado não está numa branch", "the paddock's HEAD is not on a branch"))
        }
        let base = await out(["rev-parse", "--verify", "HEAD^{commit}"])
        let head = await out(["rev-parse", "--verify", "\(andar.branch)^{commit}"], in: repo)
        guard base == precheck.baseCommit, head == precheck.andarHead, rules.mode == precheck.mode else { return .redo }

        /// Back to the base: off a rebase's detached HEAD, a merge aborted, and a reset only of the commit this landing
        /// made (on a tree that was clean and nobody's): never anything else.
        func undo(made: String?) async {
            if rules.mode == .rebase {
                _ = await raw(["rebase", "--abort"])
                _ = await raw(["checkout", "-q", "-f", branch])
            }
            if await out(["rev-parse", "-q", "--verify", "MERGE_HEAD"]) != nil { _ = await raw(["merge", "--abort"]) }
            guard let h = await out(["rev-parse", "HEAD"]), h != precheck.baseCommit else { return }
            let parent = await out(["rev-parse", "--verify", "HEAD^"])
            if h == made || parent == precheck.baseCommit {
                _ = await raw(["reset", "-q", "--hard", precheck.baseCommit])
            }
        }
        let message = tr("andar \(andar.name): aterrissagem", "andar \(andar.name): landing")
        let tree: String, commit: String
        switch await AndarMergeSim.apply(mode: rules.mode, in: dir, base: precheck.baseCommit, andarHead: precheck.andarHead,
                                         message: message, host: host) {
        case .applied(let t, let c): tree = t; commit = c
        case .nothing: await undo(made: nil); return .redo
        case .conflict(let files): await undo(made: nil); return .blocked(AndarBlock(.conflito, detail: files))
        case .failed(let m): await undo(made: nil); return .failed(m)
        }
        guard tree == precheck.treeHash else { await undo(made: commit); return .redo }
        if rules.mode == .rebase {
            // the detached result becomes the paddock's branch, only if the branch is still at the base
            let moved = await raw(["update-ref", "refs/heads/\(branch)", commit, precheck.baseCommit])
            var back: ProcessResult?
            if moved?.status == 0 { back = await raw(["checkout", "-q", branch]) }
            guard back?.status == 0 else {
                await undo(made: commit)
                return .failed(HarnessHook.clean((back ?? moved)?.stderr ?? "git did not run", 300))
            }
        }
        return .landed(sha: commit)
    }
}

/// l4-4: pre-check, then land; a `.redo` (the base or the andar moved) runs the pre-check again at most `maxRedo` times
/// in a row, then `bloqueado(base-mudou)`. The count is this request's, never persisted. The rules are read again from
/// the base each round (a mode changed at the base counts). The andar stays `verificando` throughout; the caller (l4-6)
/// writes the state and the green pre-check from the outcome.
enum AndarLandFlow {
    enum Outcome: Sendable, Equatable {
        case landed(sha: String, precheck: AndarPrecheck)
        case blocked(AndarBlock)
        /// The pre-check ended without a green (empty, cancelled, failed): its own outcome.
        case precheck(AndarPrecheck.Outcome)
        case failed(String)
    }

    static let maxRedo = 2

    static func run(andar: Andar, paddock: Paddock, daemonRoot: URL, integrators: PaddockIntegrators, runner: some AndarCheckRunner, host: some LoopHost,
                    wait: Duration = FieldLand.paddockWait, poll: Duration = .seconds(2),
                    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
                    nap: @escaping @Sendable (Duration) async -> Void = { await WorkLoop.nap($0) },
                    date: () -> Date = { Date() }) async -> Outcome {
        for _ in 0...maxRedo {
            let config: AndarLandConfig
            switch await AndarLandConfig.load(paddock: paddock) {
            case .success(let c): config = c
            case .failure(let e): return .failed(e.message)
            }
            guard let rules = config.rules else { return .failed(tr("a base não tem factory.land", "the base has no factory.land")) }
            if let b = await AndarLand.gates(andar: andar, paddock: paddock, rules: rules, daemonRoot: daemonRoot) { return .blocked(b) }
            let p: AndarPrecheck
            switch await AndarPrecheckRunner.run(andar: andar, paddock: paddock, rules: rules, baseCommit: config.baseCommit,
                                                 runner: runner, host: host, now: date) {
            case .green(let g, _): p = g
            case .blocked(let b): return .blocked(b)
            case let other: return .precheck(other)
            }
            switch await AndarLand.land(andar: andar, paddock: paddock, precheck: p, rules: rules, daemonRoot: daemonRoot, integrators: integrators,
                                        host: host, wait: wait, poll: poll, now: now, nap: nap) {
            case .landed(let sha): return .landed(sha: sha, precheck: p)
            case .redo: continue
            case .blocked(let b): return .blocked(b)
            case .failed(let m): return .failed(m)
            }
        }
        return .blocked(AndarBlock(.baseMudou, detail: [tr("a base mudou \(maxRedo + 1) vezes durante o landing", "the base changed \(maxRedo + 1) times during the landing")]))
    }
}
