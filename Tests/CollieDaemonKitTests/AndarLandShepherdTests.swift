import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func lshAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func lshInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func lshRecord(_ name: String) -> TerminalRecord? { ws.terminals.first { $0.name == name } }
    func lshAndar(_ name: String) -> Andar? { ws.andares.first { $0.name == name } }
    func lshRunner(_ r: any AndarCheckRunner) { andarCheckRunner = r }
    func lshSandboxed(_ t: TerminalRecord) -> Bool { sandboxed(t) }
    func lshShepherd(_ id: UUID, _ on: Bool) {
        if let i = ws.terminals.firstIndex(where: { $0.id == id }) { ws.terminals[i].isShepherd = on }
    }
    /// `id` has one request open and it is a `field land`: it only waits (`fieldShepherdOnlyWaits`).
    func lshOnlyWaits(_ id: UUID) { openRequests[id] = 1; fieldLandHolds[id] = 1 }
}

private struct OkRunner: AndarCheckRunner {
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
    }
}

/// An injected clock: each nap moves it by the nap; `after(n)` runs on the n-th nap.
private final class FakeClock: @unchecked Sendable {
    let t0 = ContinuousClock.now
    private let lock = NSLock(), after: @Sendable (Int) async -> Void
    private var off: Duration = .zero, count = 0
    init(after: @escaping @Sendable (Int) async -> Void = { _ in }) { self.after = after }
    func now() -> ContinuousClock.Instant { lock.withLock { t0 + off } }
    var naps: Int { lock.withLock { count } }
    func nap(_ d: Duration) async {
        let n = lock.withLock { () -> Int in off += d; count += 1; return count }
        await after(n)
        await Task.yield()
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}

private let landConfig = #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"}}}"#

/// A daemon over a fake home with a real git repository and the paddock `p` (its `collie-work.json` with
/// `factory.land`), `sandboxHome` nil unless `sandbox` (the daemon run with `--no-terminal-sandbox`), a Shepherd record S
/// and an andar `x` with one commit. `agentShepherd`: S summons P running `/bin/cat` in the paddock and P becomes the
/// paddock's Shepherd (S does not), so its turn and its waits are real ones of the ask coordinator.
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    let d: Daemon
    var s: TerminalRecord!

