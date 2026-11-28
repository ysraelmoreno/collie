import Testing
import Foundation
import os
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n3: Collie terminals as capture targets (`term:<id>`, `summon --net`), their own network commands and owned rules.
/// No mitmdump, adb nor network: a fake proxy per session, whose addon lines the test writes.
private final class TermProxy: NetworkProxy, @unchecked Sendable {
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
    func restart() async throws(ProtocolError) -> any NetworkProxy { TermProxy(port: port, ca: caCert) }
    func stop() { cont.finish() }
}

/// Fake proxies by target; each writes a CA file of its own so a copy can be checked.
private final class Proxies: @unchecked Sendable {
    let dir = URL(fileURLWithPath: "/tmp/collie-netterm-\(UUID().uuidString.prefix(8))")
    private let state = OSAllocatedUnfairLock(initialState: (next: 41000, by: [String: TermProxy]()))
    func start(_ target: String) -> TermProxy {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ca = dir.appendingPathComponent("\(UUID().uuidString.prefix(6)).pem")
        FileManager.default.createFile(atPath: ca.path, contents: Data("-----BEGIN CERTIFICATE-----\nFAKE\n".utf8))
        return state.withLock { s in s.next += 1; let p = TermProxy(port: s.next, ca: ca); s.by[target] = p; return p }
    }
    subscript(_ target: String) -> TermProxy? { state.withLock { $0.by[target] } }
    var count: Int { state.withLock { $0.by.count } }
}

