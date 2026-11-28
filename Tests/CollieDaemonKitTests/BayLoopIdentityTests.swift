import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private struct Term { var id: String; var token: String; var uuid: UUID { UUID(uuidString: id)! } }

private extension CommandRouter {
    /// The terminal `id` stands in the bay `a` (its worktree its folder and project), as `summon --bay` puts one.
    func idPutInBay(_ id: UUID, _ a: Bay) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].bayId = a.id; ws.terminals[i].cwd = a.path; ws.terminals[i].projectRoot = a.path
    }
    func idSetBayState(_ id: UUID, _ s: Bay.State) {
        if let i = ws.bays.firstIndex(where: { $0.id == id }) { ws.bays[i].state = s }
    }
    func idBay(_ name: String) -> Bay? { ws.bays.first { $0.name == name } }
    func idRecord(_ id: UUID) -> TerminalRecord? { ws.terminals.first { $0.id == id } }
    func idHost(_ work: UUID) async -> RouterLoopHost? {
        guard let e = workLoops[work]?.engine else { return nil }
        return await e.host as? RouterLoopHost
    }
    func idAddPaddock(_ p: Paddock) { ws.paddocks.append(p) }
    func idInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func idSet(_ id: UUID, bay: UUID?, cwd: String) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].bayId = bay; ws.terminals[i].cwd = cwd
    }
    func idReviewer(_ id: UUID) { loopReviewers.insert(id) }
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

/// A repo, the paddock "feat" with its Shepherd S (an active work), and the bays a Shepherd P of each stands in
/// (spawned in the paddock, then put on the bay by hand, as `summon --bay` would: this daemon sandboxes no terminal).
/// The paddock is trusted for loops: `work run` starts without the card unless a test turns it off.
private final class Pad {
    let d: Daemon, p: Paths, repo: URL, s: Term, work: UUID, pid: UUID
    var dir: URL { repo.appendingPathComponent(".collie/paddocks/feat") }
    init(_ d: Daemon, _ p: Paths, trust: Bool = true) async throws {
        self.d = d; self.p = p
        repo = try await makeRepo()
        let m = try await spawnIn(d, p, "M", cwd: repo, shepherd: true)
        let c = try await call(d, p, m, "paddock.create", ["name": .string("feat")])
        #expect(c.ok, "\(c)")
        s = try await spawnIn(d, p, "S", cwd: repo, shepherd: true, paddock: "feat")
        #expect(try await call(d, p, s, "work.start", ["title": .string("Paddock work")]).ok)
        work = try #require(try await d.router.work.active(terminal: s.uuid)).id
        pid = try #require(await d.router.ws.paddocks.first { $0.name == "feat" }?.id)
        if trust { _ = try await d.router.setTrustLoops(pid, true) }
    }
    /// The bay `name` (made by S) and its Shepherd P-`name` with an active work started from it.
    func bay(_ name: String) async throws -> (bay: Bay, p: Term, work: UUID) {
        let r = try await call(d, p, s, "bay.new", ["name": .string(name)])
        #expect(r.ok, "\(r)")
        let a = try #require(await d.router.idBay(name))
        let t = try await spawnIn(d, p, "P-\(name)", cwd: repo, shepherd: true, paddock: "feat")
        await d.router.idPutInBay(t.uuid, a)
        let st = try await call(d, p, t, "work.start", ["title": .string("Bay \(name) work")])
        #expect(st.ok, "\(st)")
        return (a, t, try #require(try await d.router.work.active(terminal: t.uuid)).id)
    }
    func task(_ t: Term, _ title: String, check: String) async throws {
        let r = try await call(d, p, t, "work.task.add", ["title": .string(title), "check": .string(check)])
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
            rec = await d.router.idRecord(id)
            return rec != nil
        }
        return rec
    }
    func stop(_ t: Term, _ work: UUID) async throws {
        let r = try await call(d, p, t, "work.stop", ["now": .bool(true)])
        #expect(r.ok, "\(r)")
        let d = d
        #expect(await waitFor(60) { (try? await d.router.work.get(work))?.loop.map { $0.state != .running } ?? false })
    }
    func reserved(_ ctx: UUID) async -> Bool { await d.router.loopContexts.contains(ctx) }
    func freed(_ ctx: UUID) async -> Bool { let d = d; return await waitFor(30) { await !d.router.loopContexts.contains(ctx) } }
}

