import Foundation
import CollieCore
import CollieProtocol

/// F3: one `LaneIntegrator` per loop context, so the loop's lanes and the fields land through one FIFO queue on the
/// context's branch; and the fields landing now (one land per field at a time).
/// w3-2: the key is the context (`contextId`: the bay, else the paddock): a bay's loop integrates its lanes on the
/// bay's branch in a queue of its own, never the paddock's; the landing of a bay to the base (wave 4) is the
/// paddock's integrator, one per paddock, which serialises the landings (`landingIntegrator`).
actor PaddockIntegrators {
    private var byContextId: [UUID: LaneIntegrator] = [:], landing: Set<String> = []

    /// The context's integrator (`contextId`: a bay's id, else a paddock's): `make`'s, the first time.
    func integrator(context contextId: UUID, make: @Sendable () -> LaneIntegrator) -> LaneIntegrator {
        if let i = byContextId[contextId] { return i }
        let i = make()
        byContextId[contextId] = i
        return i
    }

    /// The paddock's own integrator (the context is the paddock): `field land`, `paddock land`, the paddock's loop.
    func integrator(paddock: UUID, make: @Sendable () -> LaneIntegrator) -> LaneIntegrator {
        integrator(context: paddock, make: make)
    }

    /// w3-2: the landing's seam (wave 4): always the paddock's integrator, whoever asks (a bay's landing too), so
    /// the landings of one paddock wait in one queue.
    func landingIntegrator(paddock: UUID, make: @Sendable () -> LaneIntegrator) -> LaneIntegrator {
        integrator(context: paddock, make: make)
    }

    /// The field (`branch`) starts landing; false: it already is.
    func beginLanding(_ branch: String) -> Bool { landing.insert(branch).inserted }
    func endLanding(_ branch: String) { landing.remove(branch) }
    /// F4: the field (`branch`) is landing now (its dismissal removes the worktree only after).
    func isLanding(_ branch: String) -> Bool { landing.contains(branch) }

    /// l4-4: one bay's landing per paddock at a time (any branch); false: another bay of the paddock is landing.
    /// l4-8: only the marker: the exclusion from the fields and the loop is the paddock's integrator (`BayLand.land`).
    func beginBayLanding(paddock: UUID) -> Bool { bayLanding.insert(paddock).inserted }
    func endBayLanding(paddock: UUID) { bayLanding.remove(paddock) }
    private var bayLanding: Set<UUID> = []
}

/// F3: a field's land: the integrator joins the field's branch to the paddock's, the gate again on the merged tree.
enum FieldLand {
    enum Outcome: Sendable, Equatable {
        case landed(sha: String)
        /// Conflict or broken gate: undone by the integrator; `patch`: the field's new code (`git diff base..branch`).
        case conflict(reason: String, patch: URL?)
        /// Nothing ran: another land of the field, or the paddock not free in time (the caller tells the Shepherd).
        case waiting(reason: String)
    }

    static var alreadyLanding: String { tr("já integrando", "already landing") }
    /// Spec, answer 6: how long a land waits for the paddock to be free.
    static let paddockWait: Duration = .seconds(600)

    /// `dir`: the paddock's worktree (the integrator's); `host`: this land's (its `othersWorking` is who blocks the
    /// paddock); `patches`: `<root>/fields`. Waits while the tree's tracked files are dirty or someone is in a turn in
    /// it, up to `wait`, looking every `poll`.
    static func land(_ lane: Lane, dir: URL, integrators: PaddockIntegrators, integrator: LaneIntegrator, host: any LoopHost,
                     gate: String?, gateTimeout: Duration, patches: URL,
                     wait: Duration = paddockWait, poll: Duration = .seconds(2), tip: String? = nil) async -> Outcome {
        guard lane.isField else { return .conflict(reason: tr("'\(lane.branch)' não é branch de field", "'\(lane.branch)' is not a field branch"), patch: nil) }
        guard await integrators.beginLanding(lane.branch) else { return .waiting(reason: alreadyLanding) }
        let out = await landing(lane, dir: dir, integrator: integrator, host: host, gate: gate, gateTimeout: gateTimeout,
                                patches: patches, wait: wait, poll: poll, tip: tip)
        await integrators.endLanding(lane.branch)
        return out
    }

