import Testing
import Foundation
import os
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n9: per-terminal isolation of the network (majors 1 to 3 of rev-net/rev-host). A terminal never falls on another
/// terminal's `term:` without `--target`, `term:` flows never reach a panel's event ring, and closing the last network
/// panel stops only what a panel holds up (emulators, simulators), never a `term:` nor `host`.
/// Fakes only: proxies whose addon lines the test writes, devices that log, a fake Mac for `host`; nothing touches this Mac.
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
    let ca = URL(fileURLWithPath: "/tmp/collie-netfix-ca-\(UUID().uuidString.prefix(8)).pem")
    private let state = OSAllocatedUnfairLock(initialState: (next: 42000, by: [String: FakeProxy]()))
    func start(_ target: String) -> FakeProxy {
        if !FileManager.default.fileExists(atPath: ca.path) { FileManager.default.createFile(atPath: ca.path, contents: Data("FAKE".utf8)) }
        return state.withLock { s in s.next += 1; let p = FakeProxy(port: s.next, ca: ca); s.by[target] = p; return p }
    }
    subscript(_ target: String) -> FakeProxy? { state.withLock { $0.by[target] } }
}

/// An emulator's or a simulator's device side: it logs, never runs adb, simctl nor networksetup.
private final class LogDevice: NetworkDevice, @unchecked Sendable {
    let log = OSAllocatedUnfairLock(initialState: [String]())
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        log.withLock { $0.append("attach " + serial) }
        return .init(sdk: 37, hash: "c8750f0d", system: "mounted", user: "added", previousProxy: "null", restartSuggested: [])
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { log.withLock { $0.append("detach " + serial) }; return [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
    var detached: [String] { log.withLock { $0.filter { $0.hasPrefix("detach ") } } }
}

/// A fake Mac for `host`: `networksetup` from a dictionary, `security` trusts the CA; every call logged.
private final class FakeMac: @unchecked Sendable {
    let state = OSAllocatedUnfairLock(initialState: (web: [String: String](), log: [String]()))
    let stage = FileManager.default.temporaryDirectory.appendingPathComponent("collie-netfix-\(UUID().uuidString)/host-stage.json")
    var log: [String] { state.withLock { $0.log } }
    var host: HostNetworkSetup {
        HostNetworkSetup(
            proxy: SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in self.networksetup(a) },
                                         simctl: { _ throws(ProtocolError) in throw ProtocolError(code: .internal, message: "simctl used") },
                                         stage: stage),
            security: { a throws(ProtocolError) in self.state.withLock { $0.log.append("security " + a[0]) }; return "ok" },
            keychain: URL(fileURLWithPath: "/Users/me/Library/Keychains/login.keychain-db"), ca: URL(fileURLWithPath: "/tmp/collie-netfix-host-ca.pem"))
    }
    private func networksetup(_ a: [String]) -> String {
        state.withLock { s in
            s.log.append("ns " + a.joined(separator: " "))
            switch a[0] {
            case "-listallnetworkservices": return "An asterisk (*) denotes that a network service is disabled.\nWi-Fi"
            case "-getinfo": return "IP address: 192.168.1.5\n"
            case "-getwebproxy", "-getsecurewebproxy": return s.web[a[0] + a[1]] ?? "Enabled: No\nServer: \nPort: 0\n"
            case "-setwebproxy", "-setsecurewebproxy":
                s.web[a[0].replacingOccurrences(of: "-set", with: "-get") + a[1]] = "Enabled: Yes\nServer: \(a[2])\nPort: \(a[3])\n"; return ""
            default: return ""
            }
        }
    }
}

private struct Rig {
    let proxies = Proxies(), emu = LogDevice(), sim = LogDevice(), mac = FakeMac()
    func service(_ emit: @escaping @Sendable (String, String, JSONValue) async -> Void) -> NetworkService {
        let proxies = proxies, emu = emu
        let d = URL(fileURLWithPath: "/tmp/collie-netfix-rules-\(UUID().uuidString.prefix(8))")
        return NetworkService(pollInterval: .seconds(3600), rules: RuleStore(file: d.appendingPathComponent("all.json"), active: d.appendingPathComponent("run/rules.json")),
                              startProxy: { t throws(ProtocolError) in proxies.start(t) }, device: { emu }, onlineEmulators: { ["emulator-5554"] },
                              simulatorDevice: sim, hostDevice: mac.host,
                              startHostProxy: { _ throws(ProtocolError) in proxies.start(NetTarget.host.id) }, emit: emit)
    }
}