    init(sandbox: Bool = false) async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws)
        if sandbox { c.sandboxHome = f.home }
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.lshAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.lshInsert(s)
        try commit("collie-work.json", landConfig, in: f.paddock)
        _ = try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: "andar.new", args: ["name": .string("x")]), from: s.id)
        try commit("x.txt", "x\n", in: f.repo.appendingPathComponent(".collie/paddocks/andar-x"))
    }
    func stop() async { await d.stop() }
    var dir: URL { URL(fileURLWithPath: paddock.path) }
    var andar: Andar { get async throws { try #require(await d.router.lshAndar("x")) } }

    /// S summons `name` running `/bin/cat` in the paddock, settled idle (not in a turn).
    func agent(_ name: String) async throws -> TerminalRecord {
        let a: [String: JSONValue] = ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat")]
        _ = try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: "summon", args: a), from: s.id)
        let rec = try #require(await d.router.lshRecord(name))
        let asks = await d.router.asks, d = d
        #expect(await waitFor(10) { await asks.commandState(rec.id) != nil })
        #expect(await waitFor(10) { await d.badge(rec.id) == .idle })
        return rec
    }
    /// P, the paddock's only Shepherd, in a turn (its UserPromptSubmit hook).
    func shepherdInTurn() async throws -> TerminalRecord {
        let p = try await agent("P")
        await d.router.lshShepherd(p.id, true)
        await d.router.lshShepherd(s.id, false)
        await d.router.asks.promptSubmitted(p.id)
        return p
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func head(_ dir: URL) async throws -> String {
        try await GitRunner.run(["rev-parse", "HEAD"], in: dir).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func status() async throws -> String {
        try await GitRunner.run(["status", "--porcelain", "--untracked-files=no"], in: dir).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// The owner's land of `x` (`admin.andar.land`'s flow), its reply's state.
    func ownerLand() async throws -> JSONValue {
        try await d.router.andarLandCommand("andar.land", try await andar, paddock: paddock, by: nil, owner: true)
    }
    /// The paddock's integrator's starter, as the land left it.
    func integratorStarter() async -> UUID? {
        let i = await d.router.integrators.landingIntegrator(paddock: paddock.id) { LaneIntegrator(host: LoopFakeHost(dir: self.f.repo), dir: self.dir) }
        return (await i.host as? RouterLoopHost)?.starter
    }
    func precheck() async throws -> AndarPrecheck {
        let o = await AndarPrecheckRunner.run(andar: try await andar, paddock: paddock, rules: LandRules(mode: .merge), baseCommit: try await head(dir),
                                              runner: OkRunner(), host: LoopFakeHost(dir: f.repo), now: { Date(timeIntervalSince1970: 1_000) })
        guard case .green(let p, _) = o else { Issue.record("pre-check not green: \(o)"); throw CancellationError() }
        return p
    }
    /// `AndarLand.land` with the router's own busy look for the owner's land (the Shepherd `landShepherd` picks) and an
    /// injected clock.
    func land(_ p: AndarPrecheck, clock: FakeClock, wait: Duration = .seconds(10)) async throws -> AndarLand.Outcome {
        let router = d.router, pid = paddock.id, dir = dir
        let shepherd = await router.landShepherd(paddock: pid, caller: nil)
        return await AndarLand.land(andar: try await andar, paddock: paddock, precheck: p, rules: LandRules(mode: .merge), daemonRoot: paths.root,
                                    integrators: router.integrators, host: LoopFakeHost(dir: f.repo),
                                    busy: { await router.fieldPaddockBusy(paddock: pid, dir: dir, shepherd: shepherd) },
                                    wait: wait, poll: .seconds(2), now: { clock.now() }, nap: { await clock.nap($0) })
    }
}

private func withRig(sandbox: Bool = false, _ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig(sandbox: sandbox)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private func state(_ v: JSONValue) -> String? {
    guard case .object(let o) = v, case .string(let s)? = o["state"] else { return nil }
    return s
}

/// l4-10: the owner's land picks the paddock's Shepherd without asking for the sandbox (a daemon with no terminal
/// sandbox has `sandboxHome` nil), for its busy look and for its integrator's starter; a dirty tree fails at once.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarLandShepherdTests {
    // MARK: the Shepherd without sandbox

    @Test func theLandsShepherdIsThePaddocksWithoutSandbox() async throws {
        try await withRig { r in
            #expect(await r.d.router.lshSandboxed(r.s) == false, "sandboxHome nil: no terminal is sandboxed")
            #expect(await r.d.router.landShepherd(paddock: r.paddock.id, caller: nil) == r.s.id)
            let caller = UUID()
            #expect(await r.d.router.landShepherd(paddock: r.paddock.id, caller: caller) == caller, "the caller first")
            #expect(await r.d.router.landShepherd(paddock: UUID(), caller: nil) == nil, "a paddock with no Shepherd")
        }
    }

    @Test func thePaddockHostsStarterIsItsShepherdElseAFreshId() {
        let s = UUID()
        #expect(CommandRouter.paddockHostStarter(s) == s)
        let a = CommandRouter.paddockHostStarter(nil), b = CommandRouter.paddockHostStarter(nil)
        #expect(a != b && a != s)
    }

    @Test func theShepherdOnlyWaitingIsSkippedWithoutSandbox() async throws {
        try await withRig { r in
            let p = try await r.shepherdInTurn()
            let shepherd = await r.d.router.landShepherd(paddock: r.paddock.id, caller: nil)
            #expect(shepherd == p.id)
            #expect(await r.d.router.fieldPaddockBusy(paddock: r.paddock.id, dir: r.dir, shepherd: shepherd) == "P", "nothing open: its turn counts")
            await r.d.router.lshOnlyWaits(p.id)
            #expect(await r.d.router.fieldPaddockBusy(paddock: r.paddock.id, dir: r.dir, shepherd: shepherd) == nil, "it only waits")
        }
    }

    @Test func theOwnersLandDoesNotWaitForTheShepherdThatOnlyWaits() async throws {
        try await withRig { r in
            let p = try await r.shepherdInTurn()
            await r.d.router.lshOnlyWaits(p.id)
            let pc = try await r.precheck(), clock = FakeClock()
            guard case .landed(let sha) = try await r.land(pc, clock: clock) else { Issue.record("not landed"); return }
            #expect(clock.naps == 0, "no wait at all")
            #expect(try await r.head(r.dir) == sha)
        }
    }

    @Test func anotherTerminalWorkingGivesTheTurnBackAndBlocksOnlyAtTheDeadline() async throws {
        try await withRig { r in
            let w = try await r.agent("W")   // summoned while S is still the Shepherd
            let p = try await r.shepherdInTurn()
            await r.d.router.lshOnlyWaits(p.id)
            await r.d.router.asks.promptSubmitted(w.id)
            let pc = try await r.precheck(), base = try await r.head(r.dir)
            let integ = await r.d.router.integrators.landingIntegrator(paddock: r.paddock.id) { LaneIntegrator(host: LoopFakeHost(dir: r.f.repo), dir: r.dir) }
            let free = Counter()
            let clock = FakeClock { _ in await integ.exclusive { _ = free.next() } }   // the turn is free while it waits
            guard case .blocked(let b) = try await r.land(pc, clock: clock, wait: .seconds(6)) else { Issue.record("not blocked"); return }
            #expect(b.kind == .integradorOcupado && b.detail.first?.contains("W") == true)
            #expect(clock.naps >= 3 && free.next() > clock.naps)
            #expect(try await r.head(r.dir) == base)
        }
    }

    @Test func theOwnersLandWithoutSandboxLandsAndItsIntegratorStarterIsTheShepherd() async throws {
        try await withRig { r in
            await r.d.router.lshRunner(OkRunner())
            let p = try await r.shepherdInTurn()
            await r.d.router.lshOnlyWaits(p.id)
            let out = try await r.ownerLand()
            #expect(state(out) == "aterrissado", "\(out)")
            #expect(await r.integratorStarter() == p.id)
        }
    }

    @Test func theIntegratorStarterIsTheShepherdWithSandboxToo() async throws {
        try await withRig(sandbox: true) { r in
            await r.d.router.lshRunner(OkRunner())
            let out = try await r.ownerLand()
            #expect(state(out) == "aterrissado", "\(out)")
            #expect(await r.integratorStarter() == r.s.id)
        }
    }

    @Test func theRunnerStillRefusesWithoutASandboxProfile() async throws {
        try await withRig(sandbox: true) { r in
            let before = try await r.head(r.dir)
            do {
                _ = try await r.ownerLand()
                Issue.record("landed without a sandbox profile")
            } catch let e as ProtocolError {
                #expect(e.code == .unavailable && e.message.contains("sandbox"), "\(e)")
            }
            #expect(try await r.head(r.dir) == before)
        }
    }

    // MARK: a dirty tree

    @Test func aDirtyTreeBlocksAtOnceAndIsLeftAlone() async throws {
        try await withRig { r in
            let pc = try await r.precheck(), base = try await r.head(r.dir)
            try "owner\n".write(to: r.dir.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
            let clock = FakeClock(), t0 = clock.now()
            guard case .blocked(let b) = try await r.land(pc, clock: clock, wait: .seconds(600)) else { Issue.record("not blocked"); return }
            #expect(b.kind == .baseSuja)
            #expect(clock.naps == 0 && clock.now() == t0, "no wait")
            #expect(try await r.head(r.dir) == base)
            #expect(try await r.status() == "M collie-work.json")
            #expect(try String(contentsOf: r.dir.appendingPathComponent("collie-work.json"), encoding: .utf8) == "owner\n")
        }
    }

    @Test func aDirtyTreeWithTheShepherdWorkingWaitsAsBefore() async throws {
        try await withRig { r in
            let p = try await r.shepherdInTurn()   // in a turn, nothing open: working
            let pc = try await r.precheck()
            try "owner\n".write(to: r.dir.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
            let clock = FakeClock()
            guard case .blocked(let b) = try await r.land(pc, clock: clock, wait: .seconds(6)) else { Issue.record("not blocked"); return }
            #expect(b.kind == .integradorOcupado && b.detail.first?.contains(p.name) == true)
            #expect(clock.naps >= 3)
            #expect(try await r.status() == "M collie-work.json")
        }
    }
}
