import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private struct Term { var id: String; var token: String; var uuid: UUID { UUID(uuidString: id)! } }

private extension CommandRouter {
    func taPutInBay(_ id: UUID, _ a: Bay) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].bayId = a.id; ws.terminals[i].cwd = a.path; ws.terminals[i].projectRoot = a.path
    }
    func taBay(_ name: String) -> Bay? { ws.bays.first { $0.name == name } }
    func taRecord(_ id: UUID) -> TerminalRecord? { ws.terminals.first { $0.id == id } }
    func taRecord(named n: String) -> TerminalRecord? { ws.terminals.first { $0.name == n } }
    func taHost(_ work: UUID) async -> RouterLoopHost? {
        guard let e = workLoops[work]?.engine else { return nil }
        return await e.host as? RouterLoopHost
    }
    func taSetRunner(_ r: CheckRunner?) { loopCheckRunner = r }
}

private func spawnIn(_ d: Daemon, _ p: Paths, _ name: String, cwd: URL, shepherd: Bool = false, paddock: String? = nil) async throws -> Term {
    var args: [String: JSONValue] = ["name": .string(name), "preset": .string("shell"), "cwd": .string(cwd.path), "shepherd": .bool(shepherd)]
    if let paddock { args["paddock"] = .string(paddock); args["cwd"] = nil }
    let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: args), timeoutSeconds: 60)
    guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
    return Term(id: id, token: try await tokenOf(d, id))
}
/// `t` nil: the app (admin token).
private func call(_ d: Daemon, _ p: Paths, _ t: Term?, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "w", terminalId: t?.id, token: t?.token ?? d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}
private func output(_ r: Response) -> String {
    guard case .object(let o)? = r.result, case .string(let s)? = o["output"] else { return "\(r)" }
    return s
}

