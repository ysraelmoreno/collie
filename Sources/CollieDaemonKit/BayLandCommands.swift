import Foundation
import CollieCore
import CollieProtocol

/// l4-6: the owner's landing of a bay. `bay.ready|land|cancel` (the Shepherd's, its own paddock) and
/// `admin.bay.ready|land|cancel` (the app's). The Shepherd's `land` only verifies (the pre-check of `factory.land` on
/// the paddock's base) and says the bay waits for the owner's click; only `admin.bay.land` lands (design: no agent
/// lands on the base without the file's conditions or the owner's click). The flow runs in a `Task` per bay
/// (`bayLandTasks`): its git and test wait off the router's actor, only its state moves on it.
extension CommandRouter {
    private func landError(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }

    func bayLandCommand(_ op: String, _ a: Bay, paddock p: Paddock, by shepherd: UUID?, owner: Bool, approved: String? = nil) async throws -> JSONValue {
        if op != "bay.cancel", bayPushing.contains(a.id) { throw Self.bayPushBusy(a) }   // p6-3
        switch op {
        case "bay.ready":
            switch a.state {
            case .pronto: break
            case .ativo, .bloqueado: moveBay(a.id, .pronto)   // bloqueado: as a new request, its reason cleared
            default: throw landError(tr("a baia '\(a.name)' está \(a.state.label): só uma baia ativa ou bloqueada fica pronta",
                                        "the bay '\(a.name)' is \(a.state.label): only an active or blocked bay becomes ready"))
            }
            try await persist()
            // l4-12: the owner's `ready` resolves a `land-interrompido`: its marker goes once the state is on disk
            if owner { BayLandMarker.remove(a.id, daemonRoot: config.paths.root) }
            return landReply(a.id, verdict: nil, message: tr("baia '\(a.name)' pronta", "bay '\(a.name)' ready"))
        case "bay.cancel":
            guard bayLandTasks[a.id] != nil else {
                throw landError(tr("a baia '\(a.name)' não está verificando: nada a cancelar", "the bay '\(a.name)' is not checking: nothing to cancel"))
            }
            await cancelBayLand(a.id)
            return landReply(a.id, verdict: nil, message: tr("verificação da baia '\(a.name)' cancelada", "the bay '\(a.name)''s check was cancelled"))
        default:   // bay.land
            // marked before the first await (the actor is reentrant): a second land meanwhile is refused
            guard bayLandTasks[a.id] == nil, a.state != .verificando else {
                throw landError(tr("a baia '\(a.name)' já está verificando: espere o fim ou cancele com `bay cancel`",
                                   "the bay '\(a.name)' is already checking: wait for it or cancel with `bay cancel`"))
            }
            guard !bayDropping.contains(a.id) else { throw landError(tr("a baia '\(a.name)' está sendo descartada", "the bay '\(a.name)' is being dropped")) }
            guard [.ativo, .pronto, .bloqueado].contains(a.state) else {
                throw landError(tr("a baia '\(a.name)' está \(a.state.label): não aterrissa", "the bay '\(a.name)' is \(a.state.label): it does not land"))
            }
            // bl-4: already in the base (a merge by hand): refused before the pre-check, no build spent. After an await,
            // so the same guards again (the actor is reentrant) before the flow's task is marked.
            let cg = BayContained.git(fieldGit(p))
            if await BayContained.check(bay: a, git: cg) {
                throw landError(BayContained.message(bay: a.name, base: await BayContained.baseName(git: cg)))
            }
            guard bayLandTasks[a.id] == nil, !bayDropping.contains(a.id), !bayPushing.contains(a.id),
                  let now = ws.bays.first(where: { $0.id == a.id }), [.ativo, .pronto, .bloqueado].contains(now.state) else {
                throw landError(tr("a baia '\(a.name)' mudou durante a verificação: tente de novo", "the bay '\(a.name)' changed meanwhile: try again"))
            }
            let id = a.id
            let t = Task { try await self.bayLandFlow(id, paddock: p, by: shepherd, owner: owner, approved: approved) }
            bayLandTasks[id] = t
            defer { bayLandTasks[id] = nil }
            return try await t.value
        }
    }

