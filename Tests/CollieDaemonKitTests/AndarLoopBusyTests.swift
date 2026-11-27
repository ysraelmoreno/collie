import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func loopBusyAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func loopBusyInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func loopBusyRecord(_ name: String) -> TerminalRecord? { ws.terminals.first { $0.name == name } }
    /// What `cut`/`summon --field` put on a record: its andar or field and the tree it stands in.
    func loopBusyPlace(_ id: UUID, cwd: String, andar: UUID? = nil, field: FieldRef? = nil) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].cwd = cwd; ws.terminals[i].andarId = andar
        if let field { ws.terminals[i].field = field }
    }
}

/// The `AndarBusyTests` rig: a daemon over a fake home with a real git repository, the paddock `p` on record and a
/// Shepherd S (the loop's starter). Agents run `/bin/cat`; a turn is the ask coordinator's own `promptSubmitted`.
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
        await d.router.loopBusyAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.loopBusyInsert(s)
    }
    func stop() async { await d.stop() }
    var dir: URL { URL(fileURLWithPath: paddock.path) }

    func agent(_ name: String) async throws -> TerminalRecord {
        let a: [String: JSONValue] = ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat")]
        let out: Response
        do { out = Response(id: "m", ok: true, result: try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: "summon", args: a), from: s.id)) }
        catch let e as ProtocolError { out = Response(id: "m", ok: false, error: e) }
        #expect(out.ok, "\(out)")
        let rec = try #require(await d.router.loopBusyRecord(name))
        let asks = await d.router.asks
        let tracked = await waitFor(10) { await asks.commandState(rec.id) != nil }
        #expect(tracked, "the ask coordinator tracks \(name)")
        let d = d
        let idle = await waitFor(10) { await d.badge(rec.id) == .idle }
        #expect(idle, "\(name) settles idle")
        return rec
    }
    func turn(_ t: TerminalRecord) async { await d.router.asks.promptSubmitted(t.id) }
    func head() async throws -> String {
        try await GitRunner.run(["rev-parse", "HEAD"], in: f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// The paddock's loop as it runs: `loopOthersWorking` with the Shepherd as starter.
    func loopBusy() async -> String? { await d.router.loopOthersWorking(paddock: paddock.id, starter: s.id, dir: dir) }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// Andares-fix x3: one unreadable entry of `andares` loses only itself (named), and the paddock's loop
/// (`loopOthersWorking` → `loopReaching` → `loopSharesWorktree`) pauses only for terminals in the paddock's own tree.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarLoopBusyTests {
    private func andarJSON(_ name: String) throws -> String {
        let a = Andar(name: name, paddockId: UUID(), branch: "collie/andar/\(name)", base: "abc1234",
                      path: "/r/.collie/paddocks/andar-\(name)", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        return String(decoding: try JSONEncoder().encode(a), as: UTF8.self)
    }
    private func workspaceJSON(andares: [String]) -> String {
        #"{"schemaVersion":3,"id":"\#(UUID())","name":"w","terminals":[],"connections":[],"andares":[\#(andares.joined(separator: ","))]}"#
    }

    @Test func corruptEntryDropsOnlyItselfAndIsNamed() throws {
        let bad = #"{"name":"quebrado","state":"ativo"}"#   // no id, branch, path: unreadable as an Andar
        let w = try JSONDecoder().decode(Workspace.self, from: Data(workspaceJSON(andares: [try andarJSON("a"), bad, try andarJSON("c")]).utf8))
        #expect(w.andares.map(\.name) == ["a", "c"])
        #expect(w.unreadableAndares == ["quebrado"])
    }

    @Test func corruptEntryWithoutNameIsNamedByIndex() throws {
        let w = try JSONDecoder().decode(Workspace.self, from: Data(workspaceJSON(andares: [try andarJSON("a"), "7"]).utf8))
        #expect(w.andares.map(\.name) == ["a"] && w.unreadableAndares == ["#1"])
    }

    @Test func threeAndaresOneCorruptPersistKeepsTwo() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("collie-x3-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["a", "b", "c"]
        var entries = try names.map(andarJSON)
        entries.insert(#"{"id":"not-a-uuid","name":"podre"}"#, at: 1)
        let w = try JSONDecoder().decode(Workspace.self, from: Data(workspaceJSON(andares: entries).utf8))
        #expect(w.andares.count == 3 && w.unreadableAndares == ["podre"])
        let store = WorkspaceStore(paths: Paths(root: root))
        try await store.save(w)   // what `persist()` does
        let back = try await store.load(w.id)
        #expect(back.andares.map(\.name) == names, "the readable andares survive the save")
        #expect(back.unreadableAndares.isEmpty, "the dropped one was reported on load, not written back")
    }

    @Test func cleanWorkspaceReportsNothing() throws {
        let w = try JSONDecoder().decode(Workspace.self, from: Data(workspaceJSON(andares: [try andarJSON("a")]).utf8))
        #expect(w.andares.count == 1 && w.unreadableAndares.isEmpty)
    }

    @Test func andarTerminalInTurnDoesNotPauseLoop() async throws {
        try await withRig { r in
            let w = try await r.agent("w")
            let tree = r.f.repo.appendingPathComponent(".collie/paddocks/andar-x")
            _ = try await GitRunner.run(["worktree", "add", "-b", "collie/andar/x", tree.path, try await r.head()], in: r.f.repo)
            await r.d.router.loopBusyPlace(w.id, cwd: SignedAppCheck.realPath(tree), andar: UUID())
            await r.turn(w)
            #expect(await r.loopBusy() == nil, "the andar's terminal works in the andar's worktree: the paddock's loop runs")
        }
    }

    @Test func paddockTerminalInTurnPausesLoop() async throws {
        try await withRig { r in
            let dev = try await r.agent("dev")
            #expect(await r.loopBusy() == nil, "idle")
            await r.turn(dev)
            #expect(await r.loopBusy() == "dev", "in the paddock's own tree: the loop pauses")
        }
    }

    @Test func fieldTerminalInTurnNeverPausesLoop() async throws {
        try await withRig { r in
            let fw = try await r.agent("fw")
            let base = try await r.head()
            let lane = try await LaneWorktree.createField(repoRoot: r.f.repo, base: base, name: "fw", owner: fw.id, host: await r.d.router.fieldGit(r.paddock))
            let path = SignedAppCheck.realPath(lane.path)
            await r.d.router.loopBusyPlace(fw.id, cwd: path, field: FieldRef(name: "fw", branch: lane.branch, base: base, path: path))
            await r.turn(fw)
            #expect(await r.loopBusy() == nil, "a field's agent works in its own tree")
        }
    }
}
