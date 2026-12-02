import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func landTestsAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func landTestsInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func landTestsBays() -> [Bay] { ws.bays }
    func landTestsToken(_ id: UUID) async -> String { await auth.issue(for: id) }
    func landTestsRunner(_ r: any BayCheckRunner) { bayCheckRunner = r }
    func landTestsRun() -> UUID { bayRun }
    func landTestsEdit(_ name: String, _ f: @Sendable (inout Bay) -> Void) async throws {
        guard let i = ws.bays.firstIndex(where: { $0.name == name }) else { return }
        f(&ws.bays[i]); try await persist()
    }
    /// A pre-check worktree as the land flow makes one (this daemon's mark), left behind.
    func landTestsLeftPrecheck(_ p: Paddock, bay: UUID) async throws -> Lane {
        let host = RouterLoopHost(router: self, starter: UUID(), root: config.paths.root, work: UUID(), paddock: p.id,
                                  dir: URL(fileURLWithPath: p.path), sandbox: nil)
        let head = try await GitRunner.run(["rev-parse", "HEAD"], in: URL(fileURLWithPath: p.path)).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await LaneWorktree.createPrecheck(repoRoot: URL(fileURLWithPath: p.repoRoot), base: head, bay: bay, host: host)
    }
}

/// The pre-check's test runner: calls counted, a status, `onRun` first (a test moves the base there), and `hang`: held
/// in a continuation until its task is cancelled (`entered` says it got there).
private final class FakeRunner: BayCheckRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0, waiter: CheckedContinuation<Void, Never>?, cancelled = false
    let status: Int32, hang: Bool, onRun: @Sendable (Int) async throws -> Void
    let entered: AsyncStream<Void>, enteredC: AsyncStream<Void>.Continuation
    init(status: Int32 = 0, hang: Bool = false, onRun: @escaping @Sendable (Int) async throws -> Void = { _ in }) {
        self.status = status; self.hang = hang; self.onRun = onRun
        (entered, enteredC) = AsyncStream<Void>.makeStream()
    }
    var calls: Int { lock.withLock { n } }
    func waitEntered() async { for await _ in entered { return } }
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        let k = lock.withLock { n += 1; return n }
        try? await onRun(k)
        if hang {
            enteredC.yield()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    let now = lock.withLock { () -> Bool in if cancelled { return true }; waiter = c; return false }
                    if now { c.resume() }
                }
            } onCancel: {
                let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in cancelled = true; defer { waiter = nil }; return waiter }
                c?.resume()
            }
            throw ProtocolError(code: .internal, message: "cancelled")
        }
        return ProcessResult(status: status, stdout: status == 0 ? "ok" : "FAIL: test_x", stderr: "", truncated: false)
    }
}

private let landConfig = #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"}}}"#

/// The `BayAdminCommandsTests` rig (a real git repository, the paddock `p`, a Shepherd S in it, the app's admin
/// channel over the socket), the pre-check's runner a fake.
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var s: TerminalRecord!

    init(factory: Bool = true) async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.landTestsAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.landTestsInsert(s)
        if factory { try commit("collie-work.json", landConfig, in: f.paddock) }
    }
    func stop() async { await d.stop() }
    func restart(afterAuth: (@Sendable () async -> Void)? = nil) async throws {
        await d.stop()
        var c = testConfig(paths, ws); c.sandboxHome = f.home; c.afterAuthPersist = afterAuth
        d = try Daemon(config: c)
        try await d.start()
    }
    func use(_ r: FakeRunner) async { await d.router.landTestsRunner(r) }

    func shepherd(_ cmd: String, _ name: String = "x", as who: TerminalRecord? = nil) async -> Response {
        let me = who ?? s!
        do {
            return Response(id: "m", ok: true, result: try await d.router.shepherd(
                Request(id: "m", terminalId: me.id.uuidString, command: cmd, args: ["name": .string(name)]), from: me.id))
        } catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    func admin(_ cmd: String, _ name: String = "x") async throws -> Response {
        try await UnixSocketClient.send(Request(id: "a", token: d.adminToken, command: cmd,
                                                args: ["paddock": .string(paddock.id.uuidString), "name": .string(name)]),
                                        to: paths.socket, timeoutSeconds: 120)
    }
    func asTerminal(_ cmd: String) async throws -> Response {
        let tok = await d.router.landTestsToken(s.id)
        return try await UnixSocketClient.send(Request(id: "t", terminalId: s.id.uuidString, token: tok, command: cmd,
                                                       args: ["paddock": .string(paddock.id.uuidString), "name": .string("x")]),
                                               to: paths.socket, timeoutSeconds: 60)
    }
    /// The bay `x` with one commit of `file` over the base.
    func makeBay(_ name: String = "x", file: String = "x.txt", text: String = "x\n") async throws {
        let out = await shepherd("bay.new", name)
        #expect(out.ok, "\(out)")
        try commit(file, text, in: bayDir(name))
    }
    func bayDir(_ name: String = "x") -> URL { f.repo.appendingPathComponent(".collie/paddocks/bay-\(name)") }
    func bay(_ name: String = "x") async -> Bay? { await d.router.landTestsBays().first { $0.name == name } }
    func head(_ dir: URL) async throws -> String {
        try await GitRunner.run(["rev-parse", "HEAD"], in: dir).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func prechecks() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: f.repo.appendingPathComponent(".collie/paddocks").path)) ?? [])
            .filter { $0.hasPrefix(LaneWorktree.precheckDirPrefix) }
    }
    func edit(_ name: String = "x", _ body: @escaping @Sendable (inout Bay) -> Void) async throws { try await d.router.landTestsEdit(name, body) }
}

