import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// w3-6 (docs/superpowers/specs/bays-3/w3-6.md): the harness base is per bay, copied from the paddock's at
/// `bay new`; the bay's HEAD raises only the bay's, and its adopt swaps only the bay's.

private let base = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" } ] } } }
"""
private let advisory = base.replacingOccurrences(of: #""mode": "block""#, with: #""mode": "advisory""#)
private let stricter = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" },
                                         { "match": "rm -rf*", "mode": "block" } ] } } }
"""

private extension CommandRouter {
    func ahpAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func ahpInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func ahpBay(_ name: String) -> Bay? { ws.bays.first { $0.name == name } }
    func ahpToken(_ id: UUID) async -> String { await auth.issue(for: id) }
}

private func string(_ r: Response, _ k: String) -> String? { if case .object(let o)? = r.result, case .string(let s)? = o[k] { s } else { nil } }

/// A fake home with a real git repository whose paddock `p` has `base` committed, a Shepherd S in it, and the socket.
private final class Rig {
    let f: FakeHome, paths: Paths, paddock: Paddock, d: Daemon
    var s: TerminalRecord!

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        try Self.put("collie-work.json", base, in: f.paddock)
        paths = Paths(root: f.collie)
        d = try Daemon(config: testConfig(paths, UUID()))
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.ahpAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.ahpInsert(s)
    }
    static func put(_ file: String, _ text: String?, in dir: URL) throws {
        if let text { try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8); try FakeHome.git(["add", "."], in: dir) }
        else { try FakeHome.git(["rm", "-q", file], in: dir) }
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func shepherd(_ cmd: String, _ args: [String: JSONValue]) async -> Response {
        do { return Response(id: "m", ok: true, result: try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: cmd, args: args), from: s.id)) }
        catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    func new(_ name: String) async throws -> Bay {
        let out = await shepherd("bay.new", ["name": .string(name)])
        #expect(out.ok, "\(out)")
        return try #require(await d.router.ahpBay(name))
    }
    /// A terminal standing in the bay `a` (as `summon --bay` records it).
    func inBay(_ name: String, _ a: Bay) async -> TerminalRecord {
        var t = TerminalRecord(id: UUID(), name: name, preset: .shell, command: nil, cwd: a.path, isShepherd: false, paddockId: paddock.id, projectRoot: a.path)
        t.bayId = a.id
        await d.router.ahpInsert(t)
        return t
    }
    func asTerminal(_ t: TerminalRecord, _ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
        let tok = await d.router.ahpToken(t.id)
        return try await UnixSocketClient.send(Request(id: "t", terminalId: t.id.uuidString, token: tok, command: cmd, args: args), to: paths.socket, timeoutSeconds: 60)
    }
    func admin(_ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
        try await UnixSocketClient.send(Request(id: "a", token: d.adminToken, command: cmd, args: args), to: paths.socket, timeoutSeconds: 60)
    }
    func explain(_ t: TerminalRecord, _ command: String = "git push origin main") async throws -> Response {
        try await asTerminal(t, "harness.explain", ["command": .string(command)])
    }
    func mode(_ t: TerminalRecord, _ command: String = "git push origin main") async throws -> String? { string(try await explain(t, command), "mode") }
    func pinFile(_ id: UUID) -> URL { HarnessPin.file(id.uuidString, daemonRoot: paths.root) }
    func repoFile() async throws -> URL { try #require(await HarnessPin.repoFile(root: f.repo, daemonRoot: paths.root)) }
    func bytes(_ u: URL) -> Data? { try? Data(contentsOf: u) }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.d.stop(); throw error }
    await r.d.stop()
}

