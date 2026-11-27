import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Each check process started by `RouterLoopHost.runCheck`'s fake: the command, the timeout it got, the logical instant.
final class CheckRan: @unchecked Sendable {
    struct Item: Sendable { let command: String; let timeout: Duration; let at: Date }
    private let lock = NSLock()
    private var all: [Item] = []
    /// How many times `command` ran, this one included.
    @discardableResult func add(_ command: String, _ timeout: Duration, _ at: Date) -> Int {
        lock.withLock { all.append(Item(command: command, timeout: timeout, at: at)); return all.filter { $0.command == command }.count }
    }
    var items: [Item] { lock.withLock { all } }
    func first(_ command: String) -> Item? { items.first { $0.command == command } }
}

/// A `RouterLoopHost` over the daemon's real router (its `checkGate`), on `fake`'s logical clock, whose processes are a
/// fake that records them: `status(command, n)` is the exit of its `n`-th run (default 0).
func checkHost(_ d: Daemon, _ p: Paths, dir: URL, ran: CheckRan, clock: @escaping @Sendable () -> Date,
               status: @escaping @Sendable (String, Int) -> Int32 = { _, _ in 0 },
               fails: (@Sendable (String) -> ProtocolError?)? = nil) -> RouterLoopHost {
    RouterLoopHost(router: d.router, starter: UUID(), root: p.root, work: UUID(), paddock: UUID(), dir: dir, sandbox: nil,
                   runCheck: { c, _, _, _, t async throws(ProtocolError) in
                       let n = ran.add(c, t, clock())
                       if let e = fails?(c) { throw e }
                       return ProcessResult(status: status(c, n), stdout: "", stderr: "", truncated: false)
                   },
                   clock: clock)
}

/// Holds the gate's one slot until a check queues behind it, then moves the logical clock `wait` seconds and frees it:
/// that check waited `wait` s for its slot. Once (the first `arm`).
actor SlotBlocker {
    private var armed = false
    func arm(_ gate: CheckGate, wait: TimeInterval, advance: @escaping @Sendable (TimeInterval) -> Void) async {
        guard !armed else { return }
        armed = true
        let hold = GateHold()
        Task { try? await gate.withSlot(.loop) { await hold.wait() } }
        _ = await gateUntil(gate) { $0.inUse == 1 }
        Task {
            _ = await gateUntil(gate) { $0.waiting.count == 1 }
            advance(wait)
            await hold.open()
        }
    }
}

/// A lane loop's host on a logical clock: an agent that commits its task's file, and every check through a real
/// `RouterLoopHost.check` (`real`), in the paddock's worktree or in a lane.
private struct LaneWaitHost: LoopHost {
    let real: RouterLoopHost, clock: Skew, base: Date, dir: URL, before: @Sendable (String) async -> Void
    func summon(name: String, for work: Work, loop: WorkLoopState) async throws(ProtocolError) -> UUID { UUID() }
    func ask(_ terminal: UUID, prompt: String, timeout: Duration) async throws(ProtocolError) -> AskResult.Source {
        if prompt != WorkLoop.nudgePrompt { do { try await commit("a.txt", "a\n", in: dir) } catch { Issue.record("\(error)") } }
        return .hook
    }
    func working(_ terminal: UUID) async -> Bool { false }
    func dismiss(_ terminal: UUID) async {}
    func othersWorking() async -> String? { nil }
    func starterAlive() async -> Bool { true }
    func git(_ args: [String], in dir: URL) async throws(ProtocolError) -> ProcessResult { try await GitRunner.run(args, in: dir) }
    func check(_ command: String, in dir: URL, timeout: Duration) async throws(ProtocolError) -> ProcessResult {
        await before(command)
        return try await real.check(command, in: dir, timeout: timeout)
    }
    func readSpec(_ path: String) async -> String? { nil }
    func exists(_ path: String, in dir: URL) async -> Bool { false }
    func patchDir(_ work: UUID) -> URL { URL(fileURLWithPath: "/tmp/collie-lanewait-patches").appendingPathComponent(work.uuidString.lowercased()) }
    func now() -> Date { base + clock.seconds }
    func laneHost(_ lane: Lane) async throws(ProtocolError) -> any LoopHost {
        LaneWaitHost(real: real, clock: clock, base: base, dir: lane.path, before: before)
    }
}

