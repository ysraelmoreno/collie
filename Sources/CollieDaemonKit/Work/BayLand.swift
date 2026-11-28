import Foundation
import CollieCore
import CollieProtocol

/// l4-2: the landing rule of a bay, `factory.land` of the `collie-work.json` committed at the paddock's HEAD (the
/// base the owner controls), never the bay's worktree nor its branch: a rule loosened inside a bay only counts once
/// it has landed (decision c48d2762). `baseCommit` is the sha read, so the pre-check runs against that same commit.
struct BayLandConfig: Sendable, Equatable {
    /// nil: no `collie-work.json` at the base, or one without `factory.land` (validated landing off). r5-9: everything
    /// the landing reads from the file, the pin's hash included.
    var input: LandPinInput?
    var baseCommit: String
    var rules: LandRules? { input?.land }

    static func load(paddock: Paddock) async -> Result<BayLandConfig, ProtocolError> {
        let dir = URL(fileURLWithPath: paddock.path)
        func bad(_ m: String) -> ProtocolError {
            ProtocolError(code: .invalidArgs, message: RerailText.clean(tr("collie-work.json do HEAD do cercado: ", "collie-work.json at the paddock's HEAD: ") + m, max: 300))
        }
        guard let r = try? await GitRunner.run(["rev-parse", "--verify", "HEAD^{commit}"], in: dir, timeout: .seconds(30)), r.status == 0 else {
            return .failure(bad(tr("o HEAD do cercado não pôde ser lido", "the paddock's HEAD could not be read")))
        }
        let head = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        switch await WorkConfigFile.config(base: head, dir: dir) {
        case .success(let c): return .success(BayLandConfig(input: c.flatMap(LandPinInput.init), baseCommit: head))
        case .failure(let e): return .failure(bad(e.message))
        }
    }
}

/// l4-4: the landing of a bay's validated pair on the paddock's base: in the paddock's bay slot
/// (`PaddockIntegrators.beginBayLanding`) and, l4-8, in the paddock's integrator's turn, on a free tree, only when the base tip, the bay's head and the mode are
/// the pre-check's, by the same `BayMergeSim.apply`, and kept only when the tree is the one the pre-check tested.
/// The gate is not run again (the tree hash is the proof); the bay's branch and worktree stay (the owner drops it).
enum BayLand {
    enum Outcome: Sendable, Equatable {
        case landed(sha: String)
        /// The pair or the tree is not the pre-check's: nothing kept; run the pre-check again.
        case redo
        case blocked(BayBlock)
        /// Decision: git failed without a conflict (or an internal refusal): its output, the paddock back at the base.
        case failed(String)
    }

    /// l4-5/l4-7: the gates in front of a pre-check and of the queue, in this order: `harness` (the paddock's effective
    /// harness, its pin, never the bay's, refuses the synthetic `collie bay land <name>` in `block` or `ask`: the land
    /// cannot ask) and `base-protegida`. `daemonRoot` is where the pins live (`config.paths.root`). nil: free.
    static func gates(bay: Bay, paddock: Paddock, rules: LandRules, daemonRoot: URL) async -> BayBlock? {
        if let h = await paddockHarness(paddock, daemonRoot: daemonRoot) {
            // ponytail: an advisory verdict lets the land through with no note in the reply; add one when the card shows it
            switch HarnessMatcher.evaluate(command: "collie bay land \(bay.name)", config: h, root: paddock.path, cwd: paddock.path,
                                           checkPassed: { _ in false }) {
            case .block(let m, _), .ask(let m, _): return BayBlock(.harness, detail: [HarnessHook.clean(m, 300)])
            case .advisory, .allow: break
            }
        }
        if rules.base == .protected { return BayBlock(.baseProtegida, detail: [tr("esta base exige PR", "this base requires a PR")]) }
        return nil
    }

