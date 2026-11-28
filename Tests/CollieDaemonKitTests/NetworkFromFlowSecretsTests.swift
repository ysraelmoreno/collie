import Testing
import Foundation
import os
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n15: `rule-add --from` by a terminal, of a flow of a session that is not its own `term:`, keeps no secret (n19: only
/// the response's shape), never lands in its creator's `term:` file, and its card says where it came from.
/// Fakes only: proxies whose addon lines the test writes, a device that logs; nothing touches this Mac.
private final class FakeProxy: NetworkProxy, @unchecked Sendable {
    let port: Int
    let caCert: URL
    let upstreamCA = UpstreamCA(url: URL(fileURLWithPath: "/tmp/fake-up.pem"), mode: .system, certs: nil, reason: nil)
    let lines: AsyncStream<String>
    private let cont: AsyncStream<String>.Continuation
    init(port: Int, ca: URL) { self.port = port; caCert = ca; (lines, cont) = AsyncStream.makeStream(of: String.self) }
    func consumed(_ line: String) {}
    var dropped: Int { 0 }
    var exited: Int32? { nil }
    func send(_ line: String) { cont.yield(line) }
    func restart() async throws(ProtocolError) -> any NetworkProxy { FakeProxy(port: port, ca: caCert) }
    func stop() { cont.finish() }
}

private final class Proxies: @unchecked Sendable {
    let ca = URL(fileURLWithPath: "/tmp/collie-n15-ca-\(UUID().uuidString.prefix(8)).pem")
    private let state = OSAllocatedUnfairLock(initialState: (next: 43000, by: [String: FakeProxy]()))
    func start(_ target: String) -> FakeProxy {
        if !FileManager.default.fileExists(atPath: ca.path) { FileManager.default.createFile(atPath: ca.path, contents: Data("FAKE".utf8)) }
        return state.withLock { s in s.next += 1; let p = FakeProxy(port: s.next, ca: ca); s.by[target] = p; return p }
    }
    subscript(_ target: String) -> FakeProxy? { state.withLock { $0.by[target] } }
}

private struct LogDevice: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        .init(sdk: 37, hash: "c8750f0d", system: "mounted", user: "added", previousProxy: "null", restartSuggested: [])
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
}

private extension CommandRouter {
    func n15Insert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func n15Panel(leashedTo t: UUID) {
        let p = Panel(id: UUID(), name: "Rede", pluginId: "network", placement: .canvas, state: [:])
        ws.panels.append(p)
        ws.connections.append(Connection(a: t, b: p.id))
    }
}

