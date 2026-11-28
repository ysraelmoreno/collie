import Foundation
import CollieCore
import CollieProtocol

/// l4-6: the owner's landing of an andar. `andar.ready|land|cancel` (the Shepherd's, its own paddock) and
/// `admin.andar.ready|land|cancel` (the app's). The Shepherd's `land` only verifies (the pre-check of `factory.land` on
/// the paddock's base) and says the andar waits for the owner's click; only `admin.andar.land` lands (design: no agent
/// lands on the base without the file's conditions or the owner's click). The flow runs in a `Task` per andar
/// (`andarLandTasks`): its git and test wait off the router's actor, only its state moves on it.
extension CommandRouter {
    private func landError(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }

    func andarLandCommand(_ op: String, _ a: Andar, paddock p: Paddock, by shepherd: UUID?, owner: Bool, approved: String? = nil) async throws -> JSONValue {
        switch op {
        case "andar.ready":
            switch a.state {
            case .pronto: break
            case .ativo, .bloqueado: moveAndar(a.id, .pronto)   // bloqueado: as a new request, its reason cleared
            default: throw landError(tr("o andar '\(a.name)' está \(a.state.label): só um andar ativo ou bloqueado fica pronto",
                                        "the andar '\(a.name)' is \(a.state.label): only an active or blocked andar becomes ready"))
            }
            try await persist()
            // l4-12: the owner's `ready` resolves a `land-interrompido`: its marker goes once the state is on disk
            if owner { AndarLandMarker.remove(a.id, daemonRoot: config.paths.root) }
            return landReply(a.id, verdict: nil, message: tr("andar '\(a.name)' pronto", "andar '\(a.name)' ready"))
        case "andar.cancel":
            guard andarLandTasks[a.id] != nil else {
                throw landError(tr("o andar '\(a.name)' não está verificando: nada a cancelar", "the andar '\(a.name)' is not checking: nothing to cancel"))
            }
            await cancelAndarLand(a.id)
            return landReply(a.id, verdict: nil, message: tr("verificação do andar '\(a.name)' cancelada", "the andar '\(a.name)''s check was cancelled"))
        default:   // andar.land
            // marked before the first await (the actor is reentrant): a second land meanwhile is refused
            guard andarLandTasks[a.id] == nil, a.state != .verificando else {
                throw landError(tr("o andar '\(a.name)' já está verificando: espere o fim ou cancele com `andar cancel`",
                                   "the andar '\(a.name)' is already checking: wait for it or cancel with `andar cancel`"))
            }
            guard !andarDropping.contains(a.id) else { throw landError(tr("o andar '\(a.name)' está sendo descartado", "the andar '\(a.name)' is being dropped")) }
            guard [.ativo, .pronto, .bloqueado].contains(a.state) else {
                throw landError(tr("o andar '\(a.name)' está \(a.state.label): não aterrissa", "the andar '\(a.name)' is \(a.state.label): it does not land"))
            }
            let id = a.id
            let t = Task { try await self.andarLandFlow(id, paddock: p, by: shepherd, owner: owner, approved: approved) }
            andarLandTasks[id] = t
            defer { andarLandTasks[id] = nil }
            return try await t.value
        }
    }

    /// r5-5: `admin.andar.cards`, every andar's landing card in the workspace by `createdAt` then name; `current` false
    /// once the andar moved on (a new commit, another state): the app shows it stale, an answer to it is refused.
    func andarCards() async -> JSONValue {
        let iso = ISO8601DateFormatter()
        var rows: [(at: Date, name: String, row: JSONValue)] = []
        for a in ws.andares {
            guard let d = a.decision, let p = ws.paddocks.first(where: { $0.id == a.paddockId }) else { continue }
            let head = await andarHead(a, paddock: p)
            var pc: [String: JSONValue] = ["baseCommit": .string(String(d.baseCommit.prefix(12))), "andarHead": .string(String(d.andarHead.prefix(12)))]
            if let k = a.precheck, k.andarHead == d.andarHead, k.baseCommit == d.baseCommit {
                pc["mode"] = .string(k.mode.rawValue); pc["tests"] = .string(k.tests)
            }
            var o: [String: JSONValue] = [
                "card": .string(d.id.uuidString), "paddock": .string(p.id.uuidString), "paddockName": .string(p.name),
                "andar": .string(a.name), "branch": .string(a.branch), "reasons": .array(d.reasons.map { .string($0) }),
                "curator": .array(d.curator.map { .string($0) }), "createdAt": .string(iso.string(from: d.createdAt)),
                "precheck": .object(pc), "current": .bool(head.map { d.isCurrent(for: a, headNow: $0) } ?? false),
            ]
            if let s = d.stats { o["stats"] = .object(["files": .number(Double(s.files)), "lines": .number(Double(s.lines))]) }
            rows.append((d.createdAt, a.name, .object(o)))
        }
        rows.sort { $0.at != $1.at ? $0.at < $1.at : $0.name < $1.name }
        return .object(["cards": .array(rows.map(\.row))])
    }

