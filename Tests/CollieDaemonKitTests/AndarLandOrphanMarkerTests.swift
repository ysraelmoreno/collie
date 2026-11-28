import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func orphanAdd(_ p: Paddock, _ s: TerminalRecord) async throws { ws.paddocks.append(p); ws.terminals.append(s); try await persist() }
    func orphanAndares() -> [Andar] { ws.andares }
    func orphanEdit(_ id: UUID, _ f: @Sendable (inout Andar) -> Void) async throws {
        guard let i = ws.andares.firstIndex(where: { $0.id == id }) else { return }
        f(&ws.andares[i]); try await persist()
    }
}

/// Sends `cmd` as the Shepherd `s` straight to the router.
private func send(_ router: CommandRouter, _ s: UUID, _ cmd: String, _ args: [String: JSONValue]) async -> Response {
    do { return Response(id: "m", ok: true, result: try await router.shepherd(Request(id: "m", terminalId: s.uuidString, command: cmd, args: args), from: s)) }
    catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
    catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
}

/// A real repository and daemon: the paddock `p` on `collie/p`, its Shepherd, the andar `x` made by `andar new` with one
/// commit; `andar drop` is the real command (its record removed).
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var andar: Andar!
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
        let made = await call("andar.new", ["name": .string("x")])
        #expect(made.ok, "\(made)")
        guard let a = await d.router.orphanAndares().first(where: { $0.name == "x" }) else { Issue.record("no andar"); throw CancellationError() }
        andar = a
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
    func rebasing() throws -> Bool { AndarLandMarker.inProgress(gitDir: try git(f.paddock, "rev-parse", "--absolute-git-dir")) }
    var markerFile: URL { AndarLandMarker.file(andar.id, daemonRoot: paths.root) }
    var hasMarker: Bool { FileManager.default.fileExists(atPath: markerFile.path) }
    var warning: AndarOrphanWarning? { AndarOrphanWarning.load(andar.id, daemonRoot: paths.root) }
    var warningFiles: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: AndarOrphanWarning.dir(daemonRoot: paths.root).path)) ?? []
    }

    /// The owner's land cut off after its apply: `made` is the branch's tip, the marker holds it (unproven: no `tree`),
    /// the andar `verificando` on disk (settle's `persist()` never ran).
    func cutOff() async throws -> (base: String, made: String) {
        let base = try tip(), ah = try git(f.repo, "rev-parse", andar.branch)
        guard case .applied(_, let made) = await AndarMergeSim.apply(mode: .merge, in: f.paddock, base: base, andarHead: ah, message: "m", host: host) else {
            Issue.record("not applied"); throw CancellationError()
        }
        #expect(AndarLandMarker(andar: andar.id, paddockPath: paddock.path, branch: "collie/p", baseCommit: base, andarHead: ah, made: made)
            .save(daemonRoot: paths.root))
        try await d.router.orphanEdit(andar.id) { $0.state = .verificando }
        return (base, made)
    }
    /// The real `andar drop`: its record removed.
    func drop() async {
        let out = await call("andar.drop", ["name": .string("x")])
        #expect(out.ok, "\(out)")
        #expect(await d.router.orphanAndares().isEmpty, "`andar drop` removes the record")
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
        var m = try JSONDecoder().decode(AndarLandMarker.self, from: Data(contentsOf: markerFile))
        m.paddockPath = path
        #expect(m.save(daemonRoot: paths.root))
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

/// l4-17/l4-18: `andar drop` removes the record, so the repair of its landing marker warns on a channel of its own
/// (`AndarOrphanWarning`, one per marker), never as an andar and never with a `descartado` state.
@Suite struct AndarLandOrphanMarkerTests {
    @Test func aRealDropWithTheOwnersRebaseKeepsTheMarkerAndWarnsOnceInThreeStarts() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            await r.drop()
            try r.ownersRebase(base: base, onto: made)
            var seen: [AndarOrphanWarning?] = []
            for _ in 0..<3 {
                try await r.restart()
                #expect(try r.hasMarker && r.tip() == made && r.rebasing(), "nothing touched, the marker kept")
                seen.append(r.warning)
                #expect(r.warningFiles.count == 1, "one warning per marker: \(r.warningFiles)")
            }
            let w = seen[0]
            #expect(w?.motivo == "operacao-alheia" && w?.markerKept == true && w?.baseCommit == base, "\(String(describing: w))")
            #expect(w?.message.contains("andar-landing/\(r.andar.id.uuidString).json") == true, "the card says how to end it: \(w?.message ?? "")")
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
            let file = r.markerFile, root = r.paths.root, id = r.andar.id
            let seen = Seen()
            await AndarLandMarker.repair(daemonRoot: root, dropped: { _ in true }, log: { _ in }, persist: { found in
                let w = found.first.flatMap { CommandRouter.orphanWarning(id, $0.result, marker: AndarLandMarker.load(id, daemonRoot: root), daemonRoot: root) }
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

    @Test func theWarningIsNotAnAndarInTheListNorTheSnapshot() async throws {
        try await withRig { r in
            let (base, made) = try await r.cutOff()
            await r.drop()
            try r.ownersRebase(base: base, onto: made)
            try await r.restart()
            let w = try #require(r.warning)
            #expect(await r.d.router.orphanAndares().allSatisfy { $0.id != r.andar.id }, "never back in ws.andares")
            let list = await r.call("andar.list")
            #expect(list.ok && !"\(list)".contains(r.andar.id.uuidString), "\(list)")
            // the snapshot carries it in its own field, decoded back; the event too
            let snap = WorkspaceSnapshot(terminals: [], connections: [], badges: [:], andares: await r.d.router.orphanAndares(),
                                         andarWarnings: AndarOrphanWarning.all(daemonRoot: r.paths.root))
            let back = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(snap))
            #expect(back.andarWarnings == [w] && back.andares.isEmpty)
            let e = try JSONDecoder().decode(WorkspaceEvent.self, from: JSONEncoder().encode(WorkspaceEvent.andarWarning(w)))
            #expect(e == .andarWarning(w))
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
            #expect(await r.d.router.orphanAndares().allSatisfy { $0.state != .descartado })
            #expect(r.warning?.motivo == "base-desfeita")
        }
        // the paths that emit warnings and andars: none writes `.descartado` (only reading old data may name it)
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/CollieDaemonKit")
        let files = FileManager.default.enumerator(at: src, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(files.count > 10)
        let write = try NSRegularExpression(pattern: #"(state\s*(=|:)\s*\.descartado|go\(\s*\.descartado|moveAndar\([^)]*\.descartado|Andar\.State\.descartado\s*[,)])"#)
        for f in files {
            let text = try String(contentsOf: f, encoding: .utf8)
            let hits = write.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
            #expect(hits == 0, "\(f.lastPathComponent) writes .descartado")
        }
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var w: AndarOrphanWarning?, m = false
    func set(_ x: AndarOrphanWarning?, marker: Bool) { lock.withLock { w = x; m = marker } }
    var warning: AndarOrphanWarning? { lock.withLock { w } }
    var marker: Bool { lock.withLock { m } }
}