private func withRig(factory: Bool = true, _ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig(factory: factory)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private func obj(_ out: Response) -> [String: JSONValue] {
    guard case .object(let o)? = out.result else { return [:] }
    return o
}
private func blockedKind(_ out: Response) -> String? {
    guard case .object(let b)? = obj(out)["blocked"], case .string(let k)? = b["kind"] else { return nil }
    return k
}

private let somePrecheck = BayPrecheck(baseCommit: "b", bayHead: "h", treeHash: String(repeating: "a", count: 40), mode: .merge,
                                         tests: "echo smoke", at: Date(timeIntervalSince1970: 1))

/// l4-6: `bay.ready`, `bay.land` (verify only), `admin.bay.land` (the owner's landing) and `verificando`'s cancel.
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayLandCommandsTests {
    @Test func readyFromActiveAndIdempotent() async throws {
        try await withRig { r in
            try await r.makeBay()
            for _ in 0..<2 {
                let out = await r.shepherd("bay.ready")
                #expect(out.ok && obj(out)["state"] == .string("pronto"), "\(out)")
            }
            #expect(await r.bay()?.state == .pronto)
            let app = try await r.admin("admin.bay.ready")
            #expect(app.ok, "\(app)")
        }
    }

    @Test func readyRefusedInFinalOrCheckingStates() async throws {
        try await withRig { r in
            try await r.makeBay()
            for s in [Bay.State.aterrissado, .descartado, .verificando] {
                try await r.edit { $0.state = s }
                let out = await r.shepherd("bay.ready")
                #expect(out.error?.code == .invalidArgs, "\(s): \(out)")
                #expect(await r.bay()?.state == s)
            }
        }
    }

    @Test func readyFromBlockedClearsReasonKeepsPrecheck() async throws {
        try await withRig { r in
            try await r.makeBay()
            try await r.edit { $0.state = .bloqueado; $0.blockedReason = BayBlock(.testes, detail: ["x"]); $0.precheck = somePrecheck }
            #expect(await r.shepherd("bay.ready").ok)
            let a = try #require(await r.bay())
            #expect(a.state == .pronto && a.blockedReason == nil && a.precheck == somePrecheck)
        }
    }

    @Test func landWithoutFactoryLandIsAClearError() async throws {
        try await withRig(factory: false) { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            let out = await r.shepherd("bay.land")
            #expect(out.error?.message.contains("factory.land") == true, "\(out)")
            #expect(runner.calls == 0 && r.prechecks().isEmpty)
            #expect(await r.bay()?.state == .ativo)
        }
    }

    /// bl-2: the refusal names the paddock's committed collie-work.json and its branch, the minimal rule and the
    /// guardrails note; the list's `landBlock` says why the land is off (active first, then the missing rule).
    @Test func landWithoutRuleNamesFileBranchAndShape() async throws {
        try await withRig(factory: false) { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            func block() async throws -> String? {
                let list = try await r.admin("admin.bay.list")
                guard case .array(let rows)? = obj(list)["bays"], case .object(let row)? = rows.first,
                      case .object(let b)? = row["landBlock"], case .string(let k)? = b["kind"] else { return nil }
                return k
            }
            #expect(try await block() == "notReady")
            try await r.edit { $0.state = .pronto }
            #expect(try await block() == "noLandRule")
            let branch = try await GitRunner.run(["rev-parse", "--abbrev-ref", "HEAD"], in: r.f.paddock).stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
            for out in [await r.shepherd("bay.land"), try await r.admin("admin.bay.land")] {
                let m = out.error?.message ?? ""
                #expect(out.error?.code == .invalidArgs, "\(out)")
                #expect(m.contains(URL(fileURLWithPath: r.paddock.path).appendingPathComponent("collie-work.json").path), "\(m)")
                #expect(m.contains("branch \(branch)") && m.contains("commit"))
                #expect(m.contains(#""land": {"#) && m.contains("factory.guardrails.land"))
            }
            #expect(runner.calls == 0 && r.prechecks().isEmpty)
            try await commit("collie-work.json", landConfig, in: r.f.paddock)
            #expect(try await block() == nil)
        }
    }

    /// bl-4: a bay merged by hand into the paddock's base: the list says `contained`, `bay land` refuses before the
    /// pre-check (the fake runner never called, no pre-check worktree), the bay's state untouched; its branch gone, the
    /// list still answers (`contained` false).
    @Test func containedBayRefusesLandBeforePrecheck() async throws {
        try await withRig { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            try await r.edit { $0.state = .bloqueado; $0.blockedReason = BayBlock(.testes, detail: ["x"]) }
            try FakeHome.git(["merge", "-q", "--no-ff", "-m", "merge bay by hand", "collie/bay/x"], in: r.f.paddock)
            func contained() async throws -> JSONValue? {
                let list = try await r.admin("admin.bay.list")
                guard case .array(let rows)? = obj(list)["bays"], case .object(let row)? = rows.first else { return nil }
                return row["contained"]
            }
            #expect(try await contained() == .bool(true))
            for out in [await r.shepherd("bay.land"), try await r.admin("admin.bay.land")] {
                #expect(out.error?.code == .invalidArgs && out.error?.message.contains("bay drop") == true, "\(out)")
            }
            #expect(runner.calls == 0 && r.prechecks().isEmpty)
            #expect(await r.bay()?.state == .bloqueado)
            try FakeHome.git(["worktree", "remove", "--force", r.bayDir().path], in: r.f.repo)
            try FakeHome.git(["branch", "-D", "collie/bay/x"], in: r.f.repo)
            #expect(try await contained() == .bool(false))
        }
    }

    @Test func landGreenOnlyVerifies() async throws {
        try await withRig { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            let before = try await r.head(r.f.paddock)
            let out = await r.shepherd("bay.land")
            let o = obj(out)
            #expect(out.ok && o["verdict"] == .string("verde") && o["needsOwner"] == .bool(true) && o["state"] == .string("pronto"), "\(out)")
            #expect(o["precheck"] != nil && o["landed"] == nil)
            #expect(try await r.head(r.f.paddock) == before)   // the paddock got no commit
            let a = try #require(await r.bay())
            #expect(a.state == .pronto && a.precheck?.baseCommit == before && runner.calls == 1)
            #expect(r.prechecks().isEmpty)
        }
    }

    @Test func landConflictBlocksKeepsPrecheck() async throws {
        try await withRig { r in
            await r.use(FakeRunner())
            try await r.makeBay(file: "c.txt", text: "bay\n")
            try await r.edit { $0.precheck = somePrecheck }
            try r.commit("c.txt", "base\n", in: r.f.paddock)
            let out = await r.shepherd("bay.land")
            #expect(out.ok && obj(out)["verdict"] == .string("bloqueado") && blockedKind(out) == "conflito", "\(out)")
            #expect("\(obj(out)["blocked"] ?? .null)".contains("c.txt"))
            let a = try #require(await r.bay())
            #expect(a.state == .bloqueado && a.blockedReason?.kind == .conflito && a.precheck == somePrecheck)
        }
    }

    @Test func landRedTestsBlocksKeepsPrecheck() async throws {
        try await withRig { r in
            await r.use(FakeRunner(status: 1))
            try await r.makeBay()
            try await r.edit { $0.precheck = somePrecheck }
            let out = await r.shepherd("bay.land")
            #expect(blockedKind(out) == "testes", "\(out)")
            #expect(await r.bay()?.precheck == somePrecheck)
            // bloqueado → a new request: verifies again
            await r.use(FakeRunner())
            #expect(obj(await r.shepherd("bay.land"))["verdict"] == .string("verde"))
        }
    }

    @Test func adminLandReusesTheValidPrecheck() async throws {
        try await withRig { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            #expect(await r.shepherd("bay.land").ok)
            let before = try await r.head(r.f.paddock)
            let out = try await r.admin("admin.bay.land")
            let o = obj(out)
            #expect(out.ok && o["landed"] == .bool(true) && o["state"] == .string("aterrissado"), "\(out)")
            #expect(runner.calls == 1)   // not run again
            let after = try await r.head(r.f.paddock)
            #expect(after != before && o["sha"] == .string(after))
            #expect(FileManager.default.fileExists(atPath: r.f.paddock.appendingPathComponent("x.txt").path))
            #expect(await r.bay()?.state == .aterrissado)
        }
    }

    @Test func adminLandWithoutPrecheckRunsItAndLands() async throws {
        try await withRig { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            let before = try await r.head(r.f.paddock)
            let out = try await r.admin("admin.bay.land")
            #expect(out.ok && obj(out)["landed"] == .bool(true), "\(out)")
            let after = try await r.head(r.f.paddock)
            #expect(runner.calls == 1 && after != before)
            let a = try #require(await r.bay())
            #expect(a.state == .aterrissado && a.blockedReason == nil)
        }
    }

    @Test func adminLandAfterTheBaseMovedRedoesAndLands() async throws {
        try await withRig { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            #expect(await r.shepherd("bay.land").ok)
            try r.commit("other.txt", "o\n", in: r.f.paddock)   // the pair is old now
            let out = try await r.admin("admin.bay.land")
            #expect(out.ok && obj(out)["landed"] == .bool(true), "\(out)")
            #expect(runner.calls == 2)
        }
    }

    @Test func adminLandBaseMovingThreeTimesBlocks() async throws {
        try await withRig { r in
            let dir = r.f.paddock
            let runner = FakeRunner { n in
                try "\(n)\n".write(to: dir.appendingPathComponent("moving.txt"), atomically: true, encoding: .utf8)
                try FakeHome.git(["add", "."], in: dir)
                try FakeHome.git(["commit", "-qm", "move \(n)"], in: dir)
            }
            await r.use(runner)
            try await r.makeBay()
            let out = try await r.admin("admin.bay.land")
            #expect(blockedKind(out) == "base-mudou", "\(out)")
            let state = await r.bay()?.state
            #expect(runner.calls == 3 && state == .bloqueado)
        }
    }

    @Test func adminLandRefusedFromATerminalsChannel() async throws {
        try await withRig { r in
            try await r.makeBay()
            for cmd in ["admin.bay.land", "admin.bay.cancel", "admin.bay.ready"] {
                let out = try await r.asTerminal(cmd)
                #expect(out.error?.code == .unauthorized, "\(cmd): \(out)")
            }
            #expect(await r.bay()?.state == .ativo)
        }
    }

    @Test func agentAndOtherPaddockShepherdRefused() async throws {
        try await withRig { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            let path = SignedAppCheck.realPath(r.f.paddock)
            let agent = TerminalRecord(id: UUID(), name: "A", preset: .shell, command: nil, cwd: path, isShepherd: false, paddockId: r.paddock.id, projectRoot: path)
            await r.d.router.landTestsInsert(agent)
            #expect(await r.shepherd("bay.land", as: agent).error?.code == .notShepherd)
            // a Shepherd of another paddock of the repository: the bay is not there
            let dir2 = r.f.repo.appendingPathComponent(".collie/paddocks/p2")
            try FakeHome.git(["worktree", "add", "-q", "-b", "collie/p2", dir2.path], in: r.f.repo)
            let p2 = Paddock(id: UUID(), name: "p2", repoRoot: r.f.repo.path, path: dir2.path, branch: "collie/p2", baseBranch: "main")
            await r.d.router.landTestsAdd(p2)
            let real2 = SignedAppCheck.realPath(dir2)
            let s2 = TerminalRecord(id: UUID(), name: "S2", preset: .shell, command: nil, cwd: real2, isShepherd: true, paddockId: p2.id, projectRoot: real2)
            await r.d.router.landTestsInsert(s2)
            #expect(await r.shepherd("bay.land", as: s2).error?.code == .notFound)
            #expect(runner.calls == 0)
        }
    }

    @Test func cancelWhileChecking() async throws {
        try await withRig { r in
            try await r.makeBay()
            try await r.edit { $0.precheck = somePrecheck }
            let runner = FakeRunner(hang: true); await r.use(runner)
            async let land = r.admin("admin.bay.land")
            await runner.waitEntered()
            #expect(await r.bay()?.state == .verificando)
            #expect(!r.prechecks().isEmpty)
            let again = await r.shepherd("bay.land")
            #expect(again.error?.message.contains("já está verificando") == true, "\(again)")
            let c = try await r.admin("admin.bay.cancel")
            #expect(c.ok && obj(c)["state"] == .string("pronto"), "\(c)")
            let l = try await land
            #expect(!l.ok, "\(l)")
            let a = try #require(await r.bay())
            #expect(a.state == .pronto && a.precheck == somePrecheck)
            #expect(r.prechecks().isEmpty)
            let twice = await r.shepherd("bay.cancel")
            #expect(twice.error?.message.contains("não está verificando") == true, "\(twice)")
        }
    }

    @Test func restartPutsCheckingBackToReady() async throws {
        try await withRig { r in
            try await r.makeBay()
            let a = try #require(await r.bay())
            _ = try await r.d.router.landTestsLeftPrecheck(r.paddock, bay: a.id)
            #expect(!r.prechecks().isEmpty)
            try await r.edit { $0.state = .verificando }
            try await r.restart()
            #expect(await r.bay()?.state == .pronto)
            #expect(r.prechecks().isEmpty)
        }
    }

    /// l4-8: a daemon that died mid-landing (its marker, the paddock detached at the bay's head) and the bay left
    /// `verificando`: the real start (`recoverBays`, then `resetBaysLeftChecking`). `dirty`: the owner edited.
    private func cutOffLanding(dirty: Bool, _ check: @escaping (Rig, _ bayHead: String) async throws -> Void) async throws {
        try await withRig { r in
            try await r.makeBay()
            let a = try #require(await r.bay())
            try await r.edit { $0.state = .verificando }
            let base = try await r.head(r.f.paddock), ah = try await r.head(r.bayDir())
            let branch = try await GitRunner.run(["symbolic-ref", "--short", "HEAD"], in: r.f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(BayLandMarker(bay: a.id, paddockPath: r.paddock.path, branch: branch, baseCommit: base, bayHead: ah, made: nil)
                .save(daemonRoot: r.paths.root))
            try FakeHome.git(["checkout", "-q", "--detach", ah], in: r.f.paddock)
            if dirty { try "owner's edit\n".write(to: r.f.paddock.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8) }
            try await r.restart()
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: BayLandMarker.dir(daemonRoot: r.paths.root).path)) ?? []).isEmpty)
            try await check(r, ah)
        }
    }

    @Test func startRepairBlocksTheBayAndLeavesADirtyTreeAlone() async throws {
        try await cutOffLanding(dirty: true) { r, ah in
            let a = await r.bay()
            #expect(a?.state == .bloqueado && a?.blockedReason?.message.contains("git status") == true, "\(String(describing: a))")
            let sym = try await GitRunner.run(["symbolic-ref", "-q", "HEAD"], in: r.f.paddock)
            let at = try await r.head(r.f.paddock)
            #expect(sym.status != 0 && at == ah)
            let text = try String(contentsOf: r.f.paddock.appendingPathComponent("x.txt"), encoding: .utf8)
            #expect(text == "owner's edit\n")
        }
    }

    @Test func startRepairPutsACleanDetachedPaddockBackAndTheBayReady() async throws {
        try await cutOffLanding(dirty: false) { r, _ in
            #expect(await r.bay()?.state == .pronto)
            let sym = try await GitRunner.run(["symbolic-ref", "-q", "--short", "HEAD"], in: r.f.paddock)
            #expect(sym.status == 0)
        }
    }

    /// l4-9: the start sequence's fake: right after the admin token is written (an `admin.bay.land`'s first chance),
    /// the cut-off landing is already repaired: its marker gone, the paddock back on its branch.
    @Test func startRepairsBeforeAnyClientCanAuthenticate() async throws {
        try await withRig { r in
            try await r.makeBay()
            let a = try #require(await r.bay())
            let base = try await r.head(r.f.paddock), ah = try await r.head(r.bayDir())
            let branch = try await GitRunner.run(["symbolic-ref", "--short", "HEAD"], in: r.f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(BayLandMarker(bay: a.id, paddockPath: r.paddock.path, branch: branch, baseCommit: base, bayHead: ah, made: nil)
                .save(daemonRoot: r.paths.root))
            try FakeHome.git(["checkout", "-q", "--detach", ah], in: r.f.paddock)
            let seen = SeenBox(), markers = BayLandMarker.dir(daemonRoot: r.paths.root).path, paddock = r.f.paddock
            try await r.restart(afterAuth: {
                let left = (try? FileManager.default.contentsOfDirectory(atPath: markers)) ?? []
                let sym = try? await GitRunner.run(["symbolic-ref", "-q", "--short", "HEAD"], in: paddock)
                seen.set("markers=\(left.count) branch=\(sym?.status == 0)")
            })
            #expect(seen.value == "markers=0 branch=true")
        }
    }

    /// l4-9: a live land flow of this daemon (its task, its marker) is no crash: the start's reset leaves both.
    @Test func aLiveFlowIsNeitherRepairedNorPutBackToReady() async throws {
        try await withRig { r in
            try await r.makeBay()
            let runner = FakeRunner(hang: true); await r.use(runner)
            async let land = r.admin("admin.bay.land")
            await runner.waitEntered()
            let a = try #require(await r.bay())
            #expect(a.state == .verificando)
            let base = try await r.head(r.f.paddock), ah = try await r.head(r.bayDir())
            var m = BayLandMarker(bay: a.id, paddockPath: r.paddock.path, branch: "collie/p", baseCommit: base, bayHead: ah, made: nil)
            m.daemon = await r.d.router.landTestsRun()
            #expect(m.save(daemonRoot: r.paths.root))
            await r.d.router.resetBaysLeftChecking()
            #expect(await r.bay()?.state == .verificando)
            #expect(FileManager.default.fileExists(atPath: BayLandMarker.file(a.id, daemonRoot: r.paths.root).path))
            let c = try await r.admin("admin.bay.cancel")
            #expect(c.ok, "\(c)")
            _ = try await land
            BayLandMarker.remove(a.id, daemonRoot: r.paths.root)
        }
    }

    @Test func dropWhileCheckingCancelsThenRemoves() async throws {
        try await withRig { r in
            try await r.makeBay()
            let runner = FakeRunner(hang: true); await r.use(runner)
            async let land = r.admin("admin.bay.land")
            await runner.waitEntered()
            let drop = await r.shepherd("bay.drop")
            #expect(drop.ok, "\(drop)")
            #expect(await r.bay() == nil && !FileManager.default.fileExists(atPath: r.bayDir().path))
            #expect(!(try await land).ok)
            #expect(r.prechecks().isEmpty)
        }
    }

    // MARK: l4-7: the gates on the real land path

    /// The paddock's pin (its harness base, `harness explain`'s) with a `deny "collie bay land*"`, HEAD's file without it.
    private func pinDeny(_ r: Rig, mode: String = "block") async throws {
        let text = #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"}},"harness":{"guardrails":{"deny":[{"match":"collie bay land*","mode":"\#(mode)","message":"landing só depois da revisão"}]}}}"#
        try r.commit("collie-work.json", text, in: r.f.paddock)   // ha-2: the paddock's committed HEAD, no pin
    }

    @Test func thePaddocksHarnessBlocksTheOwnersLandWithNoPrecheck() async throws {
        try await withRig { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            try await r.edit { $0.precheck = somePrecheck }
            try await pinDeny(r)
            let before = try await r.head(r.f.paddock)
            for out in [try await r.admin("admin.bay.land"), await r.shepherd("bay.land")] {
                #expect(out.ok && blockedKind(out) == "harness", "\(out)")
                #expect("\(obj(out)["blocked"] ?? .null)".contains("landing só depois da revisão"))
            }
            let after = try await r.head(r.f.paddock)
            #expect(runner.calls == 0 && r.prechecks().isEmpty && after == before)
            let a = try #require(await r.bay())
            #expect(a.state == .bloqueado && a.blockedReason?.kind == .harness && a.precheck == somePrecheck)
        }
    }

    @Test func anAdvisoryHarnessLetsTheLandThrough() async throws {
        try await withRig { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            try await pinDeny(r, mode: "advisory")
            let out = try await r.admin("admin.bay.land")
            #expect(out.ok && obj(out)["landed"] == .bool(true), "\(out)")
        }
    }

    @Test func aRuleOnlyInTheBayDoesNotBlock() async throws {
        try await withRig { r in
            let runner = FakeRunner(); await r.use(runner)
            try await r.makeBay()
            try r.commit("collie-work.json", #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"}},"harness":{"guardrails":{"deny":[{"match":"collie bay land*","mode":"block"}]}}}"#,
                         in: r.bayDir())
            let out = await r.shepherd("bay.land")
            #expect(out.ok && obj(out)["verdict"] == .string("verde"), "\(out)")
            #expect(runner.calls == 1)
        }
    }

    @Test func aProtectedBaseBlocksBothLandsWithNoPrecheck() async throws {
        try await withRig(factory: false) { r in
            let runner = FakeRunner(); await r.use(runner)
            try r.commit("collie-work.json", #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge","base":"protected"}}}"#, in: r.f.paddock)
            try await r.makeBay()
            let before = try await r.head(r.f.paddock)
            for out in [await r.shepherd("bay.land"), try await r.admin("admin.bay.land")] {
                #expect(out.ok && blockedKind(out) == "base-protegida", "\(out)")
            }
            let after = try await r.head(r.f.paddock)
            #expect(runner.calls == 0 && r.prechecks().isEmpty && after == before)
            #expect(await r.bay()?.state == .bloqueado)
        }
    }

    @Test func getAndListShowTheBlockAndThePrecheck() async throws {
        try await withRig { r in
            try await r.makeBay()
            let plain = obj(await r.shepherd("bay.get"))
            guard case .object(let row0)? = plain["bay"] else { Issue.record("no row: \(plain)"); return }
            #expect(row0["blocked"] == nil && row0["precheck"] == nil)   // a1's reply unchanged
            try await r.edit { $0.state = .bloqueado; $0.blockedReason = BayBlock(.testes, detail: ["FAIL: t"]); $0.precheck = somePrecheck }
            let get = obj(await r.shepherd("bay.get")), list = obj(await r.shepherd("bay.list"))
            guard case .object(let row)? = get["bay"], case .array(let rows)? = list["bays"], case .object(let lrow)? = rows.first else {
                Issue.record("no rows: \(get) \(list)"); return
            }
            for o in [row, lrow] {
                guard case .object(let b)? = o["blocked"], case .object(let p)? = o["precheck"] else { Issue.record("no fields: \(o)"); continue }
                #expect(b["kind"] == .string("testes") && b["message"].map { "\($0)".contains("FAIL: t") } == true)
                #expect(p["treeHash"] == .string(String(repeating: "a", count: 12)) && p["mode"] == .string("merge") && p["at"] != nil)
            }
        }
    }
}

/// What a start probe saw.
private final class SeenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var v = ""
    func set(_ s: String) { lock.withLock { v = s } }
    var value: String { lock.withLock { v } }
}

/// bl-1: the land flow over the socket's Shepherd command: a pre-check whose worktree the profile cannot write is an
/// error to the caller, the bay back in `pronto` (never `bloqueado`), no test run. Here for the file's `Rig`.
extension BayPrecheckEnvTests {
    @Test func landWithUnwritablePrecheckIsAnErrorBayStaysReady() async throws {
        try await withRig { r in
            let runner = EnvFakeRunner(probe: "Operation not permitted")
            await r.d.router.landTestsRunner(runner)
            try await r.makeBay()
            try await r.edit { $0.precheck = somePrecheck }
            let out = await r.shepherd("bay.land")
            #expect(!out.ok && out.error?.code == .unavailable, "\(out)")
            #expect(out.error?.message.contains("Operation not permitted") == true)
            #expect(out.error?.message.contains(LaneWorktree.precheckDirPrefix) == true)
            let a = try #require(await r.bay())
            #expect(a.state == .pronto && a.blockedReason == nil && a.precheck == somePrecheck)
            #expect(runner.runs == 0 && runner.probes.count == 1)
            #expect(r.prechecks().isEmpty)
        }
    }
}