    /// r5-5: `admin.bay.cards`, every bay's landing card in the workspace by `createdAt` then name; `current` false
    /// once the bay moved on (a new commit, another state): the app shows it stale, an answer to it is refused.
    func bayCards() async -> JSONValue {
        let iso = ISO8601DateFormatter()
        var rows: [(at: Date, name: String, row: JSONValue)] = []
        for a in ws.bays {
            guard let d = a.decision, let p = ws.paddocks.first(where: { $0.id == a.paddockId }) else { continue }
            let head = await bayHead(a, paddock: p)
            var pc: [String: JSONValue] = ["baseCommit": .string(String(d.baseCommit.prefix(12))), "bayHead": .string(String(d.bayHead.prefix(12)))]
            if let k = a.precheck, k.bayHead == d.bayHead, k.baseCommit == d.baseCommit {
                pc["mode"] = .string(k.mode.rawValue); pc["tests"] = .string(k.tests)
            }
            var o: [String: JSONValue] = [
                "card": .string(d.id.uuidString), "paddock": .string(p.id.uuidString), "paddockName": .string(p.name),
                "bay": .string(a.name), "branch": .string(a.branch), "reasons": .array(d.reasons.map { .string($0) }),
                "curator": .array(d.curator.map { .string($0) }), "createdAt": .string(iso.string(from: d.createdAt)),
                "precheck": .object(pc), "current": .bool(head.map { d.isCurrent(for: a, headNow: $0) } ?? false),
            ]
            if let s = d.stats { o["stats"] = .object(["files": .number(Double(s.files)), "lines": .number(Double(s.lines))]) }
            rows.append((d.createdAt, a.name, .object(o)))
        }
        rows.sort { $0.at != $1.at ? $0.at < $1.at : $0.name < $1.name }
        return .object(["cards": .array(rows.map(\.row))])
    }

    /// r5-5: `admin.bay.answer`, the owner's answer to the card `card` of `a` (only the app: `admin.*` refuses a
    /// terminal's token). The id must be the bay's card now (an old screen is a `conflict`). `deny` drops the card, the
    /// bay `pronto` with its pre-check. `allow` lands only while the card is current (same head, `pronto`): the owner's
    /// flow (`admin.bay.land`: the kept pre-check when it still holds for the pair, else a new one, never the risk nor
    /// the curator again), bound to the card's head; a bay that moved loses the card and nothing lands.
    func answerBayCard(_ r: Request, _ a: Bay, paddock p: Paddock) async throws -> JSONValue {
        let allow = flag(r, "allow"), deny = flag(r, "deny")
        guard allow != deny else { throw landError(tr("responda com --allow ou --deny (um dos dois)", "answer with --allow or --deny (one of them)")) }
        let card = try need(r, "card")
        let stale = ProtocolError(code: .conflict, message: tr("este card não é mais o da baia; recarregue", "this card is no longer the bay's; reload"))
        let busy = ProtocolError(code: .conflict, message: tr("a baia '\(a.name)' já está em andamento", "the bay '\(a.name)' is already in progress"))
        guard let d = a.decision, d.id.uuidString.caseInsensitiveCompare(card) == .orderedSame else { throw stale }
        guard bayLandTasks[a.id] == nil, !bayAnswering.contains(a.id) else { throw busy }
        guard !bayPushing.contains(a.id) else { throw Self.bayPushBusy(a) }   // p6-3
        // c12-1: claimed before the first await, so a second answer in a race is `busy` (one already landed has no card:
        // `stale`), both `conflict`, whatever the order; the contained refusal (bl-4) is left to a bay merged by hand
        bayAnswering.insert(a.id)
        defer { bayAnswering.remove(a.id) }
        if deny {
            try await clearCard(a.id)
            return .object(["denied": .bool(true), "name": .string(a.name), "state": .string(a.state.rawValue)])
        }
        let head = await bayHead(a, paddock: p)
        // after the await (the actor is reentrant): still this card, no landing started meanwhile; from here to the
        // landing's task no await, so a second `allow` finds the task
        guard let now = ws.bays.first(where: { $0.id == a.id }), now.decision == d else { throw stale }
        guard bayLandTasks[a.id] == nil else { throw busy }
        guard let head, d.isCurrent(for: now, headNow: head) else {
            try await clearCard(a.id)
            throw ProtocolError(code: .conflict, message: BayLandFlow.headChanged)
        }
        return try await bayLandCommand("bay.land", now, paddock: p, by: nil, owner: true, approved: d.bayHead)
    }

    /// bl-2: the branch the land rule is read from: the one checked out in the paddock (`BayLandConfig` reads its HEAD),
    /// `baseBranch` when HEAD is detached or unreadable.
    func landRuleBranch(_ p: Paddock) async -> String {
        let b = await BayContained.git(fieldGit(p))(["rev-parse", "--abbrev-ref", BayContained.baseTip])?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return b.isEmpty || b == "HEAD" ? p.baseBranch : b
    }