private func withPad(trust: Bool = true, _ body: (Pad) async throws -> Void) async throws {
    try await withDaemon { d, p in try await body(try await Pad(d, p, trust: trust)) }
}

/// Bays w3-1: the loop's identity by bay. A Shepherd of a bay runs the bay's loop, in the bay's worktree,
/// beside the paddock's loop and the other bays'; nothing changes for a work without a bay.
@Suite(.serialized, .timeLimit(.minutes(10))) struct BayLoopIdentityTests {
    @Test func workStartFromAnBayTerminalRecordsTheBayAndItsBranch() async throws {
        try await withPad { x in
            let (a, _, id) = try await x.bay("a1")
            let w = try #require(try await x.d.router.work.get(id))
            #expect(w.bayId == a.id && w.branch == a.branch && w.paddockId == x.pid, "\(w)")
            #expect(w.contextId == a.id)
            let pw = try #require(try await x.d.router.work.get(x.work))
            #expect(pw.bayId == nil && pw.branch == "collie/feat", "the paddock's Shepherd: as before")
        }
    }

    @Test func theBayLoopRunsInTheBayTreeWithAnBayAgent() async throws {
        try await withPad { x in
            let (a, p, id) = try await x.bay("a1")
            try await x.task(p, "T", check: "false")
            let r = try await x.run(p)
            #expect(r.ok, "\(r)")
            let mine = await x.reserved(a.id), paddock = await x.reserved(x.pid)
            #expect(mine && !paddock, "the reservation is the bay's")
            let host = try #require(await x.d.router.idHost(id))
            #expect(host.dir.path == a.path && host.bay?.id == a.id && host.context == a.id && host.paddock == x.pid)
            let agent = try #require(await x.attemptAgent(id))
            #expect(agent.bayId == a.id && SignedAppCheck.realPath(URL(fileURLWithPath: agent.cwd)) == a.path, "\(agent)")
            #expect(agent.paddockId == x.pid && agent.projectRoot == a.path)
            try await x.stop(p, id)
            #expect(await x.freed(a.id))
        }
    }

    @Test func aPaddockLoopAndAnBayLoopRunTogether() async throws {
        try await withPad { x in
            let (a, p, id) = try await x.bay("a1")
            try await x.task(p, "T", check: "false")
            try await x.task(x.s, "P", check: "false")
            #expect(try await x.run(p).ok)
            let r = try await x.run(x.s)
            #expect(r.ok, "the paddock's loop starts beside the bay's: \(r)")
            #expect(await x.reserved(a.id))
            #expect(await x.reserved(x.pid))
            let pa = try #require(await x.attemptAgent(x.work)), aa = try #require(await x.attemptAgent(id))
            #expect(pa.bayId == nil && aa.bayId == a.id)
            #expect(try await x.d.router.work.get(x.work)?.loop?.state == .running)
            #expect(try await x.d.router.work.get(id)?.loop?.state == .running)
            try await x.stop(x.s, x.work)
            #expect(await x.freed(x.pid))
            #expect(try await x.d.router.work.get(id)?.loop?.state == .running, "stopping the paddock's loop leaves the bay's")
            try await x.stop(p, id)
            #expect(await x.freed(a.id))
        }
    }

    @Test func aSecondRunInTheSameBayIsRefusedAndThePaddocksIsNot() async throws {
        try await withPad { x in
            let (a, p, id) = try await x.bay("a1")
            try await x.task(p, "T", check: "false")
            try await x.task(x.s, "P", check: "false")
            #expect(try await x.run(p).ok)
            let again = try await x.run(p)
            #expect(again.error?.code == .invalidArgs && again.error?.message.contains("bay 'a1'") == true, "\(again)")
            let paddock = try await x.run(x.s)
            #expect(paddock.ok, "\(paddock)")
            try await x.stop(x.s, x.work)
            try await x.stop(p, id)
            #expect(await x.freed(a.id))
            #expect(await x.freed(x.pid))
        }
    }

    @Test func parallelAutoLandAndQueueAreRefusedInAnBay() async throws {
        try await withPad { x in
            let (a, p, _) = try await x.bay("a1")
            try await x.task(p, "T", check: "false")
            for extra: [String: JSONValue] in [["parallel": .number(2)], ["auto-land": .bool(true)], ["auto-land": .bool(true), "queue": .bool(true)], ["queue": .bool(true)]] {
                let r = try await x.run(p, extra)
                #expect(r.error?.code == .invalidArgs && r.error?.message.contains("baia") == true, "\(extra): \(r)")
                #expect(!(await x.reserved(a.id)), "a refusal holds no reservation")
            }
            // the paddock still takes --parallel: never the bay's refusal (here, without a sandbox, its own)
            try await x.task(x.s, "P", check: "false")
            let r = try await x.run(x.s, ["parallel": .number(2)])
            #expect(r.error?.message.contains("bay") != true, "\(r)")
            #expect(try await x.run(x.s, ["parallel": .number(1)]).ok)
            try await x.stop(x.s, x.work)
        }
    }

    @Test func aDroppedBayOrOneWithoutItsWorktreeIsRefused() async throws {
        try await withPad { x in
            let (a, p, _) = try await x.bay("a1")
            try await x.task(p, "T", check: "false")
            await x.d.router.idSetBayState(a.id, .descartado)
            let dropped = try await x.run(p)
            #expect(dropped.error?.code == .invalidArgs && dropped.error?.message.contains("descartado") == true, "\(dropped)")
            await x.d.router.idSetBayState(a.id, .ativo)
            let moved = URL(fileURLWithPath: a.path + "-moved")
            try FileManager.default.moveItem(at: URL(fileURLWithPath: a.path), to: moved)
            let gone = try await x.run(p)
            #expect(gone.error?.code == .invalidArgs && gone.error?.message.contains("worktree") == true, "\(gone)")
            #expect(!(await x.reserved(a.id)))
        }
    }

    /// The reservation goes on every path: the loop's end (`work stop`), the denied card, the preparation that fails
    /// (the bay's worktree gone before Permitir); after each a new `work run` passes.
    @Test func theReservationIsFreedOnEveryPath() async throws {
        try await withPad(trust: false) { x in
            let (a, p, id) = try await x.bay("a1")
            try await x.task(p, "T", check: "false")
            func answer(_ allow: Bool) async throws {
                let d = x.d
                var card: AppCard?
                _ = await waitFor(20) { card = await d.router.appCards.first { $0.app == "work-loop" }; return card != nil }
                let c = try #require(card)
                #expect(c.call?.contains("bay a1") == true, "the card names the bay: \(c.call ?? "")")
                let r = try await send(x.p, Request(id: "a", token: d.adminToken, command: "admin.app.answer",
                                                    args: ["id": .string(c.id.uuidString), "allow": .bool(allow)]))
                #expect(r.ok, "\(r)")
            }
            // denied card
            #expect(try await x.run(p).ok)
            #expect(await x.reserved(a.id))
            try await answer(false)
            #expect(await x.freed(a.id))
            // the preparation fails: the worktree goes while the card waits
            #expect(try await x.run(p).ok)
            let moved = URL(fileURLWithPath: a.path + "-away")
            try FileManager.default.moveItem(at: URL(fileURLWithPath: a.path), to: moved)
            try await answer(true)
            #expect(await x.freed(a.id))
            #expect(try await x.d.router.work.get(id)?.loop == nil, "nothing started")
            try FileManager.default.moveItem(at: moved, to: URL(fileURLWithPath: a.path))
            // the loop runs, then `work stop`
            #expect(try await x.run(p).ok)
            try await answer(true)
            #expect(await x.attemptAgent(id) != nil)
            try await x.stop(p, id)
            #expect(await x.freed(a.id))
            // and a new run passes
            #expect(try await x.run(p).ok)
            try await answer(false)
            #expect(await x.freed(a.id))
        }
    }

    /// The loop's natural end frees the bay too.
    @Test func theLoopsEndFreesTheBay() async throws {
        try await withPad { x in
            let (a, p, id) = try await x.bay("a1")
            try await x.task(p, "Write done", check: "test -f done.txt")
            let agent = "bash -c 'read l; echo ok > done.txt; git add done.txt; git commit -qm done; cat'"
            #expect(try await x.run(p, ["command": .string(agent), "timeout": .number(60)]).ok)
            let d = x.d
            let ended = await waitFor(90) { (try? await d.router.work.get(id))?.loop?.state == .finished }
            let state = String(describing: try await d.router.work.get(id))
            #expect(ended, "\(state)")
            #expect(await x.freed(a.id))
            #expect(FileManager.default.fileExists(atPath: a.path + "/done.txt"), "the agent wrote in the bay")
            #expect(!FileManager.default.fileExists(atPath: x.dir.appendingPathComponent("done.txt").path), "never in the paddock")
            try await x.task(p, "Again", check: "false")
            #expect(try await x.run(p).ok)
            try await x.stop(p, id)
        }
    }

    /// The start sweep stops a bay's loop a fallen daemon left `running` (`daemonRestart`), never touching the
    /// paddock's work nor its worktree; a bay gone gets the note too.
    @Test func theRestartSweepStopsTheBayLoopAndLeavesThePaddock() async throws {
        try await withPad { x in
            let (a, _, id) = try await x.bay("a1")
            let (b, _, gone) = try await x.bay("b1")
            try FileManager.default.removeItem(at: URL(fileURLWithPath: b.path))
            for w in [id, gone] { try await x.d.router.work.update(w) { $0.loop = WorkLoopState(state: .running, max: 3) } }
            try await x.d.router.work.update(x.work) { $0.loop = WorkLoopState(state: .finished, max: 3) }
            try "mine\n".write(to: x.dir.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
            await x.d.router.stopLoopsLeftRunning()
            for w in [id, gone] {
                let l = try #require(try await x.d.router.work.get(w)?.loop)
                #expect(l.state == .stopped && l.stopReason?.code == .daemonRestart, "\(l)")
            }
            #expect(try await x.d.router.work.get(gone)?.notes.contains { $0.text.contains("baia") } == true)
            #expect(try await x.d.router.work.get(id)?.notes.contains { $0.text.contains("sumiu") || $0.text.contains("is gone") } == false)
            #expect(try await x.d.router.work.get(x.work)?.loop?.state == .finished)
            #expect(try String(contentsOf: x.dir.appendingPathComponent("f.txt"), encoding: .utf8) == "mine\n", "the paddock's tree untouched")
            #expect(FileManager.default.fileExists(atPath: a.path))
        }
    }

    /// Without a bay nothing changes: the paddock's loop, its tree, its reservation and its agent as before.
    @Test func withoutAnBayNothingChanges() async throws {
        try await withPad { x in
            try await x.task(x.s, "P", check: "false")
            #expect(try await x.run(x.s).ok)
            #expect(await x.reserved(x.pid))
            let host = try #require(await x.d.router.idHost(x.work))
            #expect(SignedAppCheck.realPath(host.dir) == SignedAppCheck.realPath(x.dir) && host.bay == nil && host.context == x.pid)
            let agent = try #require(await x.attemptAgent(x.work))
            #expect(agent.bayId == nil && SignedAppCheck.realPath(URL(fileURLWithPath: agent.cwd)) == SignedAppCheck.realPath(x.dir))
            let again = try await x.run(x.s)
            #expect(again.error?.message.contains("paddock 'feat'") == true, "\(again)")
            try await x.stop(x.s, x.work)
            #expect(await x.freed(x.pid))
        }
    }

    @Test func contextIdAndBayOf() async throws {
        try await withPad { x in
            let (a, p, _) = try await x.bay("a1")
            let pr = try #require(await x.d.router.idRecord(p.uuid)), sr = try #require(await x.d.router.idRecord(x.s.uuid))
            #expect(await x.d.router.contextId(of: pr) == a.id)
            #expect(await x.d.router.contextId(of: sr) == x.pid)
            #expect(await x.d.router.bayOf(pr)?.bay.id == a.id)
            #expect(await x.d.router.bayOf(pr)?.paddock.id == x.pid)
            #expect(await x.d.router.bayOf(sr) == nil)
        }
    }

    /// `harnessLoopRuns`: the agent of bay 1's loop is a loop's; bay 2's terminal and the Shepherd are not.
    @Test func harnessLoopRunsIsByBay() {
        let pid = UUID(), a1 = UUID(), a2 = UUID()
        func rec(_ name: String, bay: UUID?, shepherd: Bool = false) -> TerminalRecord {
            var t = TerminalRecord(id: UUID(), name: name, preset: .claude, command: nil, cwd: "/x", isShepherd: shepherd, paddockId: pid)
            t.bayId = bay
            return t
        }
        let agent = rec("w-t1", bay: a1), other = rec("x", bay: a2), shepherd = rec("P", bay: a1, shepherd: true)
        var w = Work(title: "W", terminalId: shepherd.id, paddockId: pid, bayId: a1)
        w.loop = WorkLoopState(state: .running, max: 3)
        w.jobs = [WorkJob(id: "w-t1", kind: .loop, label: "t1", terminal: agent.id)]
        #expect(CommandRouter.harnessLoopRuns(agent, in: [w]))
        var twin = other; twin.id = agent.id   // the same id in bay 2: still not this loop's
        #expect(!CommandRouter.harnessLoopRuns(twin, in: [w]))
        #expect(!CommandRouter.harnessLoopRuns(other, in: [w]) && !CommandRouter.harnessLoopRuns(shepherd, in: [w]))
        // without bayId, as today
        var pw = Work(title: "P", terminalId: UUID(), paddockId: pid); pw.loop = w.loop
        let plain = rec("w-t2", bay: nil)
        pw.jobs = [WorkJob(id: "w-t2", kind: .loop, label: "t2", terminal: plain.id)]
        #expect(CommandRouter.harnessLoopRuns(plain, in: [pw]) && !CommandRouter.harnessLoopRuns(agent, in: [pw]))
    }
}

/// The pause by bay and the bay loop's profile, over records: the `BayBusyTests` rig (a fake home with a real
/// repository, the paddock `p`, a Shepherd S; agents running `/bin/cat`, a turn by the hook's `promptSubmitted`).
private final class Rig {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var s: TerminalRecord!
    init(sandbox: Bool = false) async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws); if sandbox { c.sandboxHome = f.home }
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.idAddPaddock(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.idInsert(s)
    }
    func stop() async { await d.stop() }
    var dir: URL { URL(fileURLWithPath: SignedAppCheck.realPath(f.paddock)) }
    func newBay(_ name: String) async throws -> Bay {
        let r = try await d.router.adminBayCommand(Request(id: "a", command: "admin.bay.new", args: ["paddock": .string(paddock.id.uuidString), "name": .string(name)]))
        _ = r
        return try #require(await d.router.idBay(name))
    }
    /// S summons `name` running `/bin/cat`; `bay`: then put on that bay (its worktree its folder).
    func agent(_ name: String, bay: Bay? = nil) async throws -> TerminalRecord {
        let a: [String: JSONValue] = ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat")]
        _ = try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: "summon", args: a), from: s.id)
        let rec = try #require(await d.router.ws.terminals.first { $0.name == name })
        let d = d, asks = await d.router.asks
        #expect(await waitFor(10) { await asks.commandState(rec.id) != nil })
        #expect(await waitFor(10) { await d.badge(rec.id) == .idle })
        if let bay { await d.router.idSet(rec.id, bay: bay.id, cwd: bay.path) }
        return try #require(await d.router.idRecord(rec.id))
    }
    func turn(_ t: TerminalRecord) async { await d.router.asks.promptSubmitted(t.id) }
    /// The loop of bay `a` as its host asks (its Shepherd `starter`), or the paddock's (`a` nil).
    func busy(_ a: Bay?, starter: UUID) async -> String? {
        let host = RouterLoopHost(router: d.router, starter: starter, root: f.collie, work: UUID(), paddock: paddock.id,
                                  dir: a.map { URL(fileURLWithPath: $0.path) } ?? dir, sandbox: nil, bay: a)
        return await host.othersWorking()
    }
}