private struct NoDevice: NetworkDevice {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        calls.withLock { $0 += 1 }
        return .init(sdk: 37, hash: "c8750f0d", system: "mounted", user: "added", previousProxy: "null", restartSuggested: [])
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { calls.withLock { $0 += 1 }; return [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
}

private func tmpRules() -> RuleStore {
    let d = URL(fileURLWithPath: "/tmp/collie-netterm-rules-\(UUID().uuidString.prefix(8))")
    return RuleStore(file: d.appendingPathComponent("all.json"), active: d.appendingPathComponent("run/rules.json"))
}

private func service(_ proxies: Proxies, rules: RuleStore = tmpRules(), device: NoDevice = NoDevice()) -> NetworkService {
    NetworkService(pollInterval: .seconds(3600), rules: rules, startProxy: { t throws(ProtocolError) in proxies.start(t) },
                   device: { device }, onlineEmulators: { [] }, emit: { _, _, _ in })
}

private func rule(_ id: String, owner: UUID? = nil, target: String? = nil, enabled: Bool = true) -> MapRule {
    MapRule(id: id, name: nil, enabled: enabled, match: .init(host: "api.example.com"), action: .local(status: 500, headers: [], bodyB64: nil),
            owner: owner, target: target)
}

private func activeRules(_ url: URL) throws -> [[String: Any]] {
    let o = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    return o?["rules"] as? [[String: Any]] ?? []
}

private let secretRequest = #"{"type":"request","id":"f1","ts":1730000000.1,"method":"GET","url":"https://api.example.com/me","httpVersion":"HTTP/1.1","headers":[{"name":"Authorization","value":"Bearer s3cret"},{"name":"Cookie","value":"sid=abc"},{"name":"Accept","value":"*/*"}],"body":null,"tls":{"sni":"api.example.com","alpn":"http/1.1"}}"#

private extension CommandRouter {
    func ntInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func ntRecord(_ id: UUID) -> TerminalRecord? { ws.terminals.first { $0.id == id } }
}

/// Yields until `cond` holds (actor hops only: no clock).
private func settle(_ cond: () async -> Bool) async -> Bool {
    for _ in 0..<20_000 { if await cond() { return true }; await Task.yield() }
    return await cond()
}

@Suite(.serialized) struct NetworkTerminalTests {
    // MARK: environment

    @Test func netEnvironmentHasEveryProxyVariableAndTheCA() {
        let ca = URL(fileURLWithPath: "/x/ca.pem")
        let e = NetworkService.proxyEnv(port: 41234, ca: ca)
        for k in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] { #expect(e[k] == "http://127.0.0.1:41234", "\(k)") }
        #expect(e["NO_PROXY"] == "localhost,127.0.0.1,::1" && e["no_proxy"] == "localhost,127.0.0.1,::1")
        for k in ["SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "GIT_SSL_CAINFO"] { #expect(e[k] == ca.path, "\(k)") }
    }

    @Test func terminalEnvStartsItsOwnSessionAndHandsTheCAOver() async throws {
        let proxies = Proxies(), s = service(proxies), id = UUID(), t = "term:" + id.uuidString
        let dest = proxies.dir.appendingPathComponent("files/collie-network-ca.pem")
        let e = try await s.terminalEnv(id, ca: dest)
        let p = try #require(proxies[t])
        #expect(e["HTTPS_PROXY"] == "http://127.0.0.1:\(p.port)" && e["SSL_CERT_FILE"] == dest.path)
        #expect(try Data(contentsOf: dest) == Data(contentsOf: p.caCert))   // the terminal reads a copy in its own files/
        guard case .object(let o) = await s.status(t) else { Issue.record("status"); return }
        #expect(o["attached"] == .bool(true) && o["target"] == .string(t) && o["coverage"] == .string("environment"))
        // idempotent: the same session, one proxy
        #expect(try await s.terminalEnv(id, ca: dest)["HTTPS_PROXY"] == e["HTTPS_PROXY"] && proxies.count == 1)
        await s.stop()
    }

    @Test func withoutNetTheLaunchEnvironmentIsExactlyTheSame() async throws {
        try await withDaemon { d, _ in
            let rec = TerminalRecord(id: UUID(), name: "plain", preset: .shell, command: nil, cwd: "/tmp", isShepherd: false)
            let before = try await d.router.launchSpec(rec, token: "tok", user: [:]).environment
            #expect(try await d.router.launchSpec(rec, token: "tok", user: [:], net: [:]).environment == before)
            let net = NetworkService.proxyEnv(port: 1, ca: URL(fileURLWithPath: "/ca.pem"))
            let with = try await d.router.launchSpec(rec, token: "tok", user: [:], net: net).environment
            #expect(with == before.merging(net) { _, n in n })   // the same builder, the variables added and nothing else
        }
    }

    @Test func stopNeverTouchesADeviceForATerminal() async throws {
        let proxies = Proxies(), dev = NoDevice(), s = service(proxies, device: dev)
        _ = try await s.terminalEnv(UUID(), ca: nil)
        await s.stop()
        #expect(dev.calls.withLock { $0 } == 0 && proxies.count == 1)
    }

    // MARK: rules

    @Test func ownRuleReachesOnlyItsOwnSessionFile() async throws {
        let rules = tmpRules(), a = UUID(), ta = "term:" + a.uuidString
        _ = try await rules.add(rule("glob1"))
        _ = try await rules.add(rule("mine01", owner: a, target: ta))
        // the addon (any fake reading the file) of A's session sees A's rule and the untargeted one; the shared file only the latter
        #expect(try activeRules(await rules.active(for: ta)).compactMap { $0["id"] as? String } == ["glob1", "mine01"])
        #expect(try activeRules(rules.active).compactMap { $0["id"] as? String } == ["glob1"])
        #expect(await rules.active(for: "emulator-5554") == rules.active)
        #expect(try activeRules(await rules.active(for: "term:" + UUID().uuidString)).compactMap { $0["id"] as? String } == ["glob1"])
    }

    @Test func atMostTwentyRulesPerTerminal() async throws {
        let rules = tmpRules(), a = UUID(), b = UUID()
        for i in 0..<MapRule.maxRulesPerTerminal { _ = try await rules.add(rule("a\(i)", owner: a, target: "term:" + a.uuidString)) }
        do { _ = try await rules.add(rule("a99", owner: a)); Issue.record("21st accepted") } catch { #expect(error.code == .invalidArgs) }
        _ = try await rules.add(rule("b0", owner: b))   // another terminal's ceiling is its own
        _ = try await rules.add(rule("g0"))
        #expect(await rules.all().count == 22)
    }

    @Test func ownedRulesDieWithTheDaemonAndUnknownFieldsDoNotBreakTheFile() async throws {
        let d = URL(fileURLWithPath: "/tmp/collie-netterm-rules-\(UUID().uuidString.prefix(8))")
        let file = d.appendingPathComponent("all.json")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let json = #"[{"id":"old001","enabled":true,"match":{},"action":{"drop":{}},"delayMs":0},"# +
            #"{"id":"own001","enabled":true,"match":{},"action":{"drop":{}},"delayMs":0,"owner":"\#(UUID().uuidString)","target":"term:x"},"# +
            #"{"id":"new001","enabled":true,"match":{},"action":{"drop":{}},"delayMs":0,"owner":"not-a-uuid","target":"watch:9"}]"#
        try Data(json.utf8).write(to: file)
        let rules = RuleStore(file: file, active: d.appendingPathComponent("run/rules.json"))
        let all = await rules.all()
        #expect(all.map(\.id) == ["old001", "new001"])   // a terminal's rule never outlives it; a bad owner reads as none
        #expect(all.allSatisfy { !$0.enabled } && all[1].target == "watch:9")
    }

    @Test func closingTheTerminalClosesItsSessionAndDeletesItsRules() async throws {
        let proxies = Proxies(), rules = tmpRules(), s = service(proxies, rules: rules), a = UUID(), b = UUID()
        _ = try await s.terminalEnv(a, ca: nil); _ = try await s.terminalEnv(b, ca: nil)
        _ = try await rules.add(rule("ra", owner: a, target: "term:" + a.uuidString))
        _ = try await rules.add(rule("rb", owner: b, target: "term:" + b.uuidString))
        let fileA = await rules.active(for: "term:" + a.uuidString)
        await s.terminalGone(a)
        #expect(await s.attached == ["term:" + b.uuidString])
        let left = await rules.all()
        #expect(left.map(\.id) == ["rb"] && !FileManager.default.fileExists(atPath: fileA.path))
        await s.stop()
    }

    // MARK: secrets

    @Test func maskedHidesAuthorizationAndCookieOnly() throws {
        let line = try #require(FlowEvent.decode(line: secretRequest))
        var store = FlowStore(capacity: 10, serial: nil, target: "term:x")
        _ = store.apply(line)
        let f = NetworkService.masked(try #require(store.flow("f1")))
        #expect(f.reqHeaders.map(\.value) == [NetworkService.maskedValue, NetworkService.maskedValue, "*/*"])
    }

    // MARK: records and orientation

    @Test func terminalRecordNetIsOptionalAndLenient() throws {
        let rec = TerminalRecord(id: UUID(), name: "a", preset: .shell, command: nil, cwd: "/tmp", isShepherd: false)
        var o = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(rec)) as? [String: Any])
        #expect(o["net"] == nil)   // old records and new ones without --net read and write the same
        o["net"] = "yes-from-a-newer-build"
        #expect(try JSONDecoder().decode(TerminalRecord.self, from: JSONSerialization.data(withJSONObject: o)).net == nil)
        var on = rec; on.net = true
        #expect(try JSONDecoder().decode(TerminalRecord.self, from: JSONEncoder().encode(on)).net == true)
    }

    @Test func orientationTeachesMockingOnlyWithNet() {
        let off = CollieOrientation.text(terminal: "a", isShepherd: false, paddock: nil, peers: [], panels: [])
        let on = CollieOrientation.text(terminal: "a", isShepherd: false, paddock: nil, peers: [], panels: [], net: true)
        #expect(!off.contains("network rule-add") && on.contains("collie network rule-add"))
    }

    // MARK: the agent's commands (daemon)

    private func rig(_ body: (Daemon, Paths, Proxies) async throws -> Void, cardWait: Double = 1) async throws {
        let proxies = Proxies()
        try await withDaemon(configure: { $0.networkProxy = { t throws(ProtocolError) in proxies.start(t) }; $0.ruleCardWait = cardWait }) { d, p in
            try await body(d, p, proxies)
        }
    }

    /// A terminal record (no process) with a token, optionally with its `term:` session up.
    private func agent(_ d: Daemon, _ name: String, net: Bool) async throws -> (id: UUID, token: String) {
        var rec = TerminalRecord(id: UUID(), name: name, preset: .shell, command: nil, cwd: "/tmp", isShepherd: true)
        rec.net = net ? true : nil
        await d.router.ntInsert(rec)
        if net { _ = try await d.router.network.terminalEnv(rec.id, ca: nil) }
        return (rec.id, await d.router.auth.issue(for: rec.id))
    }

    private func call(_ p: Paths, _ a: (id: UUID, token: String), _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "t", terminalId: a.id.uuidString, token: a.token, command: cmd, args: args, cwd: "/tmp"), timeoutSeconds: 30)
    }

    private func ids(_ r: Response) -> [String] {
        guard case .array(let a)? = r.result else { return [] }
        return a.compactMap { if case .object(let o) = $0, case .string(let id)? = o["id"] { id } else { nil } }
    }

    @Test func agentCommandWithoutNetIsAClearError() async throws {
        try await rig { d, p, _ in
            let a = try await agent(d, "plain", net: false)
            let r = try await call(p, a, "network.list")   // no panel, no --net: today's leash, and it names --net
            #expect(r.error?.code == .notFound && (r.error?.message.contains("--net") ?? false), "\(r)")
            let own = try await call(p, a, "network.list", ["target": .string("term:" + a.id.uuidString)])
            #expect(own.error?.code == .unavailable && (own.error?.message.contains("--net") ?? false), "\(own)")
            let st = try await call(p, a, "network.status", ["target": .string("term:" + a.id.uuidString)])
            #expect(st.result.flatMap { if case .object(let o) = $0 { o["attached"] } else { nil } } == .bool(false), "\(st)")
        }
    }

    @Test func ownRuleIsBornOnWithNoPanelNorCard() async throws {
        try await rig { d, p, _ in
            let a = try await agent(d, "api", net: true)
            let r = try await call(p, a, "network.rule-add", ["host": "api.example.com", "status": 500])
            guard case .object(let o)? = r.result else { Issue.record("\(r)"); return }
            #expect(o["enabled"] == .bool(true) && o["target"] == .string("term:" + a.id.uuidString) && o["owner"] == .string(a.id.uuidString))
            let rules = d.router.network.rules
            let file = await rules.active(for: "term:" + a.id.uuidString)
            #expect(try activeRules(file).count == 1 && activeRules(rules.active).isEmpty)
        }
    }

    @Test func emulatorRuleFromATerminalIsStillBornOff() async throws {
        try await rig { d, p, _ in
            // a live Shepherd (as NetworkRuleApprovalTests) with a network panel leashed to it
            let r0 = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                args: ["name": "M", "preset": "shell", "cwd": "/tmp", "shepherd": true]), timeoutSeconds: 60)
            guard case .object(let o)? = r0.result, case .string(let id)? = o["id"] else { Issue.record("\(r0)"); return }
            let a = (id: try terminalUUID(id), token: try await tokenOf(d, id))
            let opened = try await call(p, a, "panel.open", ["plugin": "network"])
            #expect(opened.ok, "\(opened)")
            // with a panel and no target: today's rule, born off and refused without the user's card (cardWait 1 s)
            let r = try await call(p, a, "network.rule-add", ["host": "api.example.com", "status": 500])
            #expect(r.error?.code == .unauthorized, "\(r)")
            let all = await d.router.network.rules.all()
            #expect(all.count == 1 && all[0].enabled == false && all[0].owner == nil)
        }
    }

    @Test func agentANeverSeesNorTouchesAgentBsFlowsAndRules() async throws {
        try await rig { d, p, proxies in
            let a = try await agent(d, "a", net: true), b = try await agent(d, "b", net: true)
            let ta = "term:" + a.id.uuidString
            let ra = try await call(p, a, "network.rule-add", ["host": "a.example.com", "status": 500])
            guard case .object(let o)? = ra.result, case .string(let rid)? = o["id"] else { Issue.record("\(ra)"); return }
            _ = try await call(p, b, "network.rule-add", ["host": "b.example.com", "status": 404])
            proxies[ta]?.send(secretRequest)
            #expect(await settle { (try? await d.router.network.list(ta)).map { if case .array(let x) = $0 { !x.isEmpty } else { false } } ?? false })
            #expect(ids(try await call(p, a, "network.list")) == ["f1"])
            #expect(ids(try await call(p, b, "network.list")).isEmpty)
            #expect(try await call(p, b, "network.list", ["target": .string(ta)]).error?.code == .unauthorized)
            #expect(try await call(p, b, "network.get", ["id": "f1", "target": .string(ta)]).error?.code == .unauthorized)
            #expect(try await call(p, b, "network.clear", ["target": .string(ta)]).error?.code == .unauthorized)
            #expect(ids(try await call(p, a, "network.rule-list")) == [rid])
            #expect(!ids(try await call(p, b, "network.rule-list")).contains(rid))
            for cmd in ["network.rule-remove", "network.rule-disable", "network.rule-enable"] {
                #expect(try await call(p, b, cmd, ["id": .string(rid)]).error?.code == .notFound, "\(cmd)")
            }
            #expect(try await call(p, b, "network.rule-clear").ok)
            let left = await d.router.network.rules.all()
            #expect(left.map(\.id) == [rid] && left[0].enabled)   // B cleared only its own
        }
    }

    @Test func revealIsOnlyForTheOwnerOfTheTerm() async throws {
        try await rig { d, p, proxies in
            let a = try await agent(d, "a", net: true)
            let ta = "term:" + a.id.uuidString
            proxies[ta]?.send(secretRequest)
            #expect(await settle { (try? await d.router.network.get(ta, id: "f1")) != nil })
            func auth(_ r: Response) -> String? {
                guard case .object(let o)? = r.result, case .array(let hs)? = o["reqHeaders"] else { return nil }
                return hs.compactMap { if case .object(let h) = $0, h["name"] == .string("Authorization"), case .string(let v)? = h["value"] { v } else { nil } }.first
            }
            #expect(auth(try await call(p, a, "network.get", ["id": "f1"])) == NetworkService.maskedValue)
            #expect(auth(try await call(p, a, "network.get", ["id": "f1", "reveal": true])) == "Bearer s3cret")
            guard case .object(let c)? = try await call(p, a, "network.curl", ["id": "f1"]).result, case .string(let curl)? = c["curl"] else { Issue.record("curl"); return }
            #expect(!curl.contains("s3cret") && !curl.contains("sid=abc"))
            let app = try await send(p, Request(id: "a", token: d.adminToken, command: "network.get", args: ["id": "f1", "target": .string(ta)]))
            #expect(auth(app) == "Bearer s3cret")   // the app's panel as before
        }
    }

    @Test func runningTerminalIsRefusedAndNeverRestarted() async throws {
        try await rig { d, p, _ in
            let (id, r) = try await spawn(d, p, "live")
            #expect(r.ok, "\(r)")
            let u = try terminalUUID(id)
            let before = try await liveProcess(d, u)
            let res = try await send(p, Request(id: "a", token: d.adminToken, command: "network.attach", args: ["target": .string("term:" + id)]))
            #expect(res.error?.code == .unavailable && (res.error?.message.contains("--net") ?? false), "\(res)")
            #expect(await d.process(u).map(ObjectIdentifier.init) == ObjectIdentifier(before) && before.isRunning)
            let rec = await d.router.ntRecord(u), attached = await d.router.network.attached
            #expect(rec?.net == nil && attached.isEmpty)
            // a terminal that is not running yet is marked: it starts with the proxy
            let idle = try await agent(d, "idle", net: false)
            let ok = try await send(p, Request(id: "a", token: d.adminToken, command: "network.attach", args: ["target": .string("term:" + idle.id.uuidString)]))
            let marked = await d.router.ntRecord(idle.id)?.net
            #expect(ok.ok && marked == true, "\(ok)")
        }
    }

    @Test func removingTheTerminalClosesItsSessionAndItsRules() async throws {
        try await rig { d, p, _ in
            let a = try await agent(d, "a", net: true)
            #expect(try await call(p, a, "network.rule-add", ["host": "a.example.com"]).ok)
            try await d.router.remove(try #require(await d.router.ntRecord(a.id)))
            let attached = await d.router.network.attached, left = await d.router.network.rules.all()
            #expect(attached.isEmpty && left.isEmpty)
        }
    }
}