/// Andares w3-9: the wait for a slot of the machine's `CheckGate` is counted in `RouterLoopHost.check` alone and
/// taken out by `WorkLoop` once: at no check point does another loop's queue shrink this loop's `budgeted` (the
/// timeout its checks get) nor its `--budget` (`spent`). Through the real path: the loop (`LoopRig`), whose checks go
/// to a real `RouterLoopHost.check` on the daemon's router, on one logical clock.
@Suite(.serialized, .timeLimit(.minutes(5))) struct CheckWaitBudgetTests {
    static let wait: TimeInterval = 600, budget = 1000

    /// A loop of one task (`check-a`, plus `gate`, `precheck`, `accept` when given) whose check `target` waits `wait`
    /// s for its slot. Returns the rig and what ran.
    private static func run(target: String, gate: String? = nil, precheck: String? = nil, accept: String? = nil, greenPreCheck: Bool = false,
                            autoLand: Bool = false, status: @escaping @Sendable (String, Int) -> Int32 = { _, _ in 0 },
                            _ d: Daemon, _ p: Paths) async throws -> (LoopRig, CheckRan, WorkLoopState.State) {
        var t = WorkTask(id: "a", title: "Task a", check: "check-a")
        t.accept = accept
        let r = try await LoopRig([t], tries: 1, budget: Int(budget), gate: gate, precheck: precheck, checkTimeout: .seconds(5000))
        try await r.store.update(r.work) { $0.loop?.greenPreCheck = greenPreCheck ? true : nil }
        if autoLand {
            let personas = r.repo.appendingPathComponent(CommandRouter.personasDir)
            try FileManager.default.createDirectory(at: personas, withIntermediateDirectories: true)
            try "---\nname: correcao\nmodel: sonnet\npaths: [\"**\"]\n---\nCorpo\n".write(to: personas.appendingPathComponent("correcao.md"), atomically: true, encoding: .utf8)
            try await commit("spec.md", "SPEC\n", in: r.repo)
            let spec = r.repo.appendingPathComponent("spec.md").path
            try await r.store.update(r.work) {
                $0.tasks[0].spec = spec; $0.loop?.review = true
                $0.loop?.autoLand = WorkLoopState.AutoLand(gate: "land-gate", ci: "land-ci", timeout: 60)
            }
            await r.host.setFactory(true)
        }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("a.swift", "let a = 1\n", in: $0) }))
        let fake = r.host, ran = CheckRan(), blocker = SlotBlocker(), gateRef = d.router.checkGate
        let real = checkHost(d, p, dir: r.repo, ran: ran, clock: { fake.now() }, status: status)
        await r.host.setCheckStub { cmd, timeout async throws(ProtocolError) in
            if cmd == target { await blocker.arm(gateRef, wait: Self.wait) { fake.advance($0) } }
            return try await real.check(cmd, in: fake.dir, timeout: timeout)
        }
        let end = await r.run()
        return (r, ran, end)
    }

    /// `target` waited `wait` s (its process started that much later than it asked), every check got its full timeout,
    /// and the attempt's `spent` does not hold the wait.
    private static func expectNotShrunk(_ r: LoopRig, _ ran: CheckRan, target: String, asked: [String: Duration], _ at: SourceLocation = #_sourceLocation) async throws {
        #expect(ran.first(target) != nil, "\(target) ran: \(ran.items.map(\.command))", sourceLocation: at)
        for item in ran.items {
            if let want = asked[item.command] { #expect(item.timeout >= want, "\(item.command): \(item.timeout) < \(want)", sourceLocation: at) }
        }
        let w = try await r.get()
        #expect((w.loop?.spent ?? 0) < 300, "spent \(String(describing: w.loop?.spent)) holds the \(Int(wait)) s wait", sourceLocation: at)
        #expect(await r.host.commands.contains(target), sourceLocation: at)
    }

    /// What each check is asked with a full budget (1000 s, the check timeout 5000 s): after a 600 s wait counted on
    /// the budget the check and the gate would get about 400 s, and the accept 400 s instead of its own 600 s.
    private static let full: [String: Duration] = ["check-a": .seconds(900), "gate-x": .seconds(900), "accept-x": .seconds(600),
                                                   "precheck-x": .seconds(WorkLoop.precheckTimeout), "land-gate": .seconds(5000), "land-ci": .seconds(60)]

    @Test func aWaitAtThePrecheckShrinksNothing() async throws {
        try await withDaemon { d, p in
            let (r, ran, end) = try await Self.run(target: "precheck-x", precheck: "precheck-x", d, p); defer { r.cleanup() }
            #expect(end == .finished)
            try await Self.expectNotShrunk(r, ran, target: "precheck-x", asked: Self.full)
            #expect(try #require(ran.first("check-a")).timeout >= .seconds(900), "the check after the wait has the whole budget")
        }
    }

    @Test func aWaitAtTheTaskCheckShrinksNothing() async throws {
        try await withDaemon { d, p in
            let (r, ran, end) = try await Self.run(target: "check-a", gate: "gate-x", d, p); defer { r.cleanup() }
            #expect(end == .finished)
            try await Self.expectNotShrunk(r, ran, target: "check-a", asked: Self.full)
            #expect(try #require(ran.first("gate-x")).timeout >= .seconds(900), "the gate after the wait has the whole budget")
        }
    }

    @Test func aWaitAtTheGateShrinksNothing() async throws {
        try await withDaemon { d, p in
            let (r, ran, end) = try await Self.run(target: "gate-x", gate: "gate-x", accept: "accept-x", d, p); defer { r.cleanup() }
            #expect(end == .finished)
            try await Self.expectNotShrunk(r, ran, target: "gate-x", asked: Self.full)
            #expect(try #require(ran.first("accept-x")).timeout == .seconds(600), "the accept keeps its own limit")
        }
    }

    @Test func aWaitAtTheAcceptShrinksNothing() async throws {
        try await withDaemon { d, p in
            let (r, ran, end) = try await Self.run(target: "accept-x", accept: "accept-x", d, p); defer { r.cleanup() }
            #expect(end == .finished)
            try await Self.expectNotShrunk(r, ran, target: "accept-x", asked: Self.full)
            let a = try #require(ran.first("accept-x"))
            #expect(a.timeout == .seconds(600))
        }
    }

    @Test func aWaitAtTheQueuePreCheckShrinksNothing() async throws {
        try await withDaemon { d, p in
            // the first run of the check is the loop's pre-check (red), the second the attempt's (green)
            let (r, ran, end) = try await Self.run(target: "check-a", greenPreCheck: true, status: { c, n in c == "check-a" && n == 1 ? 1 : 0 }, d, p)
            defer { r.cleanup() }
            #expect(end == .finished)
            try await Self.expectNotShrunk(r, ran, target: "check-a", asked: Self.full.filter { $0.key != "check-a" })
            let runs = ran.items.filter { $0.command == "check-a" }
            #expect(runs.count == 2, "\(runs.map(\.timeout))")
            #expect(runs.first?.timeout == WorkLoop.defaultPreCheckTimeout, "the pre-check's own limit, after its wait")
            #expect(runs.last.map { $0.timeout >= .seconds(900) } == true, "the attempt's check has the whole budget")
        }
    }

    @Test func aWaitAtTheLandingGateShrinksNothing() async throws {
        try await withDaemon { d, p in
            let (r, ran, end) = try await Self.run(target: "land-gate", autoLand: true, d, p); defer { r.cleanup() }
            #expect(end == .finished)
            let w = try await r.get()
            #expect(w.loop?.stopReason?.code == .landed, "\(String(describing: w.loop?.stopReason))")
            try await Self.expectNotShrunk(r, ran, target: "land-gate", asked: Self.full)
            #expect(ran.first("land-gate")?.timeout == .seconds(5000) && ran.first("land-ci")?.timeout == .seconds(60))
        }
    }

    // MARK: the host's own path

    @Test func theProcessTimeoutDoesNotDropWhileWaitingAndTheWaitIsCounted() async throws {
        try await withDaemon { d, p in
            let skew = Skew(), base = Date(timeIntervalSince1970: 1_000_000), ran = CheckRan()
            let clock: @Sendable () -> Date = { base + skew.seconds }
            let host = checkHost(d, p, dir: p.root, ran: ran, clock: clock)
            let box = CheckWaitBox(), blocker = SlotBlocker()
            await blocker.arm(d.router.checkGate, wait: 250) { skew.seconds += $0 }
            let res = try await CheckWaitBox.$current.withValue(box) { try await host.check("c", in: p.root, timeout: .seconds(300)) }
            #expect(res.status == 0)
            let item = try #require(ran.first("c"))
            #expect(item.timeout == .seconds(300), "the process gets the whole timeout, after the wait")
            #expect(item.at == base + 250, "the process starts only once the slot is taken")
            #expect(box.total == 250)
            #expect(await d.router.checkGate.snapshot().inUse == 0)
        }
    }

    @Test func aCancelDuringTheWaitIsCountedAndRunsNothing() async throws {
        try await withDaemon { d, p in
            let skew = Skew(), base = Date(timeIntervalSince1970: 1_000_000), ran = CheckRan()
            let host = checkHost(d, p, dir: p.root, ran: ran, clock: { base + skew.seconds })
            let gate = d.router.checkGate, hold = GateHold(), box = CheckWaitBox()
            let holder = Task { try? await gate.withSlot(.loop) { await hold.wait() } }
            _ = await gateUntil(gate) { $0.inUse == 1 }
            let waiter = Task { () async -> Bool in
                await CheckWaitBox.$current.withValue(box) {
                    do { _ = try await host.check("c", in: p.root, timeout: .seconds(300)); return true } catch { return false }
                }
            }
            #expect(await gateUntil(gate) { $0.waiting.count == 1 })
            skew.seconds += 40
            waiter.cancel()
            #expect(await waiter.value == false, "a cancelled wait throws")
            #expect(box.total == 40, "the wait until the cancel is counted")
            #expect(ran.items.isEmpty, "nothing ran")
            await hold.open(); await holder.value
            let after = await gate.snapshot()
            #expect(after.inUse == 0 && after.waiting.isEmpty)
        }
    }

    @Test func anErrorOfTheCheckStillCountsItsWait() async throws {
        try await withDaemon { d, p in
            let skew = Skew(), base = Date(timeIntervalSince1970: 1_000_000), ran = CheckRan()
            let host = checkHost(d, p, dir: p.root, ran: ran, clock: { base + skew.seconds },
                                 fails: { _ in ProtocolError(code: .timeout, message: "ran over") })
            let box = CheckWaitBox(), blocker = SlotBlocker()
            await blocker.arm(d.router.checkGate, wait: 70) { skew.seconds += $0 }
            await CheckWaitBox.$current.withValue(box) {
                do throws(ProtocolError) { _ = try await host.check("c", in: p.root, timeout: .seconds(300)); Issue.record("no error") }
                catch { #expect(error.code == .timeout) }
            }
            #expect(box.total == 70)
            #expect(await d.router.checkGate.snapshot().inUse == 0, "the error freed the slot")
        }
    }

    @Test func aCheckWithNoBoxRunsAndKeepsNothing() async throws {
        try await withDaemon { d, p in
            let ran = CheckRan()
            let host = checkHost(d, p, dir: p.root, ran: ran, clock: { Date(timeIntervalSince1970: 5) })
            #expect(CheckWaitBox.current == nil)
            let res = try await host.check("c", in: p.root, timeout: .seconds(9))
            #expect(res.status == 0 && ran.first("c")?.timeout == .seconds(9))
            #expect(await d.router.checkGate.snapshot().inUse == 0)
        }
    }

    // MARK: a loop with lanes

    @Test func aWaitInALaneShrinksNeitherItsShareNorTheBudget() async throws {
        try await withDaemon { d, p in
            let repo = try await makeRepo(), storeDir = URL(fileURLWithPath: "/tmp/collie-lanewait-\(UUID().uuidString.prefix(8))")
            defer { for u in [repo, storeDir] { try? FileManager.default.removeItem(at: u) } }
            let store = WorkStore(dir: storeDir), skew = Skew(), base = Date(timeIntervalSince1970: 1_000_000), ran = CheckRan()
            let w = try await store.start(title: "W", terminal: UUID(), paddockId: UUID(), branch: "main")
            let task = WorkTask(id: "a", title: "Task a", check: "check-a", scope: ["a.txt"])
            try await store.update(w.id) {
                $0.tasks = [task]
                $0.loop = WorkLoopState(tries: 1, timeout: 600, budget: Int(Self.wait) + 400, tasks: ["a"], gate: "gate-x", parallel: 2)
            }
            let real = checkHost(d, p, dir: repo, ran: ran, clock: { base + skew.seconds }), gate = d.router.checkGate, blocker = SlotBlocker()
            let host = LaneWaitHost(real: real, clock: skew, base: base, dir: repo) { cmd in
                if cmd == "check-a" { await blocker.arm(gate, wait: Self.wait) { skew.seconds += $0 } }
            }
            let loop = WorkLoop(store: store, host: host, poll: .milliseconds(10), checkTimeout: .seconds(5000), othersWait: .milliseconds(50))
            let end = await loop.run(work: w.id, dir: repo)
            #expect(end == .finished)
            let after = try #require(try await store.get(w.id))
            #expect(after.tasks.map(\.state) == [.done], "\(after.notes.map(\.text))")
            #expect(ran.first("check-a")?.at == base + Self.wait, "the lane's check waited its slot")
            // the integrator's gate, after the lane's 600 s wait: the whole 1000 s, not the 400 s left by the clock
            let g = try #require(ran.first("gate-x"))
            #expect(g.timeout >= .seconds(900), "\(g.timeout)")
            #expect((after.loop?.spent ?? 0) < 300, "spent \(String(describing: after.loop?.spent)) holds the lane's wait")
            #expect(after.loop?.lanes == nil)
        }
    }

    @Test func unspentTakesEachLiveLanesWaitOut() {
        let now = Date(timeIntervalSince1970: 1000)
        var l = WorkLoopState(budget: 100, parallel: 2)
        l.lanes = [.init(lane: "lane-a", task: "a", since: now - 50, started: now - 50),
                   .init(lane: "lane-b", task: "b", since: now - 30, started: now - 30)]
        #expect(WorkLoop.unspent(l, now: now) == 20)
        #expect(WorkLoop.unspent(l, now: now, waited: ["lane-a": 40, "gone": 99]) == 60, "100 − (10 + 30); a lane not alive counts nothing")
        // a lane's box reports to its run's box by name, until the lane ends
        let run = CheckWaitBox(), lane = CheckWaitBox(lane: "lane-a", in: run)
        lane.add(40); lane.add(-5)
        #expect(lane.total == 40 && run.laneWaits == ["lane-a": 40] && lane.laneWaits == ["lane-a": 40] && run.total == 0)
        lane.laneEnded()
        #expect(run.laneWaits.isEmpty)
    }

    @Test func theBoxCountsFromTheAttemptsMark() {
        let box = CheckWaitBox()
        box.add(30); box.mark(); box.add(5); box.add(-3)
        #expect(box.total == 35 && box.sinceMark == 5, "a negative wait counts as none")
    }
}
