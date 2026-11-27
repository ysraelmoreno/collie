import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func andarBusyAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func andarBusyInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func andarBusyRecord(_ name: String) -> TerminalRecord? { ws.terminals.first { $0.name == name } }
    func andarBusySet(_ id: UUID, andar: UUID?, field: FieldRef? = nil) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].andarId = andar
        if let field { ws.terminals[i].field = field }
    }
    /// The Shepherd `id` has one request open and it is a `field land`: it only waits (`fieldShepherdOnlyWaits`).
    func andarBusyOnlyWaits(_ id: UUID) { openRequests[id] = 1; fieldLandHolds[id] = 1 }
}

/// The `FieldCommandsTests` rig without the sandbox: a daemon over a fake home with a real git repository, the paddock
/// `p` on record and a Shepherd S (a record, no process). Agents are summoned running `/bin/cat` (a live process the ask
/// coordinator tracks), standing in the paddock's tree; an andar's terminal gets its `andarId` by hand, as `cut` puts a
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
        await d.router.andarBusyAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.andarBusyInsert(s)
    }
    func stop() async { await d.stop() }
    var dir: URL { URL(fileURLWithPath: paddock.path) }

    /// S summons `name` running `/bin/cat` in the paddock; `andar`: then put on that andar.
    func agent(_ name: String, andar: UUID? = nil) async throws -> TerminalRecord {
        let a: [String: JSONValue] = ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat")]
        let out: Response
        do { out = Response(id: "m", ok: true, result: try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: "summon", args: a), from: s.id)) }
        catch let e as ProtocolError { out = Response(id: "m", ok: false, error: e) }
        #expect(out.ok, "\(out)")
        let rec = try #require(await d.router.andarBusyRecord(name))
        let asks = await d.router.asks
        let tracked = await waitFor(10) { await asks.commandState(rec.id) != nil }
        #expect(tracked, "the ask coordinator tracks \(name)")
        let d = d
        let idle = await waitFor(10) { await d.badge(rec.id) == .idle }   // its start's output is over: not in a turn
        #expect(idle, "\(name) settles idle")
        if let andar { await d.router.andarBusySet(rec.id, andar: andar) }
        return try #require(await d.router.andarBusyRecord(name))
    }
    /// `t` starts a turn (its UserPromptSubmit hook).
    func turn(_ t: TerminalRecord) async { await d.router.asks.promptSubmitted(t.id) }
    func paddockBusy(shepherd: UUID? = nil) async -> String? {
        await d.router.fieldPaddockBusy(paddock: paddock.id, dir: dir, shepherd: shepherd)
    }
    func andarBusy(_ andar: UUID, shepherd: UUID? = nil) async -> String? { await d.router.andarBusy(andarId: andar, shepherd: shepherd) }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// Andares a4: a terminal of an andar never pauses the paddock's loop (`fieldPaddockBusy`), and `andarBusy` tells who
/// is in a turn in one andar.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarBusyTests {
    @Test func andarTerminalInTurnDoesNotPausePaddockLoop() async throws {
        try await withRig { r in
            let w = try await r.agent("w", andar: UUID())
            #expect(w.cwd.hasPrefix(SignedAppCheck.realPath(r.f.paddock)), "in the paddock's tree: only its andar keeps it out")
            await r.turn(w)
            #expect(await r.paddockBusy() == nil, "an andar's terminal in a turn: the paddock's loop does not pause")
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
            await r.d.router.andarBusySet(fw.id, andar: nil, field: FieldRef(name: "fw", branch: lane.branch, base: base, path: path))
            await r.d.router.andarBusyMove(fw.id, to: path)
            await r.turn(fw)
            #expect(await r.paddockBusy() == nil, "a field's agent works in its own tree, as before a4")
        }
    }

    @Test func andarBusyNamesTheOneInTurnInThatAndar() async throws {
        try await withRig { r in
            let x = UUID(), y = UUID()
            let a = try await r.agent("a", andar: x)
            _ = try await r.agent("b", andar: x)
            let c = try await r.agent("c", andar: y)
            #expect(await r.andarBusy(x) == nil, "both idle")
            await r.turn(c)
            #expect(await r.andarBusy(x) == nil, "the turn is in another andar")
            #expect(await r.andarBusy(y) == "c")
            await r.turn(a)
            #expect(await r.andarBusy(x) == "a")
        }
    }

    @Test func shepherdThatOnlyWaitsInAndarDoesNotCount() async throws {
        try await withRig { r in
            let x = UUID()
            let p = try await r.agent("P", andar: x)
            await r.turn(p)
            #expect(await r.andarBusy(x, shepherd: p.id) == "P", "nothing open: its turn counts")
            await r.d.router.andarBusyOnlyWaits(p.id)
            #expect(await r.andarBusy(x, shepherd: p.id) == nil, "it only waits: not working")
            #expect(await r.andarBusy(x) == "P", "not the Shepherd asked about: it counts")
        }
    }
}

private extension CommandRouter {
    func andarBusyMove(_ id: UUID, to cwd: String) {
        if let i = ws.terminals.firstIndex(where: { $0.id == id }) { ws.terminals[i].cwd = cwd }
    }
}
