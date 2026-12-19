import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

extension CommandRouter {
    func legacyAdd(_ p: Paddock, _ s: TerminalRecord) async throws { ws.paddocks.append(p); ws.terminals.append(s); try await persist() }
    func legacyBays() -> [Bay] { ws.bays }
    func legacyTerminal(_ id: UUID) -> TerminalRecord? { ws.terminals.first { $0.id == id } }
    func legacyPersist() async throws { try await persist() }
}

/// b1: a real repository and daemon (the paddock `p` on `collie/p`, its Shepherd), and bays as made BEFORE the rename:
/// worktree `andar-<name>` on `collie/andar/<name>`, the record written into `workspace.json` with the old keys.
final class BayLegacyRig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, wsId = UUID()
    var d: Daemon
    var s: TerminalRecord!
    let host: LoopFakeHost

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, wsId); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        host = LoopFakeHost(dir: f.repo)
        try await d.start()
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        try await d.router.legacyAdd(paddock, s)
    }
    func call(_ cmd: String, _ args: [String: JSONValue] = [:]) async -> Response {
        do {
            let r = Request(id: "m", terminalId: s.id.uuidString, command: cmd, args: args)
            return Response(id: "m", ok: true, result: try await d.router.shepherd(r, from: s.id))
        } catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    func stop() async { await d.stop() }
    func start() async throws {
        var c = testConfig(paths, wsId); c.sandboxHome = f.home
        d = try Daemon(config: c)
        try await d.start()
    }
    func restart() async throws { await d.stop(); try await start() }

    var wsFile: URL { paths.workspaceDir(wsId).appendingPathComponent("workspace.json") }
    var paddocksDir: URL { f.repo.appendingPathComponent(".collie/paddocks") }

    @discardableResult
    func git(_ dir: URL, _ args: String...) throws -> String { try gitOut(dir, args) }
    func gitOut(_ dir: URL, _ args: [String]) throws -> String {
        let (st, out) = try run(dir, args)
        #expect(st == 0, "git \(args)")
        return out
    }
    func run(_ dir: URL, _ args: [String]) throws -> (Int32, String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run(); try waitBounded(p)
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (p.terminationStatus, out)
    }
    func hasBranch(_ b: String) throws -> Bool { try run(f.repo, ["show-ref", "--verify", "--quiet", "refs/heads/\(b)"]).0 == 0 }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }

    /// The workspace file as JSON (the daemon stopped).
    func wsJSON() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: wsFile)) as? [String: Any])
    }
    func writeWS(_ o: [String: Any]) throws { try JSONSerialization.data(withJSONObject: o).write(to: wsFile) }

    /// The daemon stopped, a bay `name` made as before the rename: its worktree `andar-<name>` on the new branch
    /// `collie/andar/<name>` from the paddock's HEAD, and its record (old keys: `andares`) in `workspace.json`, with
    /// `extra` fields; then the daemon started again. The record as written.
    @discardableResult
    func oldBay(_ name: String, state: String = "ativo", id: UUID = UUID(), commit file: String? = nil,
                extra: (_ head: String, _ base: String) -> [String: Any] = { _, _ in [:] }, startAfter: Bool = true) async throws -> [String: Any] {
        await d.stop()
        let base = try git(f.paddock, "rev-parse", "HEAD")
        let dir = paddocksDir.appendingPathComponent("andar-\(name)")
        try git(f.repo, "worktree", "add", "-q", "-b", "collie/andar/\(name)", dir.path, base)
        if let file { try commit(file, "\(file)\n", in: dir) }
        let head = try git(dir, "rev-parse", "HEAD"), gitDir = try git(dir, "rev-parse", "--absolute-git-dir")
        var row: [String: Any] = ["id": id.uuidString, "name": name, "paddockId": paddock.id.uuidString, "branch": "collie/andar/\(name)",
                                  "base": base, "path": SignedAppCheck.realPath(dir), "createdAt": 0, "state": state,
                                  "gitDir": SignedAppCheck.realPath(URL(fileURLWithPath: gitDir))]
        for (k, v) in extra(head, base) { row[k] = v }
        var o = try wsJSON()
        #expect(o["bays"] == nil, "the fixture is the old format: no new key")
        o["andares"] = ((o["andares"] as? [Any]) ?? []) + [row]
        try writeWS(o)
        if startAfter { try await start() }
        return row
    }
}

