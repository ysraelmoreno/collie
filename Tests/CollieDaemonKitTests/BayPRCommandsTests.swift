import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func prTestsAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func prTestsInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func prTestsBays() -> [Bay] { ws.bays }
    func prTestsToken(_ id: UUID) async -> String { await auth.issue(for: id) }
    func prTestsRunner(_ r: any BayCheckRunner) { bayCheckRunner = r }
    func prTestsEdit(_ name: String, _ f: @Sendable (inout Bay) -> Void) async throws {
        guard let i = ws.bays.firstIndex(where: { $0.name == name }) else { return }
        f(&ws.bays[i]); try await persist()
    }
    func prTestsPushing(_ id: UUID, _ on: Bool) { if on { bayPushing.insert(id) } else { bayPushing.remove(id) } }
    /// The app's command, straight on the router (so a test's `GitRunner.testExecutable` reaches its git).
    func prTestsAdmin(_ r: Request) async -> Response {
        do { return Response(id: r.id, ok: true, result: try await adminBayCommand(r)) }
        catch let e as ProtocolError { return Response(id: r.id, ok: false, error: e) }
        catch { return Response(id: r.id, ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
}

private struct GreenRunner: BayCheckRunner {
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
    }
}

private let landConfig = #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"}}}"#
private let protectedConfig = #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge","base":"protected"}}}"#
private let somePrecheck = BayPrecheck(baseCommit: "b", bayHead: "h", treeHash: String(repeating: "a", count: 40), mode: .merge,
                                       tests: "echo smoke", at: Date(timeIntervalSince1970: 1))

/// A real repository with the paddock `p`, a Shepherd S, and a bare repository on disk as the remote (no network).
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    let d: Daemon
    var s: TerminalRecord!
    var bare: URL { f.home.appendingPathComponent("remote.git") }
    var hooks: URL { f.repo.appendingPathComponent(".git/hooks") }

    init(config: String = landConfig, remote: Bool = true) async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.prTestsAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.prTestsInsert(s)
        try commit("collie-work.json", config, in: f.paddock)
        try FakeHome.git(["init", "-q", "--bare", bare.path], in: f.home)
        try FakeHome.git(["config", "core.hooksPath", bare.appendingPathComponent("hooks").path], in: bare)
        if remote { try FakeHome.git(["remote", "add", "origin", bare.path], in: f.repo) }
    }
    func stop() async { await d.stop() }

    func git(_ args: [String], in dir: URL? = nil) throws { try FakeHome.git(args, in: dir ?? f.repo) }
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
    func request(_ cmd: String, _ name: String, _ extra: [String: JSONValue] = [:]) -> Request {
        Request(id: "a", command: cmd, args: ["paddock": .string(paddock.id.uuidString), "name": .string(name)].merging(extra) { $1 })
    }
    /// Over the socket, with the admin token (as the app).
    func admin(_ cmd: String = "admin.bay.pr", _ name: String = "x") async throws -> Response {
        var r = request(cmd, name); r.token = d.adminToken
        return try await UnixSocketClient.send(r, to: paths.socket, timeoutSeconds: 120)
    }
    /// The bay `name`, one commit over the base, `pronto`.
    func makeBay(_ name: String = "x", commit: Bool = true) async throws {
        let out = await shepherd("bay.new", name)
        #expect(out.ok, "\(out)")
        if commit { try self.commit("\(name).txt", "\(name)\n", in: bayDir(name)) }
        try await edit(name) { $0.state = .pronto }
    }
    func bayDir(_ name: String = "x") -> URL { f.repo.appendingPathComponent(".collie/paddocks/bay-\(name)") }
    func bay(_ name: String = "x") async -> Bay? { await d.router.prTestsBays().first { $0.name == name } }
    func edit(_ name: String = "x", _ body: @escaping @Sendable (inout Bay) -> Void) async throws { try await d.router.prTestsEdit(name, body) }
    func out(_ args: [String], in dir: URL) async throws -> String {
        try await GitRunner.run(args, in: dir).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func refs() async throws -> [String] {
        try await out(["for-each-ref", "--format=%(refname) %(objectname)"], in: bare).split(separator: "\n").map(String.init).sorted()
    }
    func head(_ branch: String = "collie/bay/x") async throws -> String { try await out(["rev-parse", branch], in: f.repo) }
    func hook(_ file: URL, _ body: String) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n\(body)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    func preReceive(_ body: String) throws { try hook(bare.appendingPathComponent("hooks/pre-receive"), body) }

    /// A fake `git` that writes each call's arguments to its log, then runs the real one; with `failOnPush`, a call
    /// with `push` fails (97) without running.
    func fakeGit(failOnPush: Bool) throws -> (exe: URL, log: URL) {
        let dir = f.home.appendingPathComponent("fakegit-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("calls.log"), exe = dir.appendingPathComponent("git")
        let stop = failOnPush ? #"case " $* " in *" push "*) exit 97;; esac"# : ""
        try "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(log.path)'\n\(stop)\nexec /usr/bin/git \"$@\"\n"
            .write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        return (exe, log)
    }
    static func calls(_ log: URL) -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    static func pushes(_ log: URL) -> [String] { calls(log).filter { " \($0) ".contains(" push ") } }
}

private func withRig(config: String = landConfig, remote: Bool = true, _ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig(config: config, remote: remote)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private func obj(_ out: Response) -> [String: JSONValue] {
    guard case .object(let o)? = out.result else { return [:] }
    return o
}

/// p6-3: `admin.bay.pr`, the owner's push of the bay's branch alone (spec bays-6/p6-3).
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayPRCommandsTests {
    @Test func pushesOnlyTheBayBranchWhateverTheRepoConfig() async throws {
        try await withRig { r in
            try await r.makeBay()
            try r.git(["config", "push.default", "matching"])
            try r.git(["config", "remote.origin.push", "refs/heads/*:refs/heads/*"])
            try r.git(["config", "push.followTags", "true"])
            try r.git(["tag", "-a", "-m", "t", "v1", "collie/bay/x"])
            try r.git(["branch", "other"])
            try r.git(["push", "-q", "origin", "main"])   // the remote holds main already
            let before = try await r.refs()
            let out = try await r.admin()
            #expect(out.ok, "\(out)")
            let head = try await r.head()
            #expect(try await r.refs() == (before + ["refs/heads/collie/bay/x \(head)"]).sorted())
            let a = try #require(await r.bay())
            #expect(a.state == .aguardandoPR && a.pr?.pushedHead == head && a.pr?.remote == "origin" && a.pr?.target == "main")
            #expect(obj(out)["pushedHead"] == .string(String(head.prefix(12))) && obj(out)["remote"] == .string("origin"))
            // no upstream written
            #expect((try? await GitRunner.run(["config", "branch.collie/bay/x.remote"], in: r.f.repo))?.status != 0)
        }
    }

    @Test func githubURLFromTheServerOnDisk() async throws {
        try await withRig { r in
            try await r.makeBay()
            try r.git(["config", "remote.origin.url", "https://github.com/acme/app.git"])
            try r.git(["config", "remote.origin.pushurl", r.bare.path])
            try r.preReceive("echo '      https://github.com/acme/app/pull/new/collie/bay/x?from=server'")
            let out = try await r.admin()
            #expect(out.ok, "\(out)")
            #expect(obj(out)["provider"] == .string("github"))
            #expect(obj(out)["url"] == .string("https://github.com/acme/app/pull/new/collie/bay/x?from=server"))
            #expect(try await r.refs().contains { $0.hasPrefix("refs/heads/collie/bay/x ") })
        }
    }

    @Test func githubURLBuiltWithoutServerLine() async throws {
        try await withRig { r in
            try await r.makeBay()
            try r.git(["config", "remote.origin.url", "https://github.com/acme/app.git"])
            try r.git(["config", "remote.origin.pushurl", r.bare.path])
            let out = try await r.admin()
            #expect(obj(out)["url"] == .string("https://github.com/acme/app/pull/new/collie/bay/x"), "\(out)")
            #expect(await r.bay()?.pr?.url == "https://github.com/acme/app/pull/new/collie/bay/x")
            #expect(await r.bay()?.pr?.provider == .github)
        }
    }

    @Test func azureURLBuiltWithBaseBranch() async throws {
        try await withRig { r in
            try await r.makeBay()
            try r.git(["config", "remote.origin.url", "https://dev.azure.com/acme/Proj/_git/app"])
            try r.git(["config", "remote.origin.pushurl", r.bare.path])
            let out = try await r.admin()
            #expect(obj(out)["provider"] == .string("azure"), "\(out)")
            #expect(obj(out)["url"] == .string("https://dev.azure.com/acme/Proj/_git/app/pullrequestcreate?sourceRef=collie/bay/x&targetRef=main"))
        }
    }

    @Test func unknownProviderNoInventedURL() async throws {
        try await withRig { r in
            try await r.makeBay()
            try r.git(["config", "remote.origin.url", "https://git.mycorp.com/t/a"])
            try r.git(["config", "remote.origin.pushurl", r.bare.path])
            try r.preReceive("echo '      https://git.mycorp.com/t/a/pull/new/collie/bay/x'")
            let out = try await r.admin()
            let o = obj(out)
            #expect(out.ok && o["provider"] == .string("unknown"), "\(out)")
            #expect(o["url"] == nil && o["remotePage"] == .string("https://git.mycorp.com/t/a"))
            guard case .string(let shown)? = o["output"] else { Issue.record("no output"); return }
            #expect(shown.contains("collie/bay/x"))
            let a = await r.bay()
            #expect(a?.pr?.url == nil && a?.state == .aguardandoPR)
        }
    }

    @Test func tokenInRemoteURLNeverShown() async throws {
        try await withRig { r in
            try await r.makeBay()
            try r.git(["config", "remote.origin.url", "https://u:tok123secret@github.com/acme/app"])
            try r.git(["config", "remote.origin.pushurl", r.bare.path])
            let out = try await r.admin()
            #expect(out.ok, "\(out)")
            let reply = String(decoding: try JSONEncoder().encode(out), as: UTF8.self)
            #expect(!reply.contains("tok123secret"))
            #expect(obj(out)["url"] == .string("https://github.com/acme/app/pull/new/collie/bay/x"))
            let get = try await r.admin("admin.bay.list")
            #expect(!String(decoding: try JSONEncoder().encode(get), as: UTF8.self).contains("tok123secret"))
            let e = FileManager.default.enumerator(at: r.f.collie, includingPropertiesForKeys: nil)
            while let u = e?.nextObject() as? URL {
                if let s = try? String(contentsOf: u, encoding: .utf8) { #expect(!s.contains("tok123secret"), "\(u.path)") }
            }
        }
    }

    @Test func serverProtectedBranchBlocksTheBay() async throws {
        try await withRig { r in
            try await r.makeBay()
            try await r.edit { $0.precheck = somePrecheck }
            try r.preReceive("echo 'error: GH006: Protected branch update failed for refs/heads/collie/bay/x.'; exit 1")
            let before = try await r.refs()
            let out = try await r.admin()
            #expect(!out.ok && out.error?.message.contains("GH006") == true, "\(out)")
            let a = try #require(await r.bay())
            #expect(a.state == .bloqueado && a.blockedReason?.kind == .baseProtegida && a.pr == nil && a.precheck == somePrecheck)
            #expect(a.blockedReason?.detail.first?.contains("GH006") == true)
            #expect(try await r.refs() == before)
        }
    }

    @Test func otherServerRefusalKeepsTheBay() async throws {
        try await withRig { r in
            try await r.makeBay()
            try await r.edit { $0.precheck = somePrecheck }
            try r.preReceive("echo 'disk full'; exit 1")
            let before = try #require(await r.bay())
            let out = try await r.admin()
            #expect(!out.ok && out.error?.message.contains("disk full") == true, "\(out)")
            #expect(await r.bay() == before)
        }
    }

    @Test func noRemoteIsAClearError() async throws {
        try await withRig(remote: false) { r in
            try await r.makeBay()
            let before = try #require(await r.bay())
            let out = try await r.admin()
            #expect(out.error?.message.contains("nenhum remoto") == true || out.error?.message.contains("no remote") == true, "\(out)")
            #expect(await r.bay() == before)
        }
    }

    @Test func twoRemotesWithoutOriginListsTheNames() async throws {
        try await withRig(remote: false) { r in
            try await r.makeBay()
            try r.git(["remote", "add", "alpha", r.bare.path])
            try r.git(["remote", "add", "beta", r.bare.path])
            let before = try #require(await r.bay())
            let out = try await r.admin()
            let m = out.error?.message ?? ""
            #expect(!out.ok && m.contains("alpha") && m.contains("beta"), "\(out)")
            #expect(await r.bay() == before)
            #expect(try await r.refs().isEmpty)
        }
    }

    @Test func soleRemoteWithoutOriginIsUsed() async throws {
        try await withRig(remote: false) { r in
            try await r.makeBay()
            try r.git(["remote", "add", "up", r.bare.path])
            let out = try await r.admin()
            #expect(out.ok && obj(out)["remote"] == .string("up"), "\(out)")
        }
    }

    /// f6-4: the push runs with `core.hooksPath=/dev/null` (no repository hook, not even a refusing one), never `--no-verify`.
    @Test func localPrePushNeverRunsHooksOff() async throws {
        try await withRig { r in
            try await r.makeBay()
            try r.git(["config", "core.hooksPath", r.hooks.path])
            try r.hook(r.hooks.appendingPathComponent("pre-push"), "echo 'refused by the pre-push hook' >&2; exit 1")
            let fake = try r.fakeGit(failOnPush: false)
            let out = await GitRunner.$testExecutable.withValue(fake.exe) { await r.d.router.prTestsAdmin(r.request("admin.bay.pr", "x")) }
            #expect(out.ok, "\(out)")
            #expect(try await r.refs().count == 1)
            let pushes = Rig.pushes(fake.log)
            #expect(pushes.count == 1 && !pushes[0].contains("--no-verify") && pushes[0].hasPrefix("-c core.hooksPath=/dev/null ")
                    && pushes[0].hasSuffix("push origin refs/heads/collie/bay/x:refs/heads/collie/bay/x"), "\(pushes)")
        }
    }

    @Test func refusedStatesAndNothingNewRunNoPush() async throws {
        try await withRig { r in
            try await r.makeBay()
            let fake = try r.fakeGit(failOnPush: true)
            for s in [Bay.State.ativo, .verificando, .aterrissado, .descartado] {
                try await r.edit { $0.state = s }
                let out = await GitRunner.$testExecutable.withValue(fake.exe) { await r.d.router.prTestsAdmin(r.request("admin.bay.pr", "x")) }
                #expect(out.error?.code == .invalidArgs, "\(s): \(out)")
                #expect(await r.bay()?.state == s)
            }
            try await r.makeBay("y", commit: false)
            let out = await GitRunner.$testExecutable.withValue(fake.exe) { await r.d.router.prTestsAdmin(r.request("admin.bay.pr", "y")) }
            #expect(out.error?.message.contains("nada para publicar") == true || out.error?.message.contains("nothing to publish") == true, "\(out)")
            let other = await r.d.router.prTestsAdmin(r.request("admin.bay.pr", "nope"))
            #expect(other.error?.code == .notFound, "\(other)")
            #expect(Rig.pushes(fake.log).isEmpty)
            #expect(try await r.refs().isEmpty)
        }
    }

    @Test func blockedByProtectedLandBaseIsAccepted() async throws {
        try await withRig(config: protectedConfig) { r in
            await r.d.router.prTestsRunner(GreenRunner())
            try await r.makeBay()
            let land = await r.shepherd("bay.land")
            #expect(land.ok, "\(land)")
            let blocked = try #require(await r.bay())
            #expect(blocked.state == .bloqueado && blocked.blockedReason?.kind == .baseProtegida, "\(blocked)")
            let out = try await r.admin()
            #expect(out.ok, "\(out)")
            let a = try #require(await r.bay())
            #expect(a.state == .aguardandoPR && a.blockedReason == nil && a.precheck == blocked.precheck)
        }
    }

    @Test func againWhileAwaitingPRPushesNewCommits() async throws {
        try await withRig { r in
            try await r.makeBay()
            #expect(try await r.admin().ok)
            let first = try #require(await r.bay()?.pr)
            try r.commit("more.txt", "more\n", in: r.bayDir())
            let out = try await r.admin()
            #expect(out.ok, "\(out)")
            let head = try await r.head()
            let a = try #require(await r.bay())
            #expect(a.state == .aguardandoPR && a.pr?.pushedHead == head && head != first.pushedHead)
            #expect(try await r.refs().contains("refs/heads/collie/bay/x \(head)"))
        }
    }

    @Test func bayGetAndListShowThePR() async throws {
        try await withRig { r in
            try await r.makeBay()
            try r.git(["config", "remote.origin.url", "https://github.com/acme/app.git"])
            try r.git(["config", "remote.origin.pushurl", r.bare.path])
            #expect(try await r.admin().ok)
            let head = try await r.head()
            let get = await r.shepherd("bay.get")
            guard case .object(let b)? = obj(get)["bay"], case .object(let pr)? = b["pr"] else { Issue.record("no pr: \(get)"); return }
            #expect(pr["pushedHead"] == .string(String(head.prefix(12))) && pr["provider"] == .string("github") && pr["remote"] == .string("origin"))
            #expect(pr["url"] == .string("https://github.com/acme/app/pull/new/collie/bay/x") && pr["pushedAt"] != nil)
            let list = await r.shepherd("bay.list")
            guard case .array(let rows)? = obj(list)["bays"], case .object(let row)? = rows.first else { Issue.record("\(list)"); return }
            #expect(row["pr"] != nil)
        }
    }

    @Test func onlyTheAppReachesThePush() async throws {
        try await withRig { r in
            try await r.makeBay()
            let tok = await r.d.router.prTestsToken(r.s.id)
            var req = r.request("admin.bay.pr", "x"); req.terminalId = r.s.id.uuidString; req.token = tok
            let out = try await UnixSocketClient.send(req, to: r.paths.socket, timeoutSeconds: 60)
            #expect(out.error?.code == .unauthorized, "\(out)")
            for name in ["bay.pr", "bay.push"] {
                #expect(Commands.spec(name) == nil)
                #expect(await r.shepherd(name).ok == false)
            }
            #expect(!Commands.all.contains { !$0.name.hasPrefix("admin.") && $0.name.hasPrefix("bay.") && ($0.name.contains("push") || $0.name.hasSuffix(".pr")) })
            #expect(Commands.spec("admin.bay.pr")?.exposedToMCP == false)
            #expect(try await r.refs().isEmpty)
            #expect(await r.bay()?.state == .pronto)
        }
    }

    @Test func noOtherFlowPushes() async throws {
        try await withRig { r in
            await r.d.router.prTestsRunner(GreenRunner())
            let fake = try r.fakeGit(failOnPush: true)
            func run(_ body: () async -> Response) async -> (Response, Int) {
                let n = Rig.calls(fake.log).count
                let out = await GitRunner.$testExecutable.withValue(fake.exe) { await body() }
                return (out, Rig.calls(fake.log).count - n)
            }
            try await r.makeBay()
            // the Shepherd's bay.land: the pre-check, verify only
            let (land, n1) = await run { await r.shepherd("bay.land") }
            #expect(land.ok && obj(land)["verdict"] == .string("verde"), "\(land)")
            // the owner's admin.bay.land: the landing on the base
            let (owner, n2) = await run { await r.d.router.prTestsAdmin(r.request("admin.bay.land", "x")) }
            #expect(owner.ok && obj(owner)["landed"] == .bool(true), "\(owner)")
            #expect(await r.bay()?.state == .aterrissado)
            // the owner's answer to a real card
            try await r.makeBay("y")
            let head = try await r.head("collie/bay/y"), base = try await r.out(["rev-parse", "HEAD"], in: r.f.paddock)
            let card = BayDecision(bayHead: head, baseCommit: base, treeHash: String(repeating: "a", count: 40), reasons: ["r"],
                                   createdAt: Date(timeIntervalSince1970: 1))
            try await r.edit("y") { $0.decision = card }
            let (answer, n3) = await run {
                await r.d.router.prTestsAdmin(r.request("admin.bay.answer", "y", ["card": .string(card.id.uuidString), "allow": .bool(true)]))
            }
            #expect(answer.ok && obj(answer)["landed"] == .bool(true), "\(answer)")
            // bay.drop
            try await r.makeBay("z")
            let (drop, n4) = await run { await r.shepherd("bay.drop", "z") }
            #expect(drop.ok, "\(drop)")
            #expect(await r.bay("z") == nil)
            #expect(n1 > 0 && n2 > 0 && n3 > 0 && n4 > 0, "\([n1, n2, n3, n4])")
            #expect(Rig.pushes(fake.log).isEmpty, "\(Rig.pushes(fake.log))")
            #expect(try await r.refs().isEmpty)
        }
    }

    @Test func flowsRefusedWhileThePushHoldsTheBay() async throws {
        try await withRig { r in
            try await r.makeBay()
            let a = try #require(await r.bay())
            await r.d.router.prTestsPushing(a.id, true)
            for cmd in ["bay.land", "bay.ready", "bay.drop"] {
                let out = await r.shepherd(cmd)
                #expect(out.error?.code == .conflict, "\(cmd): \(out)")
            }
            let land = await r.d.router.prTestsAdmin(r.request("admin.bay.land", "x"))
            #expect(land.error?.code == .conflict, "\(land)")
            let again = await r.d.router.prTestsAdmin(r.request("admin.bay.pr", "x"))
            #expect(again.error?.code == .conflict, "\(again)")
            await r.d.router.prTestsPushing(a.id, false)
            #expect(await r.bay() == a)
            #expect(try await r.refs().isEmpty)
        }
    }
}

/// f6-4: the owner's push never runs a repository hook, wherever it sits (spec bays-6/f6-4).
extension BayPRNoHooksTests {
    private func warned(_ out: Response) -> Bool {
        guard case .string(let w)? = obj(out)["hooksIgnored"] else { return false }
        return w.contains("não foram executados") || w.contains("were not run")
    }

    @Test func commonHooksPrePushNeverRuns() async throws {
        try await withRig { r in
            try await r.makeBay()
            let sentinel = r.f.home.appendingPathComponent("common-ran")
            try r.hook(r.hooks.appendingPathComponent("pre-push"), "touch '\(sentinel.path)'")
            let out = try await r.admin()
            #expect(out.ok, "\(out)")
            #expect(!FileManager.default.fileExists(atPath: sentinel.path))
            #expect(warned(out), "\(out)")
            #expect(try await r.refs() == ["refs/heads/collie/bay/x \(try await r.head())"])
        }
    }

    @Test func huskyPrePushNeverRuns() async throws {
        try await withRig { r in
            try await r.makeBay()
            let sentinel = r.f.home.appendingPathComponent("husky-ran")
            try r.git(["config", "core.hooksPath", ".husky"])
            try r.hook(r.f.paddock.appendingPathComponent(".husky/pre-push"), "touch '\(sentinel.path)'")
            let out = try await r.admin()
            #expect(out.ok, "\(out)")
            #expect(!FileManager.default.fileExists(atPath: sentinel.path))
            #expect(warned(out), "\(out)")
            #expect(try await r.refs().count == 1)
        }
    }

    @Test func shimReadingPackageJsonNeverRuns() async throws {
        try await withRig { r in
            try await r.makeBay()
            let sentinel = r.f.home.appendingPathComponent("shim-ran")
            try #"{"scripts":{"prepush":"touch '\#(sentinel.path)'"}}"#
                .write(to: r.f.paddock.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
            try r.hook(r.hooks.appendingPathComponent("pre-push"),
                       #"cmd=$(sed -n 's/.*"prepush":"\(.*\)".*/\1/p' package.json); sh -c "$cmd""#)
            let out = try await r.admin()
            #expect(out.ok, "\(out)")
            #expect(!FileManager.default.fileExists(atPath: sentinel.path))
            #expect(warned(out), "\(out)")
        }
    }

    @Test func referenceTransactionNeverRuns() async throws {
        try await withRig { r in
            try await r.makeBay()
            let sentinel = r.f.home.appendingPathComponent("reftx-ran")
            try r.hook(r.hooks.appendingPathComponent("reference-transaction"), "touch '\(sentinel.path)'")
            let out = try await r.admin()
            #expect(out.ok, "\(out)")
            #expect(!FileManager.default.fileExists(atPath: sentinel.path))
            #expect(warned(out), "\(out)")
        }
    }

    @Test func failingPrePushDoesNotStopThePush() async throws {
        try await withRig { r in
            try await r.makeBay()
            try r.hook(r.hooks.appendingPathComponent("pre-push"), "echo 'hook says no' >&2; exit 1")
            let out = try await r.admin()
            #expect(out.ok && warned(out), "\(out)")
            #expect(try await r.refs().count == 1)
        }
    }

    @Test func noHookNoWarning() async throws {
        try await withRig { r in
            try await r.makeBay()
            let out = try await r.admin()
            #expect(out.ok, "\(out)")
            #expect(obj(out)["hooksIgnored"] == nil, "\(out)")
            #expect(try await r.refs().count == 1)
        }
    }

    /// The token starts at character 490 of the server's line and ends past 500: a cut before the mask keeps
    /// `https://u:` + 10 characters of it with no `@`, which no redaction then finds.
    @Test func protectedLineTokenAcrossTheCutNeverStored() async throws {
        try await withRig { r in
            try await r.makeBay()
            let token = "Qz7VkSECRETt9xLmWq"
            let head = "error: GH006: Protected branch update failed "
            let pad = String(repeating: "a", count: 490 - "remote: ".count - head.count - " https://u:".count)
            let line = head + pad + " https://u:" + token + "@host.example/acme/app.git"
            #expect(("remote: " + line).range(of: token).map { ("remote: " + line).distance(from: ("remote: " + line).startIndex, to: $0.lowerBound) } == 490)
            try r.preReceive("printf '%s\\n' '\(line)'; exit 1")
            let out = try await r.admin()
            let message = out.error?.message ?? ""
            #expect(!out.ok && message.contains("GH006"), "\(out)")
            let a = try #require(await r.bay())
            let detail = a.blockedReason?.detail.joined(separator: "\n") ?? ""
            #expect(a.blockedReason?.kind == .baseProtegida && detail.contains("GH006"), "\(detail)")
            let chars = Array(token)
            for k in 0...(chars.count - 4) {
                let piece = String(chars[k..<(k + 4)])
                #expect(!detail.contains(piece) && !message.contains(piece), "\(piece): \(detail) | \(message)")
            }
        }
    }
}
