import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A door a test opens: `wait` returns once `open` was called (before or after).
actor GateHold {
    private var opened = false, waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() { opened = true; waiters.forEach { $0.resume() }; waiters = [] }
}

/// Yields until the gate's snapshot satisfies `ok` (no clock, no sleep). False: it never did.
func gateUntil(_ gate: CheckGate, _ ok: @Sendable ((capacity: Int, inUse: Int, waiting: [CheckGate.Priority])) -> Bool) async -> Bool {
    for _ in 0..<2_000_000 {
        if ok(await gate.snapshot()) { return true }
        await Task.yield()
    }
    return false
}

/// The order bodies entered in, and how many ran at once at most.
private actor Entries {
    var order: [String] = [], running = 0, most = 0
    func enter(_ n: String) { order.append(n); running += 1; most = Swift.max(most, running) }
    func leave() { running -= 1 }
    /// Yields until `ok(running)` (no clock).
    nonisolated func until(_ ok: @Sendable (Int) -> Bool) async -> Bool {
        for _ in 0..<2_000_000 {
            if ok(await running) { return true }
            await Task.yield()
        }
        return false
    }
}

private struct Term { var id: String; var token: String; var uuid: UUID { UUID(uuidString: id)! } }

private extension CommandRouter {
    func cgPutInAndar(_ id: UUID, _ a: Andar) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].andarId = a.id; ws.terminals[i].cwd = a.path; ws.terminals[i].projectRoot = a.path
    }
    func cgAndar(_ name: String) -> Andar? { ws.andares.first { $0.name == name } }
    func cgSetRunner(_ r: CheckRunner?) { loopCheckRunner = r }
}

private func spawnIn(_ d: Daemon, _ p: Paths, _ name: String, cwd: URL, shepherd: Bool = false, paddock: String? = nil) async throws -> Term {
    var args: [String: JSONValue] = ["name": .string(name), "preset": .string("shell"), "cwd": .string(cwd.path), "shepherd": .bool(shepherd)]
    if let paddock { args["paddock"] = .string(paddock); args["cwd"] = nil }
    let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: args), timeoutSeconds: 60)
    guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
    return Term(id: id, token: try await tokenOf(d, id))
}
private func call(_ d: Daemon, _ p: Paths, _ t: Term?, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "w", terminalId: t?.id, token: t?.token ?? d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}

