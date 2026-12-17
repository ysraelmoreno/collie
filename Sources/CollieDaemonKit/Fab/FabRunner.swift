import Foundation
import CollieCore
import CollieProtocol

actor FabRunner {
    static let checkTimeout: Duration = .seconds(1800)
    static let failureMax = 4000
    static let landRedo = 2

    let state: FabState
    let host: any FabHost
    private let clock: any Clock<Duration>
    private var docs: [String: FabDoc] = [:]
    private var tasks: [String: [String: Task<Void, Never>]] = [:]

    init(state: FabState, host: any FabHost, clock: any Clock<Duration> = ContinuousClock()) {
        self.state = state
        self.host = host
        self.clock = clock
    }

    func start(_ flow: String, doc: FabDoc, cwd: String) async {
        docs[flow] = doc
        let idle = tasks[flow]?.isEmpty ?? true
        await state.update(flow) { r in
            r.cwd = cwd
            r.status = .running
            guard idle else { return }
            for i in r.items.indices where r.items[i].phase == .running { r.items[i].phase = .waiting }
        }
        await schedule(flow)
    }

    func add(_ flow: String, _ item: FabItem) async {
        guard docs[flow] != nil else { return }
        let at = host.now()
        await state.update(flow) { r in
            guard !r.items.contains(where: { $0.id == item.id }) else { return }
            r.items.append(FabItemState(id: item.id, flow: flow, step: "", phase: .waiting, attempts: [:], loops: [:],
                                        events: [FabEvent(at: at, text: "queued")], item: item))
        }
        await schedule(flow)
    }

    func stop(_ flow: String) async {
        let live = tasks[flow] ?? [:]
        tasks[flow] = nil
        await state.update(flow) { r in
            r.status = .off
            for i in r.items.indices where r.items[i].phase == .running { r.items[i].phase = .waiting }
        }
        for t in live.values { t.cancel() }
    }

    func live(_ flow: String) -> Int { tasks[flow]?.count ?? 0 }

    static func wip(_ doc: FabDoc) -> Int {
        let first = doc.steps.first { s in if case .source = s.kind { false } else { true } }
        guard let first, let lane = doc.lanes.first(where: { $0.steps.contains(first.id) }) ?? doc.lanes.first else { return Int.max }
        return Swift.max(1, lane.wip)
    }

    private func schedule(_ flow: String) async {
        guard let doc = docs[flow], let run = await state.get(flow), run.status == .running else { return }
        let limit = Self.wip(doc)
        var live = tasks[flow] ?? [:]
        for item in run.items where item.phase == .waiting && live[item.id] == nil {
            guard live.count < limit else { break }
            let id = item.id
            live[id] = Task { [weak self] in
                await self?.drive(flow, id)
                await self?.finished(flow, id)
            }
        }
        tasks[flow] = live
    }

    private func finished(_ flow: String, _ id: String) async {
        tasks[flow]?[id] = nil
        await schedule(flow)
    }

    private func edit(_ flow: String, _ id: String, _ change: @escaping @Sendable (inout FabItemState) -> Void) async {
        await state.update(flow) { r in
            guard let i = r.items.firstIndex(where: { $0.id == id }) else { return }
            change(&r.items[i])
        }
    }

    private func log(_ flow: String, _ id: String, _ text: String) async {
        let at = host.now()
        await edit(flow, id) { $0.events.append(FabEvent(at: at, text: text)) }
    }

    private func park(_ flow: String, _ id: String) async {
        await edit(flow, id) { if $0.phase == .running { $0.phase = .waiting } }
    }

    private func stopwatch() -> @Sendable () -> Duration {
        let host = host, start = host.now()
        return { .seconds(host.now().timeIntervalSince(start)) }
    }

    private func drive(_ flow: String, _ id: String) async {
        guard let doc = docs[flow], let item = await state.get(flow)?.items.first(where: { $0.id == id }) else { return }
        guard !Task.isCancelled else { return }
        let machine = FabMachine(doc: doc)
        await edit(flow, id) { $0.phase = .running }
        let bay: BayRef
        do { bay = try await host.openBay(item: item.item ?? FabItem(id: id), flow: flow, existing: item.bay) } catch {
            if Task.isCancelled { await park(flow, id); return }
            let why = FabIntake.clean(error.message, max: 500)
            await edit(flow, id) { $0.phase = .blocked; $0.note = why }
            await log(flow, id, "bay: " + why)
            return
        }
        if Task.isCancelled { await park(flow, id); return }
        await edit(flow, id) { $0.bay = bay; $0.bayId = bay.id }
        var cursor: FabItemCursor
        var queue: [FabEffect]
        if let c = item.cursor {
            cursor = c
            queue = Self.resume(c, doc)
        } else {
            (cursor, queue) = machine.start(item: FabItemInput(id: id))
        }
        var failure = item.failure
        await save(flow, id, cursor, doc, failure)
        let elapsed = stopwatch()
        while !queue.isEmpty {
            let fx = queue.removeFirst()
            if Task.isCancelled { await park(flow, id); return }
            guard let event = await perform(fx, doc, bay, &failure, flow, id) else { continue }
            if Task.isCancelled { await park(flow, id); return }
            var (next, more) = machine.step(cursor, event)
            if doc.budget.minutes != nil, next.phase == .running {
                let (late, extra) = machine.step(next, .elapsed(Int(elapsed().components.seconds / 60)))
                next = late
                more += extra
            }
            cursor = next
            queue += more
            await save(flow, id, cursor, doc, failure)
        }
        await finish(flow, id, cursor, bay)
    }

    private func finish(_ flow: String, _ id: String, _ cursor: FabItemCursor, _ bay: BayRef) async {
        switch cursor.phase {
        case .done:
            await edit(flow, id) { $0.phase = .done }
            await host.closeBay(bay)
        case .failed:
            await edit(flow, id) { $0.phase = .failed }
            await host.closeBay(bay)
        case .deferred:
            await edit(flow, id) { $0.phase = .blocked }
        case .running:
            await edit(flow, id) { $0.phase = .human }
        }
    }

    private func save(_ flow: String, _ id: String, _ cursor: FabItemCursor, _ doc: FabDoc, _ failure: String?) async {
        let current = doc.steps.first { cursor.stage[$0.id] != nil }?.id
        await edit(flow, id) { s in
            s.cursor = cursor
            if let current { s.step = current }
            s.attempts = cursor.runs
            s.loops = cursor.loops
            s.failure = failure
        }
    }

    static func resume(_ c: FabItemCursor, _ doc: FabDoc) -> [FabEffect] {
        guard c.phase == .running else { return [] }
        if let b = c.blocked { return [.askHuman(b)] }
        return doc.steps.compactMap { s in
            guard let st = c.stage[s.id] else { return nil }
            switch (s.kind, st) {
            case (.expand, .run): return .runExpand(s.id)
            case (.land, .run): return .land(s.id)
            case (_, .run): return .runTask(s.id)
            case (_, .check): return .check(s.id)
            case (.review, .judge): return .review(s.id, c.runs[s.id] ?? 1)
            case (_, .judge): return .judge(s.id)
            case (_, .human): return .askHuman(s.id)
            }
        }
    }

    static func command(_ s: FabStep) -> String? {
        switch s.kind {
        case .task(_, _, _, let check, _, _): check.flatMap { $0.isEmpty ? nil : $0 }
        case .decide(let check, _, _): check.flatMap { $0.isEmpty ? nil : $0 }
        default: nil
        }
    }

    private func judged(_ sid: String, _ v: FabVerdict, _ failure: inout String?, _ flow: String, _ id: String) async -> FabEventIn {
        if v.pass {
            await log(flow, id, "\(sid) pass")
            failure = nil
            return .passed(sid)
        }
        let why = tr("o juiz de '\(sid)' reprovou:", "the judge of '\(sid)' failed it:") + "\n" + String(v.findings.suffix(Self.failureMax))
        failure = why
        await log(flow, id, "\(sid) fail")
        return .failed(sid, why)
    }

    static func summary(_ sid: String, _ doc: FabDoc, _ failure: String?) -> String {
        let head: String
        if case .human? = doc.steps.first(where: { $0.id == sid })?.kind {
            head = tr("o fluxo pede sua aprovação", "the flow asks for your approval")
        } else {
            head = tr("o passo não passou e não tem volta: Permitir aceita o passo, Negar encerra o item",
                      "the step did not pass and has no way back: Allow accepts the step, Deny ends the item")
        }
        return head + (failure.map { "\n" + String($0.suffix(600)) } ?? "")
    }

    private func landing(_ sid: String, _ doc: FabDoc, _ bay: BayRef, _ failure: inout String?, _ flow: String, _ id: String) async -> FabEventIn {
        guard let status = await state.get(flow)?.status, [.running, .paused].contains(status) else {
            await log(flow, id, "land \(sid) without allow")
            return .blocked(tr("a fábrica está sem o Allow do fluxo: nada é entregue", "the factory has no flow Allow: nothing lands"))
        }
        await log(flow, id, "land \(sid)" + (FabJudge.judgeOnly(doc, sid) ? " judge-only" : ""))
        var redo = 0
        while true {
            switch await host.land(bay: bay, flow: flow) {
            case .landed(let sha):
                failure = nil
                await log(flow, id, "landed " + FabIntake.clean(sha, max: 64))
                return .passed(sid)
            case .redo where redo < Self.landRedo && !Task.isCancelled:
                redo += 1
                await log(flow, id, "land \(sid) redo")
            case .redo:
                let why = tr("a base mudou durante a entrega de '\(sid)'", "the base moved during the landing of '\(sid)'")
                failure = why
                await log(flow, id, "land \(sid) base moved")
                return .failed(sid, why)
            case .blocked(let reason):
                let why = tr("a entrega de '\(sid)' não passou:", "the landing of '\(sid)' did not pass:") + "\n" + String(reason.suffix(Self.failureMax))
                failure = why
                await log(flow, id, "land \(sid) blocked")
                return .failed(sid, why)
            }
        }
    }

    private func perform(_ fx: FabEffect, _ doc: FabDoc, _ bay: BayRef, _ failure: inout String?, _ flow: String, _ id: String) async -> FabEventIn? {
        func step(_ sid: String) -> FabStep? { doc.steps.first { $0.id == sid } }
        switch fx {
        case .runTask(let sid):
            guard let s = step(sid), case .task(_, let spec, _, _, _, _) = s.kind else {
                return .failed(sid, tr("o passo '\(sid)' não é uma tarefa", "step '\(sid)' is not a task"))
            }
            await log(flow, id, "task \(sid)")
            switch await host.runTask(s, bay: bay, spec: spec, failure: failure) {
            case .passed:
                failure = nil
                return .passed(sid)
            case .failed(let why):
                failure = String(why.suffix(Self.failureMax))
                await log(flow, id, "task \(sid) failed")
                return .failed(sid, failure ?? "")
            case .blocked(let why):
                await log(flow, id, "task \(sid) blocked")
                return .blocked(String(why.suffix(Self.failureMax)))
            }
        case .check(let sid):
            guard let s = step(sid), let cmd = Self.command(s) else { return .passed(sid) }
            await log(flow, id, "check \(sid)")
            let r = await host.check(cmd, bay: bay, timeout: Self.checkTimeout)
            if r.passed { return .passed(sid) }
            let why = tr("a conferência de '\(sid)' falhou:", "the check of '\(sid)' failed:") + "\n" + String(r.output.suffix(Self.failureMax))
            failure = why
            await log(flow, id, "check \(sid) failed")
            return .failed(sid, why)
        case .judge(let sid):
            guard let s = step(sid), case .decide(_, let criterion?, let agent) = s.kind, !criterion.isEmpty else {
                return .failed(sid, tr("o passo '\(sid)' não tem critério", "step '\(sid)' has no criterion"))
            }
            await log(flow, id, "judge \(sid)")
            let v = await host.judge(s, criterion: criterion, quick: agent == FabJudge.quickName, bay: bay)
            return await judged(sid, v, &failure, flow, id)
        case .review(let sid, let round):
            guard let s = step(sid), case .review(let persona, let rounds, let until) = s.kind else {
                return .failed(sid, tr("o passo '\(sid)' não é uma revisão", "step '\(sid)' is not a review"))
            }
            guard FabJudge.roundAllowed(round, rounds: rounds) else {
                await log(flow, id, "review \(sid) rounds over")
                let why = tr("a revisão '\(sid)' não aprovou em \(rounds) rodadas: Permitir aceita o item, Negar encerra",
                             "review '\(sid)' did not approve in \(rounds) rounds: Allow accepts the item, Deny ends it")
                let ok = await host.askHuman(step: sid, summary: why + (failure.map { "\n" + $0 } ?? ""), flow: flow, bay: bay)
                if Task.isCancelled { return nil }
                await log(flow, id, ok ? "human \(sid) allowed" : "human \(sid) denied")
                return ok ? .passed(sid) : .humanDenied
            }
            await log(flow, id, "review \(sid) round \(round)")
            let v = await host.review(s, persona: persona, until: until, round: round, bay: bay)
            return await judged(sid, v, &failure, flow, id)
        case .land(let sid):
            return await landing(sid, doc, bay, &failure, flow, id)
        case .runExpand(let sid):
            await log(flow, id, "unsupported \(sid)")
            return .blocked(tr("o passo '\(sid)' ainda não roda nesta versão", "step '\(sid)' does not run in this version yet"))
        case .askHuman(let sid):
            await log(flow, id, "human \(sid)")
            let ok = await host.askHuman(step: sid, summary: Self.summary(sid, doc, failure), flow: flow, bay: bay)
            if Task.isCancelled { return nil }
            await log(flow, id, ok ? "human \(sid) allowed" : "human \(sid) denied")
            return ok ? .humanAllowed(sid) : .humanDenied
        case .setStatus(let e):
            await log(flow, id, "status \(e.rawValue)")
            return nil
        case .resetWork(let sid):
            await log(flow, id, "reset \(sid)")
            return nil
        case .cancel(let sid):
            await log(flow, id, "cancel \(sid)")
            return nil
        case .finish(let r):
            await log(flow, id, "finish \(r.rawValue)")
            return nil
        case .defer(let why):
            await edit(flow, id) { $0.note = why }
            await log(flow, id, "defer \(why)")
            return nil
        }
    }
}