    private static func landing(_ lane: Lane, dir: URL, integrator: LaneIntegrator, host: any LoopHost, gate: String?,
                                gateTimeout: Duration, patches: URL, wait: Duration, poll: Duration, tip: String?) async -> Outcome {
        let deadline = ContinuousClock.now + wait
        while true {
            let st = try? await host.git(["--literal-pathspecs", "status", "--porcelain", "--untracked-files=no"], in: dir)
            var why: String?
            if st?.status != 0 { why = tr("git status falhou no cercado", "git status failed in the paddock") }
            else if st?.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false { why = tr("árvore do cercado com mudanças não commitadas", "paddock tree has uncommitted changes") }
            else if let who = await host.othersWorking() { why = tr("'\(who)' está num turno no cercado", "'\(who)' is in a turn in the paddock") }
            guard let why else { break }
            if ContinuousClock.now >= deadline || Task.isCancelled { return .waiting(reason: why) }
            // ponytail: polled like the loop's `othersStillWorking`; an event per turn's end if 2 s per look bites
            await WorkLoop.nap(poll)
        }
        let name = String(lane.branch.dropFirst(LaneWorktree.fieldBranchPrefix.count))
        let r: LaneIntegrator.Result
        do {
            r = try await integrator.integrate(lane, title: "field \(name)", attempt: 1, tries: 1, gate: gate, gateTimeout: gateTimeout, as: host, tip: tip)
        } catch { return .conflict(reason: error.message, patch: nil) }
        switch r.outcome {
        case .integrated, .noop: return .landed(sha: r.head)
        case .wait(let why): return .waiting(reason: why)
        case .retryFromNewBase(let why), .defer(let why), .leftDirty(let why):
            return .conflict(reason: why, patch: await patch(lane, name: name, dir: dir, host: host, into: patches))
        }
    }