/// The `BayLoopIdentityTests` rig: a repo (`f.txt` committed), the paddock "feat" with its Shepherd S (an active
/// work), trusted for loops; `file`, a `collie-work.json` committed on the paddock's branch first. The bays' Shepherds
/// are spawned in the paddock, then put on the bay by hand, as `summon --bay` would.
private final class Pad {
    let d: Daemon, p: Paths, repo: URL, s: Term, work: UUID, pid: UUID
    var dir: URL { repo.appendingPathComponent(".collie/paddocks/feat") }
    init(_ d: Daemon, _ p: Paths, file: String? = nil) async throws {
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
        _ = try await d.router.setTrustLoops(pid, true)
    }
    func bay(_ name: String) async throws -> (bay: Bay, p: Term, work: UUID) {
        let r = try await call(d, p, s, "bay.new", ["name": .string(name)])
        #expect(r.ok, "\(r)")
        let a = try #require(await d.router.taBay(name))
        let t = try await spawnIn(d, p, "P-\(name)", cwd: repo, shepherd: true, paddock: "feat")
        await d.router.taPutInBay(t.uuid, a)
        let st = try await call(d, p, t, "work.start", ["title": .string("Bay \(name) work")])
        #expect(st.ok, "\(st)")
        return (a, t, try #require(try await d.router.work.active(terminal: t.uuid)).id)
    }
    func task(_ t: Term, _ title: String, check: String, greenOk: Bool = false) async throws {
        var a: [String: JSONValue] = ["title": .string(title), "check": .string(check)]
        if greenOk { a["green-ok"] = .bool(true) }
        let r = try await call(d, p, t, "work.task.add", a)
        #expect(r.ok, "\(r)")
    }
    /// `work run --max 3` with an agent that never ends its turn (`cat`): the loop stays in its first attempt.
    func run(_ t: Term, _ extra: [String: JSONValue] = [:]) async throws -> Response {
        var a: [String: JSONValue] = ["max": .number(3), "command": .string("cat"), "timeout": .number(600)]
        a.merge(extra) { $1 }
        return try await call(d, p, t, "work.run", a)
    }
    /// The terminal of the running attempt of `work`'s loop (its `.loop` job's), once summoned.
    func attemptAgent(_ work: UUID) async -> TerminalRecord? {
        let d = d
        var rec: TerminalRecord?
        _ = await waitFor(60) {
            guard let w = try? await d.router.work.get(work),
                  let id = w.jobs.last(where: { $0.kind == .loop && $0.state == .running })?.terminal else { return false }
            rec = await d.router.taRecord(id)
            return rec != nil
        }
        return rec
    }
    func state(_ work: UUID) async -> WorkLoopState.State? { try? await d.router.work.get(work)?.loop?.state }
    func ended(_ work: UUID) async -> Bool {
        let d = d
        return await waitFor(120) { (try? await d.router.work.get(work))?.loop.map { $0.state != .running } ?? false }
    }
    func stop(_ t: Term, _ work: UUID) async throws {
        let r = try await call(d, p, t, "work.stop", ["now": .bool(true)])
        #expect(r.ok, "\(r)")
        #expect(await ended(work))
    }
    func freed(_ ctx: UUID) async -> Bool { let d = d; return await waitFor(30) { await !d.router.loopContexts.contains(ctx) } }
    /// `f.txt` in `tree` (the sentinel every worktree tracks).
    func sentinel(_ tree: URL) throws -> String { try String(contentsOf: tree.appendingPathComponent("f.txt"), encoding: .utf8) }
    func dirty(_ tree: URL) throws { try "dirty\n".write(to: tree.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8) }
    func git(_ args: [String], _ tree: URL) async throws -> String {
        try await GitRunner.run(args, in: tree).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private func withPad(file: String? = nil, _ body: (Pad) async throws -> Void) async throws {
    try await withDaemon { d, p in try await body(try await Pad(d, p, file: file)) }
}

/// A door a test opens: `wait` returns once `open` was called (before or after).
private actor Door {
    private var opened = false, waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() { opened = true; waiters.forEach { $0.resume() }; waiters = [] }
}

/// How many checks run at once, and the most that ever did.
private actor Running {
    var now = 0, most = 0
    func enter() { now += 1; most = Swift.max(most, now) }
    func leave() { now -= 1 }
    nonisolated func until(_ ok: @Sendable (Int) -> Bool) async -> Bool {
        for _ in 0..<2_000_000 {
            if ok(await now) { return true }
            await Task.yield()
        }
        return false
    }
}

private let red = ProcessResult(status: 1, stdout: "", stderr: "", truncated: false)
/// An agent whose turn ends: it commits and goes idle.
private let committer = "bash -c 'read l; echo ok >> done.txt; git add done.txt; git commit -qm done; cat'"

/// Bays w3-7: the acceptance of stage 2. Two bays with a loop each, beside the paddock's, on one real daemon and
/// one repository: each resets only its own worktree, stopping or failing one leaves the other, the pause and the
/// harness go by bay, checks queue on the machine's limit, a new bay is made under running loops, a device is held
/// by one bay, and `work status --all` names each work's bay.
@Suite(.serialized, .timeLimit(.minutes(10))) struct TwoBayLoopsTests {
    @Test func threeLoopsRunTogetherAndStatusAllNamesTheBay() async throws {
        try await withPad { x in
            let (a, pa, wa) = try await x.bay("a"), (b, pb, wb) = try await x.bay("b")
            for t in [pa, pb, x.s] { try await x.task(t, "T", check: "false") }
            for t in [pa, pb, x.s] { #expect(try await x.run(t, ["parallel": .number(1)]).ok) }
            for w in [wa, wb, x.work] { #expect(await x.attemptAgent(w) != nil) }
            for w in [wa, wb, x.work] { #expect(await x.state(w) == .running, "the three loops run at once") }
            for c in [a.id, b.id, x.pid] { #expect(await x.d.router.loopContexts.contains(c)) }

            let all = try await call(x.d, x.p, nil, "work.status", ["all": .bool(true)])
            let out = output(all)
            #expect(out.contains("Bay a work — P-a, baia a, branch \(a.branch)"), "\(out)")   // c9-3: the daemon in this process speaks pt (L10n's default)
            #expect(out.contains("Bay b work — P-b, baia b, branch \(b.branch)"), "\(out)")
            #expect(out.contains("Paddock work — S, branch collie/feat"), "no bay: the title as before: \(out)")
            guard case .object(let o)? = all.result, case .array(let works)? = o["works"] else { Issue.record("\(all)"); return }
            let ids = works.compactMap { w -> String? in
                guard case .object(let wo) = w, case .string(let s)? = wo["bayId"] else { return nil }
                return s.lowercased()
            }
            #expect(Set(ids) == [a.id.uuidString.lowercased(), b.id.uuidString.lowercased()], "the JSON carries bayId: \(ids)")
            // the reach rule is today's (who the caller reaches), bay or not: the bay's Shepherd as the paddock's
            let fromA = try await call(x.d, x.p, pa, "work.status", ["all": .bool(true)])
            let fromS = try await call(x.d, x.p, x.s, "work.status", ["all": .bool(true)])
            #expect(output(fromA).contains("Bay a work") && !output(fromA).contains("Bay b work"), "\(output(fromA))")
            #expect(output(fromS).contains("Paddock work") && !output(fromS).contains("Bay a work"), "\(output(fromS))")
            // `work wait` takes the same `works`
            let wait = try await call(x.d, x.p, pa, "work.wait", ["since": .number(0), "timeout": .number(1)])
            guard case .object(let wo)? = wait.result, case .array(let ww)? = wo["works"], case .object(let w0)? = ww.first else { Issue.record("\(wait)"); return }
            #expect(w0["bayId"] == .string(a.id.uuidString), "\(w0)")
            for (t, w) in [(pa, wa), (pb, wb), (x.s, x.work)] { try await x.stop(t, w) }
        }
    }

    @Test func theBayTagWithoutABayAndWithOneGone() {
        let pid = UUID()
        let plain = Work(title: "W", terminalId: UUID(), paddockId: pid)
        #expect(WorkStatusText.bayTag(plain, name: "x") == nil, "no bayId: the title is today's")
        let mine = Work(title: "W", terminalId: UUID(), paddockId: pid, bayId: UUID())
        L10n.$override.withValue(.pt) {   // c9-3: tr() follows the language, pinned here
            #expect(WorkStatusText.bayTag(mine, name: "a") == "baia a")
            #expect(WorkStatusText.bayTag(mine, name: nil) == "baia ?", "the bay is gone")
        }
        #expect(WorkStatusText.bayTag(mine, name: "a\nb")?.contains("\n") == false, "one line")
    }

    /// A check of `a` that fails resets `a`'s worktree only: the sentinels dirty in `b` and in the paddock stay dirty.
    @Test func aFailedCheckInAResetsOnlyAsWorktree() async throws {
        try await withPad { x in
            let (a, pa, wa) = try await x.bay("a"), (b, pb, wb) = try await x.bay("b")
            try await x.task(pb, "TB", check: "check-b")
            try await x.task(x.s, "TP", check: "check-p")
            try await x.task(pa, "TA", check: "check-a", greenOk: true)
            // every check is red; `a`'s dirties its own tree first (a tracked file), so the loop's reset must put it back
            await x.d.router.taSetRunner { c, dir, _, _, _ async throws(ProtocolError) in
                if c == "check-a" { try? "dirty\n".write(to: dir.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8) }
                return red
            }
            #expect(try await x.run(pb).ok)
            #expect(try await x.run(x.s).ok)
            let agentB = try #require(await x.attemptAgent(wb)), agentP = try #require(await x.attemptAgent(x.work))
            let ad = URL(fileURLWithPath: a.path), bd = URL(fileURLWithPath: b.path)
            try x.dirty(bd); try x.dirty(x.dir)
            #expect(try await x.run(pa, ["command": .string(committer), "timeout": .number(60), "max": .number(1)]).ok)
            #expect(await x.ended(wa), "a's one attempt fails on its check")
            let la = try #require(try await x.d.router.work.get(wa)?.loop)
            #expect(la.events?.contains { $0.kind == .checkFinished } == true, "\(la)")
            #expect(try x.sentinel(ad) == "one\n", "a's reset put a's sentinel back")
            #expect(try x.sentinel(bd) == "dirty\n", "b's tree untouched")
            #expect(try x.sentinel(x.dir) == "dirty\n", "the paddock's tree untouched")
            #expect(await x.state(wb) == .running)
            #expect(await x.state(x.work) == .running)
            let nowB = await x.attemptAgent(wb), nowP = await x.attemptAgent(x.work)
            #expect(nowB?.id == agentB.id && nowP?.id == agentP.id, "the same agents go on")
            #expect(await x.freed(a.id))
            try await x.stop(pb, wb); try await x.stop(x.s, x.work)
        }
    }

    /// `work stop` of `a`'s loop ends it (reservation free, the attempt's agent dismissed); `b`'s goes on with the same
    /// agent, the same attempt and its worktree intact.
    @Test func stoppingAsLoopLeavesBsAgentAttemptAndTree() async throws {
        try await withPad { x in
            let (a, pa, wa) = try await x.bay("a"), (b, pb, wb) = try await x.bay("b")
            for t in [pa, pb] { try await x.task(t, "T", check: "false") }
            #expect(try await x.run(pa).ok); #expect(try await x.run(pb).ok)
            _ = try #require(await x.attemptAgent(wa))
            let agentB = try #require(await x.attemptAgent(wb))
            let bd = URL(fileURLWithPath: b.path)
            let headB = try await x.git(["rev-parse", "HEAD"], bd), attemptB = try await x.d.router.work.get(wb)?.loop?.attempt
            try await x.stop(pa, wa)
            #expect(await x.freed(a.id))
            let d = x.d
            #expect(await waitFor(30) { (try? await d.router.work.get(wa))?.jobs.contains { $0.kind == .loop && $0.state == .running } == false },
                    "a's attempt agent dismissed")
            #expect(await x.state(wb) == .running)
            #expect((await x.attemptAgent(wb))?.id == agentB.id)
            #expect(try await x.d.router.work.get(wb)?.loop?.attempt == attemptB)
            #expect(try await x.git(["rev-parse", "HEAD"], bd) == headB)
            #expect(try await x.git(["status", "--porcelain"], bd).isEmpty)
            #expect(await x.d.router.loopContexts.contains(b.id))
            try await x.stop(pb, wb)
        }
    }

    /// A check that fails until the tries run out stops `a`'s loop; `b`'s goes on, the same agent.
    @Test func failingAsLoopLeavesBRunning() async throws {
        try await withPad { x in
            let (a, pa, wa) = try await x.bay("a"), (_, pb, wb) = try await x.bay("b")
            try await x.task(pa, "TA", check: "check-a", greenOk: true)
            try await x.task(pb, "TB", check: "check-b")
            await x.d.router.taSetRunner { _, _, _, _, _ async throws(ProtocolError) in red }
            #expect(try await x.run(pb).ok)
            let agentB = try #require(await x.attemptAgent(wb))
            #expect(try await x.run(pa, ["command": .string(committer), "timeout": .number(60), "max": .number(2)]).ok)
            #expect(await x.ended(wa))
            let la = try #require(try await x.d.router.work.get(wa)?.loop)
            #expect(la.state == .stopped || la.state == .finished, "\(la)")
            #expect(la.used == 2, "both tries spent: \(la)")
            #expect(await x.freed(a.id))
            #expect(await x.state(wb) == .running)
            let nowB = await x.attemptAgent(wb)
            #expect(nowB?.id == agentB.id, "the same agent goes on")
            try await x.stop(pb, wb)
        }
    }

    /// A plain terminal of `a` in a turn pauses neither `b`'s loop nor the paddock's (only `a`'s); `harnessLoopRuns`
    /// frees only each bay's own loop terminals.
    @Test func thePauseAndTheHarnessGoByBay() async throws {
        try await withPad { x in
            let (a, pa, wa) = try await x.bay("a"), (b, pb, wb) = try await x.bay("b")
            let d = x.d, asks = await d.router.asks
            // a plain terminal of `a`: summoned by S running `/bin/cat`, then put on the bay
            let args: [String: JSONValue] = ["name": .string("dev"), "preset": .string("custom"), "command": .string("/bin/cat")]
            _ = try await d.router.shepherd(Request(id: "m", terminalId: x.s.id, command: "summon", args: args), from: x.s.uuid)
            let dev = try #require(await d.router.taRecord(named: "dev"))
            #expect(await waitFor(10) { await asks.commandState(dev.id) != nil })
            #expect(await waitFor(10) { await d.badge(dev.id) == .idle })
            await d.router.taPutInBay(dev.id, a)

            // the harness: each loop frees its own agent only
            for t in [pa, pb, x.s] { try await x.task(t, "T", check: "false") }
            for t in [pa, pb, x.s] { #expect(try await x.run(t).ok) }
            let agentA = try #require(await x.attemptAgent(wa)), agentB = try #require(await x.attemptAgent(wb))
            _ = try #require(await x.attemptAgent(x.work))
            let works = try await [d.router.work.get(wa), d.router.work.get(wb), d.router.work.get(x.work)].compactMap { $0 }
            let ra = try #require(await d.router.taRecord(agentA.id)), rb = try #require(await d.router.taRecord(agentB.id))
            let workA = try #require(works.first { $0.id == wa }), workB = try #require(works.first { $0.id == wb })
            #expect(CommandRouter.harnessLoopRuns(ra, in: [workA]) && CommandRouter.harnessLoopRuns(rb, in: [workB]))
            #expect(!CommandRouter.harnessLoopRuns(ra, in: [workB]) && !CommandRouter.harnessLoopRuns(rb, in: [workA]))
            let devRec = try #require(await d.router.taRecord(dev.id))
            #expect(!CommandRouter.harnessLoopRuns(devRec, in: works), "a plain terminal of a is no loop's")
            for (t, w) in [(pa, wa), (pb, wb), (x.s, x.work)] { try await x.stop(t, w) }

            // the pause: each loop asks "who else works here" between its agent's turn and its reset, by its context
            // (asked with no attempt agent of its own in a turn, as the loop asks it)
            await asks.promptSubmitted(dev.id)
            func busy(_ bay: Bay?, _ starter: Term, _ work: UUID) async -> String? {
                let host = RouterLoopHost(router: d.router, starter: starter.uuid, root: x.p.root, work: work, paddock: x.pid,
                                          dir: bay.map { URL(fileURLWithPath: $0.path) } ?? x.dir, sandbox: nil, bay: bay)
                return await host.othersWorking()
            }
            #expect(await busy(a, pa, wa) == "dev", "a's own loop pauses")
            #expect(await busy(b, pb, wb) == nil, "b's loop goes on")
            #expect(await busy(nil, x.s, x.work) == nil, "the paddock's loop goes on")
        }
    }

    /// `bays.maxChecks` 1: of two loops at their check, one runs and the other queues (`work status` says so) and
    /// enters when the first ends; with 2 they run together.
    @Test func checksSerializeAtOneAndRunTogetherAtTwo() async throws {
        for cap in [1, 2] {
            try await withPad(file: #"{"version":1,"bays":{"maxChecks":\#(cap)}}"#) { x in
                let (_, pa, wa) = try await x.bay("a"), (_, pb, wb) = try await x.bay("b")
                try await x.task(pa, "TA", check: "check-a")
                try await x.task(pb, "TB", check: "check-b")
                let running = Running(), door = Door()
                // the loops' first phase runs each task's check; it passes once the door opens: each loop ends
                await x.d.router.taSetRunner { _, _, _, _, _ async throws(ProtocolError) in
                    await running.enter(); await door.wait(); await running.leave()
                    return ProcessResult(status: 0, stdout: "", stderr: "", truncated: false)
                }
                let gate = x.d.router.checkGate
                #expect(try await x.run(pa).ok)
                #expect(await gateUntil(gate) { $0.inUse == 1 })
                #expect(try await x.run(pb).ok)
                if cap == 1 {
                    #expect(await gateUntil(gate) { $0.inUse == 1 && $0.waiting == [.loop] }, "b's check waits for a's")
                    let st = output(try await call(x.d, x.p, pb, "work.status"))
                    #expect(st.contains(tr("Checks na fila: 1", "Checks queued: 1")), "\(st)")
                } else {
                    #expect(await gateUntil(gate) { $0.inUse == 2 && $0.waiting.isEmpty })
                    #expect(await running.until { $0 == 2 }, "both checks run at once")
                }
                await door.open()
                #expect(await x.ended(wa)); #expect(await x.ended(wb))
                #expect(await running.most == cap)
                for w in [wa, wb] { #expect(try await x.d.router.work.get(w)?.loop?.stopReason?.code == .checkAlreadyGreen) }
            }
        }
    }

    /// `bay new` (admin) while `a` and `b` have loops: no commondir error, and their worktrees stay whole.
    @Test func aNewBayWhileTwoLoopsRunDoesNotFail() async throws {
        try await withPad { x in
            let (a, pa, wa) = try await x.bay("a"), (b, pb, wb) = try await x.bay("b")
            for t in [pa, pb] { try await x.task(t, "T", check: "false") }
            #expect(try await x.run(pa).ok); #expect(try await x.run(pb).ok)
            for w in [wa, wb] { #expect(await x.attemptAgent(w) != nil) }
            let (d, p, pid) = (x.d, x.p, x.pid)
            async let c = call(d, p, nil, "admin.bay.new", ["paddock": .string(pid.uuidString), "name": .string("c")])
            async let e = call(d, p, nil, "admin.bay.new", ["paddock": .string(pid.uuidString), "name": .string("e")])
            for r in try await [c, e] {
                #expect(r.ok, "\(r)")
                #expect(r.error?.message.contains("commondir") != true)
            }
            for name in ["c", "e"] {
                let made = try #require(await d.router.taBay(name))
                #expect(try await x.git(["rev-parse", "--abbrev-ref", "HEAD"], URL(fileURLWithPath: made.path)) == made.branch)
            }
            for t in [a, b] {
                let tree = URL(fileURLWithPath: t.path)
                #expect(try await x.git(["rev-parse", "--abbrev-ref", "HEAD"], tree) == t.branch)
                #expect(try await x.git(["status", "--porcelain"], tree).isEmpty)
            }
            for w in [wa, wb] { #expect(await x.state(w) == .running) }
            try await x.stop(pa, wa); try await x.stop(pb, wb)
        }
    }

    /// The device lease over the real bays: `a`'s panel on X holds it, `b` on X is refused with `a`'s name, `b` on
    /// another serial passes. (The `panel.open` path over a fake adb is `DeviceLeaseTests`'.)
    @Test func aDeviceOfAIsRefusedToBAndAnotherSerialPasses() async throws {
        try await withPad { x in
            let (a, pa, _) = try await x.bay("a"), (_, pb, _) = try await x.bay("b")
            let bays = await x.d.router.ws.bays, paddocks = await x.d.router.ws.paddocks
            let ra = try #require(await x.d.router.taRecord(pa.uuid)), rb = try #require(await x.d.router.taRecord(pb.uuid))
            let held = Panel(id: UUID(), name: "d", pluginId: "device", placement: .dockRight, paddockId: x.pid,
                             state: ["serial": .string("emulator-5554"), "bayId": .string(a.id.uuidString)])
            let meA = DeviceLease.requester(ra, bays: bays, paddocks: paddocks), meB = DeviceLease.requester(rb, bays: bays, paddocks: paddocks)
            func decide(_ serial: String, _ me: DeviceLease.Holder?) -> DeviceLease.Decision {
                DeviceLease.decide(serial: serial, requester: me, panels: [held], bays: bays, paddocks: paddocks)
            }
            #expect(decide("emulator-5554", meA) == .granted, "a's own device")
            guard case .heldBy(let h) = decide("emulator-5554", meB) else { Issue.record("b gets a's device"); return }
            #expect(h.name == "a" && h.isBay)
            #expect(L10n.$override.withValue(.pt) { DeviceLease.refusal("emulator-5554", h).message }.contains("baia a"))   // c9-3
            #expect(decide("emulator-5556", meB) == .granted)
        }
    }
}