    /// l4-5: `a` becomes `bloqueado` by `b` (also from `bloqueado`: the new reason replaces the old one); its last green
    /// pre-check kept. false: the state does not allow it, nothing changed.
    @discardableResult
    static func block(_ b: BayBlock, on a: inout Bay) -> Bool {
        guard a.state == .bloqueado || a.state.canGo(to: .bloqueado) else { return false }
        a.state = .bloqueado
        a.blockedReason = b
        a.decision = nil   // r5-4: a blocked bay has no card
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

    /// l4-9: `busy`, who blocks the paddock's tree (nil: `host.othersWorking()`); the owner's land passes the fields'
    /// look (`CommandRouter.fieldPaddockBusy`), which leaves out the paddock's Shepherd while it only waits. `run`: the
    /// daemon's run that writes the marker (`BayLandMarker.daemon`), so its own start repair skips a live landing.
    /// l4-12: `keepMarker`, the marker stays when the landing returns: the caller removes it once the bay's final state is
    /// on disk (the router's `settle`), so a daemon dying in between finds it at its start.
    static func land(bay: Bay, paddock: Paddock, precheck: BayPrecheck, rules: LandRules, daemonRoot: URL, integrators: PaddockIntegrators,
                     host: some LoopHost, paddockHost: (any LoopHost)? = nil, busy: (@Sendable () async -> String?)? = nil, run: UUID? = nil,
                     keepMarker: Bool = false,
                     wait: Duration = FieldLand.paddockWait, poll: Duration = .seconds(2),
                     now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
                     nap: @escaping @Sendable (Duration) async -> Void = { await WorkLoop.nap($0) }) async -> Outcome {
        guard rules.mode != .pr, precheck.mode != .pr else { return .failed("internal: mode pr does not land here") }
        if let b = await gates(bay: bay, paddock: paddock, rules: rules, daemonRoot: daemonRoot) { return .blocked(b) }
        let deadline = now() + wait
        // ponytail: polled, not a strict FIFO (two contenders behave the same); a queue of tickets if many ever wait
        while !(await integrators.beginBayLanding(paddock: paddock.id)) {
            if now() >= deadline || Task.isCancelled {
                return .blocked(BayBlock(.integradorOcupado, detail: [tr("outra baia está aterrissando no cercado", "another bay is landing in the paddock")]))
            }
            await nap(poll)
        }
        let dir = URL(fileURLWithPath: paddock.path)
        // `paddockHost`: the one the integrator keeps if this landing makes it (the paddock's, its Shepherd the starter),
        // never `host`, whose starter (the owner's land: a fresh id) would make the fields and the loop see their own
        // Shepherd as someone else in a turn. The landing's checks run on `host`, passed to `landing`.
        let own = paddockHost ?? host
        let integrator = await integrators.landingIntegrator(paddock: paddock.id) { LaneIntegrator(host: own, dir: dir) }
        let busy = busy ?? { await host.othersWorking() }
        // l4-8: in the paddock's integrator, the queue of its fields and its loop: the tree's checks and the apply in one
        // turn, no other merge between them. l4-9: the wait for a free tree is outside the turn; in it, one look, and a
        // busy tree gives the turn back (the field or loop queued behind may be what the Shepherd waits on) and waits again.
        func attempt() async -> Outcome {
            while true {
                if let o = await waitFree(dir: dir, host: host, busy: busy, deadline: deadline, poll: poll, now: now, nap: nap) { return o }
                let turn = await integrator.exclusive { () async -> Turn in
                    if let o = await treeBusy(dir: dir, host: host, busy: busy) {
                        if case .blocked(let b) = o, b.kind == .integradorOcupado { return .busy(b) }
                        return .done(o)   // l4-10: a dirty tree (or git failing) ends it now
                    }
                    return .done(await landing(bay: bay, paddock: paddock, precheck: precheck, rules: rules, daemonRoot: daemonRoot, host: host, run: run,
                                               keepMarker: keepMarker))
                }
                switch turn {
                case .done(let o): return o
                case .busy(let b):
                    if now() >= deadline || Task.isCancelled { return .blocked(b) }
                    await nap(poll)
                }
            }
        }
        let out = await attempt()
        await integrators.endBayLanding(paddock: paddock.id)
        return out
    }

    /// One turn of the integrator: landed (or not), or the tree busy at its look (the turn given back).
    private enum Turn: Sendable { case done(Outcome), busy(BayBlock) }

    /// The tree free, as `FieldLand.landing`: never stashed nor reset while it is the owner's. nil: free; `.blocked`:
    /// someone in a turn (`integrador-ocupado`: wait) or, with no one, dirty (`base-suja`: final); `.failed`: git could not tell.
    /// l4-10: who works is asked first, so a tree dirty by someone's turn in it waits for the turn as before.
    private static func treeBusy(dir: URL, host: some LoopHost, busy: @Sendable () async -> String?) async -> Outcome? {
        if let who = await busy() { return .blocked(BayBlock(.integradorOcupado, detail: [tr("'\(who)' está num turno no cercado", "'\(who)' is in a turn in the paddock")])) }
        guard let r = try? await host.laneGit(["--literal-pathspecs", "status", "--porcelain", "--untracked-files=no"], in: dir), r.status == 0 else {
            return .failed(tr("git status falhou no cercado", "git status failed in the paddock"))
        }
        let st = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !st.isEmpty { return .blocked(BayBlock(.baseSuja, detail: st.split(separator: "\n").prefix(BayMergeSim.maxFiles).map(String.init))) }
        return nil
    }

    /// Off the integrator's turn: waits for a free tree up to `deadline`. nil: free now.
    private static func waitFree(dir: URL, host: some LoopHost, busy: @Sendable () async -> String?, deadline: ContinuousClock.Instant, poll: Duration,
                                 now: @Sendable () -> ContinuousClock.Instant, nap: @Sendable (Duration) async -> Void) async -> Outcome? {
        while let o = await treeBusy(dir: dir, host: host, busy: busy) {
            guard case .blocked(let b) = o, b.kind == .integradorOcupado, now() < deadline, !Task.isCancelled else { return o }
            await nap(poll)
        }
        return nil
    }

    private static func landing(bay: Bay, paddock: Paddock, precheck: BayPrecheck, rules: LandRules, daemonRoot: URL, host: some LoopHost,
                                run: UUID?, keepMarker: Bool) async -> Outcome {
        let dir = URL(fileURLWithPath: paddock.path), repo = URL(fileURLWithPath: paddock.repoRoot)
        func raw(_ args: [String], in d: URL = dir) async -> ProcessResult? { try? await host.laneGit(args, in: d) }
        func out(_ args: [String], in d: URL = dir) async -> String? {
            guard let r = await raw(args, in: d), r.status == 0 else { return nil }
            return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // the pair: anything not the pre-check's is a redo, nothing touched
        guard let branch = await out(["symbolic-ref", "-q", "--short", "HEAD"]) else {
            return .failed(tr("o HEAD do cercado não está numa branch", "the paddock's HEAD is not on a branch"))
        }
        let base = await out(["rev-parse", "--verify", "HEAD^{commit}"])
        let head = await out(["rev-parse", "--verify", "\(bay.branch)^{commit}"], in: repo)
        guard base == precheck.baseCommit, head == precheck.bayHead, rules.mode == precheck.mode else { return .redo }

        // l4-8: marked before the tree is touched, so a daemon that dies mid-way finds it at its start (`BayLandMarker.repair`)
        var marker = BayLandMarker(bay: bay.id, paddockPath: paddock.path, branch: branch, baseCommit: precheck.baseCommit,
                                     bayHead: precheck.bayHead, made: nil, daemon: run, tree: precheck.treeHash)
        guard marker.save(daemonRoot: daemonRoot) else {
            return .failed(tr("o marcador do landing não pôde ser gravado", "the landing's marker could not be written"))
        }
        defer { if !keepMarker { BayLandMarker.remove(bay.id, daemonRoot: daemonRoot) } }
        func undo(made: String?) async {
            await BayLand.undo(made: made, branch: branch, base: precheck.baseCommit, bayHead: precheck.bayHead, in: dir, host: host)
        }
        let message = tr("baia \(bay.name): aterrissagem", "bay \(bay.name): landing")
        let tree: String, commit: String
        switch await BayMergeSim.apply(mode: rules.mode, in: dir, base: precheck.baseCommit, bayHead: precheck.bayHead,
                                         message: message, host: host) {
        case .applied(let t, let c):
            tree = t; commit = c
            marker.made = c
            _ = marker.save(daemonRoot: daemonRoot)   // ponytail: unsaved, a crash now leaves `made` unknown: the repair blocks instead
        case .nothing: await undo(made: nil); return .redo
        case .conflict(let files): await undo(made: nil); return .blocked(BayBlock(.conflito, detail: files))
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

    /// l4-8: back to the base after a landing that did not keep its result, touching only what this landing did: a merge
    /// or rebase in progress aborted; off a detached HEAD (`checkout <branch>`) only when it is one this landing leaves
    /// (the base, the bay's head, `made`); a `reset --hard <base>` only when the branch's tip is `made`, the commit
    /// this landing's apply created. Never a reset without `made`: a commit on the base that is not this landing's (a
    /// field's, the owner's) stays.
    static func undo(made: String?, branch: String, base: String, bayHead: String, in dir: URL, host: some LoopHost) async {
        func raw(_ args: [String]) async -> ProcessResult? { try? await host.laneGit(args, in: dir) }
        func out(_ args: [String]) async -> String? {
            guard let r = await raw(args), r.status == 0 else { return nil }
            return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let g = await out(["rev-parse", "--absolute-git-dir"]), BayLandMarker.inProgress(gitDir: g) { _ = await raw(["rebase", "--abort"]) }
        if await out(["rev-parse", "-q", "--verify", "MERGE_HEAD"]) != nil { _ = await raw(["merge", "--abort"]) }
        guard var h = await out(["rev-parse", "HEAD"]) else { return }
        if await out(["symbolic-ref", "-q", "--short", "HEAD"]) == nil {
            guard ([base, bayHead] + (made.map { [$0] } ?? [])).contains(h) else { return }
            _ = await raw(["checkout", "-q", branch])
            guard let back = await out(["rev-parse", "HEAD"]) else { return }
            h = back
        }
        guard let made, h == made, made != base, await out(["symbolic-ref", "-q", "--short", "HEAD"]) == branch else { return }
        _ = await raw(["reset", "-q", "--hard", base])
    }
}

/// l4-8: a bay's landing in progress in the paddock's tree, `<daemon root>/bay-landing/<bay id>.json` (0600):
/// written before the tree is touched, removed once the landing kept or undid its result (l4-12: the router's, only once the
/// bay's final state is on disk). One found at the daemon's
/// start is a landing cut off mid-way: `repair` brings the paddock back to its branch when that is safe, else leaves the
/// tree alone and the bay `bloqueado` (`stuck`).
struct BayLandMarker: Codable, Sendable, Equatable {
    var bay: UUID
    /// The paddock's worktree, where the landing ran.
    var paddockPath: String
    var branch: String, baseCommit: String, bayHead: String
    /// The commit the apply created, once it did.
    var made: String?
    /// l4-9: the daemon's run that is landing (`CommandRouter.bayRun`): its own start repair leaves it alone.
    var daemon: UUID? = nil
    /// l4-12: the tree the pre-check tested (`BayPrecheck.treeHash`): the repair keeps a `made` whose tree is this one.
    var tree: String? = nil
    fileprivate enum CodingKeys: String, CodingKey { case bay, paddockPath, branch, baseCommit, bayHead, made, daemon, tree }

    /// l4-12: what the start repair did with a marker.
    enum Repaired: Sendable, Equatable {
        /// The paddock back on its branch, nothing undone.
        case back
        /// l4-18: `made` was the branch's unproven tip and the repair reset the branch to `baseCommit` (the owner is told).
        case undone
        /// `made` is the branch's tip and its tree the pre-check's: the landing happened, the bay is `aterrissado`.
        case landed(String)
        /// Final (l4-15): the repair will never be able to undo it (`base-andou`, an alien operation, a stuck tree).
        case blocked(BayBlock)
        /// l4-15: `made` on the base and the undo failed for a passing reason (a dirty tree, a checkout or reset that
        /// failed): the marker always stays, so a later start undoes it once the tree allows.
        case retry(BayBlock)
    }

    static func dir(daemonRoot: URL) -> URL { daemonRoot.appendingPathComponent("bay-landing") }
    static func file(_ bay: UUID, daemonRoot: URL) -> URL { dir(daemonRoot: daemonRoot).appendingPathComponent("\(bay.uuidString).json") }
    /// b1: the folders read, `dir` first, then the one from before the rename (`BayLegacy.legacyDirs`); written: `dir` only.
    static func dirs(daemonRoot: URL) -> [URL] { BayLegacy.dirs(daemonRoot, dir(daemonRoot: daemonRoot).lastPathComponent) }

    func save(daemonRoot: URL) -> Bool {
        let fm = FileManager.default, d = Self.dir(daemonRoot: daemonRoot), f = Self.file(bay, daemonRoot: daemonRoot)
        guard (try? fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              let data = try? JSONEncoder().encode(self) else { return false }
        return fm.createFile(atPath: f.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    /// b1: from both folders.
    static func remove(_ bay: UUID, daemonRoot: URL) {
        for d in dirs(daemonRoot: daemonRoot) { try? FileManager.default.removeItem(at: d.appendingPathComponent("\(bay.uuidString).json")) }
    }

    /// l4-18: the marker of `bay`, nil when there is none or it does not decode. b1: the new folder first, then the old one.
    static func load(_ bay: UUID, daemonRoot: URL) -> BayLandMarker? {
        dirs(daemonRoot: daemonRoot).lazy.compactMap { d in
            (try? Data(contentsOf: d.appendingPathComponent("\(bay.uuidString).json"))).flatMap { try? JSONDecoder().decode(BayLandMarker.self, from: $0) }
        }.first
    }

    /// A rebase stopped in the worktree whose git dir is `gitDir`.
    static func inProgress(gitDir: String) -> Bool {
        ["rebase-merge", "rebase-apply"].contains { FileManager.default.fileExists(atPath: URL(fileURLWithPath: gitDir).appendingPathComponent($0).path) }
    }

    /// The bay's block after a landing cut off on a tree the repair would not touch.
    static var stuck: BayBlock {
        BayBlock(.integradorOcupado, detail: [tr("o cercado ficou no meio de um landing: veja `git status` no cercado",
                                                   "the paddock was left mid-landing: see `git status` in the paddock")])
    }

    /// l4-9: the bay's block when the paddock has a rebase or a merge that is not this landing's (the owner's own).
    static var alien: BayBlock {
        BayBlock(.integradorOcupado, detail: [tr("o cercado tem uma operação git que não é do Collie: veja `git status`",
                                                   "the paddock has a git operation that is not Collie's: see `git status`")])
    }

    /// At the daemon's start, each marker: a rebase or merge in progress aborted only when it is this landing's (l4-9: a
    /// rebase onto `baseCommit` from `bayHead` or `baseCommit`, a merge of `bayHead`; any other is `alien`, nothing
    /// touched); then `checkout <branch>` only on a clean tree whose HEAD is one of the marker's commits; else nothing
    /// touched and its bay returned with its block. l4-11: a branch whose tip is `made` (the tree guard may not have run)
    /// is then reset to `baseCommit`; one built on `made`, or an undo that cannot run, is `land-interrompido`, untouched.
    /// l4-12: a tip at `made` whose tree is the marker's `tree` is kept (`.landed`, no undo). `persist` gets every result
    /// (an empty list too) and writes the bays' states; only once it returns true are the markers removed, and never a
    /// `land-interrompido` one (it stays until the owner resolves it). An unreadable marker is removed; each is told in
    /// `log`; a live one (`live`: this daemon's own landing, or a bay already blocked by it) is left as it is.
    /// l4-13: one whose bay is already `aterrissado` (`settled`) has nothing to undo: removed once `persist` returns
    /// true, the paddock's tree and HEAD untouched (no git at all). l4-14: a block is logged with its reason before
    /// `persist`, so one the bay cannot take (the router's orphans) is told to the owner before its marker goes.
    /// l4-15: `dropped`, a bay `descartado` (or gone): the land ended before the drop, so a detached HEAD is the owner's
    /// and is checked out only when there is an undo to run; a `made` proven by its tree is kept with no checkout either.
    /// l4-16: an alien operation, or a paddock whose git does not answer, with the tip at `made` is a `retry` (marker kept).
    /// l4-18: an undo that ran is `.undone` (the router warns of it); a dropped bay's paddock gone for good is final.
    @discardableResult
    static func repair(daemonRoot: URL, live: (BayLandMarker) -> Bool = { _ in false }, settled: (BayLandMarker) -> Bool = { _ in false },
                       dropped: (BayLandMarker) -> Bool = { _ in false },
                       log: (String) -> Void = { FileHandle.standardError.write(Data("collied: \($0)\n".utf8)) },
                       git: @Sendable ([String], URL) async -> ProcessResult? = { try? await RouterLoopHost.loopGit($0, in: $1, profile: nil) },
                       persist: @Sendable ([(bay: UUID, result: Repaired)]) async -> Bool = { _ in true }) async -> [(bay: UUID, block: BayBlock)] {
        // b1: a marker left in the old folder is repaired the same, and removed from there
        let files = dirs(daemonRoot: daemonRoot).flatMap { d in
            ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
        }
        var found: [(bay: UUID, result: Repaired)] = [], done: [URL] = []
        for f in files where f.pathExtension == "json" {
            guard let m = (try? Data(contentsOf: f)).flatMap({ try? JSONDecoder().decode(BayLandMarker.self, from: $0) }) else {
                try? FileManager.default.removeItem(at: f)
                log("bay landing marker \(f.lastPathComponent) unreadable: removed"); continue
            }
            if live(m) { continue }
            if settled(m) { log("bay \(m.bay.uuidString): landing marker of a final bay; removed, paddock untouched"); done.append(f); continue }
            let r = await m.repaired(git: git, dropped: dropped(m))
            found.append((m.bay, r))
            switch r {
            case .back: log("bay \(m.bay.uuidString): landing cut off; paddock back on \(m.branch)"); done.append(f)
            case .undone: log("bay \(m.bay.uuidString): landing cut off; \(m.branch) reset to \(m.baseCommit.prefix(12))"); done.append(f)
            case .landed(let sha): log("bay \(m.bay.uuidString): landing cut off after it landed at \(sha.prefix(12)); kept"); done.append(f)
            case .blocked(let b):
                log("bay \(m.bay.uuidString): landing cut off; paddock left as is: \(b.message) (see git status in \(m.paddockPath))")
                if b.kind != .landInterrompido { done.append(f) }
            case .retry(let b):
                log("bay \(m.bay.uuidString): landing cut off; undo put off, marker kept: \(b.message) (see git status in \(m.paddockPath))")
            }
        }
        guard await persist(found) else { return blocks(found) }
        for f in done { try? FileManager.default.removeItem(at: f) }
        return blocks(found)
    }

    private static func blocks(_ found: [(bay: UUID, result: Repaired)]) -> [(bay: UUID, block: BayBlock)] {
        found.compactMap { f -> (bay: UUID, block: BayBlock)? in
            switch f.result {
            case .blocked(let b), .retry(let b): return (f.bay, b)
            case .back, .undone, .landed: return nil
            }
        }
    }

    /// The paddock back on its branch (at `baseCommit` if `made` was its unproven tip), `made` kept as landed, or the
    /// bay's block, the tree left as it is.
    private func repaired(git: @Sendable ([String], URL) async -> ProcessResult?, dropped: Bool) async -> Repaired {
        let d = URL(fileURLWithPath: paddockPath)
        func out(_ args: [String]) async -> String? {
            guard let r = await git(args, d), r.status == 0 else { return nil }
            return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // l4-16: an alien operation or a paddock git cannot read stops the repair; with the tip at `made` (or unknown:
        // the paddock unreadable) the undo may still run once it clears, so the marker stays (`.retry`); with nothing to
        // undo a dropped bay's marker just goes (no warning), a live one's is blocked as before.
        func tipAtMade() async -> Bool? {
            guard let made, made != baseCommit else { return false }
            return await out(["rev-parse", "-q", "--verify", "refs/heads/\(branch)^{commit}"]).map { $0 == made }
        }
        func halted(_ code: String, _ why: String, else final: BayBlock) async -> Repaired {
            if await tipAtMade() != false { return .retry(interrupted("\(code): \(why)")) }
            return dropped ? .back : .blocked(final)
        }
        guard let g = await out(["rev-parse", "--absolute-git-dir"]) else {
            // l4-18: a dropped bay's paddock removed for good: no start will ever undo it, so the marker goes (with a warning)
            if dropped, let made, made != baseCommit, !FileManager.default.fileExists(atPath: paddockPath) {
                return .blocked(interrupted("cercado-removido: " + tr("o cercado não existe mais", "the paddock no longer exists")))
            }
            return await halted("cercado-indisponivel", tr("o git do cercado não respondeu", "the paddock's git did not answer"), else: Self.stuck)
        }
        func read(_ name: String) -> String? {
            (try? String(contentsOf: URL(fileURLWithPath: g).appendingPathComponent(name), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let rebase = ["rebase-merge", "rebase-apply"].first { FileManager.default.fileExists(atPath: URL(fileURLWithPath: g).appendingPathComponent($0).path) }
        let mergeHead = await out(["rev-parse", "-q", "--verify", "MERGE_HEAD"])
        // l4-9: only this landing's operation is aborted: the owner's own rebase or merge (its resolutions) stays
        let alienRebase = rebase.map { r in read("\(r)/onto") != baseCommit || !([bayHead, baseCommit].contains { $0 == read("\(r)/orig-head") }) } ?? false
        if alienRebase || (mergeHead.map { $0 != bayHead } ?? false) {
            return await halted("operacao-alheia", tr("operação git do dono em curso", "the owner's git operation in progress"), else: Self.alien)
        }
        if rebase != nil { _ = await git(["rebase", "--abort"], d) }
        if mergeHead != nil { _ = await git(["merge", "--abort"], d) }
        // l4-11: `made` on the branch is a commit the tree guard may never have checked: undone as `BayLand.undo`, or blocked
        let tip = await out(["rev-parse", "-q", "--verify", "refs/heads/\(branch)^{commit}"])
        let onBase: Bool
        if let made, made != baseCommit, let tip {
            if tip != made, await git(["merge-base", "--is-ancestor", made, tip], d)?.status == 0 {
                return .blocked(interrupted("base-andou: " + tr("a base andou depois dele", "the base moved on after it")))   // someone built on it: never reset
            }
            onBase = tip == made
        } else { onBase = false }
        // l4-15: a dropped bay's repair with nothing to undo runs no checkout (the owner's HEAD stays where it is)
        if dropped, !onBase { return .back }
        if dropped, onBase, let made, let tree, await out(["rev-parse", "--verify", "\(made)^{tree}"]) == tree { return .landed(made) }
        guard await out(["--literal-pathspecs", "status", "--porcelain", "--untracked-files=no"]) == "",
              let h = await out(["rev-parse", "HEAD"]), ([baseCommit, bayHead] + (made.map { [$0] } ?? [])).contains(h) else {
            return onBase ? .retry(interrupted("arvore-suja: " + tr("a árvore do cercado não está limpa", "the paddock's tree is not clean"))) : .blocked(Self.stuck)
        }
        if await out(["symbolic-ref", "-q", "--short", "HEAD"]) != branch {
            guard await git(["checkout", "-q", branch], d)?.status == 0 else {
                return onBase ? .retry(interrupted("checkout-falhou: " + tr("o checkout da branch falhou", "the branch's checkout failed"))) : .blocked(Self.stuck)
            }
        }
        guard onBase, let made else { return .back }
        // l4-12: the tree guard's proof, made again: `made`'s tree is the pre-check's, so the landing is kept, not undone
        if let tree, await out(["rev-parse", "--verify", "\(made)^{tree}"]) == tree,
           await out(["rev-parse", "HEAD"]) == made, await out(["symbolic-ref", "-q", "--short", "HEAD"]) == branch {
            return .landed(made)
        }
        // only while HEAD and the branch are still `made` (the checkout above put HEAD on the branch)
        guard await out(["rev-parse", "HEAD"]) == made, await out(["symbolic-ref", "-q", "--short", "HEAD"]) == branch,
              await git(["reset", "-q", "--hard", baseCommit], d)?.status == 0, await out(["rev-parse", "HEAD"]) == baseCommit else {
            return .retry(interrupted("reset-falhou: " + tr("o reset para a base falhou", "the reset to the base failed")))
        }
        return .undone
    }

    /// l4-11: the block when `made` is on the base and the repair did not undo it.
    private func interrupted(_ why: String) -> BayBlock {
        BayBlock(.landInterrompido, detail: ["\(why) (\(made.map { String($0.prefix(12)) } ?? "?"))"])
    }
}

/// b1: a marker written before the rename (the old keys, `BayLegacy.legacyKeys`) still decodes; it is written with the new keys.
extension BayLandMarker {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        bay = try BayLegacy.decode(UUID.self, c, .bay, d) ?? c.decode(UUID.self, forKey: .bay)
        paddockPath = try c.decode(String.self, forKey: .paddockPath); branch = try c.decode(String.self, forKey: .branch)
        baseCommit = try c.decode(String.self, forKey: .baseCommit)
        bayHead = try BayLegacy.decode(String.self, c, .bayHead, d) ?? c.decode(String.self, forKey: .bayHead)
        made = try c.decodeIfPresent(String.self, forKey: .made); daemon = try c.decodeIfPresent(UUID.self, forKey: .daemon)
        tree = try c.decodeIfPresent(String.self, forKey: .tree)
    }
}

/// l4-18: the warnings of landing markers whose bay is gone, `<daemon root>/bay-warnings/<bay id>.json` (0600): one
/// file per bay, so a warning is replaced, never repeated. Written before the marker goes; it stays (in the snapshot's
/// `bayWarnings`) until its repair ends without one, or the owner deletes the file.
extension BayOrphanWarning {
    static func dir(daemonRoot: URL) -> URL { daemonRoot.appendingPathComponent("bay-warnings") }
    static func file(_ bay: UUID, daemonRoot: URL) -> URL { dir(daemonRoot: daemonRoot).appendingPathComponent("\(bay.uuidString).json") }
    /// b1: the folders read, `dir` first, then the one from before the rename; written: `dir` only.
    static func dirs(daemonRoot: URL) -> [URL] { BayLegacy.dirs(daemonRoot, dir(daemonRoot: daemonRoot).lastPathComponent) }

    func save(daemonRoot: URL) -> Bool {
        let fm = FileManager.default, d = Self.dir(daemonRoot: daemonRoot)
        guard (try? fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              let data = try? JSONEncoder().encode(self) else { return false }
        return fm.createFile(atPath: Self.file(bayId, daemonRoot: daemonRoot).path, contents: data, attributes: [.posixPermissions: 0o600])
    }
    static func load(_ bay: UUID, daemonRoot: URL) -> BayOrphanWarning? {
        dirs(daemonRoot: daemonRoot).lazy.compactMap { d in
            (try? Data(contentsOf: d.appendingPathComponent("\(bay.uuidString).json"))).flatMap { try? JSONDecoder().decode(BayOrphanWarning.self, from: $0) }
        }.first
    }
    /// b1: from both folders.
    static func remove(_ bay: UUID, daemonRoot: URL) {
        for d in dirs(daemonRoot: daemonRoot) { try? FileManager.default.removeItem(at: d.appendingPathComponent("\(bay.uuidString).json")) }
    }
    /// Every readable warning, by bay id. b1: both folders; one bay in both is the new folder's.
    static func all(daemonRoot: URL) -> [BayOrphanWarning] {
        var seen = Set<UUID>()
        return dirs(daemonRoot: daemonRoot).flatMap { d in
            ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
                .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(BayOrphanWarning.self, from: $0) } }
        }.filter { seen.insert($0.bayId).inserted }
    }
}

/// l4-4: pre-check, then land; a `.redo` (the base or the bay moved) runs the pre-check again at most `maxRedo` times
/// in a row, then `bloqueado(base-mudou)`. The count is this request's, never persisted. The rules are read again from
/// the base each round (a mode changed at the base counts). The bay stays `verificando` throughout; the caller (l4-6)
/// writes the state and the green pre-check from the outcome.
enum BayLandFlow {
    enum Outcome: Sendable, Equatable {
        case landed(sha: String, precheck: BayPrecheck)
        case blocked(BayBlock)
        /// The pre-check ended without a green (empty, cancelled, failed): its own outcome.
        case precheck(BayPrecheck.Outcome)
        case failed(String)
        /// r5-4: the risk asked the owner: the card to keep, the green pre-check it judged.
        case ask(BayDecision, precheck: BayPrecheck)
    }

    static let maxRedo = 2

    /// One round's pre-check: the rules read again from the base, the gates, the pre-check; green, or how the flow ends.
    private enum Round { case green(LandPinInput, BayPrecheck), end(Outcome) }

    private static func round(bay: Bay, paddock: Paddock, daemonRoot: URL, runner: some BayCheckRunner, host: some LoopHost,
                              date: () -> Date) async -> Round {
        let config: BayLandConfig
        switch await BayLandConfig.load(paddock: paddock) {
        case .success(let c): config = c
        case .failure(let e): return .end(.failed(e.message))
        }
        guard let input = config.input else { return .end(.failed(tr("a base não tem factory.land", "the base has no factory.land"))) }
        let rules = input.land
        if let b = await BayLand.gates(bay: bay, paddock: paddock, rules: rules, daemonRoot: daemonRoot) { return .end(.blocked(b)) }
        switch await BayPrecheckRunner.run(bay: bay, paddock: paddock, rules: rules, baseCommit: config.baseCommit,
                                             runner: runner, host: host, now: date) {
        case .green(let g, _): return .green(input, g)
        case .blocked(let b): return .end(.blocked(b))
        case let other: return .end(.precheck(other))
        }
    }

    /// r5-5: the bay got a commit after its card was shown.
    static var headChanged: String { tr("a baia mudou depois da pergunta: peça de novo", "the bay changed after the question: ask again") }

    static var baseChanged: BayBlock {
        BayBlock(.baseMudou, detail: [tr("a base mudou \(maxRedo + 1) vezes durante o landing", "the base changed \(maxRedo + 1) times during the landing")])
    }

    static func run(bay: Bay, paddock: Paddock, daemonRoot: URL, integrators: PaddockIntegrators, runner: some BayCheckRunner, host: some LoopHost,
                    paddockHost: (any LoopHost)? = nil, busy: (@Sendable () async -> String?)? = nil, run: UUID? = nil, keepMarker: Bool = false,
                    wait: Duration = FieldLand.paddockWait, poll: Duration = .seconds(2),
                    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
                    nap: @escaping @Sendable (Duration) async -> Void = { await WorkLoop.nap($0) },
                    date: () -> Date = { Date() }, head: String? = nil) async -> Outcome {
        for _ in 0...maxRedo {
            let rules: LandRules, p: BayPrecheck
            switch await round(bay: bay, paddock: paddock, daemonRoot: daemonRoot, runner: runner, host: host, date: date) {
            case .green(let r, let g): rules = r.land; p = g
            case .end(let o): return o
            }
            // r5-5: the owner's "yes" counts for the head it was shown; a newer one is never landed by it
            if let head, p.bayHead != head { return .failed(headChanged) }
            switch await BayLand.land(bay: bay, paddock: paddock, precheck: p, rules: rules, daemonRoot: daemonRoot, integrators: integrators,
                                        host: host, paddockHost: paddockHost, busy: busy, run: run, keepMarker: keepMarker, wait: wait, poll: poll, now: now, nap: nap) {
            case .landed(let sha): return .landed(sha: sha, precheck: p)
            case .redo: continue
            case .blocked(let b): return .blocked(b)
            case .failed(let m): return .failed(m)
            }
        }
        return .blocked(baseChanged)
    }

    /// r5-4: the decision after a green pre-check `precheck` (the Shepherd's `bay.land`): the diff's stats, the rule's
    /// risk, the curator only when the rule alone says `auto` (it can only raise it), then `.auto` lands (a redo runs the
    /// pre-check and the whole decision again, at most `maxRedo` times, then `base-mudou`) and `.ask` is the owner's card,
    /// nothing touched. `curator`: the judge of a green pair (the router's `BayCurator.judge`, a test's fake).
    /// r5-9: `input`, what the round read from the file: its `land` is the rule, its `hash` what the pin must be.
    static func afterGreen(bay: Bay, paddock: Paddock, precheck: BayPrecheck, input: LandPinInput, daemonRoot: URL, integrators: PaddockIntegrators,
                           runner: some BayCheckRunner, host: some LoopHost,
                           curator: @Sendable (BayPrecheck, BayDiffStats?) async -> BayCurator.Verdict,
                           autoPin: @Sendable () async -> String?,
                           paddockHost: (any LoopHost)? = nil, busy: (@Sendable () async -> String?)? = nil, run: UUID? = nil, keepMarker: Bool = false,
                           wait: Duration = FieldLand.paddockWait, poll: Duration = .seconds(2),
                           now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
                           nap: @escaping @Sendable (Duration) async -> Void = { await WorkLoop.nap($0) },
                           date: () -> Date = { Date() }) async -> Outcome {
        var input = input, p = precheck
        for i in 0...maxRedo {
            if i > 0 {
                switch await round(bay: bay, paddock: paddock, daemonRoot: daemonRoot, runner: runner, host: host, date: date) {
                case .green(let r, let g): input = r; p = g
                case .end(let o): return o
                }
            }
            let stats = await BayDiffStats.read(base: p.baseCommit, tree: p.treeHash, dir: URL(fileURLWithPath: paddock.path), host: host)
            // r5-8: the pin read now (the owner may clear it during the pre-check), each round
            let rules = input.land
            let risk = BayRisk.decide(stats: stats, input: input, pin: await autoPin())
            let verdict: BayCurator.Verdict? = rules.curator && rules.auto != nil && risk == .auto ? await curator(p, stats) : nil
            if case .ask(let reasons) = BayRisk.combine(risk, verdict) {
                var notes: [String] = []
                if case .ask(let c)? = verdict { notes = c.map { BayRisk.Reason.safe($0) } }
                return .ask(BayDecision(bayHead: p.bayHead, baseCommit: p.baseCommit, treeHash: p.treeHash, reasons: reasons.map(\.message),
                                          stats: stats.map { .init(files: $0.files, lines: $0.lines) }, curator: notes, createdAt: date()), precheck: p)
            }
            switch await BayLand.land(bay: bay, paddock: paddock, precheck: p, rules: rules, daemonRoot: daemonRoot, integrators: integrators,
                                        host: host, paddockHost: paddockHost, busy: busy, run: run, keepMarker: keepMarker, wait: wait, poll: poll, now: now, nap: nap) {
            case .landed(let sha): return .landed(sha: sha, precheck: p)
            case .redo: continue
            case .blocked(let b): return .blocked(b)
            case .failed(let m): return .failed(m)
            }
        }
        return .blocked(baseChanged)
    }
}
