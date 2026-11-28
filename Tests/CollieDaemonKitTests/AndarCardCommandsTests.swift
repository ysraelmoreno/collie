import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func cardTestsAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func cardTestsInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func cardTestsAndares() -> [Andar] { ws.andares }
    func cardTestsToken(_ id: UUID) async -> String { await auth.issue(for: id) }
    func cardTestsRunner(_ r: any AndarCheckRunner) { andarCheckRunner = r }
    func cardTestsCurator(_ c: @escaping @Sendable (Andar, Paddock, AndarPrecheck, AndarDiffStats?) async -> AndarCurator.Verdict) { andarCurator = c }
    func cardTestsEdit(_ name: String, _ f: @Sendable (inout Andar) -> Void) async throws {
        guard let i = ws.andares.firstIndex(where: { $0.name == name }) else { return }
        f(&ws.andares[i]); try await persist()
    }
}

/// No `auto`: every green asks the owner (`noAutoRule`), the curator never called.
private let askAlways = #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge","curator":true}}}"#

/// The pre-check's runner: calls counted, `onRun` first (a test moves the base there).
private final class CardRunner: AndarCheckRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    let onRun: @Sendable (Int) async throws -> Void
    init(onRun: @escaping @Sendable (Int) async throws -> Void = { _ in }) { self.onRun = onRun }
    var calls: Int { lock.withLock { n } }
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        let k = lock.withLock { n += 1; return n }
        try? await onRun(k)
        return ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
    }
}

