import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func checkTestsAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func checkTestsInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func checkTestsBays() -> [Bay] { ws.bays }
    func checkTestsToken(_ id: UUID) async -> String { await auth.issue(for: id) }
    func checkTestsEdit(_ name: String, _ f: @Sendable (inout Bay) -> Void) async throws {
        guard let i = ws.bays.firstIndex(where: { $0.name == name }) else { return }
        f(&ws.bays[i]); try await persist()
    }
    func checkTestsAdmin(_ r: Request) async -> Response {
        do { return Response(id: r.id, ok: true, result: try await adminBayCommand(r)) }
        catch let e as ProtocolError { return Response(id: r.id, ok: false, error: e) }
        catch { return Response(id: r.id, ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
}

private let landConfig = #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"}}}"#

/// A real repository with the paddock `p` (base `main`), a Shepherd S, and a bare repository on disk as `origin`
/// (no network); `aux` is a clone of the bare where the test plays the forge's merge button.
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var s: TerminalRecord!
    var bare: URL { f.home.appendingPathComponent("remote.git") }
    var aux: URL { f.home.appendingPathComponent("aux") }

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.checkTestsAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.checkTestsInsert(s)
        try commit("collie-work.json", landConfig, in: f.paddock)
        try FakeHome.git(["init", "-q", "--bare", "-b", "main", bare.path], in: f.home)
        try FakeHome.git(["remote", "add", "origin", bare.path], in: f.repo)
        try FakeHome.git(["push", "-q", "origin", "main:main"], in: f.repo)
    }
    func stop() async { await d.stop() }
    func restart() async throws {
        await d.stop()
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        try await d.start()
    }

    func git(_ args: [String], in dir: URL) throws { try FakeHome.git(args, in: dir) }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func shepherd(_ cmd: String, _ name: String = "x") async -> Response {
        do {
            return Response(id: "m", ok: true, result: try await d.router.shepherd(
                Request(id: "m", terminalId: s.id.uuidString, command: cmd, args: ["name": .string(name)]), from: s.id))
        } catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    func request(_ cmd: String, _ name: String = "x", paddock: UUID? = nil) -> Request {
        Request(id: "a", command: cmd, args: ["paddock": .string((paddock ?? self.paddock.id).uuidString), "name": .string(name)])
    }
    func admin(_ cmd: String, _ name: String = "x") async -> Response { await d.router.checkTestsAdmin(request(cmd, name)) }
    func check(_ name: String = "x") async -> Response { await admin("admin.bay.pr-check", name) }

    /// The bay `name`, one commit over the base, pushed by `admin.bay.pr`: `aguardandoPR`.
    func pushedBay(_ name: String = "x") async throws {
        let out = await shepherd("bay.new", name)
        #expect(out.ok, "\(out)")
        try commit("\(name).txt", "\(name)\n", in: bayDir(name))
        try await edit(name) { $0.state = .pronto }
        let pr = await admin("admin.bay.pr", name)
        #expect(pr.ok, "\(pr)")
        #expect(await bay(name)?.state == .aguardandoPR)
    }
    func bayDir(_ name: String = "x") -> URL { f.repo.appendingPathComponent(".collie/paddocks/bay-\(name)") }
    func bay(_ name: String = "x") async -> Bay? { await d.router.checkTestsBays().first { $0.name == name } }
    func edit(_ name: String = "x", _ body: @escaping @Sendable (inout Bay) -> Void) async throws { try await d.router.checkTestsEdit(name, body) }
    func out(_ args: [String], in dir: URL) async throws -> String {
        try await GitRunner.run(args, in: dir).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Every ref of the paddock's repository (local branches, refs/remotes, Collie's own).
    func localRefs() async throws -> [String] {
        try await out(["for-each-ref", "--format=%(refname) %(objectname)"], in: f.repo).split(separator: "\n").map(String.init).sorted()
    }

    /// The forge's merge button on `main` of the bare, through the clone `aux` (`body` runs on its `main`).
    func onRemoteMain(_ body: (Rig) throws -> Void) throws {
        if !FileManager.default.fileExists(atPath: aux.path) { try FakeHome.git(["clone", "-q", bare.path, aux.path], in: f.home) }
        try git(["fetch", "-q", "origin"], in: aux)
        try git(["checkout", "-q", "-B", "main", "origin/main"], in: aux)
        try body(self)
        try git(["push", "-q", "origin", "main:main"], in: aux)
    }
    func mergeNoFF(_ branch: String = "collie/bay/x") throws {
        try onRemoteMain { try $0.git(["merge", "-q", "--no-ff", "-m", "Merge PR", "origin/\(branch)"], in: $0.aux) }
    }

    func fakeGit() throws -> (exe: URL, log: URL) {
        let dir = f.home.appendingPathComponent("fakegit-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("calls.log"), exe = dir.appendingPathComponent("git")
        try "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(log.path)'\nexec /usr/bin/git \"$@\"\n".write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        return (exe, log)
    }
    static func calls(_ log: URL) -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private func obj(_ out: Response) -> [String: JSONValue] {
    guard case .object(let o)? = out.result else { return [:] }
    return o
}

private func noPrivateRef(_ refs: [String]) -> Bool { !refs.contains { $0.hasPrefix("refs/collie/pr-base/") } }

/// p6-4: `admin.bay.pr-check` and `admin.bay.merged`, the owner's two ways out of `aguardandoPR` (spec bays-6/p6-4).
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayPRCheckTests {
    @Test func normalMergeIsAncestorAndLeavesNoRef() async throws {
        try await withRig { r in
            try await r.pushedBay()
            try r.mergeNoFF()
            let before = try await r.localRefs()
            let pr = try #require(await r.bay()?.pr)
            let out = await r.check()
            #expect(out.ok && obj(out)["merged"] == .bool(true) && obj(out)["how"] == .string("ancestor"), "\(out)")
            let main = try await r.out(["rev-parse", "main"], in: r.aux)
            #expect(obj(out)["base"] == .string(String(main.prefix(12))))
            let a = try #require(await r.bay())
            #expect(a.state == .aterrissado && a.pr == pr && a.blockedReason == nil)
            let after = try await r.localRefs()
            #expect(after == before, "\(Set(after).symmetricDifference(before).sorted())")   // branch, base, refs/remotes untouched; no private ref left
            #expect(noPrivateRef(before))
            #expect(!FileManager.default.fileExists(atPath: r.f.repo.appendingPathComponent(".git/FETCH_HEAD").path))
        }
    }

    @Test func rebaseMergeIsCherry() async throws {
        try await withRig { r in
            try await r.pushedBay()
            try r.onRemoteMain { try $0.git(["cherry-pick", "main..origin/collie/bay/x"], in: $0.aux) }
            let out = await r.check()
            #expect(out.ok && obj(out)["merged"] == .bool(true) && obj(out)["how"] == .string("cherry"), "\(out)")
            #expect(await r.bay()?.state == .aterrissado)
        }
    }

    @Test func squashMergeNeedsTheOwnersWord() async throws {
        try await withRig { r in
            try await r.pushedBay()
            try r.onRemoteMain {
                try $0.git(["merge", "-q", "--squash", "origin/collie/bay/x"], in: $0.aux)
                try $0.git(["commit", "-qm", "squash"], in: $0.aux)
            }
            let out = await r.check()
            #expect(out.ok && obj(out)["merged"] == .bool(false), "\(out)")
            guard case .string(let hint)? = obj(out)["hint"] else { Issue.record("no hint: \(out)"); return }
            #expect(hint.contains("já foi mergeado") || hint.contains("already merged"))
            #expect(await r.bay()?.state == .aguardandoPR)
            let pr = try #require(await r.bay()?.pr)
            let fake = try r.fakeGit()
            let merged = await GitRunner.$testExecutable.withValue(fake.exe) { await r.admin("admin.bay.merged") }
            #expect(merged.ok && obj(merged)["how"] == .string("owner") && obj(merged)["merged"] == .bool(true), "\(merged)")
            let a = try #require(await r.bay())
            #expect(a.state == .aterrissado && a.pr == pr)
            #expect(!Rig.calls(fake.log).contains { " \($0) ".contains(" fetch ") }, "\(Rig.calls(fake.log))")
        }
    }

    @Test func baseWithoutTheCommitKeepsAwaiting() async throws {
        try await withRig { r in
            try await r.pushedBay()
            try r.onRemoteMain { try $0.commit("other.txt", "other\n", in: $0.aux) }
            let before = try #require(await r.bay())
            let out = await r.check()
            #expect(out.ok && obj(out)["merged"] == .bool(false) && obj(out)["hint"] != nil && obj(out)["unpushed"] == nil, "\(out)")
            #expect(await r.bay() == before)
            #expect(noPrivateRef(try await r.localRefs()))
        }
    }

    @Test func failingFetchIsAnErrorStateIntact() async throws {
        try await withRig { r in
            try await r.pushedBay()
            try FileManager.default.moveItem(at: r.bare, to: r.f.home.appendingPathComponent("moved.git"))
            let before = try #require(await r.bay())
            let out = await r.check()
            #expect(!out.ok && out.error?.code == .unavailable, "\(out)")
            #expect((out.error?.message ?? "").contains("remote.git") || (out.error?.message ?? "").contains("repository"), "\(out)")
            #expect(await r.bay() == before)
            #expect(noPrivateRef(try await r.localRefs()))
        }
    }

    @Test func unpushedCommitsAreWarnedNotCounted() async throws {
        try await withRig { r in
            try await r.pushedBay()
            try r.commit("u1.txt", "1\n", in: r.bayDir())
            try r.commit("u2.txt", "2\n", in: r.bayDir())
            try r.mergeNoFF()
            let out = await r.check()
            #expect(out.ok && obj(out)["merged"] == .bool(true) && obj(out)["unpushed"] == .number(2), "\(out)")
            #expect(await r.bay()?.state == .aterrissado)
        }
    }

    @Test func onlyAMiddleCommitOnTheBaseIsNotMerged() async throws {
        try await withRig { r in
            try await r.pushedBay()   // the bay's pushed range: collie-work.json, then x.txt
            try r.onRemoteMain { try $0.git(["cherry-pick", "origin/collie/bay/x~1"], in: $0.aux) }
            let out = await r.check()
            #expect(out.ok && obj(out)["merged"] == .bool(false), "\(out)")
            #expect(await r.bay()?.state == .aguardandoPR)
        }
    }

    @Test func wrongStatesRefused() async throws {
        try await withRig { r in
            try await r.pushedBay()
            let fake = try r.fakeGit()
            for s in [Bay.State.pronto, .ativo, .bloqueado, .aterrissado, .descartado] {
                try await r.edit { $0.state = s }
                for cmd in ["admin.bay.pr-check", "admin.bay.merged"] {
                    let out = await GitRunner.$testExecutable.withValue(fake.exe) { await r.admin(cmd) }
                    #expect(out.error?.code == .invalidArgs && out.error?.message.isEmpty == false, "\(cmd) \(s): \(out)")
                    #expect(await r.bay()?.state == s)
                }
            }
            try await r.edit { $0.state = .aguardandoPR; $0.pr = nil }
            for cmd in ["admin.bay.pr-check", "admin.bay.merged"] {
                let out = await GitRunner.$testExecutable.withValue(fake.exe) { await r.admin(cmd) }
                #expect(out.error?.code == .invalidArgs && (out.error?.message.contains("PR") ?? false), "\(cmd): \(out)")
                #expect(await r.bay()?.state == .aguardandoPR)
            }
            #expect(!Rig.calls(fake.log).contains { " \($0) ".contains(" fetch ") })
        }
    }

    @Test func otherPaddocksBayIsNotFound() async throws {
        try await withRig { r in
            try await r.pushedBay()
            let q = Paddock(id: UUID(), name: "q", repoRoot: r.f.repo.path, path: r.f.paddock.path, branch: "collie/q", baseBranch: "main")
            await r.d.router.checkTestsAdd(q)
            for cmd in ["admin.bay.pr-check", "admin.bay.merged"] {
                let out = await r.d.router.checkTestsAdmin(r.request(cmd, paddock: q.id))
                #expect(out.error?.code == .notFound, "\(cmd): \(out)")
            }
            #expect(await r.bay()?.state == .aguardandoPR)
        }
    }

    @Test func onlyTheAppReachesThem() async throws {
        try await withRig { r in
            try await r.pushedBay()
            let tok = await r.d.router.checkTestsToken(r.s.id)
            for cmd in ["admin.bay.pr-check", "admin.bay.merged"] {
                var req = r.request(cmd); req.terminalId = r.s.id.uuidString; req.token = tok
                let out = try await UnixSocketClient.send(req, to: r.paths.socket, timeoutSeconds: 60)
                #expect(out.error?.code == .unauthorized, "\(cmd): \(out)")
                #expect(Commands.spec(cmd)?.exposedToMCP == false)
            }
            for name in ["bay.pr-check", "bay.merged"] {
                #expect(Commands.spec(name) == nil)
                #expect(await r.shepherd(name).ok == false)
            }
            #expect(await r.bay()?.state == .aguardandoPR)
        }
    }

    @Test func noWatcherAndRestartKeepsAwaiting() async throws {
        try await withRig { r in
            let fake = try r.fakeGit()
            try await GitRunner.$testExecutable.withValue(fake.exe) {
                try await r.pushedBay()
                try r.mergeNoFF()   // merged on the forge: still nothing moves the bay by itself
                let n = Rig.calls(fake.log).count
                // ponytail: the router has no clock driving bays (nothing to advance 24 h); yields let any spawned task run
                for _ in 0..<200 { await Task.yield() }
                #expect(Rig.calls(fake.log).count == n, "\(Rig.calls(fake.log).suffix(Rig.calls(fake.log).count - n))")
            }
            let pr = try #require(await r.bay()?.pr)
            try await r.restart()
            let a = try #require(await r.bay())
            #expect(a.state == .aguardandoPR && a.pr == pr)
        }
    }

    @Test func dropOfAnAwaitingBayKeepsTheRemoteBranch() async throws {
        try await withRig { r in
            try await r.pushedBay()
            let drop = await r.shepherd("bay.drop")
            #expect(drop.ok, "\(drop)")
            #expect(await r.bay() == nil)
            let remote = try await r.out(["for-each-ref", "--format=%(refname)"], in: r.bare)
            #expect(remote.contains("refs/heads/collie/bay/x"))
        }
    }
}