@Suite(.serialized, .timeLimit(.minutes(5))) struct BayHarnessPinTests {
    @Test func theKeyIsTheBaysThenThePaddocks() {
        let p = UUID(), a = UUID(), root = URL(fileURLWithPath: "/x")
        var t = TerminalRecord(id: UUID(), name: "t", preset: .shell, command: nil, cwd: "/x", isShepherd: false, paddockId: p, projectRoot: "/x")
        #expect(HarnessPin.key(t, root: root) == p.uuidString)
        t.bayId = a
        #expect(HarnessPin.key(t, root: root) == a.uuidString)
    }

    @Test func bayNewCopiesThePaddocksPin() async throws {
        try await withRig { r in
            #expect(try await r.mode(r.s) == "block")   // pins the paddock
            let a = try await r.new("x")
            let own = HarnessPin.load(r.pinFile(a.id))
            #expect(own != nil && own == HarnessPin.load(r.pinFile(r.paddock.id)))
            #expect(try await r.mode(await r.inBay("w", a)) == "block")
        }
    }

    @Test func aLooserBayHeadKeepsTheBaysBase() async throws {
        try await withRig { r in
            #expect(try await r.mode(r.s) == "block")
            let a = try await r.new("x"), w = await r.inBay("w", a)
            try Rig.put("collie-work.json", advisory, in: URL(fileURLWithPath: a.path))
            let e = try await r.explain(w)
            #expect(string(e, "mode") == "block" && (string(e, "output") ?? "").contains("mais frouxa"), "\(e)")
            try Rig.put("collie-work.json", nil, in: URL(fileURLWithPath: a.path))
            #expect(try await r.mode(w) == "block")
        }
    }

    @Test func aStricterBayHeadRaisesOnlyTheBays() async throws {
        try await withRig { r in
            #expect(try await r.mode(r.s) == "block")
            let repo = try await r.repoFile()
            let padBytes = r.bytes(r.pinFile(r.paddock.id)), repoBytes = r.bytes(repo)
            #expect(padBytes != nil && repoBytes != nil)
            let a = try await r.new("x"), w = await r.inBay("w", a)
            try Rig.put("collie-work.json", stricter, in: URL(fileURLWithPath: a.path))
            #expect(try await r.mode(w, "rm -rf x") == "block")
            #expect(HarnessPin.load(r.pinFile(a.id)).map { String(decoding: $0.data, as: UTF8.self) } == stricter)
            #expect(r.bytes(r.pinFile(r.paddock.id)) == padBytes && r.bytes(repo) == repoBytes)
            #expect(try await r.mode(r.s, "rm -rf x") != "block")   // the paddock's terminal: the paddock's base
        }
    }

    @Test func adoptFromAnBayTerminalSwapsOnlyTheBays() async throws {
        try await withRig { r in
            #expect(try await r.mode(r.s) == "block")
            let repo = try await r.repoFile()
            let padBytes = r.bytes(r.pinFile(r.paddock.id)), repoBytes = r.bytes(repo)
            let a = try await r.new("x"), w = await r.inBay("w", a)
            try Rig.put("collie-work.json", advisory, in: URL(fileURLWithPath: a.path))
            let byTerminal = try await r.asTerminal(w, "harness.adopt", ["terminal": .string(w.id.uuidString)])
            #expect(!byTerminal.ok && byTerminal.error?.code == .unauthorized, "\(byTerminal)")
            #expect(try await r.mode(w) == "block")
            #expect(try await r.admin("harness.adopt", ["terminal": .string(w.id.uuidString)]).ok)
            #expect(try await r.mode(w) == "advisory")
            #expect(r.bytes(r.pinFile(r.paddock.id)) == padBytes && r.bytes(repo) == repoBytes)
            #expect(try await r.mode(r.s) == "block")
        }
    }

    @Test func adoptWithTheBayFlagSwapsOnlyTheBays() async throws {
        try await withRig { r in
            #expect(try await r.mode(r.s) == "block")
            let repo = try await r.repoFile(), repoBytes = r.bytes(repo)
            let a = try await r.new("x"), w = await r.inBay("w", a)
            try Rig.put("collie-work.json", advisory, in: URL(fileURLWithPath: a.path))
            let byTerminal = try await r.asTerminal(w, "harness.adopt", ["bay": .string(a.id.uuidString)])
            #expect(!byTerminal.ok && byTerminal.error?.code == .unauthorized, "\(byTerminal)")
            let out = try await r.admin("harness.adopt", ["bay": .string(a.id.uuidString)])
            #expect(out.ok, "\(out)")
            #expect(try await r.mode(w) == "advisory" && r.bytes(repo) == repoBytes)
            #expect(try await r.mode(r.s) == "block")
        }
    }

    @Test func aPaddockAdoptLaterDoesNotMoveAnExistingBay() async throws {
        try await withRig { r in
            #expect(try await r.mode(r.s) == "block")
            let a = try await r.new("x"), w = await r.inBay("w", a)
            let before = r.bytes(r.pinFile(a.id))
            try Rig.put("collie-work.json", advisory, in: r.f.paddock)
            #expect(try await r.admin("harness.adopt", ["paddock": .string(r.paddock.id.uuidString)]).ok)
            #expect(try await r.mode(r.s) == "advisory")
            #expect(r.bytes(r.pinFile(a.id)) == before)
            #expect(try await r.mode(w) == "block")
        }
    }

    @Test func noPaddockPinTakesTheRepositorysAndNoneLeavesNoFile() async throws {
        try await withRig { r in
            let repo = try await r.repoFile()
            let rp = HarnessPin.Pin(head: String(repeating: "a", count: 40), data: Data(base.utf8))
            HarnessPin.save(rp, to: repo)
            let a = try await r.new("x")
            #expect(HarnessPin.load(r.pinFile(a.id)) == rp && HarnessPin.load(r.pinFile(r.paddock.id)) == nil)
            // neither: no file, and the bay's first readable read becomes its base (never the paddock's nor the repository's)
            try FileManager.default.removeItem(at: repo)
            let b = try await r.new("y")
            #expect(HarnessPin.load(r.pinFile(b.id)) == nil)
            #expect(try await r.mode(await r.inBay("w", b)) == "block")
            #expect(HarnessPin.load(r.pinFile(b.id)) != nil)
            #expect(HarnessPin.load(r.pinFile(r.paddock.id)) == nil && HarnessPin.load(repo) == nil)
        }
    }

    @Test func aWorkerInTheBayReadsTheSamePinAndThePaddocksTerminalItsOwn() async throws {
        try await withRig { r in
            #expect(try await r.mode(r.s) == "block")
            let a = try await r.new("x"), w = await r.inBay("w", a)
            #expect(try await r.mode(w) == "block")
            try Rig.put("collie-work.json", nil, in: URL(fileURLWithPath: a.path))
            let worker = await r.inBay("worker", a)   // its first read comes after the loosening commit
            let e = try await r.explain(worker)
            #expect(string(e, "mode") == "block" && (string(e, "output") ?? "").contains("mais frouxa"), "\(e)")
            #expect(HarnessPin.key(worker, root: URL(fileURLWithPath: a.path)) == a.id.uuidString)
            #expect(HarnessPin.key(r.s, root: r.f.paddock) == r.paddock.id.uuidString)
            #expect(r.pinFile(a.id) != r.pinFile(r.paddock.id))
        }
    }

    @Test func bayDropDeletesItsPin() async throws {
        try await withRig { r in
            #expect(try await r.mode(r.s) == "block")
            let a = try await r.new("x")
            #expect(FileManager.default.fileExists(atPath: r.pinFile(a.id).path))
            let out = await r.shepherd("bay.drop", ["name": .string("x")])
            #expect(out.ok, "\(out)")
            #expect(!FileManager.default.fileExists(atPath: r.pinFile(a.id).path))
            #expect(HarnessPin.load(r.pinFile(r.paddock.id)) != nil)
        }
    }

    @Test func aWaveOneBayWithNoPinSeedsFromThePaddockAtFirstUse() async throws {
        try await withRig { r in
            #expect(try await r.mode(r.s) == "block")
            let a = try await r.new("x")
            try FileManager.default.removeItem(at: r.pinFile(a.id))   // as a bay made before w3-6
            try Rig.put("collie-work.json", advisory, in: URL(fileURLWithPath: a.path))
            let e = try await r.explain(await r.inBay("w", a))
            #expect(e.ok && string(e, "mode") == "block", "\(e)")
            #expect(HarnessPin.load(r.pinFile(a.id)) == HarnessPin.load(r.pinFile(r.paddock.id)))
        }
    }
}