    /// bl-2: whether the paddock's committed base has `factory.land`, and its branch, for `bay.list`'s `landBlock`.
    /// ponytail: a file that does not parse counts as a rule: the land itself says what is wrong with it.
    func landRuleState(_ p: Paddock) async -> (hasRule: Bool, branch: String) {
        let has = if case .success(let c) = await BayLandConfig.load(paddock: p) { c.input != nil } else { true }
        return (has, await landRuleBranch(p))
    }

    /// bl-3: `{on, branch, hasFactory}` of the paddock's committed rule (`error`: the file could not be read). Only read.
    func landRuleJSON(_ p: Paddock, _ loaded: Result<BayLandConfig, ProtocolError>) async -> JSONValue {
        var o: [String: JSONValue] = ["branch": .string(await landRuleBranch(p))]
        switch loaded {
        case .success(let c): o["on"] = .bool(c.input != nil); o["hasFactory"] = .bool(c.hasFactory)
        case .failure(let e): o["on"] = .bool(false); o["error"] = .string(e.message)
        }
        return .object(o)
    }

    private func bayHead(_ a: Bay, paddock p: Paddock) async -> String? {
        let git = fieldGit(p)
        return (try? await git.laneGit(["rev-parse", "--verify", "\(a.branch)^{commit}"], in: git.dir))
            .flatMap { $0.status == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
    }

    private func clearCard(_ id: UUID) async throws {
        guard let i = ws.bays.firstIndex(where: { $0.id == id }) else { return }
        ws.bays[i].decision = nil
        let a = ws.bays[i], hub = hub
        try await persist()
        Task { await hub.emit(.bay(a)) }
    }

    /// Cancels the land flow of `id` (if any) and waits for its end: its pre-check worktree removed, the bay `pronto`.
    func cancelBayLand(_ id: UUID) async {
        guard let t = bayLandTasks[id] else { return }
        t.cancel()
        _ = try? await t.value
    }

    /// l4-8: the land flow host's starter (who `othersWorking` leaves out). The owner's land touches the paddock's tree,
    /// so no one of the paddock is its starter (a fresh id): the paddock's Shepherd in a turn is seen and the land waits
    /// for its end. The Shepherd's own `bay.land` only verifies, in a worktree of its own: the Shepherd is its starter.
    static func bayLandStarter(shepherd: UUID?, owner: Bool) -> UUID { owner ? UUID() : shepherd ?? UUID() }

    /// l4-10: the paddock's Shepherd of a land flow: the caller, else the paddock's first. Never filtered by sandbox (a
    /// daemon without terminal sandbox has no `sandboxHome`, and with no Shepherd chosen the busy look would count it
    /// while it only waits, and the integrator would get a random starter); `bayRunner` refuses to run without its profile.
    func landShepherd(paddock: UUID, caller: UUID?) -> UUID? {
        caller ?? ws.terminals.first(where: { $0.isShepherd && $0.paddockId == paddock })?.id
    }

    /// l4-8/l4-10: the starter of the host the paddock's integrator keeps: its Shepherd; a fresh id only with none.
    static func paddockHostStarter(_ shepherd: UUID?) -> UUID { shepherd ?? UUID() }

    /// At the daemon's start: no flow outlives its daemon, so a bay left `verificando` is `pronto` again (its
    /// `precheck-*` worktree goes with the start sweep, `sweepOrphanLanes`). l4-8: first, a landing cut off in a paddock's
    /// tree (`BayLandMarker`) is repaired, or its bay `bloqueado` with the tree left as it is.
    /// l4-9: it runs before any client can authenticate (`Daemon.start`); even so a live flow of this daemon (its task,
    /// or its marker by `bayRun`) is no crash: neither repaired nor put back to `pronto`.
    /// l4-12: the markers go only after the states are on disk (`BayLandMarker.repair`'s `persist`); a bay already
    /// `bloqueado(land-interrompido)` keeps its marker and is not repaired again until the owner resolves it.
    /// l4-13: a bay `aterrissado` has its marker removed without a repair (`settled`): its `made` is in the landed history.
    /// l4-14: only `aterrissado`. A dropped bay (`bay drop` removed its record; a `descartado` record is only old data,
    /// read, never written) still runs the repair: its unproven `made` undone, a rebase or merge aborted.
    /// l4-18: its outcome reaches the owner as an `BayOrphanWarning`, never as a bay.
    func resetBaysLeftChecking() async {
        let run = bayRun, flowing = Set(bayLandTasks.keys)
        // f6-3: a bay `aguardandoPR` is held too: its marker is skipped (kept, never run), the bay stays as the push left it
        let held = Set(ws.bays.filter { ($0.state == .bloqueado && $0.blockedReason?.kind == .landInterrompido) || $0.state == .aguardandoPR }.map(\.id))
        let final = Set(ws.bays.filter { $0.state == .aterrissado }.map(\.id))
        let known = Set(ws.bays.filter { $0.state != .descartado }.map(\.id))
        await BayLandMarker.repair(daemonRoot: config.paths.root, live: { $0.daemon == run || flowing.contains($0.bay) || held.contains($0.bay) },
                                     settled: { final.contains($0.bay) && !flowing.contains($0.bay) },
                                     dropped: { !known.contains($0.bay) },
                                     persist: { [self] found in await self.settleRepairs(found) })
    }

    /// The start's states from the repair's results, then `verificando` back to `pronto`, persisted. false: not on disk.
    private func settleRepairs(_ found: [(bay: UUID, result: BayLandMarker.Repaired)]) async -> Bool {
        var changed = false, orphans: [UUID] = [], warned: [Bay] = []   // l4-13: also a bay whose state refuses the block (final)
        var notices: [BayOrphanWarning] = [], cleared: [UUID] = []
        let root = config.paths.root
        for (id, r) in found {
            guard bayLandTasks[id] == nil else { continue }
            // l4-18: a bay gone (`bay drop` removes the record; a `descartado` record is old data) has no card: its
            // warning goes on its own channel, one per marker, written before the marker goes; a `retry` keeps the marker
            guard let i = ws.bays.firstIndex(where: { $0.id == id }), ws.bays[i].state != .descartado else {
                let w = Self.orphanWarning(id, r, marker: BayLandMarker.load(id, daemonRoot: root), daemonRoot: root)
                if let w {
                    if BayOrphanWarning.load(id, daemonRoot: root) != w {
                        guard w.save(daemonRoot: root) else { return false }   // unsaved: the marker stays, the next start tells it
                        notices.append(w)
                    }
                } else if BayOrphanWarning.load(id, daemonRoot: root) != nil {
                    BayOrphanWarning.remove(id, daemonRoot: root); cleared.append(id)
                }
                if !Self.retrying(r) { orphans.append(id) }
                continue
            }
            if ws.bays[i].state == .pronto { _ = ws.bays[i].go(.verificando) }   // `recoverBays` moved it from there
            switch r {
            case .back, .undone, .landed:
                if case .landed = r { changed = ws.bays[i].go(.aterrissado) || changed }
                // l4-15: a final bay's warning from an earlier start goes once its undo ran (or `made` was proven)
                if ws.bays[i].state != .bloqueado, ws.bays[i].blockedReason != nil {
                    ws.bays[i].blockedReason = nil; changed = true; warned.append(ws.bays[i])
                }
            case .blocked(let b), .retry(let b):
                if BayLand.block(b, on: &ws.bays[i]) { changed = true; continue }
                // l4-15: a final bay keeps its state; the reason goes on its card and event (the owner's, as a block's).
                // Only a final `blocked` loses its marker; a `retry` keeps it and runs again at the next start.
                ws.bays[i].blockedReason = b; changed = true; warned.append(ws.bays[i])
                if !Self.retrying(r) { orphans.append(id) }
            }
        }
        for i in ws.bays.indices where ws.bays[i].state == .verificando && bayLandTasks[ws.bays[i].id] == nil {
            changed = ws.bays[i].go(.pronto) || changed
        }
        if changed { do { try await persist() } catch { return false } }
        let hub = hub
        for a in warned { Task { await hub.emit(.bay(a)) } }
        for w in notices { Task { await hub.emit(.bayWarning(w)) } }
        for id in cleared { Task { await hub.emit(.bayWarningRemoved(id)) } }
        for id in orphans { BayLandMarker.remove(id, daemonRoot: config.paths.root) }
        return true
    }

    private static func retrying(_ r: BayLandMarker.Repaired) -> Bool { if case .retry = r { true } else { false } }

    /// l4-18: the owner's warning of the repair `r` of a gone bay's marker `m`; nil: nothing to tell (nothing undone, or
    /// `made` proven and kept). The motivo is the block's code (`BayLandMarker.interrupted`'s first word).
    static func orphanWarning(_ id: UUID, _ r: BayLandMarker.Repaired, marker m: BayLandMarker?, daemonRoot: URL) -> BayOrphanWarning? {
        let who = tr("baia descartada \(id.uuidString.prefix(8))", "dropped bay \(id.uuidString.prefix(8))")
        let base = m?.baseCommit ?? "", branch = m?.branch ?? "?", path = m?.paddockPath ?? ""
        func code(_ b: BayBlock) -> String {
            b.detail.first.flatMap { $0.split(separator: ":").first.map(String.init) }.flatMap { $0.contains(" ") ? nil : $0 } ?? b.kind.rawValue
        }
        let dismiss = tr("apague \(BayOrphanWarning.file(id, daemonRoot: daemonRoot).lastPathComponent) em bay-warnings/ para dispensar",
                         "delete \(BayOrphanWarning.file(id, daemonRoot: daemonRoot).lastPathComponent) in bay-warnings/ to dismiss")
        switch r {
        case .back, .landed: return nil
        case .undone:
            return BayOrphanWarning(bayId: id, paddockPath: path, motivo: "base-desfeita", baseCommit: base, markerKept: false,
                                      message: tr("\(who): o landing interrompido foi desfeito, base \(branch) desfeita para \(base.prefix(12)); \(dismiss)",
                                                  "\(who): the cut-off landing was undone, base \(branch) reset to \(base.prefix(12)); \(dismiss)"))
        case .blocked(let b):
            return BayOrphanWarning(bayId: id, paddockPath: path, motivo: code(b), baseCommit: base, markerKept: false,
                                      message: tr("\(who), landing interrompido (\(code(b))): o Collie não mexeu na base nem guarda o marcador; veja `git log` no cercado; \(dismiss). \(b.detail.first ?? "")",
                                                  "\(who), landing cut off (\(code(b))): Collie left the base and keeps no marker; see `git log` in the paddock; \(dismiss). \(b.detail.first ?? "")"))
        case .retry(let b):
            return BayOrphanWarning(bayId: id, paddockPath: path, motivo: code(b), baseCommit: base, markerKept: true,
                                      message: tr("\(who), landing interrompido (\(code(b))): o marcador fica e o próximo start desfaz quando o cercado deixar; para encerrar sem desfazer, apague bay-landing/\(id.uuidString).json. \(b.detail.first ?? "")",
                                                  "\(who), landing cut off (\(code(b))): the marker stays and the next start undoes it once the paddock allows; to end it without undoing, delete bay-landing/\(id.uuidString).json. \(b.detail.first ?? "")"))
        }
    }

    /// The bay `id` moved to `next` (`go`'s rules; already there is fine), with `precheck` when given, and its event.
    @discardableResult
    private func moveBay(_ id: UUID, _ next: Bay.State, block: BayBlock? = nil, precheck: BayPrecheck? = nil) -> Bool {
        guard let i = ws.bays.firstIndex(where: { $0.id == id }) else { return false }
        if let precheck { ws.bays[i].precheck = precheck }
        let ok = if next == .bloqueado, let block { BayLand.block(block, on: &ws.bays[i]) }
                 else { ws.bays[i].state == next || ws.bays[i].go(next) }
        let a = ws.bays[i], hub = hub
        Task { await hub.emit(.bay(a)) }
        return ok
    }

    /// The flow: config, pre-check (and for the owner, the landing), then the bay's state from the outcome, persisted.
    /// r5-5: `approved`, the bay head the owner's card answer said yes to: any other head is not landed.
    private func bayLandFlow(_ id: UUID, paddock p: Paddock, by shepherd: UUID?, owner: Bool, approved: String? = nil) async throws -> JSONValue {
        guard let a = ws.bays.first(where: { $0.id == id }) else { throw ProtocolError(code: .notFound, message: "bay sumiu") }
        let land: BayLandConfig
        switch await BayLandConfig.load(paddock: p) {
        case .success(let c): land = c
        case .failure(let e): throw e
        }
        guard let input = land.input else {
            throw landError(BayLandBlock.noLandRuleMessage(paddockPath: p.path, branch: await landRuleBranch(p)))   // bl-2
        }
        let rules = input.land
        if a.state == .ativo { moveBay(id, .pronto) }   // design: `ativo → pronto` implicit when the owner asks to land
        // r5-4: a new land judges a new pair: the old card goes (the new one, if any, replaces it)
        if let i = ws.bays.firstIndex(where: { $0.id == id }) { ws.bays[i].decision = nil }
        moveBay(id, .verificando)
        try await persist()
        if let b = await BayLand.gates(bay: a, paddock: p, rules: rules) {
            return try await settle(id, .blocked(b), marker: owner)   // no pre-check spent; the last one kept
        }
        // l4-10: one Shepherd for the busy look, the hosts and the runner, sandboxed or not (only the runner needs a profile)
        let shepherdId = landShepherd(paddock: p.id, caller: shepherd)
        let host = RouterLoopHost(router: self, starter: Self.bayLandStarter(shepherd: shepherdId, owner: owner), root: config.paths.root, work: UUID(), paddock: p.id,
                                  dir: URL(fileURLWithPath: p.path), sandbox: config.sandboxHome.map { (home: $0, shell: config.shell) })
        // l4-8: the paddock's integrator, if this land makes it, keeps a host whose starter is the paddock's Shepherd (as the
        // fields' and the loop's), never the owner's fresh one
        let paddockHost = RouterLoopHost(router: self, starter: Self.paddockHostStarter(shepherdId), root: config.paths.root, work: UUID(), paddock: p.id,
                                         dir: URL(fileURLWithPath: p.path), sandbox: config.sandboxHome.map { (home: $0, shell: config.shell) })
        let runner = await bayRunner(shepherd: shepherdId)
        // l4-9: who blocks the paddock's tree, as for a field: the paddock's Shepherd only waiting (a `field land` queued
        // behind this landing, a `work wait`) is not in a turn, or the queue and the Shepherd would wait on each other
        let dir = URL(fileURLWithPath: p.path), pid = p.id
        let busy: @Sendable () async -> String? = { [self] in await self.fieldPaddockBusy(paddock: pid, dir: dir, shepherd: shepherdId) }
        let run = bayRun
        guard owner else {
            // r5-6: the calling Shepherd is in its own turn (this request) while the land waits for the paddock to be free:
            // a hold, so `fieldPaddockBusy` leaves it out (only it, never another terminal), released on any exit (error or
            // cancel included). Only the caller's own id: with no caller, nobody's turn is ours.
            // r5-7: not a bare count (d7-2: the `field land` holds the same way now), but a wait as `ownWaits`' with the
            // client's pid and the activity `seq`: `shepherdSkip`'s filter drops it once the client is gone (MCP timeout,
            // Ctrl-C: this `Task` goes on) or the Shepherd called another tool since (a real turn). Its `work` is the bay's
            // id, never a work's, so the loop's `liveWaits(on:)` never counts it.
            let hold = shepherd.map { ($0, ownWaitBegan($0, on: id, pid: Self.requestPeer)) }
            defer { if let hold { ownWaitEnded(hold.0, hold.1) } }
            let out = await BayPrecheckRunner.run(bay: a, paddock: p, rules: rules, baseCommit: land.baseCommit, runner: runner,
                                                    host: host, now: { Date() })
            switch out {
            case .green(let g, _):
                // r5-4: `auto` within the limits lands now (no agent lands without the file's conditions); else the owner's card
                let judge = bayCurator ?? { a, p, pc, stats in await BayCurator.judge(bay: a, paddock: p, precheck: pc, diff: stats, host: host) }
                let after = await BayLandFlow.afterGreen(bay: a, paddock: p, precheck: g, input: input, daemonRoot: config.paths.root,
                                                           integrators: integrators, runner: runner, host: host,
                                                           curator: { pc, stats in await judge(a, p, pc, stats) },
                                                           autoPin: { [self] in await self.paddockAutoPin(pid) },
                                                           paddockHost: paddockHost, busy: busy, run: run, keepMarker: true)
                let reply = try await settle(id, after, marker: true)
                guard case .landed = after, case .object(var o) = reply else { return reply }
                o["decision"] = .string("auto")
                return .object(o)
            case .blocked(let b): return try await settle(id, .blocked(b))
            default: return try await settle(id, .precheck(out))
            }
        }
        // the kept green pre-check counts only for the current pair and mode; else (or on a redo) the whole flow
        var out: BayLandFlow.Outcome?
        let head = (try? await host.laneGit(["rev-parse", "--verify", "\(a.branch)^{commit}"], in: URL(fileURLWithPath: p.repoRoot)))
            .flatMap { $0.status == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
        if let approved, head != approved { return try await settle(id, .failed(BayLandFlow.headChanged), marker: true) }
        if let pc = a.precheck, let head, pc.matches(base: land.baseCommit, head: head, mode: rules.mode) {
            switch await BayLand.land(bay: a, paddock: p, precheck: pc, rules: rules, daemonRoot: config.paths.root,
                                        integrators: integrators, host: host, paddockHost: paddockHost, busy: busy, run: run, keepMarker: true) {
            case .landed(let sha): out = .landed(sha: sha, precheck: pc)
            case .redo: out = nil
            case .blocked(let b): out = .blocked(b)
            case .failed(let m): out = .failed(m)
            }
        }
        if out == nil { out = await BayLandFlow.run(bay: a, paddock: p, daemonRoot: config.paths.root, integrators: integrators, runner: runner, host: host,
                                                    paddockHost: paddockHost, busy: busy, run: run, keepMarker: true, head: approved) }
        return try await settle(id, out ?? .failed("internal"), marker: true)
    }

    /// The bay's state from `out`, persisted, and the reply. Decision: a flow that failed without a block reason (git, the
    /// runner, cancelled) puts the bay back to `pronto` and is an error, the last green pre-check kept. l4-12: `marker`
    /// (the owner's flow), the bay's landing marker is removed only once the state is on disk.
    private func settle(_ id: UUID, _ out: BayLandFlow.Outcome, marker: Bool = false) async throws -> JSONValue {
        var reply: JSONValue?, failure: ProtocolError?
        switch out {
        case .landed(let sha, let p):
            moveBay(id, .aterrissado, precheck: p)
            reply = landReply(id, verdict: "verde", message: tr("baia aterrissada em \(sha.prefix(12))", "bay landed at \(sha.prefix(12))"), landed: sha)
        case .ask(let card, let p):
            moveBay(id, .pronto, precheck: p)
            if let i = ws.bays.firstIndex(where: { $0.id == id }) { ws.bays[i].decision = card }
            reply = landReply(id, verdict: "verde", message: tr("pre-check verde: a baia aguarda o dono para aterrissar (\(card.reasons.first ?? ""))",
                                                               "pre-check green: the bay waits for the owner to land (\(card.reasons.first ?? ""))"))
            if case .object(var o)? = reply {
                o["decision"] = .string("ask"); o["reasons"] = .array(card.reasons.map { .string($0) }); o["card"] = .string(card.id.uuidString)
                reply = .object(o)
            }
        case .blocked(let b):
            moveBay(id, .bloqueado, block: b)
            reply = landReply(id, verdict: "bloqueado", message: tr("baia bloqueada (\(b.kind.rawValue)): ", "bay blocked (\(b.kind.rawValue)): ") + b.message)
        case .precheck(.empty):
            moveBay(id, .pronto)
            reply = landReply(id, verdict: "nada", message: tr("nenhum commit da baia sobre a base: nada a aterrissar", "no commit of the bay over the base: nothing to land"))
        case .precheck(.cancelled):
            moveBay(id, .pronto)
            failure = landError(tr("verificação cancelada", "check cancelled"))
        case .precheck(.failed(let m)), .failed(let m):
            moveBay(id, .pronto)
            failure = ProtocolError(code: .unavailable, message: tr("o landing não terminou: \(m)", "the landing did not finish: \(m)"))
        case .precheck(.green), .precheck(.blocked):
            moveBay(id, .pronto)
            failure = ProtocolError(code: .internal, message: "internal: unexpected pre-check outcome")
        }
        try await persist()
        if marker { BayLandMarker.remove(id, daemonRoot: config.paths.root) }
        if let failure { throw failure }
        return reply ?? .null
    }

    private func landReply(_ id: UUID, verdict: String?, message: String, landed sha: String? = nil) -> JSONValue {
        guard let a = ws.bays.first(where: { $0.id == id }) else { return .object(["message": .string(message)]) }
        var o: [String: JSONValue] = ["name": .string(a.name), "state": .string(a.state.rawValue), "message": .string(message)]
        if let verdict { o["verdict"] = .string(verdict); o["needsOwner"] = .bool(sha == nil) }
        if let p = a.precheck, let v = try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(p)) { o["precheck"] = v }
        if a.state == .bloqueado, let b = a.blockedReason {
            o["blocked"] = Self.blockedJSON(b)
        }
        if let sha { o["landed"] = .bool(true); o["sha"] = .string(sha) }
        return .object(o)
    }

    /// The pre-check's runner: the tests' (`bayCheckRunner`), else a `.landing` slot of the machine's `CheckGate`, then
    /// the check under the profile of a Shepherd of the paddock (never unsandboxed when the daemon sandboxes terminals),
    /// bl-1: extended per call with writes in the pre-check's worktree (`BayPrecheckProfile`).
    private func bayRunner(shepherd: UUID?) async -> any BayCheckRunner {
        if let bayCheckRunner { return bayCheckRunner }
        let root = config.paths.root, home = config.sandboxHome
        let profile = home == nil ? nil : shepherd.map { SandboxLaunch.profileFile($0, root: root) }
        let env = RouterLoopHost.checkEnv(await loopUserEnv(), sandbox: home.flatMap { h in shepherd.map { ($0, root, config.shell, h) } })
        return GatedCheckRunner(gate: checkGate) { (c: String, d: URL, t: Duration) async throws(ProtocolError) -> ProcessResult in
            if home != nil, !(profile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false) {
                throw ProtocolError(code: .unavailable, message: tr("sem o perfil de sandbox de um Pastor do cercado: o pre-check não roda sem sandbox",
                                                                    "no sandbox profile of a Shepherd of the paddock: the pre-check does not run unsandboxed"))
            }
            // bl-1: the Shepherd's profile plus writes in this pre-check's worktree (`d`), written for this call and removed
            guard home != nil, let profile else { return try await RouterLoopHost.runCheck(c, in: d, profile: nil, env: env, timeout: t) }
            return try await BayPrecheckProfile.with(shepherdProfile: profile, dir: d, root: root) { (p: URL) async throws(ProtocolError) -> ProcessResult in
                try await RouterLoopHost.runCheck(c, in: d, profile: p, env: env, timeout: t)
            }
        }
    }
    /// r5-8: the pin the landing checks, read when it decides.
    func paddockAutoPin(_ id: UUID) -> String? { ws.paddocks.first { $0.id == id }?.autoPin }

    /// r5-8: `admin.paddock.auto-pin` (app only: no terminal command writes `autoPin`). r5-9: `--show` only reads (the
    /// pin, the HEAD's whole `LandPinInput` as `rule`, its full `hash`, whether they match); pinning needs `expect`, the
    /// `hash` of the `--show` the owner saw, and writes only when the HEAD's input hashes to it now (else `conflict`, nothing
    /// written): what is pinned is what was shown, never a rule an agent committed after. `--clear` drops the pin.
    func autoPinCommand(_ r: Request) async throws -> JSONValue {
        guard let i = ws.paddocks.firstIndex(where: { $0.id.uuidString.caseInsensitiveCompare(str(r, "paddock") ?? "") == .orderedSame }) else {
            throw ProtocolError(code: .notFound, message: "Paddock '\(str(r, "paddock") ?? "")' not found")
        }
        let id = ws.paddocks[i].id
        func reply(_ input: LandPinInput?) -> JSONValue {
            let f = ws.paddocks.first { $0.id == id }!
            var o: [String: JSONValue] = ["paddock": .string(f.id.uuidString), "name": .string(f.name), "pinned": .bool(f.autoPin != nil)]
            if let pin = f.autoPin { o["hash12"] = .string(String(pin.prefix(12))); o["matches"] = .bool(input?.hash == pin) }
            if let input {
                o["hash"] = .string(input.hash)
                if let v = try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(input)) { o["rule"] = v }
                if let auto = input.land.auto {
                    o["auto"] = .object(["maxFiles": .number(Double(auto.maxFiles)), "maxLines": .number(Double(auto.maxLines)),
                                         "denyPaths": .array(auto.denyPaths.map(JSONValue.string)),
                                         "allowPaths": .array(auto.allowPaths.map(JSONValue.string))])
                }
            }
            return .object(o)
        }
        func headInput() async throws -> LandPinInput? {
            switch await BayLandConfig.load(paddock: ws.paddocks[i]) {
            case .success(let c): return c.input
            case .failure(let e): throw e
            }
        }
        if flag(r, "clear") {
            ws.paddocks[i].autoPin = nil
        } else if flag(r, "show") {
            // bl-3: `landRule` (whether validated landing is on, where the rule goes) for Preferências › Laços
            let p = ws.paddocks[i], loaded = await BayLandConfig.load(paddock: p)
            let input = if case .success(let c) = loaded { c.input } else { nil as LandPinInput? }
            guard case .object(var o) = reply(input) else { return reply(input) }
            o["landRule"] = await landRuleJSON(p, loaded)
            return .object(o)
        } else {
            guard let expect = str(r, "expect"), !expect.isEmpty else {
                throw landError(tr("falta expect: o hash do --show que você viu", "missing expect: the hash of the --show you saw"))
            }
            guard let input = try await headInput(), input.land.auto != nil else {
                throw landError(tr("o collie-work.json do HEAD do cercado não tem factory.land.auto: nada a fixar",
                                   "the collie-work.json at the paddock's HEAD has no factory.land.auto: nothing to pin"))
            }
            guard input.hash == expect.lowercased() else {
                throw ProtocolError(code: .conflict, message: tr("a regra mudou depois de mostrada; recarregue", "the rule changed after it was shown; reload"))
            }
            guard let j = ws.paddocks.firstIndex(where: { $0.id == id }) else { throw ProtocolError(code: .notFound, message: "Paddock gone") }
            ws.paddocks[j].autoPin = input.hash
            try await persist()
            if let f = ws.paddocks.first(where: { $0.id == id }) { await hub.emit(.paddock(f)) }
            return reply(input)
        }
        try await persist()
        if let f = ws.paddocks.first(where: { $0.id == id }) { await hub.emit(.paddock(f)) }
        return reply(nil)
    }
}
