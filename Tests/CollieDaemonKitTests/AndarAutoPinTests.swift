import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func pinTestsAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func pinTestsInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func pinTestsToken(_ id: UUID) async -> String { await auth.issue(for: id) }
    func pinTestsRunner(_ r: any AndarCheckRunner) { andarCheckRunner = r }
    func pinTestsCurator(_ c: @escaping @Sendable (Andar, Paddock, AndarPrecheck, AndarDiffStats?) async -> AndarCurator.Verdict) { andarCurator = c }
    func pinTestsPin(_ id: UUID) -> String? { ws.paddocks.first { $0.id == id }?.autoPin }
    func pinTestsAndar(_ name: String) -> Andar? { ws.andares.first { $0.name == name } }
}

private func land(_ auto: String, curator: Bool = false) -> String {
    #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge""# + (auto.isEmpty ? "" : #","auto":"# + auto) + #","curator":\#(curator)}}}"#
}
private let strict = #"{"maxFiles":5,"maxLines":100,"denyPaths":["secret/**"],"allowPaths":"# + andarTestAllowJSON + "}"
/// rev-w5g's rule: what an agent commits to let a big andar land on its own.
private let loose = #"{"maxFiles":500,"maxLines":20000,"denyPaths":[],"allowPaths":"# + andarTestAllowJSON + "}"

final class PinCounter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    var calls: Int { lock.withLock { n } }
    func hit() { lock.withLock { n += 1 } }
}

/// A real repository (the paddock `p` on `collie/p`), a Shepherd S, the app's admin channel over the socket, a green runner.
/// r5-9: shared with `AndarAutoPinCoverageTests` and `AndarAutoPinExpectTests`.
final class PinRig: @unchecked Sendable {
    let f: FakeHome, paths: Paths, paddock: Paddock, ws = UUID(), d: Daemon, curator = PinCounter()
    var s: TerminalRecord!

    init(_ factory: String) async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, ws); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.pinTestsAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.pinTestsInsert(s)
        await d.router.pinTestsRunner(ShepherdProbeRunner {})
        let k = curator
        await d.router.pinTestsCurator { _, _, _, _ in k.hit(); return .ok }
        try commit("collie-work.json", factory, in: f.paddock)
    }
    func stop() async { await d.stop() }
    var pin: String? { get async { await d.router.pinTestsPin(paddock.id) } }
    func andar(_ name: String) async -> Andar? { await d.router.pinTestsAndar(name) }

    /// No args: pin as the app does (`--show`, then `expect` = its `hash`, r5-9).
    func admin(_ args: [String: JSONValue] = [:]) async throws -> Response {
        if args.isEmpty, case .object(let o)? = try await admin(["show": .bool(true)]).result, let h = o["hash"] {
            return try await admin(["expect": h])
        }
        return try await UnixSocketClient.send(Request(id: "a", token: d.adminToken, command: "admin.paddock.auto-pin",
                                                args: args.merging(["paddock": .string(paddock.id.uuidString)]) { a, _ in a }),
                                        to: paths.socket, timeoutSeconds: 60)
    }
    func asTerminal(_ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
        let tok = await d.router.pinTestsToken(s.id)
        return try await UnixSocketClient.send(Request(id: "t", terminalId: s.id.uuidString, token: tok, command: cmd, args: args),
                                               to: paths.socket, timeoutSeconds: 60)
    }
    func shepherd(_ cmd: String) async -> Response {
        do {
            return Response(id: "m", ok: true, result: try await d.router.shepherd(
                Request(id: "m", terminalId: s.id.uuidString, command: cmd, args: ["name": .string("x")]), from: s.id))
        } catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
        catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
    }
    /// The andar `x` with `files` new files over the base.
    func makeAndar(files: Int = 1, name: (Int) -> String = { "src/x\($0).txt" }) async throws {
        let out = await shepherd("andar.new")
        #expect(out.ok, "\(out)")
        let dir = f.repo.appendingPathComponent(".collie/paddocks/andar-x")
        for i in 0..<files {
            let u = dir.appendingPathComponent(name(i))
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "x\n".write(to: u, atomically: true, encoding: .utf8)
        }
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", "andar"], in: dir)
    }
    func head() throws -> String {
        let p = Process(); let out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["rev-parse", "HEAD"]
        p.currentDirectoryURL = f.paddock; p.standardOutput = out
        try p.run(); p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
}

func withPinRig(_ factory: String, _ body: (PinRig) async throws -> Void) async throws {
    let r = try await PinRig(factory)
    do { try await body(r) } catch { await r.stop(); throw error }
    await r.stop()
}
func pinObj(_ out: Response) -> [String: JSONValue] { if case .object(let o)? = out.result { o } else { [:] } }
func pinStrings(_ v: JSONValue?) -> [String] {
    guard case .array(let a)? = v else { return [] }
    return a.compactMap { if case .string(let s) = $0 { s } else { nil } }
}

