import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func orphanAdd(_ p: Paddock, _ s: TerminalRecord) async throws { ws.paddocks.append(p); ws.terminals.append(s); try await persist() }
    func orphanBays() -> [Bay] { ws.bays }
    func orphanEdit(_ id: UUID, _ f: @Sendable (inout Bay) -> Void) async throws {
        guard let i = ws.bays.firstIndex(where: { $0.id == id }) else { return }
        f(&ws.bays[i]); try await persist()
    }
}

/// Sends `cmd` as the Shepherd `s` straight to the router.
private func send(_ router: CommandRouter, _ s: UUID, _ cmd: String, _ args: [String: JSONValue]) async -> Response {
    do { return Response(id: "m", ok: true, result: try await router.shepherd(Request(id: "m", terminalId: s.uuidString, command: cmd, args: args), from: s)) }
    catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
    catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
}

/// A real repository and daemon: the paddock `p` on `collie/p`, its Shepherd, the bay `x` made by `bay new` with one
/// commit; `bay drop` is the real command (its record removed).
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var bay: Bay!
    var s: TerminalRecord!
    let host: LoopFakeHost

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        host = LoopFakeHost(dir: f.repo)
        try await d.start()
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        try await d.router.orphanAdd(paddock, s)
        let made = await call("bay.new", ["name": .string("x")])
        #expect(made.ok, "\(made)")
        guard let a = await d.router.orphanBays().first(where: { $0.name == "x" }) else { Issue.record("no bay"); throw CancellationError() }
        bay = a
        try commit("x.txt", "x\n", in: URL(fileURLWithPath: a.path))
    }
    func call(_ cmd: String, _ args: [String: JSONValue] = [:]) async -> Response { await send(d.router, s.id, cmd, args) }
    func stop() async { await d.stop() }
    func restart() async throws {
        await d.stop()
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        try await d.start()
    }

    @discardableResult
    func git(_ dir: URL, _ args: String...) throws -> String {
        let (s, out) = try run(dir, args)
        #expect(s == 0, "git \(args)")
        return out
    }
    func run(_ dir: URL, _ args: [String]) throws -> (Int32, String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (p.terminationStatus, out)
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func tip() throws -> String { try git(f.paddock, "rev-parse", "refs/heads/collie/p") }
    func headBranch() throws -> String? {
        let (s, out) = try run(f.paddock, ["symbolic-ref", "-q", "--short", "HEAD"])
        return s == 0 ? out : nil
    }
    func clean() throws -> Bool { try git(f.paddock, "status", "--porcelain", "--untracked-files=no") == "" }
    func rebasing() throws -> Bool { BayLandMarker.inProgress(gitDir: try git(f.paddock, "rev-parse", "--absolute-git-dir")) }
    var markerFile: URL { BayLandMarker.file(bay.id, daemonRoot: paths.root) }
    var hasMarker: Bool { FileManager.default.fileExists(atPath: markerFile.path) }
    var warning: BayOrphanWarning? { BayOrphanWarning.load(bay.id, daemonRoot: paths.root) }
    var warningFiles: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: BayOrphanWarning.dir(daemonRoot: paths.root).path)) ?? []
    }

    /// The owner's land cut off after its apply: `made` is the branch's tip, the marker holds it (unproven: no `tree`),
    /// the bay `verificando` on disk (settle's `persist()` never ran).
    func cutOff() async throws -> (base: String, made: String) {
        let base = try tip(), ah = try git(f.repo, "rev-parse", bay.branch)
        guard case .applied(_, let made) = await BayMergeSim.apply(mode: .merge, in: f.paddock, base: base, bayHead: ah, message: "m", host: host) else {
            Issue.record("not applied"); throw CancellationError()
        }
        #expect(BayLandMarker(bay: bay.id, paddockPath: paddock.path, branch: "collie/p", baseCommit: base, bayHead: ah, made: made)
            .save(daemonRoot: paths.root))
        try await d.router.orphanEdit(bay.id) { $0.state = .verificando }
        return (base, made)
    }
    /// The real `bay drop`: its record removed.
    func drop() async {
        let out = await call("bay.drop", ["name": .string("x")])
        #expect(out.ok, "\(out)")
        #expect(await d.router.orphanBays().isEmpty, "`bay drop` removes the record")
    }
    /// The owner's own rebase in the paddock, stopped on a conflict: `own` from `base`, rebased onto `made`.
    func ownersRebase(base: String, onto made: String) throws {
        try git(f.paddock, "checkout", "-q", "-b", "own", base)
        try commit("x.txt", "owner\n", in: f.paddock)
        #expect(try run(f.paddock, ["rebase", "-q", made]).0 != 0)
    }
    func ownerDone() throws {
        try git(f.paddock, "rebase", "--abort")
        try git(f.paddock, "checkout", "-q", "collie/p")
    }
    /// The marker pointed at `path` (another paddock folder), as written.
    func repoint(_ path: String) throws {
        var m = try JSONDecoder().decode(BayLandMarker.self, from: Data(contentsOf: markerFile))
        m.paddockPath = path
        #expect(m.save(daemonRoot: paths.root))
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// l4-17/l4-18: `bay drop` removes the record, so the repair of its landing marker warns on a channel of its own
/// (`BayOrphanWarning`, one per marker), never as a bay and never with a `descartado` state.
@Suite struct BayLandOrphanMarkerTests {
    @Test func aRealDropWithTheOwnersRebaseKeepsTheMarkerAndWarnsOnceInThreeStarts() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            await r.drop()
            try r.ownersRebase(base: base, onto: made)
            var seen: [BayOrphanWarning?] = []
            for _ in 0..<3 {
                try await r.restart()
                #expect(try r.hasMarker && r.tip() == made && r.rebasing(), "nothing touched, the marker kept")
                seen.append(r.warning)
                #expect(r.warningFiles.count == 1, "one warning per marker: \(r.warningFiles)")
            }
            let w = seen[0]
            #expect(w?.motivo == "operacao-alheia" && w?.markerKept == true && w?.baseCommit == base, "\(String(describing: w))")
            #expect(w?.message.contains("bay-landing/\(r.bay.id.uuidString).json") == true, "the card says how to end it: \(w?.message ?? "")")
            #expect(seen.allSatisfy { $0 == w }, "the same warning each start")
        }
    }

    @Test func aCleanTreeLaterUndoesAndWarnsThenTheMarkerGoes() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            await r.drop()
            try r.ownersRebase(base: base, onto: made)
            try await r.restart()
            #expect(r.warning?.markerKept == true)
            try r.ownerDone()
            try await r.restart()
            #expect(try r.tip() == base && r.headBranch() == "collie/p" && r.clean(), "the undo ran")
            #expect(!r.hasMarker)
            let w = r.warning
            #expect(w?.motivo == "base-desfeita" && w?.markerKept == false && w?.message.contains(String(base.prefix(12))) == true, "\(String(describing: w))")
            #expect(r.warningFiles.count == 1, "replaced, not added")
        }
    }

    @Test func theUndoIsToldBeforeTheMarkerGoes() async throws {
        try await withRig { r in
            let (base, _) = try await r.cutOff()
            await r.drop()
            // the router's persist writes the warning; the marker is still there while it runs
            let file = r.markerFile, root = r.paths.root, id = r.bay.id
            let seen = Seen()
            await BayLandMarker.repair(daemonRoot: root, dropped: { _ in true }, log: { _ in }, persist: { found in
                let w = found.first.flatMap { CommandRouter.orphanWarning(id, $0.result, marker: BayLandMarker.load(id, daemonRoot: root), daemonRoot: root) }
                seen.set(w, marker: FileManager.default.fileExists(atPath: file.path))
                return false
            })
            #expect(seen.marker && seen.warning?.motivo == "base-desfeita", "\(String(describing: seen.warning))")
            #expect(r.hasMarker, "persist false: the marker stays")
            #expect(try r.tip() == base)
        }
    }

    @Test func aRemovedPaddockDropsTheMarkerWithAWarning() async throws {
        try await withRig { r in
            _ = try await r.cutOff()
            await r.drop()
            try r.repoint(r.f.base.appendingPathComponent("gone-paddock").path)
            try await r.restart()
            #expect(!r.hasMarker, "no start could ever undo it: the marker goes")
            let w = r.warning
            #expect(w?.motivo == "cercado-removido" && w?.markerKept == false, "\(String(describing: w))")
        }
    }

    @Test func anUnreachablePaddockThatExistsKeepsTheMarkerAndWarns() async throws {
        try await withRig { r in
            _ = try await r.cutOff()
            await r.drop()
            let notGit = r.f.base.appendingPathComponent("not-a-repo")
            try FileManager.default.createDirectory(at: notGit, withIntermediateDirectories: true)
            try r.repoint(notGit.path)
            try await r.restart()
            #expect(r.hasMarker, "it may come back: the marker stays")
            let w = r.warning
            #expect(w?.motivo == "cercado-indisponivel" && w?.markerKept == true, "\(String(describing: w))")
            try await r.restart()
            #expect(r.hasMarker && r.warning == w && r.warningFiles.count == 1)
        }
    }

    @Test func aMovedBaseIsLeftTheMarkerGoesAndTheOwnerIsWarned() async throws {
        try await withRig { r in
            _ = try await r.cutOff()
            try r.commit("owner.txt", "o\n", in: r.f.paddock)
            let owner = try r.tip()
            await r.drop()
            try await r.restart()
            #expect(try r.tip() == owner, "a base built on `made` is never touched")
            #expect(!r.hasMarker)
            let w = r.warning
            #expect(w?.motivo == "base-andou" && w?.markerKept == false, "\(String(describing: w))")
        }
    }

    @Test func aWarningWhoseRepairLaterEndsWithNothingToTellIsCleared() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            await r.drop()
            try r.ownersRebase(base: base, onto: made)
            try await r.restart()
            #expect(r.warning != nil)
            try r.ownerDone()
            try r.git(r.f.paddock, "reset", "-q", "--hard", base)   // the owner undid it by hand: nothing left to undo
            try await r.restart()
            #expect(!r.hasMarker && r.warning == nil && r.warningFiles.isEmpty)
            #expect(try r.tip() == base)
        }
    }

    @Test func theWarningIsNotAnBayInTheListNorTheSnapshot() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            await r.drop()
            try r.ownersRebase(base: base, onto: made)
            try await r.restart()
            let w = try #require(r.warning)
            #expect(await r.d.router.orphanBays().allSatisfy { $0.id != r.bay.id }, "never back in ws.bays")
            let list = await r.call("bay.list")
            #expect(list.ok && !"\(list)".contains(r.bay.id.uuidString), "\(list)")
            // the snapshot carries it in its own field, decoded back; the event too
            let snap = WorkspaceSnapshot(terminals: [], connections: [], badges: [:], bays: await r.d.router.orphanBays(),
                                         bayWarnings: BayOrphanWarning.all(daemonRoot: r.paths.root))
            let back = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(snap))
            #expect(back.bayWarnings == [w] && back.bays.isEmpty)
            let e = try JSONDecoder().decode(WorkspaceEvent.self, from: JSONEncoder().encode(WorkspaceEvent.bayWarning(w)))
            #expect(e == .bayWarning(w))
        }
    }

    @Test func noDaemonCodeWritesADroppedState() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            await r.drop()
            try r.ownersRebase(base: base, onto: made)
            try await r.restart()
            try r.ownerDone()
            try await r.restart()
            #expect(await r.d.router.orphanBays().allSatisfy { $0.state != .descartado })
            #expect(r.warning?.motivo == "base-desfeita")
        }
        // the paths that emit warnings and bays: none writes `.descartado` (only reading old data may name it)
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/CollieDaemonKit")
        let files = FileManager.default.enumerator(at: src, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(files.count > 10)
        let write = try NSRegularExpression(pattern: #"(state\s*(=|:)\s*\.descartado|go\(\s*\.descartado|moveBay\([^)]*\.descartado|Bay\.State\.descartado\s*[,)])"#)
        for f in files {
            let text = try String(contentsOf: f, encoding: .utf8)
            let hits = write.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
            #expect(hits == 0, "\(f.lastPathComponent) writes .descartado")
        }
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var w: BayOrphanWarning?, m = false
    func set(_ x: BayOrphanWarning?, marker: Bool) { lock.withLock { w = x; m = marker } }
    var warning: BayOrphanWarning? { lock.withLock { w } }
    var marker: Bool { lock.withLock { m } }
}
