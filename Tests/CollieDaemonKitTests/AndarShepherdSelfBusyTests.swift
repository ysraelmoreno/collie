import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func selfBusyAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func selfBusyInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func selfBusyRecord(_ name: String) -> TerminalRecord? { ws.terminals.first { $0.name == name } }
    func selfBusyMakeShepherd(_ id: UUID, paddock: UUID) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].isShepherd = true; ws.terminals[i].paddockId = paddock
    }
    func selfBusyRunner(_ r: any AndarCheckRunner) { andarCheckRunner = r }
    func selfBusyHolds(_ id: UUID) -> Int? { fieldLandHolds[id] }
    func selfBusyOpen(_ id: UUID) -> Int? { openRequests[id] }
    func selfBusyAndar(_ name: String) -> Andar? { ws.andares.first { $0.name == name } }
}

/// The pre-check's runner: `probe` runs inside the land call (the hold up), then the result or the error.
private final class ProbeRunner: AndarCheckRunner, @unchecked Sendable {
    let probe: @Sendable () async -> Void, fail: Bool
    init(fail: Bool = false, probe: @escaping @Sendable () async -> Void) { self.fail = fail; self.probe = probe }
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        await probe()
        if fail { throw ProtocolError(code: .internal, message: "runner broke") }
        return ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
    }
}

/// A daemon without sandbox over a fake home, the paddock `p` with `factory.land.auto`, the record S, and a Shepherd P
/// that is a live `/bin/cat` in the paddock's tree: its `andar.land` is a real request (`requestBegan`) inside a real
/// turn (`promptSubmitted`), not the bare `router.shepherd` the decision tests call.
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    let d: Daemon
    var s: TerminalRecord!

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        d = try Daemon(config: testConfig(paths, ws))
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.selfBusyAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.selfBusyInsert(s)
        try commit("collie-work.json",
                   #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge","auto":{"maxFiles":5,"maxLines":100,"denyPaths":[]},"curator":false}}}"#,
                   in: f.paddock)
    }
    func stop() async { await d.stop() }
    var dir: URL { URL(fileURLWithPath: paddock.path) }

    func call(_ cmd: String, from who: UUID, _ args: [String: JSONValue]) async -> Response {
        do { return Response(id: "m", ok: true, result: try await d.router.shepherd(Request(id: "m", terminalId: who.uuidString, command: cmd, args: args), from: who)) }
        catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    /// S summons `name` running `/bin/cat` in the paddock, settled idle.
    func agent(_ name: String) async throws -> TerminalRecord {
        let out = await call("summon", from: s.id, ["name": .string(name), "preset": .string("custom"), "command": .string("/bin/cat")])
        #expect(out.ok, "\(out)")
        let rec = try #require(await d.router.selfBusyRecord(name))
        let asks = await d.router.asks, d = d
        let tracked = await waitFor(10) { await asks.commandState(rec.id) != nil }
        let idle = await waitFor(10) { await d.badge(rec.id) == .idle }
        #expect(tracked && idle, "\(name) tracked and idle")
        return rec
    }
    /// The Shepherd P, in a turn (`working`, no wait): `fieldPaddockBusy` counts it.
    func shepherdInTurn() async throws -> TerminalRecord {
        let p = try await agent("P")
        await d.router.selfBusyMakeShepherd(p.id, paddock: paddock.id)
        await d.router.asks.promptSubmitted(p.id)
        let busy = await paddockBusy(p.id)
        #expect(busy == "P", "P in its turn is busy without a hold")
        return p
    }
    /// P's `andar.land` as the socket runs it: one request open for the whole call.
    func landAsRequest(_ p: TerminalRecord) async -> Response {
        await d.router.requestBegan(p.id)
        let open = await d.router.selfBusyOpen(p.id), held = await d.router.selfBusyHolds(p.id)
        #expect(open == 1 && held == nil)
        let out = await call("andar.land", from: p.id, ["name": .string("x")])
        await d.router.requestEnded(p.id)
        return out
    }
    func makeAndar() async throws {
        let out = await call("andar.new", from: s.id, ["name": .string("x")])
        #expect(out.ok, "\(out)")
        try commit("x.txt", "x\n", in: f.repo.appendingPathComponent(".collie/paddocks/andar-x"))
    }
    func paddockBusy(_ shepherd: UUID) async -> String? { await d.router.fieldPaddockBusy(paddock: paddock.id, dir: dir, shepherd: shepherd) }
    func head() throws -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["rev-parse", "HEAD"]; p.currentDirectoryURL = f.paddock
        let pipe = Pipe(); p.standardOutput = pipe; try p.run(); p.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [String?] = [], h: [Int?] = []
    func add(_ busy: String?, _ hold: Int?) { lock.withLock { v.append(busy); h.append(hold) } }
    var busy: [String?] { lock.withLock { v } }
    var holds: [Int?] { lock.withLock { h } }
}

/// r5-6: the Shepherd's own `andar.land` does not wait on itself: the call holds `fieldLandHolds` as `field land` does.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarShepherdSelfBusyTests {
    @Test func shepherdInTurnAutoLandsWithinLimits() async throws {
        try await withRig { r in
            let p = try await r.shepherdInTurn()
            let seen = Seen(), d = r.d, pid = r.paddock.id, dir = r.dir
            await d.router.selfBusyRunner(ProbeRunner {
                seen.add(await d.router.fieldPaddockBusy(paddock: pid, dir: dir, shepherd: p.id), await d.router.selfBusyHolds(p.id))
            })
            try await r.makeAndar()
            let before = try r.head()
            let out = await r.landAsRequest(p)
            guard case .object(let o)? = out.result else { Issue.record("\(out)"); return }
            #expect(out.ok && o["decision"] == .string("auto") && o["landed"] == .bool(true), "\(out)")
            let after = try r.head()
            #expect(after != before && o["sha"] == .string(after))   // the paddock got the commit, not `integradorOcupado`
            let st = await d.router.selfBusyAndar("x")?.state
            #expect(st == .aterrissado)
            #expect(seen.busy == [nil] && seen.holds == [1])          // inside the call: P held, nobody busy
            let held = await d.router.selfBusyHolds(p.id), busy = await r.paddockBusy(p.id)
            #expect(held == nil && busy == "P")                       // released at the end; P in its turn counts again
        }
    }

    @Test func holdReleasedOnFailureAndOnlySkipsTheShepherd() async throws {
        try await withRig { r in
            let p = try await r.shepherdInTurn()
            let w = try await r.agent("w")
            await r.d.router.asks.promptSubmitted(w.id)   // a second terminal in a turn in the paddock's tree
            let seen = Seen(), d = r.d, pid = r.paddock.id, dir = r.dir
            await d.router.selfBusyRunner(ProbeRunner(fail: true) {
                seen.add(await d.router.fieldPaddockBusy(paddock: pid, dir: dir, shepherd: p.id), await d.router.selfBusyHolds(p.id))
            })
            try await r.makeAndar()
            let before = try r.head()
            let out = await r.landAsRequest(p)
            #expect(!out.ok, "\(out)")                                // the land failed (its runner threw)
            let now = try r.head()
            #expect(now == before)
            #expect(seen.busy == ["w"] && seen.holds == [1])          // the hold leaves only P out: w still blocks
            let held = await d.router.selfBusyHolds(p.id)
            #expect(held == nil)                                      // released on the error too
        }
    }
}