func withLegacyRig(_ body: (BayLegacyRig) async throws -> Void) async throws {
    let r = try await BayLegacyRig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// b1: git names from before the rename (`collie/andar/<name>`, `andar-<name>`) are still a bay's: recognized by every
/// prefix check, dropped with their own branch and folder; a new bay is born with the new names only.
@Suite struct BayLegacyGitNamesTests {
    private func lane(_ dir: String, _ branch: String) -> Lane {
        Lane(repoRoot: URL(fileURLWithPath: "/r"), path: URL(fileURLWithPath: "/r/.collie/paddocks/\(dir)"), branch: branch, base: "")
    }

    @Test func bothPrefixPairsAreABayAndALaneShape() {
        #expect(lane("andar-x", "collie/andar/x").isBay && lane("bay-x", "collie/bay/x").isBay)
        #expect(!lane("andar-x", "collie/lane/x").isBay && !lane("lane-x", "collie/andar/x").isBay, "both halves, as before")
        #expect(LaneWorktree.isLane(URL(fileURLWithPath: "/r/.collie/paddocks/andar-x")))
        #expect(LaneWorktree.isLane(URL(fileURLWithPath: "/r/.collie/paddocks/bay-x")))
        #expect(LaneWorktree.hasBayBranchPrefix("collie/andar/x") && LaneWorktree.hasBayDirPrefix("andar-x"))
    }

    @Test func paddockNamesOfBothWordsAreReserved() {
        for n in ["bay", "bay-foo", "andar", "andar-foo"] {
            #expect(throws: ProtocolError.self, "\(n)") { try PaddockManager.validate(name: n) }
        }
        #expect(throws: Never.self) { try PaddockManager.validate(name: "bayfoo") }
    }

    @Test func aSweepSparesAnOldBay() async throws {
        let f = try FakeHome(git: true, socket: false)
        let dir = f.repo.appendingPathComponent(".collie/paddocks/andar-x")
        try FakeHome.git(["worktree", "add", "-q", "-b", "collie/andar/x", dir.path], in: f.repo)
        let l = Lane(repoRoot: f.repo, path: dir, branch: "collie/andar/x", base: "")
        let out = await LaneWorktree.sweep([l], host: LoopFakeHost(dir: f.repo))
        #expect(out.spared == [l] && out.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: dir.path))
    }

    @Test func anOldBayIsIntactAndListedWithItsRecordedNames() async throws {
        try await withLegacyRig { r in
            try await r.oldBay("x", commit: "x.txt")
            let a = try #require(await r.d.router.legacyBays().first { $0.name == "x" })
            #expect(a.branch == "collie/andar/x" && a.path.hasSuffix("/andar-x"), "kept as recorded, never recomputed")
            #expect(LaneWorktree.bayIntact(a) && LaneWorktree.bayIntact(a, head: true))
            let got = await r.call("bay.get", ["name": .string("x")])
            #expect(got.ok, "\(got)")
            guard case .object(let o)? = got.result, case .object(let row)? = o["bay"] else { Issue.record("\(got)"); return }
            #expect(row["invalid"] == nil && row["missing"] == nil && row["branch"] == .string("collie/andar/x"), "\(row)")
        }
    }

    @Test func aMismatchedPairIsNotIntact() async throws {
        try await withLegacyRig { r in
            try await r.oldBay("x")
            var a = try #require(await r.d.router.legacyBays().first { $0.name == "x" })
            a.branch = "collie/bay/x"   // the folder is the old one's
            #expect(!LaneWorktree.bayIntact(a, head: true))
        }
    }

    @Test func dropOfAnOldBayRemovesItsOwnBranchAndFolder() async throws {
        try await withLegacyRig { r in
            let row = try await r.oldBay("x", commit: "x.txt")
            let path = try #require(row["path"] as? String)
            #expect(try r.hasBranch("collie/andar/x"))
            let out = await r.call("bay.drop", ["name": .string("x")])
            #expect(out.ok, "\(out)")
            #expect(await r.d.router.legacyBays().isEmpty)
            #expect(try !r.hasBranch("collie/andar/x"), "the old branch is gone")
            #expect(!FileManager.default.fileExists(atPath: path), "the old folder is gone")
            #expect(try !r.git(r.f.repo, "worktree", "list").contains("andar-x"))
        }
    }

    @Test func aNewBayNextToAnOldOneGetsOnlyTheNewNames() async throws {
        try await withLegacyRig { r in
            try await r.oldBay("x")
            let made = await r.call("bay.new", ["name": .string("y")])
            #expect(made.ok, "\(made)")
            let y = try #require(await r.d.router.legacyBays().first { $0.name == "y" })
            #expect(y.branch == "collie/bay/y" && URL(fileURLWithPath: y.path).lastPathComponent == "bay-y")
            #expect(try r.hasBranch("collie/bay/y") && !r.hasBranch("collie/andar/y"))
            #expect(await r.d.router.legacyBays().count == 2, "the old one stays")
        }
    }
}