private func settle(_ what: String, within: Duration = .seconds(10), _ cond: () async -> Bool) async -> Bool {
    let end = ContinuousClock.now + within
    while ContinuousClock.now < end {
        if await cond() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    let ok = await cond()
    if !ok { Issue.record("timed out after \(within) waiting for: \(what)") }
    return ok
}

private func request(_ id: String) -> String {
    #"{"type":"request","id":"\#(id)","ts":1730000000.1,"method":"GET","url":"https://api.example.com/me","httpVersion":"HTTP/1.1","headers":[],"body":null,"tls":null}"#
}
/// A real session's response: Set-Cookie, Authorization, X-Api-Key, X-Auth-Token and a JSON body with tokens.
private func response(_ id: String, secret: String) -> String {
    let body = #"{"access_token":"\#(secret)-tok","user":{"name":"ana","password":"\#(secret)-pw"},"items":[{"apiKey":"\#(secret)-key"}]}"#
    let b64 = Data(body.utf8).base64EncodedString()
    return #"{"type":"response","id":"\#(id)","ts":1730000000.3,"status":200,"headers":[{"name":"Set-Cookie","value":"sid=\#(secret)-cookie"},{"name":"Authorization","value":"Bearer \#(secret)-auth"},{"name":"X-Api-Key","value":"\#(secret)-xkey"},{"name":"X-Auth-Token","value":"\#(secret)-xtok"},{"name":"Content-Type","value":"application/json"}],"body":{"size":\#(body.utf8.count),"truncated":false,"contentEncoding":null,"data":"\#(b64)"}}"#
}

@Suite(.serialized) struct NetworkFromFlowSecretsTests {
    typealias Agent = (id: UUID, token: String, term: String)
    static let emu = "emulator-5554"

    /// Agent A (`--net`, a panel), the emulator attached by the owner: flow `fe1` on the emulator, `fa1` on `term:A`.
    private func withRig(_ body: (Daemon, Paths, Agent) async throws -> Void) async throws {
        let proxies = Proxies()
        let d0 = URL(fileURLWithPath: "/tmp/collie-n15-rules-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: d0) }
        try await withDaemon(configure: { c in
            c.networkService = { emit in
                NetworkService(pollInterval: .seconds(3600), rules: RuleStore(file: d0.appendingPathComponent("all.json"), active: d0.appendingPathComponent("run/rules.json")),
                               startProxy: { t throws(ProtocolError) in proxies.start(t) }, device: { LogDevice() },
                               onlineEmulators: { [Self.emu] }, emit: emit)
            }
            c.ruleCardWait = 1
        }) { d, p in
            var rec = TerminalRecord(id: UUID(), name: "A", preset: .shell, command: nil, cwd: "/tmp", isShepherd: true)
            rec.net = true
            await d.router.n15Insert(rec)
            _ = try await d.router.network.terminalEnv(rec.id, ca: nil)
            await d.router.n15Panel(leashedTo: rec.id)
            let a: Agent = (rec.id, await d.router.auth.issue(for: rec.id), NetTarget.terminal(rec.id).id)
            _ = try await admin(d, p, "network.attach", ["serial": .string(Self.emu)])
            proxies[Self.emu]?.send(request("fe1")); proxies[Self.emu]?.send(response("fe1", secret: "emu"))
            proxies[a.term]?.send(request("fa1")); proxies[a.term]?.send(response("fa1", secret: "own"))
            #expect(await settle("both flows stored") {
                let e = try? await d.router.network.get(Self.emu, id: "fe1"), o = try? await d.router.network.get(a.term, id: "fa1")
                return e != nil && o != nil
            })
            try await body(d, p, a)
        }
    }

    private func call(_ p: Paths, _ a: Agent, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "t", terminalId: a.id.uuidString, token: a.token, command: cmd, args: args, cwd: "/tmp"), timeoutSeconds: 30)
    }

    private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
    }

    private func added(_ r: Response) -> String? {
        if case .object(let o)? = r.result, case .string(let id)? = o["id"] { id } else { nil }
    }

    private func text(_ rule: MapRule) -> String {
        String(decoding: (try? JSONEncoder().encode(rule)) ?? Data(), as: UTF8.self) + String(decoding: rule.body ?? Data(), as: UTF8.self)
    }

    private func ids(_ file: Data) -> [String] {
        struct F: Decodable { var rules: [MapRule] }
        return ((try? JSONDecoder().decode(F.self, from: file))?.rules ?? []).map(\.id)
    }

    @Test func anAgentCopyingTheEmulatorsFlowStoresNoSecretInTheClear() async throws {
        try await withRig { d, p, a in
            let r = try await call(p, a, "network.rule-add", ["from": "fe1", "serial": .string(Self.emu), "disabled": true])
            guard let id = added(r) else { Issue.record("\(r)"); return }
            let rule = try await d.router.network.rules.rule(id)
            let all = text(rule)
            for s in ["emu-cookie", "emu-auth", "emu-xkey", "emu-xtok", "emu-tok", "emu-pw", "emu-key"] { #expect(!all.contains(s), "\(s) in \(all)") }
            #expect(rule.copiedFrom == Self.emu && rule.creator == a.id && rule.target == nil)
            let body = try JSONSerialization.jsonObject(with: rule.body ?? Data()) as? [String: Any]
            #expect((body?["user"] as? [String: Any])?["name"] as? String == "<omitido>")   // n19: the shape kept, no value
            // its own rule-list does not see them either, nor does the owner (stored masked)
            let mine = String(decoding: try JSONEncoder().encode(try await call(p, a, "network.rule-list").result), as: UTF8.self)
            #expect(mine.contains(id) && !mine.contains("emu-") && mine.contains(Self.emu))
            let app = String(decoding: try JSONEncoder().encode(try await admin(d, p, "network.rule-list").result), as: UTF8.self)
            #expect(!app.contains("emu-cookie"))
        }
    }

    @Test func onceEnabledItStaysOutOfTheCreatorsTermFileButAppliesOnTheEmulator() async throws {
        try await withRig { d, p, a in
            guard let id = added(try await call(p, a, "network.rule-add", ["from": "fe1", "serial": .string(Self.emu), "disabled": true])) else { Issue.record("not added"); return }
            #expect(try await admin(d, p, "network.rule-enable", ["id": .string(id)]).error == nil)
            let rules = await d.router.network.rules.all()
            #expect(rules.first { $0.id == id }?.enabled == true)
            #expect(!ids(MapRule.activeFile(rules, target: a.term)).contains(id))
            #expect(ids(MapRule.activeFile(rules)).contains(id))   // the shared file the emulator's addon reads
            let file = await d.router.network.rules.active(for: a.term)
            #expect(!ids((try? Data(contentsOf: file)) ?? Data()).contains(id))
        }
    }

    @Test func copyingItsOwnTermFlowIsUnmaskedAndLandsInItsTermFile() async throws {
        try await withRig { d, p, a in
            let r = try await call(p, a, "network.rule-add", ["from": "fa1", "target": .string(a.term)])
            guard let id = added(r) else { Issue.record("\(r)"); return }
            let rule = try await d.router.network.rules.rule(id)
            #expect(rule.copiedFrom == nil && text(rule).contains("own-cookie") && text(rule).contains("own-tok"))
            let rules = await d.router.network.rules.all()
            #expect(rule.enabled && ids(MapRule.activeFile(rules, target: a.term)).contains(id))
        }
    }

    @Test func theOwnerCopyingAnotherTargetIsUnmasked() async throws {
        try await withRig { d, p, _ in
            let r = try await admin(d, p, "network.rule-add", ["from": "fe1", "serial": .string(Self.emu), "disabled": true])
            guard let id = added(r) else { Issue.record("\(r)"); return }
            let rule = try await d.router.network.rules.rule(id)
            #expect(rule.copiedFrom == nil && text(rule).contains("emu-cookie") && text(rule).contains("emu-pw"))
        }
    }

    @Test func theCardNamesTheOriginAndTheMask() async throws {
        try await withRig { d, p, a in
            guard let id = added(try await call(p, a, "network.rule-add", ["from": "fe1", "serial": .string(Self.emu), "disabled": true])) else { Issue.record("not added"); return }
            let card = CommandRouter.cardText(try await d.router.network.rules.rule(id))
            #expect(card.contains(Self.emu) && (card.contains("só a forma") || card.contains("shape only")), "\(card)")
            #expect(card.contains("copiada de") || card.contains("copied from"), "\(card)")
        }
    }

    @Test func aRuleWithoutFromKeepsItsCardText() {
        let r = MapRule(id: "r1", name: nil, enabled: false, match: .init(method: "GET", host: "api.example.com", path: "/me"),
                        action: .local(status: 200, headers: [], bodyB64: Data("x".utf8).base64EncodedString()))
        #expect(CommandRouter.cardText(r) == CommandRouter.plainCardText(r))
        #expect(!CommandRouter.cardText(r).contains("copi"))
        var copied = r; copied.copiedFrom = "emulator-5554"
        // n20: a body "x" is a real value, not a shape: the card says so; only a shape earns "só a forma"
        #expect(CommandRouter.cardText(copied).contains(NetworkService.realCopiedNote("emulator-5554")))
        copied.action = .local(status: 200, headers: [], bodyB64: nil)
        #expect(CommandRouter.cardText(copied).contains(NetworkService.copiedNote("emulator-5554")))
    }

    @Test func anOldRuleJSONWithoutTheNewFieldDecodesTheSame() throws {
        let old = #"{"id":"ab12cd","enabled":true,"match":{"host":"h.com","query":{}},"action":{"drop":{}},"delayMs":0,"creator":"5E5D7C35-27D9-4B6A-9C1E-6D7B3B2C1A00"}"#
        let r = try JSONDecoder().decode(MapRule.self, from: Data(old.utf8))
        #expect(r.copiedFrom == nil && r.id == "ab12cd" && r.creator != nil && r.action == .drop)
        let again = try JSONDecoder().decode(MapRule.self, from: try JSONEncoder().encode(r))
        let encoded = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        #expect(again == r && !encoded.contains("copiedFrom"))
        let term = "term:" + r.creator!.uuidString
        #expect(ids(MapRule.activeFile([r], target: term)) == ["ab12cd"])   // an untargeted rule by an agent: in its term: as before
    }

    @Test func textBodiesAndBinaryBodiesAreDropped() {
        #expect(NetworkService.shapeOnly(Data("a=1&session_id=s3cr3t&jwt=eyJhbGciOi.eyJzdWIi.sig&x=2".utf8)).isEmpty)
        #expect(NetworkService.shapeOnly(Data([0xff, 0xfe, 0x00, 0x81])).isEmpty)
        #expect(NetworkService.isSecretHeader("X-Api-Key") && NetworkService.isSecretHeader("x-auth-token") && !NetworkService.isSecretHeader("Content-Type"))
    }
}