    /// r5-5: `admin.andar.answer`, the owner's answer to the card `card` of `a` (only the app: `admin.*` refuses a
    /// terminal's token). The id must be the andar's card now (an old screen is a `conflict`). `deny` drops the card, the
    /// andar `pronto` with its pre-check. `allow` lands only while the card is current (same head, `pronto`): the owner's
    /// flow (`admin.andar.land`: the kept pre-check when it still holds for the pair, else a new one, never the risk nor
    /// the curator again), bound to the card's head; an andar that moved loses the card and nothing lands.
    func answerAndarCard(_ r: Request, _ a: Andar, paddock p: Paddock) async throws -> JSONValue {
        let allow = flag(r, "allow"), deny = flag(r, "deny")
        guard allow != deny else { throw landError(tr("responda com --allow ou --deny (um dos dois)", "answer with --allow or --deny (one of them)")) }
        let card = try need(r, "card")
        let stale = ProtocolError(code: .conflict, message: tr("este card não é mais o do andar; recarregue", "this card is no longer the andar's; reload"))
        let busy = ProtocolError(code: .conflict, message: tr("o andar '\(a.name)' já está em andamento", "the andar '\(a.name)' is already in progress"))
        guard let d = a.decision, d.id.uuidString.caseInsensitiveCompare(card) == .orderedSame else { throw stale }
        guard andarLandTasks[a.id] == nil else { throw busy }
        if deny {
            try await clearCard(a.id)
            return .object(["denied": .bool(true), "name": .string(a.name), "state": .string(a.state.rawValue)])
        }
        let head = await andarHead(a, paddock: p)
        // after the await (the actor is reentrant): still this card, no landing started meanwhile; from here to the
        // landing's task no await, so a second `allow` finds the task
        guard let now = ws.andares.first(where: { $0.id == a.id }), now.decision == d else { throw stale }
        guard andarLandTasks[a.id] == nil else { throw busy }
        guard let head, d.isCurrent(for: now, headNow: head) else {
            try await clearCard(a.id)
            throw ProtocolError(code: .conflict, message: AndarLandFlow.headChanged)
        }
        return try await andarLandCommand("andar.land", now, paddock: p, by: nil, owner: true, approved: d.andarHead)
    }