    /// Spec, answer 7: `<patches>/<name>-<n>.patch` (the lowest free n), `git diff <base>..<branch>`, 0600. `base` ""
    /// (a field found again by name): the merge base with the paddock's HEAD. Nil when git cannot say, there is no diff,
    /// or it cannot be written. `cap` (x1, a drop's): the diff by `laneGit` bounded there, not `git`'s 1 MiB.
    static func patch(_ lane: Lane, name: String, dir: URL, host: any LoopHost, into patches: URL, cap: Int? = nil) async -> URL? {
        var base = lane.base
        if base.isEmpty, let mb = try? await host.git(["merge-base", "HEAD", lane.branch], in: dir), mb.status == 0 {
            base = mb.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let args = ["diff", "--binary", "\(base)..\(lane.branch)"]
        let d: ProcessResult?
        if base.isEmpty { d = nil }
        else if let cap { d = try? await host.laneGit(args, stdin: nil, timeout: .seconds(120), cap: cap, in: dir) }
        else { d = try? await host.git(args, in: dir) }
        guard let d, d.status == 0, !d.truncated,
              !d.stdout.isEmpty else { return nil }   // F5: no diff, no file
        let fm = FileManager.default
        guard (try? fm.createDirectory(at: patches, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        var n = 1
        while fm.fileExists(atPath: patches.appendingPathComponent("\(name)-\(n).patch").path) { n += 1 }
        let f = patches.appendingPathComponent("\(name)-\(n).patch")
        return fm.createFile(atPath: f.path, contents: Data(d.stdout.utf8), attributes: [.posixPermissions: 0o600]) ? f : nil
    }
}

/// F3: the host of one field's land, on the daemon: git and the gate in the paddock's worktree under the Shepherd's own
/// profile (it commits there), and who blocks the paddock by `CommandRouter.fieldPaddockBusy`. It runs no agents.
struct FieldLandHost: LoopHost {
    let router: CommandRouter, paddock: UUID, dir: URL, shepherd: UUID?, root: URL
    let profile: URL?, env: [String: String]

    func summon(name: String, for work: Work, loop: WorkLoopState) async throws(ProtocolError) -> UUID {
        throw ProtocolError(code: .unavailable, message: "a field's land summons no agent")
    }
    func ask(_ terminal: UUID, prompt: String, timeout: Duration) async throws(ProtocolError) -> AskResult.Source {
        throw ProtocolError(code: .unavailable, message: "a field's land asks no agent")
    }
    func working(_ terminal: UUID) async -> Bool { await router.targetBusy(terminal) }
    func dismiss(_ terminal: UUID) async {}
    func othersWorking() async -> String? { await router.fieldPaddockBusy(paddock: paddock, dir: dir, shepherd: shepherd) }
    func anyoneWorking() async -> String? { await othersWorking() }
    func starterAlive() async -> Bool { true }
    func git(_ args: [String], in dir: URL) async throws(ProtocolError) -> ProcessResult {
        try await RouterLoopHost.loopGit(args, in: dir, profile: try live())
    }
    func check(_ command: String, in dir: URL, timeout: Duration) async throws(ProtocolError) -> ProcessResult {
        try await RouterLoopHost.runCheck(command, in: dir, profile: try live(), env: env, timeout: timeout)
    }
    /// F4: the fields' birth and removal (`CommandRouter.fieldGit`): the daemon's own git, never a profile, as the lanes'.
    func laneGit(_ args: [String], in dir: URL) async throws(ProtocolError) -> ProcessResult {
        try await RouterLoopHost.loopGit(args, in: dir, profile: nil)
    }
    func laneGit(_ args: [String], stdin: Data?, timeout: Duration, cap: Int, in dir: URL) async throws(ProtocolError) -> ProcessResult {
        try await RouterLoopHost.loopGit(args, in: dir, profile: nil, stdin: stdin, timeout: timeout, cap: cap)
    }
    func readSpec(_ path: String) async -> String? { nil }
    func exists(_ path: String, in dir: URL) async -> Bool { false }
    func patchDir(_ work: UUID) -> URL { root.appendingPathComponent("fields") }
    func now() -> Date { Date() }

    /// Never unsandboxed because the profile went missing.
    private func live() throws(ProtocolError) -> URL? {
        if let profile, !FileManager.default.fileExists(atPath: profile.path) {
            throw ProtocolError(code: .unavailable, message: tr("o perfil de sandbox do Pastor sumiu; o land do field não roda sem sandbox", "the Shepherd's sandbox profile is gone; the field land does not run without a sandbox"))
        }
        return profile
    }
}

extension CommandRouter {
    /// F3: lands the field `lane` of the agent `terminal`, for the Shepherd `by` (nil: the app; then its summoner's
    /// profile). The gate is `collie-work.json`'s committed at the paddock's HEAD. `asRequest`: `by` is blocked in this
    /// call (`field land`), a wait like an `ask`. Keeps `rec.field.state` (`landing`, then `landed`/`conflict`/as it was).
    /// `tip`: the sha to merge (a check's judged commit), not the branch's tip at merge time.
    func landField(_ lane: Lane, terminal: UUID, by: UUID?, asRequest: Bool = false, tip: String? = nil) async -> FieldLand.Outcome {
        guard let rec = ws.terminals.first(where: { $0.id == terminal }), let pid = rec.paddockId,
              let p = ws.paddocks.first(where: { $0.id == pid }), !p.isFolder else {
            return .conflict(reason: tr("o agente do field ou o cercado dele não existe", "the field's agent or its paddock does not exist"), patch: nil)
        }
        let shepherd = by ?? rec.summonedBy, dir = URL(fileURLWithPath: p.path), root = config.paths.root
        var profile: URL?, env = await loopUserEnv()
        if let home = config.sandboxHome {
            guard let s = shepherd.flatMap({ id in ws.terminals.first { $0.id == id } }), sandboxed(s) else {
                return .conflict(reason: tr("sem Pastor com sandbox para integrar o field", "no Shepherd with a sandbox to land the field"), patch: nil)
            }
            profile = SandboxLaunch.profileFile(s.id, root: root)
            env = RouterLoopHost.checkEnv(env, sandbox: (s.id, root, config.shell, home))
        } else { env = RouterLoopHost.checkEnv(env, sandbox: nil) }
        let host = FieldLandHost(router: self, paddock: pid, dir: dir, shepherd: shepherd, root: root, profile: profile, env: env)
        let head = (try? await host.git(["rev-parse", "HEAD"], in: dir))?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let gate: String?
        switch await WorkConfigFile.config(base: head, dir: dir) {
        case .success(let c): gate = c?.gate
        case .failure(let e): return .conflict(reason: tr("collie-work.json do HEAD: \(e.message)", "collie-work.json at HEAD: \(e.message)"), patch: nil)
        }
        let integrator = await integrators.integrator(paddock: pid) { LaneIntegrator(host: host, dir: dir) }
        let before = rec.field?.state
        setFieldState(terminal, .landing)
        let out: FieldLand.Outcome
        do {
            // d7-2: `by` blocked in this call holds a wait as `bay.land`'s (r5-7): one of `ownWaits`, with the client's pid
            // and the activity `seq`, so `shepherdSkip` drops it once the client is gone or `by` called another tool since.
            // Its `work` is the field's terminal, never a work's, so the loop's `liveWaits(on:)` never counts it.
            let hold = asRequest ? by.map { ($0, ownWaitBegan($0, on: terminal, pid: Self.requestPeer)) } : nil
            defer { if let hold { ownWaitEnded(hold.0, hold.1) } }
            await fieldLandProbe?()
            out = await FieldLand.land(lane, dir: dir, integrators: integrators, integrator: integrator, host: host, gate: gate,
                                       gateTimeout: WorkLoop.defaultCheckTimeout, patches: host.patchDir(UUID()), tip: tip)
        }
        switch out {
        case .landed: setFieldState(terminal, .landed)
        case .conflict: setFieldState(terminal, .conflict)
        case .waiting(let why): if why != FieldLand.alreadyLanding, let before { setFieldState(terminal, before) }
        }
        try? await persist()
        return out
    }

    private func setFieldState(_ terminal: UUID, _ s: FieldRef.State) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == terminal }), ws.terminals[i].field != nil else { return }
        ws.terminals[i].field?.state = s
    }