private extension CommandRouter {
    func rfInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func rfPanel(leashedTo t: UUID?) -> Panel {
        let p = Panel(id: UUID(), name: "Rede", pluginId: "network", placement: .canvas, state: [:])
        ws.panels.append(p)
        if let t { ws.connections.append(Connection(a: t, b: p.id)) }
        return p
    }
    func rfRing(_ p: UUID) -> [PanelEvent] { panelEvents[p] ?? [] }
}

/// Waits for an observable condition, with a deadline and a message (never a fixed number of yields).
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

private func request(_ id: String, host: String) -> String {
    #"{"type":"request","id":"\#(id)","ts":1730000000.1,"method":"GET","url":"https://\#(host)/me","httpVersion":"HTTP/1.1","headers":[{"name":"Authorization","value":"Bearer s3cret"}],"body":null,"tls":null}"#
}
private func response(_ id: String) -> String {
    #"{"type":"response","id":"\#(id)","ts":1730000000.3,"status":200,"headers":[{"name":"Set-Cookie","value":"sid=b-secret"}],"body":null}"#
}

@Suite(.serialized) struct NetworkReviewFixTests {
    private func withRig(_ body: (Daemon, Paths, Rig) async throws -> Void) async throws {
        let rig = Rig()
        try await withDaemon(configure: { c in
            c.networkService = { emit in rig.service(emit) }
            c.ruleCardWait = 1
        }) { d, p in try await body(d, p, rig) }
    }

    /// A terminal record (no process) with a token; `net`: its `term:` session up; `panel`: a network panel leashed to it.
    private func agent(_ d: Daemon, _ name: String, net: Bool, panel: Bool = false) async throws -> (id: UUID, token: String, term: String) {
        var rec = TerminalRecord(id: UUID(), name: name, preset: .shell, command: nil, cwd: "/tmp", isShepherd: true)
        rec.net = net ? true : nil
        await d.router.rfInsert(rec)
        if net { _ = try await d.router.network.terminalEnv(rec.id, ca: nil) }
        if panel { _ = await d.router.rfPanel(leashedTo: rec.id) }
        return (rec.id, await d.router.auth.issue(for: rec.id), NetTarget.terminal(rec.id).id)
    }