/// The `AndarLoopIdentityTests` rig: a repo, the paddock "feat" with its Shepherd S (an active work), trusted for loops
/// unless `trust` is false; `file`, a `collie-work.json` committed on the paddock's branch first.
private final class Pad {
    let d: Daemon, p: Paths, repo: URL, s: Term, work: UUID, pid: UUID
    var dir: URL { repo.appendingPathComponent(".collie/paddocks/feat") }
    init(_ d: Daemon, _ p: Paths, trust: Bool = true, file: String? = nil) async throws {
        self.d = d; self.p = p
        repo = try await makeRepo()
        let m = try await spawnIn(d, p, "M", cwd: repo, shepherd: true)
        let c = try await call(d, p, m, "paddock.create", ["name": .string("feat")])
        #expect(c.ok, "\(c)")
        if let file { try await commit(ProjectWorkConfig.fileName, file, in: repo.appendingPathComponent(".collie/paddocks/feat")) }
        s = try await spawnIn(d, p, "S", cwd: repo, shepherd: true, paddock: "feat")
        #expect(try await call(d, p, s, "work.start", ["title": .string("Paddock work")]).ok)
        work = try #require(try await d.router.work.active(terminal: s.uuid)).id
        pid = try #require(await d.router.ws.paddocks.first { $0.name == "feat" }?.id)
        if trust { _ = try await d.router.setTrustLoops(pid, true) }
    }
    func andar(_ name: String) async throws -> (andar: Andar, p: Term, work: UUID) {
        let r = try await call(d, p, s, "andar.new", ["name": .string(name)])
        #expect(r.ok, "\(r)")
        let a = try #require(await d.router.cgAndar(name))
        let t = try await spawnIn(d, p, "P-\(name)", cwd: repo, shepherd: true, paddock: "feat")
        await d.router.cgPutInAndar(t.uuid, a)
        let st = try await call(d, p, t, "work.start", ["title": .string("Andar \(name) work")])
        #expect(st.ok, "\(st)")
        return (a, t, try #require(try await d.router.work.active(terminal: t.uuid)).id)
    }
    func task(_ t: Term, _ title: String, check: String) async throws {
        let r = try await call(d, p, t, "work.task.add", ["title": .string(title), "check": .string(check)])
        #expect(r.ok, "\(r)")
    }
    func run(_ t: Term) async throws -> Response {
        try await call(d, p, t, "work.run", ["max": .number(3), "command": .string("cat"), "timeout": .number(600)])
    }
    func ended(_ work: UUID) async -> Bool {
        let d = d
        return await waitFor(60) { (try? await d.router.work.get(work))?.loop.map { $0.state != .running } ?? false }
    }
}

private func withPad(trust: Bool = true, file: String? = nil, _ body: (Pad) async throws -> Void) async throws {
    try await withDaemon { d, p in try await body(try await Pad(d, p, trust: trust, file: file)) }
}

/// Andares w3-9 (w3-4/w3-8): the machine's limit of checks at once. The gate itself (a queue, no clock), the capacity
/// from an approved `collie-work.json`, and two real loops of two andares that never run a check together.
@Suite(.serialized, .timeLimit(.minutes(10))) struct CheckGateTests {
    /// `name` holds a slot until `hold` opens; it records its entry in `log`.
    private func hold(_ gate: CheckGate, _ p: CheckGate.Priority, _ name: String, _ log: Entries, _ hold: GateHold) -> Task<Void, Never> {
        Task { try? await gate.withSlot(p) { await log.enter(name); await hold.wait(); await log.leave() } }
    }

    @Test func capacityOneTheSecondWaitsAndEntersWhenTheFirstEnds() async {
        let g = CheckGate(), log = Entries(), h1 = GateHold(), h2 = GateHold()
        let a = hold(g, .loop, "a", log, h1)
        #expect(await gateUntil(g) { $0.inUse == 1 })
        let b = hold(g, .loop, "b", log, h2)
        #expect(await gateUntil(g) { $0.waiting == [.loop] })
        #expect(await log.order == ["a"])
        await h1.open(); await a.value
        #expect(await gateUntil(g) { $0.inUse == 1 && $0.waiting.isEmpty })
        #expect(await log.order == ["a", "b"])
        await h2.open(); await b.value
        #expect(await g.snapshot().inUse == 0)
    }

    @Test func capacityTwoTwoEnterTheThirdWaits() async {
        let g = CheckGate(), log = Entries(), h = GateHold()
        await g.setCapacity(2)
        let ts = ["a", "b"].map { hold(g, .loop, $0, log, h) }
        #expect(await gateUntil(g) { $0.inUse == 2 })
        #expect(await log.until { $0 == 2 })
        let c = hold(g, .loop, "c", log, h)
        #expect(await gateUntil(g) { $0.waiting.count == 1 && $0.inUse == 2 })
        await h.open()
        for t in ts + [c] { await t.value }
        #expect(await log.most == 2)
        #expect(await g.snapshot().inUse == 0)
    }

    @Test func loopsWaitInArrivalOrder() async {
        let g = CheckGate(), log = Entries(), first = GateHold(), rest = GateHold()
        let a = hold(g, .loop, "a", log, first)
        #expect(await gateUntil(g) { $0.inUse == 1 })
        var ts: [Task<Void, Never>] = []
        for (i, n) in ["b", "c", "d"].enumerated() {
            ts.append(hold(g, .loop, n, log, rest))
            #expect(await gateUntil(g) { $0.waiting.count == i + 1 })
        }
        await rest.open(); await first.open()
        await a.value; for t in ts { await t.value }
        #expect(await log.order == ["a", "b", "c", "d"])
    }

    @Test func aLandingJumpsTheLoopsButNotWhatRuns() async {
        let g = CheckGate(), log = Entries(), first = GateHold(), rest = GateHold()
        let a = hold(g, .loop, "a", log, first)
        #expect(await gateUntil(g) { $0.inUse == 1 })
        let b = hold(g, .loop, "b", log, rest)
        #expect(await gateUntil(g) { $0.waiting.count == 1 })
        let land = hold(g, .landing, "land", log, rest)
        #expect(await gateUntil(g) { $0.waiting == [.landing, .loop] })
        #expect(await log.order == ["a"], "the one running is not stopped")
        await rest.open(); await first.open()
        for t in [a, b, land] { await t.value }
        #expect(await log.order == ["a", "land", "b"])
    }

    @Test func twoLandingsInArrivalOrder() async {
        let g = CheckGate(), log = Entries(), first = GateHold(), rest = GateHold()
        let a = hold(g, .loop, "a", log, first)
        #expect(await gateUntil(g) { $0.inUse == 1 })
        let loop = hold(g, .loop, "loop", log, rest)
        #expect(await gateUntil(g) { $0.waiting.count == 1 })
        let l1 = hold(g, .landing, "l1", log, rest)
        #expect(await gateUntil(g) { $0.waiting.count == 2 })
        let l2 = hold(g, .landing, "l2", log, rest)
        #expect(await gateUntil(g) { $0.waiting == [.landing, .landing, .loop] })
        await rest.open(); await first.open()
        for t in [a, loop, l1, l2] { await t.value }
        #expect(await log.order == ["a", "l1", "l2", "loop"])
    }

    @Test func aCancelledWaiterLeavesTheQueueAndNoSlotIsLost() async {
        let g = CheckGate(), log = Entries(), first = GateHold(), rest = GateHold()
        let a = hold(g, .loop, "a", log, first)
        #expect(await gateUntil(g) { $0.inUse == 1 })
        let gone = Task { () async -> ProtocolError? in
            do throws(ProtocolError) { try await g.withSlot(.loop) { await log.enter("gone") }; return nil } catch { return error }
        }
        #expect(await gateUntil(g) { $0.waiting.count == 1 })
        let c = hold(g, .loop, "c", log, rest)
        #expect(await gateUntil(g) { $0.waiting.count == 2 })
        gone.cancel()
        #expect(await gone.value?.message == CheckGate.cancelled.message, "a cancelled wait throws, mapped as the loop's errors")
        #expect(await gateUntil(g) { $0.waiting == [.loop] && $0.inUse == 1 }, "out of the queue, no slot taken")
        await rest.open(); await first.open()
        await a.value; await c.value
        #expect(await log.order == ["a", "c"])
        #expect(await g.snapshot().inUse == 0)
    }

    @Test func aCancelBeforeAskingTakesNoSlot() async {
        let g = CheckGate()
        let t = Task { () async -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { try await g.withSlot(.loop) {}; return true } catch { return false }
        }
        #expect(await t.value == false)
        #expect(await g.snapshot().inUse == 0)
    }

    @Test func anErrorInTheBodyFreesTheSlot() async {
        let g = CheckGate()
        do throws(ProtocolError) {
            try await g.withSlot(.loop) { () async throws(ProtocolError) in throw ProtocolError(code: .timeout, message: "x") }
            Issue.record("no error")
        } catch { #expect(error.code == .timeout) }
        #expect(await g.snapshot().inUse == 0)
        let v = try? await g.withSlot(.loop) { 7 }
        #expect(v == 7, "the slot is there again")
    }

    @Test func aCancelOfTheBodyFreesTheSlot() async {
        let g = CheckGate(), entered = GateHold(), never = GateHold()
        let t = Task {
            try? await g.withSlot(.loop) { () async throws(ProtocolError) in
                await entered.open()
                await withTaskCancellationHandler { await never.wait() } onCancel: { Task { await never.open() } }
                if Task.isCancelled { throw ProtocolError(code: .internal, message: "cancelled") }
            }
        }
        await entered.wait()
        #expect(await g.snapshot().inUse == 1)
        t.cancel()
        await t.value
        #expect(await g.snapshot().inUse == 0)
    }

    @Test func aLowerCapacityLetsTheRunningEnd() async {
        let g = CheckGate(), log = Entries(), h = GateHold(), h4 = GateHold()
        await g.setCapacity(3)
        let ts = ["a", "b", "c"].map { hold(g, .loop, $0, log, h) }
        #expect(await gateUntil(g) { $0.inUse == 3 })
        #expect(await log.until { $0 == 3 })
        await g.setCapacity(1)
        #expect(await g.snapshot().inUse == 3, "nothing running is stopped")
        let d = hold(g, .loop, "d", log, h4)
        #expect(await gateUntil(g) { $0.waiting.count == 1 })
        await h.open()
        for t in ts { await t.value }
        #expect(await gateUntil(g) { $0.inUse == 1 && $0.waiting.isEmpty }, "the fourth enters only below the new limit")
        #expect(await log.most == 3)
        await h4.open(); await d.value
        #expect(await log.order.last == "d")
    }

    @Test func aHigherCapacityWakesTheWaiting() async {
        let g = CheckGate(), log = Entries(), h = GateHold()
        let ts = ["a", "b", "c"].map { hold(g, .loop, $0, log, h) }
        #expect(await gateUntil(g) { $0.inUse == 1 && $0.waiting.count == 2 })
        await g.setCapacity(3)
        #expect(await gateUntil(g) { $0.inUse == 3 && $0.waiting.isEmpty })
        #expect(await log.until { $0 == 3 }, "the three run at once")
        await h.open()
        for t in ts { await t.value }
        #expect(await log.most == 3)
    }

    @Test func theCapacityIsClamped() async {
        let g = CheckGate()
        #expect(await g.snapshot().capacity == 1, "1 by default")
        await g.setCapacity(0)
        #expect(await g.snapshot().capacity == 1)
        await g.setCapacity(20)
        #expect(await g.snapshot().capacity == 8)
    }

    @Test func theWaitDoesNotCountInTheChecksTimeout() async throws {
        try await withDaemon { d, p in
            let skew = Skew(), base = Date(timeIntervalSince1970: 2_000_000), ran = CheckRan()
            let host = checkHost(d, p, dir: p.root, ran: ran, clock: { base + skew.seconds })
            let blocker = SlotBlocker()
            await blocker.arm(d.router.checkGate, wait: 900) { skew.seconds += $0 }
            _ = try await host.check("swift test", in: p.root, timeout: .seconds(120))
            let item = try #require(ran.first("swift test"))
            #expect(item.at == base + 900 && item.timeout == .seconds(120), "the process and its timeout start after the slot")
        }
    }

    // MARK: the capacity's wire

    @Test func anApprovedFileWithMaxChecksSetsTheCapacity() async throws {
        try await withPad(file: #"{"version":1,"andares":{"maxChecks":2}}"#) { x in
            #expect(await x.d.router.checkGate.snapshot().capacity == 1)
            try await x.task(x.s, "T", check: "true")
            let hold = GateHold()   // w3-10: the loop's check waits here, so the loop is still on while the limit is read
            await x.d.router.cgSetRunner { _, _, _, _, _ async throws(ProtocolError) in
                await hold.wait(); return ProcessResult(status: 0, stdout: "", stderr: "", truncated: false)
            }
            let r = try await x.run(x.s)
            #expect(r.ok, "\(r)")
            #expect(await gateUntil(x.d.router.checkGate) { $0.inUse == 1 })
            #expect(await x.d.router.checkGate.snapshot().capacity == 2, "the trusted paddock's run is the approval")
            await hold.open()
            #expect(try await x.d.router.work.get(x.work)?.loop?.maxChecks == 2)
            #expect(await x.ended(x.work))
            // w3-10: the machine's last loop ended: the limit is back to 1, the file still says 2
            #expect(await gateUntil(x.d.router.checkGate) { $0.capacity == 1 })
            let cfg = try await call(x.d, x.p, x.s, "work.config")
            guard case .object(let o)? = cfg.result, case .string(let out)? = o["output"] else { Issue.record("\(cfg)"); return }
            #expect(out.contains(CommandRouter.checkLimitLine(1)) && out.contains("andares.maxChecks: 2"), "\(out)")
        }
    }

    @Test func aFileNotYetApprovedOrWithoutTheKeyLeavesOne() async throws {
        try await withPad(trust: false, file: #"{"version":1,"andares":{"maxChecks":3}}"#) { x in
            try await x.task(x.s, "T", check: "true")
            let r = try await x.run(x.s)
            #expect(r.ok, "the card waits for the owner: \(r)")
            #expect(await x.d.router.checkGate.snapshot().capacity == 1, "a card not answered moves nothing")
        }
        try await withPad(file: #"{"version":1}"#) { x in
            try await x.task(x.s, "T", check: "true")
            #expect(try await x.run(x.s).ok)
            #expect(await x.d.router.checkGate.snapshot().capacity == 1)
            #expect(await x.ended(x.work))
            // `work config` shows the limit in force with no key, and with no file at all
            let cfg = try await call(x.d, x.p, x.s, "work.config")
            guard case .object(let o)? = cfg.result, case .string(let out)? = o["output"] else { Issue.record("\(cfg)"); return }
            #expect(out.contains(CommandRouter.checkLimitLine(1)), "\(out)")
        }
        try await withPad { x in
            let cfg = try await call(x.d, x.p, x.s, "work.config")
            guard case .object(let o)? = cfg.result, case .string(let out)? = o["output"] else { Issue.record("\(cfg)"); return }
            #expect(out.contains(CommandRouter.noWorkConfig) && out.contains(CommandRouter.checkLimitLine(1)), "\(out)")
            #expect(o["maxChecks"] == .number(1))
        }
    }

    // MARK: two real loops

    @Test func twoAndarLoopsNeverRunChecksTogetherAndBothEnd() async throws {
        try await withPad { x in
            let (_, pa, wa) = try await x.andar("a"), (_, pb, wb) = try await x.andar("b")
            try await x.task(pa, "TA", check: "check-a")
            try await x.task(pb, "TB", check: "check-b")
            let log = Entries(), first = GateHold()
            // each loop's first phase runs its task's check through `RouterLoopHost.check`; it passes: the loop ends
            await x.d.router.cgSetRunner { c, _, _, _, _ async throws(ProtocolError) in
                await log.enter(c)
                await first.wait()
                await log.leave()
                return ProcessResult(status: 0, stdout: "", stderr: "", truncated: false)
            }
            let gate = x.d.router.checkGate
            #expect(try await x.run(pa).ok)
            #expect(await gateUntil(gate) { $0.inUse == 1 })
            #expect(try await x.run(pb).ok)
            #expect(await gateUntil(gate) { $0.inUse == 1 && $0.waiting == [.loop] }, "the second loop's check waits for the first's")
            #expect(await log.order.count == 1)
            let st = try await call(x.d, x.p, pb, "work.status")
            guard case .object(let o)? = st.result, case .string(let out)? = o["output"] else { Issue.record("\(st)"); return }
            #expect(out.contains(tr("Checks na fila: 1 (limite 1)", "Checks queued: 1 (limit 1)")), "\(out)")
            await first.open()
            #expect(await x.ended(wa), "both loops end")
            #expect(await x.ended(wb), "both loops end")
            #expect(await log.most == 1, "never two checks at once")
            #expect(Set(await log.order) == ["check-a", "check-b"])
            for w in [wa, wb] { #expect(try await x.d.router.work.get(w)?.loop?.stopReason?.code == .checkAlreadyGreen) }
            let after = try await call(x.d, x.p, pa, "work.status")
            guard case .object(let o2)? = after.result, case .string(let out2)? = o2["output"] else { Issue.record("\(after)"); return }
            #expect(out2.contains(tr("Limite de checks: 1", "Check limit: 1")), "the limit shows with the queue empty: \(out2)")
        }
    }
}

private extension CommandRouter {
    /// A factory paddock on `repo`, reserved as a running loop holds it (`AutoLandTestsChain`'s rig).
    func clcPaddock(_ repo: URL) -> UUID {
        var p = Paddock(id: UUID(), name: "fab", repoRoot: repo.path, path: repo.path, branch: "main", baseBranch: "main")
        p.factory = true
        ws.paddocks.append(p); loopContexts.insert(p.id)
        return p.id
    }
    func clcFactory(_ id: UUID, _ on: Bool) { if let i = ws.paddocks.firstIndex(where: { $0.id == id }) { ws.paddocks[i].factory = on } }
    /// An engine as `workLoops` holds one: another loop of the machine still on, or the first work's just ended.
    func clcPlant(_ id: UUID, dir: URL) { workLoops[id] = (WorkLoop(store: work, host: LoopFakeHost(dir: dir)), Task {}, false) }
    func clcTask(_ id: UUID) -> Task<Void, Never>? { workLoops[id]?.task }
}

/// Andares w3-10: `andares.maxChecks` of an approved loop moves the machine's limit by either way a loop starts
/// (`startLoop`, `chainLoop`: one rule, `applyMaxChecks`), and the machine's last loop to end puts it back to 1.
@Suite(.serialized, .timeLimit(.minutes(10))) struct ChainLoopCapacityTests {
    private struct Rig { var a: UUID, b: UUID, paddock: UUID, chain: WorkLoop.Chain, repo: URL }

    /// A (ended, its engine planted) chains to B, queued and approved with `maxChecks`.
    private func rig(_ d: Daemon, maxChecks: Int? = 3) async throws -> Rig {
        let repo = try await makeRepo()
        try await commitFactoryProfile(repo)
        let pid = await d.router.clcPaddock(repo)
        let a = try await d.router.work.start(title: "A", terminal: UUID(), paddockId: pid, branch: nil)
        try await d.router.work.update(a.id) { $0.loop = WorkLoopState(state: .finished, tries: 1, timeout: 60, tasks: []) }
        let b = try await d.router.work.start(title: "B", terminal: UUID(), paddockId: pid, branch: nil)
        try await d.router.work.update(b.id) {
            $0.tasks = [WorkTask(id: "b", title: "Task b", check: "true")]
            var l = WorkLoopState(tries: 1, timeout: 60, tasks: ["b"]); l.autoLand = .init(gate: "true"); l.state = .queued
            l.autoLand?.approvedAt = Date(); l.maxChecks = maxChecks
            $0.loop = l
        }
        await d.router.clcPlant(a.id, dir: repo)
        return Rig(a: a.id, b: b.id, paddock: pid, chain: .init(next: b.id, max: 2, perDay: nil, chained: 1, budget: 500, after: "A"), repo: repo)
    }

    @Test func chainAppliesTheApprovedMaxChecks() async throws {
        try await withDaemon { d, _ in
            let r = try await rig(d); defer { try? FileManager.default.removeItem(at: r.repo) }
            await d.router.clcPlant(UUID(), dir: r.repo)   // another loop of the machine stays on: the limit is not reset
            #expect(await d.router.chainLoop(r.chain, paddock: r.paddock, starter: UUID()) == nil)
            await d.router.clcTask(r.b)?.value   // no terminal starter: the chained engine stops at once
            #expect(await d.router.checkGate.snapshot().capacity == 3)
        }
    }

    @Test func startAppliesTheApprovedMaxChecks() async throws {
        try await withPad(file: #"{"version":1,"andares":{"maxChecks":4}}"#) { x in
            try await x.task(x.s, "T", check: "true")
            let hold = GateHold()
            await x.d.router.cgSetRunner { _, _, _, _, _ async throws(ProtocolError) in
                await hold.wait(); return ProcessResult(status: 0, stdout: "", stderr: "", truncated: false)
            }
            #expect(try await x.run(x.s).ok)
            #expect(await gateUntil(x.d.router.checkGate) { $0.inUse == 1 })
            #expect(await x.d.router.checkGate.snapshot().capacity == 4)
            await hold.open()
            #expect(await x.ended(x.work))
        }
    }

    @Test func aLoopNotApprovedNeverMovesTheLimit() async throws {
        try await withDaemon { d, _ in
            // the rule itself: a queued loop (the card's answer not yet its run) moves nothing
            var queued = WorkLoopState(tries: 1, timeout: 60, tasks: []); queued.state = .queued; queued.maxChecks = 5
            await d.router.applyMaxChecks(queued)
            #expect(await d.router.checkGate.snapshot().capacity == 1)
            // a chain that does not start its work (the paddock lost the factory mark): the work's file moves nothing
            let r = try await rig(d); defer { try? FileManager.default.removeItem(at: r.repo) }
            await d.router.clcFactory(r.paddock, false)
            #expect(await d.router.chainLoop(r.chain, paddock: r.paddock, starter: UUID()) != nil)
            #expect(try await d.router.work.get(r.b)?.loop?.state == .queued)
            #expect(await d.router.checkGate.snapshot().capacity == 1)
        }
    }

    @Test func theLastLoopToEndResetsTheLimitToOne() async throws {
        try await withDaemon { d, _ in
            let r = try await rig(d); defer { try? FileManager.default.removeItem(at: r.repo) }
            await d.router.checkGate.setCapacity(3)
            await d.router.loopEnded(r.a, starter: UUID(), paddock: r.paddock)
            #expect(await d.router.checkGate.snapshot().capacity == 1)
            // and a chained work that ran and ended last: its limit goes too
            let s = try await rig(d); defer { try? FileManager.default.removeItem(at: s.repo) }
            await d.router.loopEnded(s.a, starter: UUID(), paddock: s.paddock, next: s.chain)
            await d.router.clcTask(s.b)?.value
            #expect(try await d.router.work.get(s.b)?.loop?.state == .stopped)
            #expect(await gateUntil(d.router.checkGate) { $0.capacity == 1 })
        }
    }

    @Test func anotherActiveLoopKeepsTheLastLimitApplied() async throws {
        try await withDaemon { d, _ in
            let r = try await rig(d); defer { try? FileManager.default.removeItem(at: r.repo) }
            await d.router.checkGate.setCapacity(3)
            await d.router.clcPlant(UUID(), dir: r.repo)
            await d.router.loopEnded(r.a, starter: UUID(), paddock: r.paddock)
            #expect(await d.router.checkGate.snapshot().capacity == 3)
        }
    }
}
