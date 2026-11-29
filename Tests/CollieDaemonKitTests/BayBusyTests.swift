import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func bayBusyAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func bayBusyInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func bayBusyRecord(_ name: String) -> TerminalRecord? { ws.terminals.first { $0.name == name } }
    func bayBusySet(_ id: UUID, bay: UUID?, field: FieldRef? = nil) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].bayId = bay
        if let field { ws.terminals[i].field = field }
    }
    /// The Shepherd `id` has one request open and it is a `field land`: it only waits (`fieldShepherdOnlyWaits`).
    func bayBusyOnlyWaits(_ id: UUID) { openRequests[id] = 1; _ = ownWaitBegan(id, on: UUID(), pid: getpid()) }
}

/// The `FieldCommandsTests` rig without the sandbox: a daemon over a fake home with a real git repository, the paddock
/// `p` on record and a Shepherd S (a record, no process). Agents are summoned running `/bin/cat` (a live process the ask
/// coordinator tracks), standing in the paddock's tree; a bay's terminal gets its `bayId` by hand, as `cut` puts a
/// field on a record. Each starts once its badge is idle (the hub's own start window, as `ModelCommandTests`); a turn is
/// the ask coordinator's own `promptSubmitted` (the UserPromptSubmit hook).
private final class Rig {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var s: TerminalRecord!

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        d = try Daemon(config: testConfig(paths, ws))
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.bayBusyAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.bayBusyInsert(s)
    }
    func stop() async { await d.stop() }
    var dir: URL { URL(fileURLWithPath: paddock.path) }

    /// S summons `name` running `/bin/cat` in the paddock; `bay`: then put on that bay.
    func agent(_ name: String, bay: UUID? = nil) async throws -> TerminalRecord {
        let a: [String: JSONValue] = ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat")]
        let out: Response
        do { out = Response(id: "m", ok: true, result: try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: "summon", args: a), from: s.id)) }
        catch let e as ProtocolError { out = Response(id: "m", ok: false, error: e) }
        #expect(out.ok, "\(out)")
        let rec = try #require(await d.router.bayBusyRecord(name))
        let asks = await d.router.asks
        let tracked = await waitFor(10) { await asks.commandState(rec.id) != nil }
        #expect(tracked, "the ask coordinator tracks \(name)")
        let d = d
        let idle = await waitFor(10) { await d.badge(rec.id) == .idle }   // its start's output is over: not in a turn
        #expect(idle, "\(name) settles idle")
        if let bay { await d.router.bayBusySet(rec.id, bay: bay) }
        return try #require(await d.router.bayBusyRecord(name))
    }
    /// `t` starts a turn (its UserPromptSubmit hook).
    func turn(_ t: TerminalRecord) async { await d.router.asks.promptSubmitted(t.id) }
    func paddockBusy(shepherd: UUID? = nil) async -> String? {
        await d.router.fieldPaddockBusy(paddock: paddock.id, dir: dir, shepherd: shepherd)
    }
    func bayBusy(_ bay: UUID, shepherd: UUID? = nil) async -> String? { await d.router.bayBusy(bayId: bay, shepherd: shepherd) }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// Bays a4: a terminal of a bay never pauses the paddock's loop (`fieldPaddockBusy`), and `bayBusy` tells who
/// is in a turn in one bay.
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayBusyTests {
    @Test func bayTerminalInTurnDoesNotPausePaddockLoop() async throws {
        try await withRig { r in
            let w = try await r.agent("w", bay: UUID())
            #expect(w.cwd.hasPrefix(SignedAppCheck.realPath(r.f.paddock)), "in the paddock's tree: only its bay keeps it out")
            await r.turn(w)
            #expect(await r.paddockBusy() == nil, "a bay's terminal in a turn: the paddock's loop does not pause")
        }
    }

    @Test func plainPaddockTerminalInTurnStillCounts() async throws {
        try await withRig { r in
            let dev = try await r.agent("dev")
            #expect(await r.paddockBusy() == nil, "idle")
            await r.turn(dev)
            #expect(await r.paddockBusy() == "dev", "as before a4")
        }
    }

    @Test func fieldTerminalInTurnStillIgnored() async throws {
        try await withRig { r in
            let fw = try await r.agent("fw")
            let base = try await GitRunner.run(["rev-parse", "HEAD"], in: r.f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let lane = try await LaneWorktree.createField(repoRoot: r.f.repo, base: base, name: "fw", owner: fw.id, host: await r.d.router.fieldGit(r.paddock))
            let path = SignedAppCheck.realPath(lane.path)
            // the field's own tree, as `summon --field` sets it
            await r.d.router.bayBusySet(fw.id, bay: nil, field: FieldRef(name: "fw", branch: lane.branch, base: base, path: path))
            await r.d.router.bayBusyMove(fw.id, to: path)
            await r.turn(fw)
            #expect(await r.paddockBusy() == nil, "a field's agent works in its own tree, as before a4")
        }
    }

    @Test func bayBusyNamesTheOneInTurnInThatBay() async throws {
        try await withRig { r in
            let x = UUID(), y = UUID()
            let a = try await r.agent("a", bay: x)
            _ = try await r.agent("b", bay: x)
            let c = try await r.agent("c", bay: y)
            #expect(await r.bayBusy(x) == nil, "both idle")
            await r.turn(c)
            #expect(await r.bayBusy(x) == nil, "the turn is in another bay")
            #expect(await r.bayBusy(y) == "c")
            await r.turn(a)
            #expect(await r.bayBusy(x) == "a")
        }
    }

    @Test func shepherdThatOnlyWaitsInBayDoesNotCount() async throws {
        try await withRig { r in
            let x = UUID()
            let p = try await r.agent("P", bay: x)
            await r.turn(p)
            #expect(await r.bayBusy(x, shepherd: p.id) == "P", "nothing open: its turn counts")
            await r.d.router.bayBusyOnlyWaits(p.id)
            #expect(await r.bayBusy(x, shepherd: p.id) == nil, "it only waits: not working")
            #expect(await r.bayBusy(x) == "P", "not the Shepherd asked about: it counts")
        }
    }
}

private extension CommandRouter {
    func bayBusyMove(_ id: UUID, to cwd: String) {
        if let i = ws.terminals.firstIndex(where: { $0.id == id }) { ws.terminals[i].cwd = cwd }
    }
}