    private func call(_ p: Paths, _ a: (id: UUID, token: String, term: String), _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "t", terminalId: a.id.uuidString, token: a.token, command: cmd, args: args, cwd: "/tmp"), timeoutSeconds: 30)
    }

    private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
    }

    private func ids(_ r: Response) -> [String] {
        guard case .array(let a)? = r.result else { return [] }
        return a.compactMap { if case .object(let o) = $0, case .string(let id)? = o["id"] { id } else { nil } }
    }

    /// A (a panel, no `--net`) and B (`--net`, one flow with a Set-Cookie): the only live session is `term:B`.
    private func twoAgents(_ d: Daemon, _ rig: Rig) async throws -> (a: (id: UUID, token: String, term: String), b: (id: UUID, token: String, term: String)) {
        let a = try await agent(d, "a", net: false, panel: true), b = try await agent(d, "b", net: true)
        rig.proxies[b.term]?.send(request("fb1", host: "b.example.com"))
        rig.proxies[b.term]?.send(response("fb1"))
        #expect(await settle("B's flow stored") { (try? await d.router.network.get(b.term, id: "fb1")) != nil })
        return (a, b)
    }

    // MARK: 1. a terminal never falls on another terminal's term:

    @Test func defaultableDropsHostAndOtherTerminalsForACaller() {
        let a = "term:" + UUID().uuidString, b = "term:" + UUID().uuidString
        let all = [a, b, "emulator-5554", "host", "sim:ABC"]
        #expect(CommandRouter.defaultable(all, own: a) == [a, "emulator-5554", "sim:ABC"])
        #expect(CommandRouter.defaultable(all, own: "term:" + UUID().uuidString) == ["emulator-5554", "sim:ABC"])
        #expect(CommandRouter.defaultable(all) == [a, b, "emulator-5554", "sim:ABC"])   // the app: as before, never host
    }

    @Test func listWithoutTargetNeverReachesAnotherTerminal() async throws {
        try await withRig { d, p, rig in
            let (a, _) = try await twoAgents(d, rig)
            let r = try await call(p, a, "network.list")
            #expect(!r.ok && ids(r).isEmpty, "\(r)")
        }
    }

    @Test func getAndCurlWithoutTargetRefuseAnotherTerminalsFlow() async throws {
        try await withRig { d, p, rig in
            let (a, _) = try await twoAgents(d, rig)
            for cmd in ["network.get", "network.curl"] {
                let r = try await call(p, a, cmd, ["id": "fb1"])
                #expect(!r.ok && r.result == nil, "\(cmd): \(r)")
            }
        }
    }

    @Test func clearAndDetachWithoutTargetLeaveBsProxyUp() async throws {
        try await withRig { d, p, rig in
            let (a, b) = try await twoAgents(d, rig)
            #expect(!(try await call(p, a, "network.clear")).ok)
            #expect(!(try await call(p, a, "network.detach")).ok)
            #expect(await d.router.network.isAttached(b.term))
            #expect((try? await d.router.network.get(b.term, id: "fb1")) != nil)   // B's flows not cleared either
        }
    }

    @Test func statusWithoutTargetShowsNothingOfB() async throws {
        try await withRig { d, p, rig in
            let (a, b) = try await twoAgents(d, rig)
            let r = try await call(p, a, "network.status")
            guard case .object(let o)? = r.result else { Issue.record("\(r)"); return }
            #expect(o["attached"] == .bool(false) && o["target"] != .string(b.term), "\(r)")
        }
    }

    @Test func ruleAddFromAnotherTerminalsFlowIsRefused() async throws {
        try await withRig { d, p, rig in
            let (a, _) = try await twoAgents(d, rig)
            let r = try await call(p, a, "network.rule-add", ["from": "fb1"])
            #expect(!r.ok, "\(r)")
            #expect(await d.router.network.rules.all().isEmpty)
        }
    }

    @Test func aResolvedTargetIsCheckedAfterResolution() async throws {
        try await withRig { d, p, rig in
            let (a, b) = try await twoAgents(d, rig)
            // explicit: refused before resolving, as since n3
            #expect(try await call(p, a, "network.list", ["target": .string(b.term)]).error?.code == .unauthorized)
            // A on its own emulator session (the panel's): B's flow id is not there
            _ = try await admin(d, p, "network.attach", ["serial": "emulator-5554"])
            let g = try await call(p, a, "network.get", ["id": "fb1"])
            #expect(g.error?.code == .notFound, "\(g)")
            #expect(ids(try await call(p, a, "network.list")).isEmpty)
        }
    }

    @Test func ruleListShowsNeitherBsRulesNorItsHeadersAndMasksSetCookie() async throws {
        try await withRig { d, p, rig in
            let (a, b) = try await twoAgents(d, rig)
            let rb = try await call(p, b, "network.rule-add", ["from": "fb1"])   // B's own, copied with its Set-Cookie
            guard case .object(let ob)? = rb.result, case .string(let bid)? = ob["id"] else { Issue.record("\(rb)"); return }
            let rules = d.router.network.rules
            let secret = [Header(name: "Set-Cookie", value: "sid=app-secret"), Header(name: "Content-Type", value: "text/plain")]
            _ = try await rules.add(MapRule(id: "app001", name: nil, enabled: false, match: .init(host: "x.example.com"),
                                            action: .local(status: 200, headers: secret, bodyB64: nil)))
            _ = try await rules.add(MapRule(id: "appb01", name: nil, enabled: false, match: .init(host: "b.example.com"),
                                            action: .local(status: 200, headers: [], bodyB64: nil), target: b.term))
            let r = try await call(p, a, "network.rule-list")
            #expect(ids(r) == ["app001"], "\(r)")
            let text = String(decoding: try JSONEncoder().encode(r.result), as: UTF8.self)
            #expect(!text.contains("app-secret") && !text.contains("b-secret") && !text.contains(bid))
            #expect(text.contains("masked"))
            // B sees its own, masked too; the app sees the real value
            let mine = String(decoding: try JSONEncoder().encode(try await call(p, b, "network.rule-list").result), as: UTF8.self)
            #expect(mine.contains(bid) && !mine.contains("b-secret"))
            let app = String(decoding: try JSONEncoder().encode(try await admin(d, p, "network.rule-list").result), as: UTF8.self)
            #expect(app.contains("app-secret"))
        }
    }

    // MARK: 2. events

    @Test func termFlowEventsReachNeitherTheRingNorPluginEmitted() async throws {
        try await withRig { d, _, rig in
            let b = try await agent(d, "b", net: true)
            let panel = await d.router.rfPanel(leashedTo: nil)
            rig.proxies[b.term]?.send(request("fb1", host: "b.example.com"))
            #expect(await settle("B's flow stored") { (try? await d.router.network.get(b.term, id: "fb1")) != nil })
            await d.router.networkEmitted(serial: b.term, name: "network.flow", payload: .object(["serial": .string(b.term)]))
            #expect(await d.router.rfRing(panel.id).isEmpty)
            // the control: an emulator's flow does reach the ring (pluginEmitted)
            await d.router.networkEmitted(serial: "emulator-5554", name: "network.flow", payload: .object(["serial": "emulator-5554"]))
            #expect(await d.router.rfRing(panel.id).count == 1)
        }
    }

    @Test func hostFlowEventsStayOutOfTheRing() async throws {
        try await withRig { d, _, _ in
            let panel = await d.router.rfPanel(leashedTo: nil)
            await d.router.networkEmitted(serial: NetTarget.host.id, name: "network.flow", payload: .object(["serial": "host"]))
            #expect(await d.router.rfRing(panel.id).isEmpty)
        }
    }

    // MARK: 3. closing the last panel

    @Test func panelBoundIsOnlyEmulatorsAndSimulators() {
        #expect(CommandRouter.panelBound("emulator-5554") && CommandRouter.panelBound("sim:ABC") && CommandRouter.panelBound("sim:*"))
        #expect(!CommandRouter.panelBound("host") && !CommandRouter.panelBound("term:" + UUID().uuidString))
    }

    /// Decision (n9): an emulator, a simulator, a `term:` and `host` cannot be attached all at once (the simulator and
    /// `host` share the Mac's one system proxy: `attachAny` refuses the second), so the restriction's "together" is two
    /// runs: emulator + simulator + term:, then emulator + term: + host. Each closes the last panel and waits (deadline).
    @Test func closingTheLastPanelDetachesEmulatorAndSimulatorButKeepsTerm() async throws {
        try await withRig { d, p, rig in
            let net = d.router.network
            let t = try await agent(d, "t", net: true)
            let sim = "sim:" + UUID().uuidString
            #expect(try await admin(d, p, "network.attach", ["serial": "emulator-5554"]).ok)
            #expect(try await admin(d, p, "network.attach", ["target": .string(sim)]).ok)
            let panel = await d.router.rfPanel(leashedTo: nil)
            #expect(await net.attached == [sim, "emulator-5554", t.term].sorted())
            try await d.router.remove(panel)
            #expect(await settle("emulator and simulator detached after the last panel closed") { await net.attached == [t.term] })
            #expect(rig.emu.detached == ["detach emulator-5554"] && rig.sim.detached == ["detach " + sim])
            #expect(await net.isAttached(t.term), "networkPanelClosed detached the term: again")
        }
    }

    @Test func closingTheLastPanelKeepsHostAndTerm() async throws {
        try await withRig { d, p, rig in
            let net = d.router.network
            let t = try await agent(d, "t", net: true)
            #expect(try await admin(d, p, "network.attach", ["serial": "emulator-5554"]).ok)
            _ = try await net.attachHost(only: ["api.example.com"])
            let panel = await d.router.rfPanel(leashedTo: nil)
            #expect(await net.attached == ["emulator-5554", "host", t.term].sorted())
            try await d.router.remove(panel)
            #expect(await settle("emulator detached after the last panel closed") { !(await net.isAttached("emulator-5554")) })
            #expect(await net.attached == ["host", t.term].sorted(), "networkPanelClosed detached host or the term: again")
            #expect(!rig.mac.log.contains { $0.contains("proxystate") && $0.hasSuffix("off") })   // the Mac's proxy never restored
        }
    }

    @Test func anotherPanelStillOpenDetachesNothing() async throws {
        try await withRig { d, p, rig in
            let net = d.router.network
            #expect(try await admin(d, p, "network.attach", ["serial": "emulator-5554"]).ok)
            let first = await d.router.rfPanel(leashedTo: nil), second = await d.router.rfPanel(leashedTo: nil)
            try await d.router.remove(first)
            #expect(await net.isAttached("emulator-5554") && rig.emu.detached.isEmpty)
            try await d.router.remove(second)
            #expect(await settle("emulator detached after the last panel closed") { await net.attached.isEmpty })
        }
    }
}
