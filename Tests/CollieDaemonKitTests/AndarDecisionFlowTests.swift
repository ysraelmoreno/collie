import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func landTestsAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func landTestsInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func landTestsAndares() -> [Andar] { ws.andares }
    /// r5-8: the owner pins the HEAD's `factory.land.auto` (the real `admin.paddock.auto-pin`), so `auto` lands as before.
    func landTestsPin(_ id: UUID) async throws { _ = try await autoPinCommand(Request(id: "pin", command: "admin.paddock.auto-pin", args: ["paddock": .string(id.uuidString)])) }
    func landTestsToken(_ id: UUID) async -> String { await auth.issue(for: id) }
    func landTestsRunner(_ r: any AndarCheckRunner) { andarCheckRunner = r }
    func landTestsCurator(_ c: @escaping @Sendable (Andar, Paddock, AndarPrecheck, AndarDiffStats?) async -> AndarCurator.Verdict) { andarCurator = c }
    func landTestsEdit(_ name: String, _ f: @Sendable (inout Andar) -> Void) async throws {
        guard let i = ws.andares.firstIndex(where: { $0.name == name }) else { return }
        f(&ws.andares[i]); try await persist()
    }
}

private func land(_ extra: String) -> String { #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"\#(extra)}}}"# }
private let landNoAuto = land(#","curator":true"#)
private func landAuto(files: Int = 5, lines: Int = 100, deny: String = #""secret/**""#, curator: Bool = false) -> String {
    land(#","auto":{"maxFiles":\#(files),"maxLines":\#(lines),"denyPaths":[\#(deny)]},"curator":\#(curator)"#)
}

/// The curator's fake: its calls counted, its answer mapped by the real `AndarCurator.verdict` (or a fixed verdict:
/// the judge's own failures, a timeout or no terminal, are `.ask` with the cause).
private final class DecisionCurator: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    let answer: @Sendable (String) -> AndarCurator.Verdict
    init(_ answer: @escaping @Sendable (String) -> AndarCurator.Verdict) { self.answer = answer }
    static func says(_ verdict: String, findings: String = "[]") -> DecisionCurator {
        DecisionCurator { nonce in
            AndarCurator.verdict(ReviewPrompt.endMarker(nonce) + "\n" + #"{"persona":"curador","nonce":"\#(nonce)","verdict":"\#(verdict)","findings":\#(findings)}"#, nonce: nonce)
        }
    }
    var calls: Int { lock.withLock { n } }
    func judge() -> AndarCurator.Verdict {
        lock.withLock { n += 1 }
        return answer(ReviewPrompt.newNonce())
    }
}

/// The pre-check's test runner: calls counted, a status, `onRun` first (a test moves the base there), and `hang`: held
/// in a continuation until its task is cancelled (`entered` says it got there).
private final class FakeRunner: AndarCheckRunner, @unchecked Sendable {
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


/// The `AndarAdminCommandsTests` rig (a real git repository, the paddock `p`, a Shepherd S in it, the app's admin
/// channel over the socket), the pre-check's runner a fake.
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    var d: Daemon
    var s: TerminalRecord!

    init(factory: String? = landNoAuto) async throws {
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
        if let factory { try commit("collie-work.json", factory, in: f.paddock) }
        if factory?.contains(#""auto":"#) == true { try await d.router.landTestsPin(paddock.id) }   // r5-8: the owner's pin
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
    /// The andar `x` with one commit of `file` over the base.
    func makeAndar(_ name: String = "x", file: String = "x.txt", text: String = "x\n") async throws {
        let out = await shepherd("andar.new", name)
        #expect(out.ok, "\(out)")
        try commit(file, text, in: andarDir(name))
    }
    func andarDir(_ name: String = "x") -> URL { f.repo.appendingPathComponent(".collie/paddocks/andar-\(name)") }
    func andar(_ name: String = "x") async -> Andar? { await d.router.landTestsAndares().first { $0.name == name } }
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
    func edit(_ name: String = "x", _ body: @escaping @Sendable (inout Andar) -> Void) async throws { try await d.router.landTestsEdit(name, body) }
}

private func withRig(factory: String? = landNoAuto, _ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig(factory: factory)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private func cardObj(_ out: Response) -> [String: JSONValue] {
    guard case .object(let o)? = out.result else { return [:] }
    return o
}
private func cardBlocked(_ out: Response) -> String? {
    guard case .object(let b)? = cardObj(out)["blocked"], case .string(let k)? = b["kind"] else { return nil }
    return k
}

private func strings(_ v: JSONValue?) -> [String] {
    guard case .array(let a)? = v else { return [] }
    return a.compactMap { if case .string(let s) = $0 { s } else { nil } }
}
private func tree(_ dir: URL) async throws -> String {
    try await GitRunner.run(["rev-parse", "HEAD^{tree}"], in: dir).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

private extension Rig {
    func curator(_ c: DecisionCurator) async { await d.router.landTestsCurator { _, _, _, _ in c.judge() } }
}

/// r5-4: the decision after a green pre-check: `auto` within the limits lands, everything else is the owner's card.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarDecisionFlowTests {
    /// The card's answer: `ask`, the reasons, the card's id, and the andar `pronto` with that card and the paddock untouched.
    private func expectAsk(_ r: Rig, _ out: Response, before: String, file: String = #filePath, line: Int = #line) async throws -> AndarDecision {
        let o = cardObj(out)
        #expect(out.ok && o["decision"] == .string("ask") && o["needsOwner"] == .bool(true) && o["state"] == .string("pronto"), "\(out)")
        #expect(o["landed"] == nil)
        #expect(try await r.head(r.f.paddock) == before)   // the paddock got no commit
        let a = try #require(await r.andar())
        let d = try #require(a.decision)
        #expect(a.state == .pronto && o["card"] == .string(d.id.uuidString) && strings(o["reasons"]) == d.reasons)
        #expect(d.andarHead == a.precheck?.andarHead && d.baseCommit == a.precheck?.baseCommit && d.treeHash == a.precheck?.treeHash)
        return d
    }

    @Test func withoutAutoAsksNoCuratorNoCommit() async throws {
        try await withRig { r in
            await r.use(FakeRunner()); let c = DecisionCurator.says("approve"); await r.curator(c)
            try await r.makeAndar()
            let before = try await r.head(r.f.paddock)
            let d = try await expectAsk(r, await r.shepherd("andar.land"), before: before)
            #expect(d.reasons == [AndarRisk.Reason.noAutoRule.message] && d.curator.isEmpty)
            #expect(d.stats == AndarDecision.Stats(files: 1, lines: 1))
            #expect(c.calls == 0)
        }
    }

    @Test func autoWithinLimitsLands() async throws {
        try await withRig(factory: landAuto()) { r in
            let runner = FakeRunner(); await r.use(runner); let c = DecisionCurator.says("reject"); await r.curator(c)
            try await r.makeAndar()
            let before = try await r.head(r.f.paddock)
            let out = await r.shepherd("andar.land")
            let o = cardObj(out)
            #expect(out.ok && o["decision"] == .string("auto") && o["landed"] == .bool(true) && o["state"] == .string("aterrissado"), "\(out)")
            let after = try await r.head(r.f.paddock)
            #expect(after != before && o["sha"] == .string(after))
            let a = try #require(await r.andar())
            #expect(a.state == .aterrissado && a.decision == nil && c.calls == 0 && runner.calls == 1)
            #expect(try await tree(r.f.paddock) == a.precheck?.treeHash)
        }
    }

    @Test func autoOverMaxFilesAsksCuratorNotCalled() async throws {
        try await withRig(factory: landAuto(files: 1, curator: true)) { r in
            await r.use(FakeRunner()); let c = DecisionCurator.says("approve"); await r.curator(c)
            try await r.makeAndar()
            try r.commit("y.txt", "y\n", in: r.andarDir())
            let before = try await r.head(r.f.paddock)
            let d = try await expectAsk(r, await r.shepherd("andar.land"), before: before)
            #expect(d.reasons == [AndarRisk.Reason.tooManyFiles(2, 1).message] && c.calls == 0)
        }
    }

    @Test func autoOverMaxLinesAsksCuratorNotCalled() async throws {
        try await withRig(factory: landAuto(lines: 2, curator: true)) { r in
            await r.use(FakeRunner()); let c = DecisionCurator.says("approve"); await r.curator(c)
            try await r.makeAndar(text: "a\nb\nc\n")
            let before = try await r.head(r.f.paddock)
            let d = try await expectAsk(r, await r.shepherd("andar.land"), before: before)
            #expect(d.reasons == [AndarRisk.Reason.tooManyLines(3, 2).message] && c.calls == 0)
        }
    }

    @Test func deniedPathAsksCuratorOkDoesNotLowerIt() async throws {
        try await withRig(factory: landAuto(curator: true)) { r in
            await r.use(FakeRunner()); let c = DecisionCurator.says("approve"); await r.curator(c)
            try await r.makeAndar()
            try FileManager.default.createDirectory(at: r.andarDir().appendingPathComponent("secret"), withIntermediateDirectories: true)
            try r.commit("secret/k.txt", "k\n", in: r.andarDir())
            let before = try await r.head(r.f.paddock)
            let d = try await expectAsk(r, await r.shepherd("andar.land"), before: before)
            #expect(d.reasons == [AndarRisk.Reason.deniedPath("secret/k.txt", "secret/**").message] && c.calls == 0)
        }
    }

    @Test func collieWorkJsonAsksWithEmptyDenyPaths() async throws {
        try await withRig(factory: landAuto(deny: "", curator: true)) { r in
            await r.use(FakeRunner()); let c = DecisionCurator.says("approve"); await r.curator(c)
            try await r.makeAndar()
            try r.commit("collie-work.json", landAuto(files: 99, deny: ""), in: r.andarDir())
            let before = try await r.head(r.f.paddock)
            let d = try await expectAsk(r, await r.shepherd("andar.land"), before: before)
            #expect(d.reasons == [AndarRisk.Reason.builtInPath("collie-work.json").message] && c.calls == 0)
        }
    }

    @Test func curatorApproveKeepsAuto() async throws {
        try await withRig(factory: landAuto(curator: true)) { r in
            await r.use(FakeRunner()); let c = DecisionCurator.says("approve"); await r.curator(c)
            try await r.makeAndar()
            let out = await r.shepherd("andar.land")
            #expect(cardObj(out)["decision"] == .string("auto") && cardObj(out)["landed"] == .bool(true), "\(out)")
            let st = await r.andar()?.state
            #expect(c.calls == 1 && st == .aterrissado)
        }
    }

    @Test func curatorRejectAsksWithItsNotesOnTheCard() async throws {
        try await withRig(factory: landAuto(curator: true)) { r in
            await r.use(FakeRunner())
            let c = DecisionCurator.says("reject", findings: #"[{"severity":"major","file":"x.txt","line":1,"claim":"workflow de release mudou","fix":"olhar"}]"#)
            await r.curator(c)
            try await r.makeAndar()
            let before = try await r.head(r.f.paddock)
            let d = try await expectAsk(r, await r.shepherd("andar.land"), before: before)
            #expect(c.calls == 1 && d.curator.count == 1 && d.curator[0].contains("workflow de release mudou"))
            #expect(d.reasons == [AndarRisk.Reason.curator(d.curator[0]).message])
        }
    }

    @Test func curatorInvalidOutputAsksWithTheCause() async throws {
        try await withRig(factory: landAuto(curator: true)) { r in
            await r.use(FakeRunner())
            let c = DecisionCurator { nonce in AndarCurator.verdict("não é json", nonce: nonce) }; await r.curator(c)
            try await r.makeAndar()
            let before = try await r.head(r.f.paddock)
            let d = try await expectAsk(r, await r.shepherd("andar.land"), before: before)
            #expect(c.calls == 1 && d.curator.count == 1 && !d.curator[0].isEmpty)
        }
    }

    @Test func curatorTimeoutOrNoTerminalAsks() async throws {
        for cause in ["sem resposta no prazo", "curador não convocado: no terminal"] {
            try await withRig(factory: landAuto(curator: true)) { r in
                await r.use(FakeRunner())
                let c = DecisionCurator { _ in .ask([cause]) }; await r.curator(c)
                try await r.makeAndar()
                let before = try await r.head(r.f.paddock)
                let d = try await expectAsk(r, await r.shepherd("andar.land"), before: before)
                #expect(d.curator == [cause] && d.reasons == [AndarRisk.Reason.curator(cause).message])
            }
        }
    }

    @Test func baseMovedDuringAutoLandRedoesAndLands() async throws {
        try await withRig(factory: landAuto()) { r in
            let dir = r.f.paddock
            let runner = FakeRunner { n in
                guard n == 1 else { return }
                try "o\n".write(to: dir.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
                try FakeHome.git(["add", "."], in: dir)
                try FakeHome.git(["commit", "-qm", "move"], in: dir)
            }
            await r.use(runner)
            try await r.makeAndar()
            let out = await r.shepherd("andar.land")
            #expect(cardObj(out)["decision"] == .string("auto") && cardObj(out)["landed"] == .bool(true), "\(out)")
            let st = await r.andar()?.state
            #expect(runner.calls == 2 && st == .aterrissado)
        }
    }

    @Test func baseMovingThreeTimesBlocksWithoutCard() async throws {
        try await withRig(factory: landAuto()) { r in
            let dir = r.f.paddock
            let runner = FakeRunner { n in
                try "\(n)\n".write(to: dir.appendingPathComponent("moving.txt"), atomically: true, encoding: .utf8)
                try FakeHome.git(["add", "."], in: dir)
                try FakeHome.git(["commit", "-qm", "move \(n)"], in: dir)
            }
            await r.use(runner)
            try await r.makeAndar()
            let out = await r.shepherd("andar.land")
            #expect(cardBlocked(out) == "base-mudou", "\(out)")
            let a = try #require(await r.andar())
            #expect(runner.calls == 3 && a.state == .bloqueado && a.decision == nil)
        }
    }

    @Test func redPrecheckNoDecisionNoCuratorNoCard() async throws {
        try await withRig(factory: landAuto(curator: true)) { r in
            await r.use(FakeRunner(status: 1)); let c = DecisionCurator.says("approve"); await r.curator(c)
            try await r.makeAndar()
            let out = await r.shepherd("andar.land")
            #expect(cardBlocked(out) == "testes" && cardObj(out)["decision"] == nil, "\(out)")
            let a = try #require(await r.andar())
            #expect(a.state == .bloqueado && a.decision == nil && c.calls == 0)
        }
    }

    @Test func conflictNoCardAndBlockedClearsAnOldOne() async throws {
        try await withRig { r in
            await r.use(FakeRunner())
            try await r.makeAndar(file: "c.txt", text: "andar\n")
            #expect(await r.shepherd("andar.land").ok)
            #expect(await r.andar()?.decision != nil)
            try r.commit("c.txt", "base\n", in: r.f.paddock)
            let out = await r.shepherd("andar.land")
            #expect(cardBlocked(out) == "conflito", "\(out)")
            #expect(await r.andar()?.decision == nil)
        }
    }

    @Test func cardSurvivesARestartAndShowsInGetAndList() async throws {
        try await withRig { r in
            await r.use(FakeRunner())
            try await r.makeAndar()
            #expect(await r.shepherd("andar.land").ok)
            let d = try #require(await r.andar()?.decision)
            try await r.restart()
            #expect(await r.andar()?.decision == d)
            for cmd in ["andar.get", "andar.list"] {
                let s = "\(await r.shepherd(cmd).result ?? .null)"
                #expect(s.contains(d.id.uuidString) && s.contains(d.reasons[0]), "\(cmd): \(s)")
            }
        }
    }

    @Test func newCommitInvalidatesTheCardAndGetHidesIt() async throws {
        try await withRig { r in
            await r.use(FakeRunner())
            try await r.makeAndar()
            #expect(await r.shepherd("andar.land").ok)
            let a = try #require(await r.andar()), d = try #require(a.decision)
            #expect(d.isCurrent(for: a, headNow: try await r.head(r.andarDir())))
            try r.commit("y.txt", "y\n", in: r.andarDir())
            #expect(!d.isCurrent(for: a, headNow: try await r.head(r.andarDir())))
            #expect(!"\(await r.shepherd("andar.get").result ?? .null)".contains(d.id.uuidString))
        }
    }

    @Test func aNewLandReplacesTheCard() async throws {
        try await withRig { r in
            await r.use(FakeRunner())
            try await r.makeAndar()
            #expect(await r.shepherd("andar.land").ok)
            let first = try #require(await r.andar()?.decision)
            try r.commit("y.txt", "y\n", in: r.andarDir())
            let out = await r.shepherd("andar.land")
            let second = try #require(await r.andar()?.decision)
            #expect(second.id != first.id && cardObj(out)["card"] == .string(second.id.uuidString))
            let h = try await r.head(r.andarDir())
            #expect(second.andarHead == h)
        }
    }

    @Test func dropTakesTheCard() async throws {
        try await withRig { r in
            await r.use(FakeRunner())
            try await r.makeAndar()
            #expect(await r.shepherd("andar.land").ok)
            #expect(await r.andar()?.decision != nil)
            let out = await r.shepherd("andar.drop")
            #expect(out.ok, "\(out)")
            #expect(await r.andar() == nil)
        }
    }

    @Test func ownerLandClearsTheCard() async throws {
        try await withRig { r in
            await r.use(FakeRunner()); let c = DecisionCurator.says("reject"); await r.curator(c)
            try await r.makeAndar()
            #expect(await r.shepherd("andar.land").ok)
            #expect(await r.andar()?.decision != nil)
            let out = try await r.admin("admin.andar.land")
            #expect(out.ok && cardObj(out)["landed"] == .bool(true) && cardObj(out)["decision"] == nil, "\(out)")
            let a = try #require(await r.andar())
            #expect(a.state == .aterrissado && a.decision == nil && c.calls == 0)
        }
    }

    // MARK: the decode

    @Test func unreadableCardIsNilAndOldWorkspaceOpens() throws {
        let a = Andar(name: "x", paddockId: UUID(), branch: "b", base: "c", path: "/p", createdAt: Date(timeIntervalSince1970: 1))
        var j = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])
        #expect(j["decision"] == nil)
        #expect(try JSONDecoder().decode(Andar.self, from: JSONSerialization.data(withJSONObject: j)) == a)   // no `decision`
        j["decision"] = ["id": "not a uuid", "reasons": 3]
        let back = try JSONDecoder().decode(Andar.self, from: JSONSerialization.data(withJSONObject: j))
        #expect(back.decision == nil && back.name == "x")
        var b = a
        b.decision = AndarDecision(andarHead: "h", baseCommit: "b", treeHash: "t", reasons: (0..<20).map(String.init),
                                   stats: .init(files: 1, lines: 2), curator: ["n"], createdAt: Date(timeIntervalSince1970: 2))
        #expect(b.decision?.reasons.count == AndarDecision.maxReasons)
        #expect(try JSONDecoder().decode(Andar.self, from: JSONEncoder().encode(b)) == b)
    }
}