/// The `AndarDecisionFlowTests` rig: a real git repository, the paddock `p`, a Shepherd S in it, the app's admin
/// channel over the socket; the pre-check's runner and the curator fakes.
private final class Rig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID()
    let d: Daemon
    var s: TerminalRecord!
    let runner: CardRunner

    init(runner: CardRunner = CardRunner()) async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        self.runner = runner
        try await d.start()
        await d.router.cardTestsAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.cardTestsInsert(s)
        await d.router.cardTestsRunner(runner)
        await d.router.cardTestsCurator { _, _, _, _ in .ok }
        try commit("collie-work.json", askAlways, in: f.paddock)
    }
    func stop() async { await d.stop() }

    func shepherd(_ cmd: String, _ name: String = "x") async -> Response {
        do {
            return Response(id: "m", ok: true, result: try await d.router.shepherd(
                Request(id: "m", terminalId: s.id.uuidString, command: cmd, args: ["name": .string(name)]), from: s.id))
        } catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    func admin(_ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        var a: [String: JSONValue] = ["paddock": .string(paddock.id.uuidString), "name": .string("x")]
        a.merge(args) { $1 }
        return try await UnixSocketClient.send(Request(id: "a", token: d.adminToken, command: cmd, args: a), to: paths.socket, timeoutSeconds: 120)
    }
    func answer(_ card: String, allow: Bool = false, deny: Bool = false) async throws -> Response {
        var a: [String: JSONValue] = ["card": .string(card)]
        if allow { a["allow"] = .bool(true) }
        if deny { a["deny"] = .bool(true) }
        return try await admin("admin.andar.answer", a)
    }
    func asTerminal(_ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
        let tok = await d.router.cardTestsToken(s.id)
        return try await UnixSocketClient.send(Request(id: "t", terminalId: s.id.uuidString, token: tok, command: cmd, args: args),
                                               to: paths.socket, timeoutSeconds: 60)
    }
    /// The andar `x` with one commit of `file`, landed by its Shepherd: the card it asked.
    func asked(file: String = "x.txt", text: String = "x\n") async throws -> AndarDecision {
        let out = await shepherd("andar.new")
        #expect(out.ok, "\(out)")
        try commit(file, text, in: andarDir())
        let land = await shepherd("andar.land")
        #expect(land.ok, "\(land)")
        let a = await andar()
        return try #require(a?.decision)
    }
    func andarDir() -> URL { f.repo.appendingPathComponent(".collie/paddocks/andar-x") }
    func andar() async -> Andar? { await d.router.cardTestsAndares().first { $0.name == "x" } }
    func head(_ dir: URL) async throws -> String {
        try await GitRunner.run(["rev-parse", "HEAD"], in: dir).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    func cards() async throws -> [[String: JSONValue]] {
        let out = try await admin("admin.andar.cards")
        #expect(out.ok, "\(out)")
        guard case .object(let o)? = out.result, case .array(let a)? = o["cards"] else { return [] }
        return a.compactMap { if case .object(let c) = $0 { c } else { nil } }
    }
}

private func withRig(runner: CardRunner = CardRunner(), _ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig(runner: runner)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}

private func obj(_ out: Response) -> [String: JSONValue] {
    guard case .object(let o)? = out.result else { return [:] }
    return o
}
private func strings(_ v: JSONValue?) -> [String] {
    guard case .array(let a)? = v else { return [] }
    return a.compactMap { if case .string(let s) = $0 { s } else { nil } }
}

/// r5-5: the owner's card of a landing that asked, `admin.andar.cards` and `admin.andar.answer`.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarCardCommandsTests {
    // MARK: cards

    @Test func cardsListTheAskedCardCurrent() async throws {
        try await withRig { r in
            let d = try await r.asked()
            let cards = try await r.cards()
            #expect(cards.count == 1)
            let c = try #require(cards.first)
            #expect(c["card"] == .string(d.id.uuidString) && c["andar"] == .string("x") && c["paddockName"] == .string("p"))
            #expect(c["paddock"] == .string(r.paddock.id.uuidString) && c["current"] == .bool(true))
            #expect(strings(c["reasons"]) == [AndarRisk.Reason.noAutoRule.message] && strings(c["curator"]).isEmpty)
            #expect(c["stats"] == .object(["files": .number(1), "lines": .number(1)]))
            guard case .object(let pc)? = c["precheck"] else { Issue.record("no precheck: \(c)"); return }
            #expect(pc["andarHead"] == .string(String(d.andarHead.prefix(12))) && pc["baseCommit"] == .string(String(d.baseCommit.prefix(12))))
            #expect(pc["mode"] == .string("merge") && pc["tests"] != nil)
        }
    }

    @Test func cardsEmptyWithoutCards() async throws {
        try await withRig { r in
            let none = try await r.cards()
            #expect(none.isEmpty)
            let made = await r.shepherd("andar.new")
            #expect(made.ok)
            let still = try await r.cards()
            #expect(still.isEmpty)
        }
    }

    @Test func cardsShowAnotherPaddocksName() async throws {
        try await withRig { r in
            _ = try await r.asked()
            let q = Paddock(id: UUID(), name: "q", repoRoot: r.f.repo.path, path: r.f.paddock.path, branch: "collie/q", baseBranch: "main")
            await r.d.router.cardTestsAdd(q)
            try await r.d.router.cardTestsEdit("x") { $0.paddockId = q.id }
            let cards = try await r.cards()
            let c = try #require(cards.first)
            #expect(c["paddockName"] == .string("q") && c["paddock"] == .string(q.id.uuidString))
        }
    }

    @Test func cardsStaleAfterACommitOnTheAndar() async throws {
        try await withRig { r in
            _ = try await r.asked()
            try r.commit("y.txt", "y\n", in: r.andarDir())
            let cards = try await r.cards()
            let c = try #require(cards.first)
            #expect(c["current"] == .bool(false))
        }
    }

    // MARK: allow

    @Test func allowLandsWithoutRunningTheTestsAgain() async throws {
        try await withRig { r in
            let d = try await r.asked()
            let before = try await r.head(r.f.paddock)
            #expect(r.runner.calls == 1)
            let out = try await r.answer(d.id.uuidString, allow: true)
            #expect(out.ok && obj(out)["landed"] == .bool(true) && obj(out)["state"] == .string("aterrissado"), "\(out)")
            let after = try await r.head(r.f.paddock)
            #expect(after != before && obj(out)["sha"] == .string(after))
            let a = try #require(await r.andar())
            #expect(a.state == .aterrissado && a.decision == nil && r.runner.calls == 1)
            let left = try await r.cards()
            #expect(left.isEmpty)
        }
    }

    @Test func allowWithTheBaseMovedRunsThePrecheckAgainAndLands() async throws {
        try await withRig { r in
            let d = try await r.asked()
            try r.commit("other.txt", "o\n", in: r.f.paddock)
            let out = try await r.answer(d.id.uuidString, allow: true)
            #expect(out.ok && obj(out)["landed"] == .bool(true), "\(out)")
            let a = try #require(await r.andar())
            #expect(a.state == .aterrissado && r.runner.calls == 2 && a.precheck?.andarHead == d.andarHead && a.precheck?.baseCommit != d.baseCommit)
        }
    }

    @Test func answerNeedsExactlyOneOfAllowOrDeny() async throws {
        try await withRig { r in
            let d = try await r.asked()
            for (allow, deny) in [(false, false), (true, true)] {
                let out = try await r.answer(d.id.uuidString, allow: allow, deny: deny)
                #expect(!out.ok && out.error?.code == .invalidArgs, "\(out)")
            }
            let a = try #require(await r.andar())
            #expect(a.decision == d && a.state == .pronto)
        }
    }

    // MARK: deny

    @Test func denyDropsTheCardKeepsReadyAndThePrecheck() async throws {
        try await withRig { r in
            let d = try await r.asked()
            let before = try await r.head(r.f.paddock), pc = await r.andar()?.precheck
            let out = try await r.answer(d.id.uuidString, deny: true)
            #expect(out.ok && obj(out)["denied"] == .bool(true), "\(out)")
            let a = try #require(await r.andar())
            #expect(a.decision == nil && a.state == .pronto && a.precheck == pc && pc != nil)
            let now = try await r.head(r.f.paddock)
            #expect(now == before && r.runner.calls == 1)
        }
    }

    // MARK: stale answers

    @Test func anOldOrWrongCardIdIsAConflictNothingTouched() async throws {
        try await withRig { r in
            let d = try await r.asked()
            let before = try await r.head(r.f.paddock)
            for allow in [true, false] {
                let out = try await r.answer(UUID().uuidString, allow: allow, deny: !allow)
                #expect(!out.ok && out.error?.code == .conflict && out.error?.message.contains("recarregue") == true, "\(out)")
            }
            let a = try #require(await r.andar())
            let now = try await r.head(r.f.paddock)
            #expect(a.decision == d && a.state == .pronto && now == before)
        }
    }

    @Test func aCommitAfterTheCardIsAConflictTheCardGoesNothingLands() async throws {
        try await withRig { r in
            let d = try await r.asked()
            let before = try await r.head(r.f.paddock)
            try r.commit("y.txt", "y\n", in: r.andarDir())
            let out = try await r.answer(d.id.uuidString, allow: true)
            #expect(!out.ok && out.error?.code == .conflict && out.error?.message == AndarLandFlow.headChanged, "\(out)")
            let a = try #require(await r.andar())
            let now = try await r.head(r.f.paddock)
            #expect(a.decision == nil && a.state == .pronto && now == before && r.runner.calls == 1)
        }
    }

    @Test func allowWhoseLandingConflictsBlocksKeepsThePrecheck() async throws {
        try await withRig { r in
            let d = try await r.asked(file: "c.txt", text: "andar\n")
            let pc = await r.andar()?.precheck
            try r.commit("c.txt", "base\n", in: r.f.paddock)
            let before = try await r.head(r.f.paddock)
            let out = try await r.answer(d.id.uuidString, allow: true)
            guard case .object(let b)? = obj(out)["blocked"] else { Issue.record("not blocked: \(out)"); return }
            #expect(b["kind"] == .string("conflito") && strings(b["detail"]).contains("c.txt"), "\(out)")
            let a = try #require(await r.andar())
            let now = try await r.head(r.f.paddock)
            #expect(a.state == .bloqueado && a.decision == nil && a.precheck == pc && now == before)
        }
    }

    // MARK: authorization

    @Test func aTerminalTokenIsUnauthorizedForBothCommands() async throws {
        try await withRig { r in
            let d = try await r.asked()
            let args: [String: JSONValue] = ["paddock": .string(r.paddock.id.uuidString), "name": .string("x"), "card": .string(d.id.uuidString),
                                             "allow": .bool(true)]
            for cmd in ["admin.andar.answer", "admin.andar.cards"] {
                let out = try await r.asTerminal(cmd, args)
                #expect(!out.ok && out.error?.code == .unauthorized, "\(cmd): \(out)")
            }
            // the Shepherd's own andar.* has no way to answer: no such command, and its land only asks again
            let out = await r.shepherd("andar.answer")
            #expect(!out.ok)
            let a = try #require(await r.andar())
            #expect(a.decision == d && a.state == .pronto)
        }
    }

    @Test func noShepherdCommandTakesAllowOrCard() {
        let hits = Commands.all.filter { $0.shepherdOnly && $0.params.contains { ["allow", "card"].contains($0.name) } }.map(\.name)
        #expect(hits.isEmpty, "\(hits)")
        for name in ["admin.andar.cards", "admin.andar.answer"] {
            let s = Commands.spec(name)
            #expect(s != nil && s?.exposedToMCP == false && s?.shepherdOnly == false)
        }
        #expect(Commands.spec("andar.answer") == nil)
    }

    // MARK: races and push

    @Test func twoAllowsAtOnceLandOnce() async throws {
        try await withRig { r in
            let d = try await r.asked()
            let before = try await r.head(r.f.paddock)
            async let one = r.answer(d.id.uuidString, allow: true)
            async let two = r.answer(d.id.uuidString, allow: true)
            let outs = try await [one, two]
            let landed = outs.filter { obj($0)["landed"] == .bool(true) }
            #expect(landed.count == 1, "\(outs)")
            let other = try #require(outs.first { obj($0)["landed"] != .bool(true) })
            #expect(!other.ok && other.error?.code == .conflict, "\(other)")
            let n = try await GitRunner.run(["rev-list", "--count", "--first-parent", "\(before)..HEAD"], in: r.f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(n == "1")
        }
    }

    @Test func theWholeFlowNeverPushes() async throws {
        try await withRig { r in
            let bare = r.f.home.appendingPathComponent("remote.git")
            try FakeHome.git(["init", "-q", "--bare", bare.path], in: r.f.home)
            try FakeHome.git(["remote", "add", "origin", bare.path], in: r.f.repo)
            let d = try await r.asked()
            let out = try await r.answer(d.id.uuidString, allow: true)
            #expect(out.ok, "\(out)")
            let refs = try await GitRunner.run(["for-each-ref"], in: bare).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(refs.isEmpty, "pushed: \(refs)")
            let st = await r.andar()?.state
            #expect(st == .aterrissado)
        }
    }
}