    private func andarHead(_ a: Andar, paddock p: Paddock) async -> String? {
        let git = fieldGit(p)
        return (try? await git.laneGit(["rev-parse", "--verify", "\(a.branch)^{commit}"], in: git.dir))
            .flatMap { $0.status == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
    }

    private func clearCard(_ id: UUID) async throws {
        guard let i = ws.andares.firstIndex(where: { $0.id == id }) else { return }
        ws.andares[i].decision = nil
        let a = ws.andares[i], hub = hub
        try await persist()
        Task { await hub.emit(.andar(a)) }
    }

    /// Cancels the land flow of `id` (if any) and waits for its end: its pre-check worktree removed, the andar `pronto`.
    func cancelAndarLand(_ id: UUID) async {
        guard let t = andarLandTasks[id] else { return }
        t.cancel()
        _ = try? await t.value
    }

    /// l4-8: the land flow host's starter (who `othersWorking` leaves out). The owner's land touches the paddock's tree,
    /// so no one of the paddock is its starter (a fresh id): the paddock's Shepherd in a turn is seen and the land waits
    /// for its end. The Shepherd's own `andar.land` only verifies, in a worktree of its own: the Shepherd is its starter.
    static func andarLandStarter(shepherd: UUID?, owner: Bool) -> UUID { owner ? UUID() : shepherd ?? UUID() }

    /// l4-10: the paddock's Shepherd of a land flow: the caller, else the paddock's first. Never filtered by sandbox (a
    /// daemon without terminal sandbox has no `sandboxHome`, and with no Shepherd chosen the busy look would count it
    /// while it only waits, and the integrator would get a random starter); `andarRunner` refuses to run without its profile.
    func landShepherd(paddock: UUID, caller: UUID?) -> UUID? {
        caller ?? ws.terminals.first(where: { $0.isShepherd && $0.paddockId == paddock })?.id
    }

    /// l4-8/l4-10: the starter of the host the paddock's integrator keeps: its Shepherd; a fresh id only with none.
    static func paddockHostStarter(_ shepherd: UUID?) -> UUID { shepherd ?? UUID() }

    /// At the daemon's start: no flow outlives its daemon, so an andar left `verificando` is `pronto` again (its
    /// `precheck-*` worktree goes with the start sweep, `sweepOrphanLanes`). l4-8: first, a landing cut off in a paddock's
    /// tree (`AndarLandMarker`) is repaired, or its andar `bloqueado` with the tree left as it is.
    /// l4-9: it runs before any client can authenticate (`Daemon.start`); even so a live flow of this daemon (its task,
    /// or its marker by `andarRun`) is no crash: neither repaired nor put back to `pronto`.
    /// l4-12: the markers go only after the states are on disk (`AndarLandMarker.repair`'s `persist`); an andar already
    /// `bloqueado(land-interrompido)` keeps its marker and is not repaired again until the owner resolves it.
    /// l4-13: an andar `aterrissado` has its marker removed without a repair (`settled`): its `made` is in the landed history.
    /// l4-14: only `aterrissado`. A dropped andar (`andar drop` removed its record; a `descartado` record is only old data,
    /// read, never written) still runs the repair: its unproven `made` undone, a rebase or merge aborted.
    /// l4-18: its outcome reaches the owner as an `AndarOrphanWarning`, never as an andar.
    func resetAndaresLeftChecking() async {
        let run = andarRun, flowing = Set(andarLandTasks.keys)
        let held = Set(ws.andares.filter { $0.state == .bloqueado && $0.blockedReason?.kind == .landInterrompido }.map(\.id))
        let final = Set(ws.andares.filter { $0.state == .aterrissado }.map(\.id))
        let known = Set(ws.andares.filter { $0.state != .descartado }.map(\.id))
        await AndarLandMarker.repair(daemonRoot: config.paths.root, live: { $0.daemon == run || flowing.contains($0.andar) || held.contains($0.andar) },
                                     settled: { final.contains($0.andar) && !flowing.contains($0.andar) },
                                     dropped: { !known.contains($0.andar) },
                                     persist: { [self] found in await self.settleRepairs(found) })
    }

    /// The start's states from the repair's results, then `verificando` back to `pronto`, persisted. false: not on disk.
    private func settleRepairs(_ found: [(andar: UUID, result: AndarLandMarker.Repaired)]) async -> Bool {
        var changed = false, orphans: [UUID] = [], warned: [Andar] = []   // l4-13: also an andar whose state refuses the block (final)
        var notices: [AndarOrphanWarning] = [], cleared: [UUID] = []
        let root = config.paths.root
        for (id, r) in found {
            guard andarLandTasks[id] == nil else { continue }
            // l4-18: an andar gone (`andar drop` removes the record; a `descartado` record is old data) has no card: its
            // warning goes on its own channel, one per marker, written before the marker goes; a `retry` keeps the marker
            guard let i = ws.andares.firstIndex(where: { $0.id == id }), ws.andares[i].state != .descartado else {
                let w = Self.orphanWarning(id, r, marker: AndarLandMarker.load(id, daemonRoot: root), daemonRoot: root)
                if let w {
                    if AndarOrphanWarning.load(id, daemonRoot: root) != w {
                        guard w.save(daemonRoot: root) else { return false }   // unsaved: the marker stays, the next start tells it
                        notices.append(w)
                    }
                } else if AndarOrphanWarning.load(id, daemonRoot: root) != nil {
                    AndarOrphanWarning.remove(id, daemonRoot: root); cleared.append(id)
                }
                if !Self.retrying(r) { orphans.append(id) }
                continue
            }
            if ws.andares[i].state == .pronto { _ = ws.andares[i].go(.verificando) }   // `recoverAndares` moved it from there
            switch r {
            case .back, .undone, .landed:
                if case .landed = r { changed = ws.andares[i].go(.aterrissado) || changed }
                // l4-15: a final andar's warning from an earlier start goes once its undo ran (or `made` was proven)
                if ws.andares[i].state != .bloqueado, ws.andares[i].blockedReason != nil {
                    ws.andares[i].blockedReason = nil; changed = true; warned.append(ws.andares[i])
                }
            case .blocked(let b), .retry(let b):
                if AndarLand.block(b, on: &ws.andares[i]) { changed = true; continue }
                // l4-15: a final andar keeps its state; the reason goes on its card and event (the owner's, as a block's).
                // Only a final `blocked` loses its marker; a `retry` keeps it and runs again at the next start.
                ws.andares[i].blockedReason = b; changed = true; warned.append(ws.andares[i])
                if !Self.retrying(r) { orphans.append(id) }
            }
        }
        for i in ws.andares.indices where ws.andares[i].state == .verificando && andarLandTasks[ws.andares[i].id] == nil {
            changed = ws.andares[i].go(.pronto) || changed
        }
        if changed { do { try await persist() } catch { return false } }
        let hub = hub
        for a in warned { Task { await hub.emit(.andar(a)) } }
        for w in notices { Task { await hub.emit(.andarWarning(w)) } }
        for id in cleared { Task { await hub.emit(.andarWarningRemoved(id)) } }
        for id in orphans { AndarLandMarker.remove(id, daemonRoot: config.paths.root) }
        return true
    }

    private static func retrying(_ r: AndarLandMarker.Repaired) -> Bool { if case .retry = r { true } else { false } }

    /// l4-18: the owner's warning of the repair `r` of a gone andar's marker `m`; nil: nothing to tell (nothing undone, or
    /// `made` proven and kept). The motivo is the block's code (`AndarLandMarker.interrupted`'s first word).
    static func orphanWarning(_ id: UUID, _ r: AndarLandMarker.Repaired, marker m: AndarLandMarker?, daemonRoot: URL) -> AndarOrphanWarning? {
        let who = tr("andar descartado \(id.uuidString.prefix(8))", "dropped andar \(id.uuidString.prefix(8))")
        let base = m?.baseCommit ?? "", branch = m?.branch ?? "?", path = m?.paddockPath ?? ""
        func code(_ b: AndarBlock) -> String {
            b.detail.first.flatMap { $0.split(separator: ":").first.map(String.init) }.flatMap { $0.contains(" ") ? nil : $0 } ?? b.kind.rawValue
        }
        let dismiss = tr("apague \(AndarOrphanWarning.file(id, daemonRoot: daemonRoot).lastPathComponent) em andar-warnings/ para dispensar",
                         "delete \(AndarOrphanWarning.file(id, daemonRoot: daemonRoot).lastPathComponent) in andar-warnings/ to dismiss")
        switch r {
        case .back, .landed: return nil
        case .undone:
            return AndarOrphanWarning(andarId: id, paddockPath: path, motivo: "base-desfeita", baseCommit: base, markerKept: false,
                                      message: tr("\(who): o landing interrompido foi desfeito, base \(branch) desfeita para \(base.prefix(12)); \(dismiss)",
                                                  "\(who): the cut-off landing was undone, base \(branch) reset to \(base.prefix(12)); \(dismiss)"))
        case .blocked(let b):
            return AndarOrphanWarning(andarId: id, paddockPath: path, motivo: code(b), baseCommit: base, markerKept: false,
                                      message: tr("\(who), landing interrompido (\(code(b))): o Collie não mexeu na base nem guarda o marcador; veja `git log` no cercado; \(dismiss). \(b.detail.first ?? "")",
                                                  "\(who), landing cut off (\(code(b))): Collie left the base and keeps no marker; see `git log` in the paddock; \(dismiss). \(b.detail.first ?? "")"))
        case .retry(let b):
            return AndarOrphanWarning(andarId: id, paddockPath: path, motivo: code(b), baseCommit: base, markerKept: true,
                                      message: tr("\(who), landing interrompido (\(code(b))): o marcador fica e o próximo start desfaz quando o cercado deixar; para encerrar sem desfazer, apague andar-landing/\(id.uuidString).json. \(b.detail.first ?? "")",
                                                  "\(who), landing cut off (\(code(b))): the marker stays and the next start undoes it once the paddock allows; to end it without undoing, delete andar-landing/\(id.uuidString).json. \(b.detail.first ?? "")"))
        }
    }

    /// The andar `id` moved to `next` (`go`'s rules; already there is fine), with `precheck` when given, and its event.
    @discardableResult
    private func moveAndar(_ id: UUID, _ next: Andar.State, block: AndarBlock? = nil, precheck: AndarPrecheck? = nil) -> Bool {
        guard let i = ws.andares.firstIndex(where: { $0.id == id }) else { return false }
        if let precheck { ws.andares[i].precheck = precheck }
        let ok = if next == .bloqueado, let block { AndarLand.block(block, on: &ws.andares[i]) }
                 else { ws.andares[i].state == next || ws.andares[i].go(next) }
        let a = ws.andares[i], hub = hub
        Task { await hub.emit(.andar(a)) }
        return ok
    }

    /// The flow: config, pre-check (and for the owner, the landing), then the andar's state from the outcome, persisted.
    /// r5-5: `approved`, the andar head the owner's card answer said yes to: any other head is not landed.
    private func andarLandFlow(_ id: UUID, paddock p: Paddock, by shepherd: UUID?, owner: Bool, approved: String? = nil) async throws -> JSONValue {
        guard let a = ws.andares.first(where: { $0.id == id }) else { throw ProtocolError(code: .notFound, message: "andar sumiu") }
        let land: AndarLandConfig
        switch await AndarLandConfig.load(paddock: p) {
        case .success(let c): land = c
        case .failure(let e): throw e
        }
        guard let input = land.input else {
            throw landError(tr("landing validado desligado: acrescente `factory.land` ao collie-work.json do cercado",
                               "validated landing is off: add `factory.land` to the paddock's collie-work.json"))
        }
        let rules = input.land
        if a.state == .ativo { moveAndar(id, .pronto) }   // design: `ativo → pronto` implicit when the owner asks to land
        // r5-4: a new land judges a new pair: the old card goes (the new one, if any, replaces it)
        if let i = ws.andares.firstIndex(where: { $0.id == id }) { ws.andares[i].decision = nil }
        moveAndar(id, .verificando)
        try await persist()
        if let b = await AndarLand.gates(andar: a, paddock: p, rules: rules, daemonRoot: config.paths.root) {
            return try await settle(id, .blocked(b), marker: owner)   // no pre-check spent; the last one kept
        }
        // l4-10: one Shepherd for the busy look, the hosts and the runner, sandboxed or not (only the runner needs a profile)
        let shepherdId = landShepherd(paddock: p.id, caller: shepherd)
        let host = RouterLoopHost(router: self, starter: Self.andarLandStarter(shepherd: shepherdId, owner: owner), root: config.paths.root, work: UUID(), paddock: p.id,
                                  dir: URL(fileURLWithPath: p.path), sandbox: config.sandboxHome.map { (home: $0, shell: config.shell) })
        // l4-8: the paddock's integrator, if this land makes it, keeps a host whose starter is the paddock's Shepherd (as the
        // fields' and the loop's), never the owner's fresh one
        let paddockHost = RouterLoopHost(router: self, starter: Self.paddockHostStarter(shepherdId), root: config.paths.root, work: UUID(), paddock: p.id,
                                         dir: URL(fileURLWithPath: p.path), sandbox: config.sandboxHome.map { (home: $0, shell: config.shell) })
        let runner = await andarRunner(shepherd: shepherdId)
        // l4-9: who blocks the paddock's tree, as for a field: the paddock's Shepherd only waiting (a `field land` queued
        // behind this landing, a `work wait`) is not in a turn, or the queue and the Shepherd would wait on each other
        let dir = URL(fileURLWithPath: p.path), pid = p.id
        let busy: @Sendable () async -> String? = { [self] in await self.fieldPaddockBusy(paddock: pid, dir: dir, shepherd: shepherdId) }
        let run = andarRun
        guard owner else {
            // r5-6: the calling Shepherd is in its own turn (this request) while the land waits for the paddock to be free:
            // a hold, so `fieldPaddockBusy` leaves it out (only it, never another terminal), released on any exit (error or
            // cancel included). Only the caller's own id: with no caller, nobody's turn is ours.
            // r5-7: not `fieldLandHolds` (the `field land`'s, a bare count: debt kept), but a wait as `ownWaits`' with the
            // client's pid and the activity `seq`: `shepherdSkip`'s filter drops it once the client is gone (MCP timeout,
            // Ctrl-C: this `Task` goes on) or the Shepherd called another tool since (a real turn). Its `work` is the andar's
            // id, never a work's, so the loop's `liveWaits(on:)` never counts it.
            let hold = shepherd.map { ($0, ownWaitBegan($0, on: id, pid: Self.requestPeer)) }
            defer { if let hold { ownWaitEnded(hold.0, hold.1) } }
            let out = await AndarPrecheckRunner.run(andar: a, paddock: p, rules: rules, baseCommit: land.baseCommit, runner: runner,
                                                    host: host, now: { Date() })
            switch out {
            case .green(let g, _):
                // r5-4: `auto` within the limits lands now (no agent lands without the file's conditions); else the owner's card
                let judge = andarCurator ?? { a, p, pc, stats in await AndarCurator.judge(andar: a, paddock: p, precheck: pc, diff: stats, host: host) }
                let after = await AndarLandFlow.afterGreen(andar: a, paddock: p, precheck: g, input: input, daemonRoot: config.paths.root,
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
        var out: AndarLandFlow.Outcome?
        let head = (try? await host.laneGit(["rev-parse", "--verify", "\(a.branch)^{commit}"], in: URL(fileURLWithPath: p.repoRoot)))
            .flatMap { $0.status == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
        if let approved, head != approved { return try await settle(id, .failed(AndarLandFlow.headChanged), marker: true) }
        if let pc = a.precheck, let head, pc.matches(base: land.baseCommit, head: head, mode: rules.mode) {
            switch await AndarLand.land(andar: a, paddock: p, precheck: pc, rules: rules, daemonRoot: config.paths.root,
                                        integrators: integrators, host: host, paddockHost: paddockHost, busy: busy, run: run, keepMarker: true) {
            case .landed(let sha): out = .landed(sha: sha, precheck: pc)
            case .redo: out = nil
            case .blocked(let b): out = .blocked(b)
            case .failed(let m): out = .failed(m)
            }
        }
        if out == nil { out = await AndarLandFlow.run(andar: a, paddock: p, daemonRoot: config.paths.root, integrators: integrators, runner: runner, host: host,
                                                    paddockHost: paddockHost, busy: busy, run: run, keepMarker: true, head: approved) }
        return try await settle(id, out ?? .failed("internal"), marker: true)
    }

    /// The andar's state from `out`, persisted, and the reply. Decision: a flow that failed without a block reason (git, the
    /// runner, cancelled) puts the andar back to `pronto` and is an error, the last green pre-check kept. l4-12: `marker`
    /// (the owner's flow), the andar's landing marker is removed only once the state is on disk.
    private func settle(_ id: UUID, _ out: AndarLandFlow.Outcome, marker: Bool = false) async throws -> JSONValue {
        var reply: JSONValue?, failure: ProtocolError?
        switch out {
        case .landed(let sha, let p):
            moveAndar(id, .aterrissado, precheck: p)
            reply = landReply(id, verdict: "verde", message: tr("andar aterrissado em \(sha.prefix(12))", "andar landed at \(sha.prefix(12))"), landed: sha)
        case .ask(let card, let p):
            moveAndar(id, .pronto, precheck: p)
            if let i = ws.andares.firstIndex(where: { $0.id == id }) { ws.andares[i].decision = card }
            reply = landReply(id, verdict: "verde", message: tr("pre-check verde: o andar aguarda o dono para aterrissar (\(card.reasons.first ?? ""))",
                                                               "pre-check green: the andar waits for the owner to land (\(card.reasons.first ?? ""))"))
            if case .object(var o)? = reply {
                o["decision"] = .string("ask"); o["reasons"] = .array(card.reasons.map { .string($0) }); o["card"] = .string(card.id.uuidString)
                reply = .object(o)
            }
        case .blocked(let b):
            moveAndar(id, .bloqueado, block: b)
            reply = landReply(id, verdict: "bloqueado", message: tr("andar bloqueado (\(b.kind.rawValue)): ", "andar blocked (\(b.kind.rawValue)): ") + b.message)
        case .precheck(.empty):
            moveAndar(id, .pronto)
            reply = landReply(id, verdict: "nada", message: tr("nenhum commit do andar sobre a base: nada a aterrissar", "no commit of the andar over the base: nothing to land"))
        case .precheck(.cancelled):
            moveAndar(id, .pronto)
            failure = landError(tr("verificação cancelada", "check cancelled"))
        case .precheck(.failed(let m)), .failed(let m):
            moveAndar(id, .pronto)
            failure = ProtocolError(code: .unavailable, message: tr("o landing não terminou: \(m)", "the landing did not finish: \(m)"))
        case .precheck(.green), .precheck(.blocked):
            moveAndar(id, .pronto)
            failure = ProtocolError(code: .internal, message: "internal: unexpected pre-check outcome")
        }
        try await persist()
        if marker { AndarLandMarker.remove(id, daemonRoot: config.paths.root) }
        if let failure { throw failure }
        return reply ?? .null
    }

    private func landReply(_ id: UUID, verdict: String?, message: String, landed sha: String? = nil) -> JSONValue {
        guard let a = ws.andares.first(where: { $0.id == id }) else { return .object(["message": .string(message)]) }
        var o: [String: JSONValue] = ["name": .string(a.name), "state": .string(a.state.rawValue), "message": .string(message)]
        if let verdict { o["verdict"] = .string(verdict); o["needsOwner"] = .bool(sha == nil) }
        if let p = a.precheck, let v = try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(p)) { o["precheck"] = v }
        if a.state == .bloqueado, let b = a.blockedReason {
            o["blocked"] = Self.blockedJSON(b)
        }
        if let sha { o["landed"] = .bool(true); o["sha"] = .string(sha) }
        return .object(o)
    }

    /// The pre-check's runner: the tests' (`andarCheckRunner`), else a `.landing` slot of the machine's `CheckGate`, then
    /// the check under the profile of a Shepherd of the paddock (never unsandboxed when the daemon sandboxes terminals).
    private func andarRunner(shepherd: UUID?) async -> any AndarCheckRunner {
        if let andarCheckRunner { return andarCheckRunner }
        let root = config.paths.root, home = config.sandboxHome
        let profile = home == nil ? nil : shepherd.map { SandboxLaunch.profileFile($0, root: root) }
        let env = RouterLoopHost.checkEnv(await loopUserEnv(), sandbox: home.flatMap { h in shepherd.map { ($0, root, config.shell, h) } })
        return GatedCheckRunner(gate: checkGate) { (c: String, d: URL, t: Duration) async throws(ProtocolError) -> ProcessResult in
            if home != nil, !(profile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false) {
                throw ProtocolError(code: .unavailable, message: tr("sem o perfil de sandbox de um Pastor do cercado: o pre-check não roda sem sandbox",
                                                                    "no sandbox profile of a Shepherd of the paddock: the pre-check does not run unsandboxed"))
            }
            return try await RouterLoopHost.runCheck(c, in: d, profile: profile, env: env, timeout: t)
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
            switch await AndarLandConfig.load(paddock: ws.paddocks[i]) {
            case .success(let c): return c.input
            case .failure(let e): throw e
            }
        }
        if flag(r, "clear") {
            ws.paddocks[i].autoPin = nil
        } else if flag(r, "show") {
            return reply((try? await headInput()) ?? nil)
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