    /// F3: who is in a turn in the paddock's worktree `dir`, but the agents of lanes and fields (their own trees) and the
    /// Shepherd `shepherd` when all it has open is waiting (`fieldShepherdOnlyWaits`).
    /// Bays a4: the terminals of a bay (`bayId` set) work in the bay's own worktree, never the paddock's.
    func fieldPaddockBusy(paddock: UUID, dir: URL, shepherd: UUID?) async -> String? {
        let skip = await shepherdSkip(shepherd)
        for t in Self.loopReaching(ws.terminals, paddock: paddock, starter: skip, dir: dir, reviewers: loopReviewers)
        where t.bayId == nil && !LaneWorktree.isLane(URL(fileURLWithPath: t.cwd)) {
            if await targetBusy(t.id) { return t.name }
        }
        return nil
    }

    /// Bays a4: who is in a turn in the bay `bayId` (its terminals share one worktree), but the Shepherd
    /// `shepherd` when all it has open is waiting. Sibling of `fieldPaddockBusy`, for the bay's own loop (stage 2).
    func bayBusy(bayId: UUID, shepherd: UUID?) async -> String? {
        let skip = await shepherdSkip(shepherd)
        for t in ws.terminals where t.bayId == bayId && t.id != skip && !loopReviewers.contains(t.id) {
            if await targetBusy(t.id) { return t.name }
        }
        return nil
    }

    /// The Shepherd to leave out of a busy check: `shepherd` when it only waits (`fieldShepherdOnlyWaits`).
    private func shepherdSkip(_ shepherd: UUID?) async -> UUID? {
        guard let s = shepherd else { return nil }
        let live = (ownWaits[s]?.values.map { $0 } ?? []).filter { (lastToolCall[s] ?? -1) < $0.seq && Self.clientAlive($0.pid) }.count
        let waits = live + (await asks.blocking(from: s))
        return Self.fieldShepherdOnlyWaits(open: openRequests[s] ?? 0, waits: waits) ? s : nil
    }

    /// F3 (spec, answer 6): the Shepherd only waits: every request it has open is an `ask`, a `wait`/`work wait` or a
    /// `field land` (and there is one). A Shepherd with nothing open counts by its turn alone.
    static func fieldShepherdOnlyWaits(open: Int, waits: Int) -> Bool { waits > 0 && open <= waits }
}