private func withRig(sandbox: Bool = false, _ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig(sandbox: sandbox)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}


extension BayLoopIdentityTests {
    @Test func aTurnInBayBPausesNeitherBayAsLoopNorThePaddocks() async throws {
        try await withRig { r in
            let a = try await r.newBay("a"), b = try await r.newBay("b")
            let pa = try await r.agent("PA", bay: a), wb = try await r.agent("wb", bay: b)
            await r.turn(wb)
            #expect(await r.busy(a, starter: pa.id) == nil, "bay B's turn: bay A's loop goes on")
            #expect(await r.busy(nil, starter: r.s.id) == nil, "bay B's turn: the paddock's loop goes on")
            #expect(await r.busy(b, starter: UUID()) == "wb", "bay B's own loop pauses")
            let wa = try await r.agent("wa", bay: a)
            await r.turn(wa)
            #expect(await r.busy(a, starter: pa.id) == "wa", "a terminal of bay A in a turn pauses bay A's loop")
        }
    }

    @Test func aTurnInThePaddockDoesNotPauseTheBaysLoopAndAReviewerNeverCounts() async throws {
        try await withRig { r in
            let a = try await r.newBay("a")
            let pa = try await r.agent("PA", bay: a), dev = try await r.agent("dev")
            await r.turn(dev)
            #expect(await r.busy(a, starter: pa.id) == nil, "the paddock's terminal in a turn: the bay's loop goes on")
            #expect(await r.busy(nil, starter: r.s.id) == "dev", "the paddock's own loop pauses, as before")
            let rev = try await r.agent("rev", bay: a)
            await r.d.router.idReviewer(rev.id)
            await r.turn(rev)
            #expect(await r.busy(a, starter: pa.id) == nil, "a reviewer never counts")
        }
    }

    /// The bay loop's profile: it writes the bay's worktree, never the paddock's nor another bay's (reads closed too).
    @Test func theBayLoopsProfileWritesOnlyTheBay() async throws {
        try await withRig(sandbox: true) { r in
            let a = try await r.newBay("a"), b = try await r.newBay("b")
            let text = try String(contentsOf: try await r.d.router.prepareLoopSandbox(UUID(), paddock: r.paddock, bay: a), encoding: .utf8)
            let p = ProfileRules(text)
            let ad = URL(fileURLWithPath: a.path)
            #expect(p.writes(ad.appendingPathComponent("new.txt")) && p.reads(ad.appendingPathComponent("README")))
            for tree in [r.dir, URL(fileURLWithPath: b.path), ad.deletingLastPathComponent().appendingPathComponent("bay-later")] {
                for u in [tree.appendingPathComponent("README"), tree.appendingPathComponent("deep/x")] {
                    #expect(!p.writes(u), "writes \(u.path)")
                    #expect(!p.reads(u), "reads \(u.path)")
                }
            }
        }
    }
}