/// r5-8 (rev-w5g): the repository proposes `factory.land.auto`, the owner pins it; an unpinned or changed rule asks.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarAutoPinTests {
    private func expectAsk(_ r: PinRig, _ out: Response, _ reasons: [AndarRisk.Reason], before: String) async throws {
        let o = pinObj(out)
        #expect(out.ok && o["decision"] == .string("ask") && o["landed"] == nil, "\(out)")
        #expect(pinStrings(o["reasons"]) == reasons.map(\.message), "\(o)")
        #expect(try r.head() == before)   // nothing landed
        #expect(await r.d.router.pinTestsAndar("x")?.state == .pronto)
    }

    @Test func withoutPinAsksAutoNotPinned() async throws {
        try await withPinRig(land(strict)) { r in
            try await r.makeAndar()
            let before = try r.head()
            try await expectAsk(r, await r.shepherd("andar.land"), [.autoNotPinned(changed: false)], before: before)
        }
    }

    @Test func pinnedRuleLandsAsToday() async throws {
        try await withPinRig(land(strict)) { r in
            let pinned = try await r.admin()
            let o = pinObj(pinned)
            let hash = try #require(await r.pin)
            #expect(o["pinned"] == .bool(true) && o["hash12"] == .string(String(hash.prefix(12))), "\(pinned)")
            #expect(o["auto"] == .object(["maxFiles": .number(5), "maxLines": .number(100), "denyPaths": .array([.string("secret/**")]),
                                     "allowPaths": .array(andarFlowAllow.map(JSONValue.string))]))
            #expect(hash == LandPinInput(land: LandRules(auto: LandAuto(maxFiles: 5, maxLines: 100, denyPaths: ["secret/**"], allowPaths: andarFlowAllow)), smoke: "echo smoke").hash)
            try await r.makeAndar()
            let before = try r.head()
            let out = await r.shepherd("andar.land")
            #expect(pinObj(out)["decision"] == .string("auto") && pinObj(out)["landed"] == .bool(true), "\(out)")
            #expect(try r.head() != before)
        }
    }

    @Test func fileChangedAfterPinAsks() async throws {
        try await withPinRig(land(strict)) { r in
            #expect(try await r.admin().ok)
            try r.commit("collie-work.json", land(loose), in: r.f.paddock)   // loosened after the pin
            try await r.makeAndar()
            let before = try r.head()
            try await expectAsk(r, await r.shepherd("andar.land"), [.autoNotPinned(changed: true)], before: before)
            let shown = pinObj(try await r.admin(["show": .bool(true)]))
            #expect(shown["pinned"] == .bool(true) && shown["matches"] == .bool(false), "\(shown)")
        }
    }

    /// rev-w5g's scenario: an agent commits the loose rule into the paddock (what `field land` brings to its HEAD), and a
    /// 400-file andar the loose rule allows must not land on its own.
    @Test func agentLooseRuleThroughFieldLandAsksFor400Files() async throws {
        try await withPinRig(land(strict)) { r in
            #expect(try await r.admin().ok)
            let field = r.f.repo.appendingPathComponent(".collie/paddocks/field-a")
            try FakeHome.git(["worktree", "add", "-q", "-b", "collie/field-a", field.path, "collie/p"], in: r.f.repo)
            try r.commit("collie-work.json", land(loose), in: field)
            try FakeHome.git(["merge", "-q", "--ff-only", "collie/field-a"], in: r.f.paddock)   // the field's commits on the paddock
            try await r.makeAndar(files: 400)
            let before = try r.head()
            try await expectAsk(r, await r.shepherd("andar.land"), [.autoNotPinned(changed: true)], before: before)
            #expect(r.curator.calls == 0)
        }
    }

    @Test func denyPathsDenyWithoutPin() async throws {
        let s = AndarDiffStats(entries: [.init(path: "secret/k", added: 1, deleted: 0, binary: false)])
        let input = LandPinInput(land: LandRules(auto: LandAuto(maxFiles: 5, maxLines: 100, denyPaths: ["secret/**"], allowPaths: andarFlowAllow)))
        #expect(AndarRisk.decide(stats: s, input: input, pin: nil) == .ask([.deniedPath("secret/k", "secret/**"), .autoNotPinned(changed: false)]))
        #expect(AndarRisk.decide(stats: s, input: input, pin: input.hash) == .ask([.deniedPath("secret/k", "secret/**")]))
        try await withPinRig(land(strict)) { r in   // and in the flow, with git
            try await r.makeAndar(files: 1) { _ in "secret/k.txt" }
            let before = try r.head()
            try await expectAsk(r, await r.shepherd("andar.land"), [.deniedPath("secret/k.txt", "secret/**"), .autoNotPinned(changed: false)], before: before)
        }
    }

    @Test func hashIsStable() throws {
        func h(_ a: LandAuto) -> String { LandPinInput(land: LandRules(auto: a)).hash }
        let a = h(LandAuto(maxFiles: 5, maxLines: 100, denyPaths: ["b/**", "A/**"]))
        #expect(a == h(LandAuto(maxFiles: 5, maxLines: 100, denyPaths: ["a/**", "B/**"])))
        #expect(a.count == 64 && a.allSatisfy(\.isHexDigit))
        #expect(a != h(LandAuto(maxFiles: 6, maxLines: 100, denyPaths: ["a/**", "b/**"])))
        #expect(a != h(LandAuto(maxFiles: 5, maxLines: 100, denyPaths: ["a/**"])))
        // the file's key order does not count either
        func parsed(_ auto: String) throws -> String? {
            let c = try ProjectWorkConfig.parse(Data(land(auto).utf8)).get().config
            return LandPinInput(c)?.hash
        }
        let x = try parsed(#"{"maxFiles":5,"maxLines":100,"denyPaths":["b/**","a/**"]}"#)
        let y = try parsed(#"{"denyPaths":["a/**","b/**"],"maxLines":100,"maxFiles":5}"#)
        #expect(x != nil && x == y)
    }

    @Test func terminalTokenIsUnauthorized() async throws {
        try await withPinRig(land(strict)) { r in
            let out = try await r.asTerminal("admin.paddock.auto-pin", ["paddock": .string(r.paddock.id.uuidString)])
            #expect(out.error?.code == .unauthorized, "\(out)")
            #expect(await r.pin == nil)
        }
    }

    @Test func clearDropsThePin() async throws {
        try await withPinRig(land(strict)) { r in
            #expect(try await r.admin().ok)
            #expect(await r.pin != nil)
            let out = try await r.admin(["clear": .bool(true)])
            #expect(pinObj(out)["pinned"] == .bool(false), "\(out)")
            #expect(await r.pin == nil)
            try await r.makeAndar()
            let before = try r.head()
            try await expectAsk(r, await r.shepherd("andar.land"), [.autoNotPinned(changed: false)], before: before)
        }
    }

    @Test func withoutRuleIsAnError() async throws {
        try await withPinRig(land("")) { r in
            let out = try await r.admin()
            #expect(!out.ok && out.error?.code == .invalidArgs && out.error?.message.contains("factory.land.auto") == true, "\(out)")
            #expect(await r.pin == nil)
        }
    }

    /// Only `admin.paddock.auto-pin` names the pin; a terminal's command with an `autoPin` arg does not set it.
    @Test func noTerminalCommandTouchesThePin() async throws {
        for c in Commands.all where !c.name.hasPrefix("admin.") {
            let text = ([c.name, c.summary] + c.params.flatMap { [$0.name, $0.help] }).joined(separator: " ").lowercased()
            #expect(!text.contains("autopin") && !text.contains("auto-pin"), "\(c.name)")
        }
        let spec = try #require(Commands.all.first { $0.name == "admin.paddock.auto-pin" })
        #expect(!spec.exposedToMCP)
        try await withPinRig(land(strict)) { r in
            let hash = JSONValue.string(LandPinInput(land: LandRules(auto: LandAuto(maxFiles: 5, maxLines: 100, denyPaths: ["secret/**"], allowPaths: andarFlowAllow)), smoke: "echo smoke").hash)
            for cmd in ["paddock.status", "harness.adopt"] {
                _ = try await r.asTerminal(cmd, ["name": .string("p"), "autoPin": hash, "auto-pin": hash, "paddock": .string(r.paddock.id.uuidString)])
            }
            #expect(await r.pin == nil)
        }
    }

    @Test func curatorNotCalledWhenNotPinned() async throws {
        try await withPinRig(land(strict, curator: true)) { r in
            try await r.makeAndar()
            let before = try r.head()
            try await expectAsk(r, await r.shepherd("andar.land"), [.autoNotPinned(changed: false)], before: before)
            #expect(r.curator.calls == 0)
            #expect(try await r.admin().ok)   // pinned: the curator judges again
            let out = await r.shepherd("andar.land")
            #expect(pinObj(out)["decision"] == .string("auto") && r.curator.calls == 1, "\(out)")
        }
    }

    @Test func messagesSayPinnedOrChanged() {
        #expect(AndarRisk.Reason.autoNotPinned(changed: false).message.contains("não foi fixada"))
        #expect(AndarRisk.Reason.autoNotPinned(changed: true).message.contains("mudou depois de fixada"))
    }
}
