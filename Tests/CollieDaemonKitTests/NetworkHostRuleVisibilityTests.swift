import Testing
import Foundation
import os
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n11: a `--target host` rule (the whole Mac) is the owner's alone: a terminal with a network panel never sees, switches,
/// removes nor clears it. A targeted rule's card names its target. Closing the last panel cancels an attach under way.
/// Fakes only: proxies, a fake Mac (`networksetup`, `simctl`) whose system proxy and stage file the test reads.
private final class Gate: @unchecked Sendable {
    let stream: AsyncStream<Void>
    private let cont: AsyncStream<Void>.Continuation
    init() { (stream, cont) = AsyncStream.makeStream(of: Void.self) }
    func wait() async { for await _ in stream {} }
    func open() { cont.finish() }
}

private final class FakeProxy: NetworkProxy, @unchecked Sendable {
    let port: Int, caCert: URL
    let upstreamCA = UpstreamCA(url: URL(fileURLWithPath: "/tmp/fake-up.pem"), mode: .system, certs: nil, reason: nil)
    let lines: AsyncStream<String>
    private let cont: AsyncStream<String>.Continuation
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    init(port: Int, ca: URL) { self.port = port; caCert = ca; (lines, cont) = AsyncStream.makeStream(of: String.self) }
    func consumed(_ line: String) {}
    var dropped: Int { 0 }
    var exited: Int32? { nil }
    var isStopped: Bool { stopped.withLock { $0 } }
    func restart() async throws(ProtocolError) -> any NetworkProxy { FakeProxy(port: port, ca: caCert) }
    func stop() { stopped.withLock { $0 = true }; cont.finish() }
}

private struct NoAdb: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        .init(sdk: 37, hash: "c8750f0d", system: "mounted", user: "added", previousProxy: "null", restartSuggested: [])
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
}

/// The Mac's system proxy (`networksetup`, Wi-Fi only) and `simctl`; the simulator's proxy start can be held (`hold`).
private final class Rig: @unchecked Sendable {
    struct State { var web: SimulatorNetworkSetup.Proxy?; var secure: SimulatorNetworkSetup.Proxy?; var starts = 0; var proxies: [FakeProxy] = [] }
    let state = OSAllocatedUnfairLock(initialState: State())
    let gate = Gate()
    let hold: Bool
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-n11-\(UUID().uuidString)")
    var stage: URL { dir.appendingPathComponent("network/sim-stage.json") }
    init(hold: Bool = false) { self.hold = hold }
    deinit { gate.open(); try? FileManager.default.removeItem(at: dir) }

    var starts: Int { state.withLock { $0.starts } }
    var macProxyOn: Bool { state.withLock { ($0.web?.enabled ?? false) || ($0.secure?.enabled ?? false) } }
    var allProxiesStopped: Bool { state.withLock { $0.proxies.allSatisfy(\.isStopped) } }

    func service() -> NetworkService {
        let ca = dir.appendingPathComponent("ca.pem")
        let sim = SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in self.networksetup(a) },
                                        simctl: { _ throws(ProtocolError) in "" }, stage: stage)
        return NetworkService(pollInterval: .seconds(3600),
                              rules: RuleStore(file: dir.appendingPathComponent("rules/all.json"), active: dir.appendingPathComponent("run/rules.json")),
                              startProxy: { _ throws(ProtocolError) in
                                  self.state.withLock { $0.starts += 1 }
                                  if self.hold { await self.gate.wait() }
                                  let p = FakeProxy(port: 43000 + self.starts, ca: ca)
                                  self.state.withLock { $0.proxies.append(p) }
                                  return p
                              },
                              device: { NoAdb() }, onlineEmulators: { [] }, simulatorDevice: sim, emit: { _, _, _ in })
    }

    private func networksetup(_ a: [String]) -> String {
        state.withLock { s in
            func show(_ p: SimulatorNetworkSetup.Proxy?) -> String {
                let p = p ?? .init(enabled: false, host: "", port: 0)
                return "Enabled: \(p.enabled ? "Yes" : "No")\nServer: \(p.host)\nPort: \(p.port)\n"
            }
            switch a[0] {
            case "-listallnetworkservices": return "An asterisk (*) denotes that a network service is disabled.\nWi-Fi"
            case "-getinfo": return "IP address: 192.168.1.5\n"
            case "-getwebproxy": return show(s.web)
            case "-getsecurewebproxy": return show(s.secure)
            case "-setwebproxy": s.web = .init(enabled: true, host: a[2], port: Int(a[3])!); return ""
            case "-setsecurewebproxy": s.secure = .init(enabled: true, host: a[2], port: Int(a[3])!); return ""
            case "-setwebproxystate": s.web = .init(enabled: a[2] == "on", host: s.web?.host ?? "", port: s.web?.port ?? 0); return ""
            case "-setsecurewebproxystate": s.secure = .init(enabled: a[2] == "on", host: s.secure?.host ?? "", port: s.secure?.port ?? 0); return ""
            default: return ""
            }
        }
    }
}

private func obj(_ v: JSONValue?) -> [String: JSONValue] { if case .object(let o)? = v { o } else { [:] } }
private func ids(_ r: Response) -> [String] {
    guard case .array(let a)? = r.result else { return [] }
    return a.compactMap { if case .object(let o) = $0, case .string(let id)? = o["id"] { id } else { nil } }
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

@Suite(.serialized) struct NetworkHostRuleVisibilityTests {
    private let hostRule: MapRule = {
        var r = MapRule(id: "h1", name: nil, enabled: false, match: .init(host: "api.secret.com"), action: .drop)
        r.target = NetTarget.host.id
        return r
    }()
    private let appRule = MapRule(id: "a1", name: nil, enabled: false, match: .init(host: "api.x.com"), action: .drop)

    /// A daemon with the owner's `host` rule and an untargeted app rule, and an agent leashed to a network panel.
    private func withAgent(_ body: (Daemon, Paths, _ send: (String, [String: JSONValue]) async throws -> Response) async throws -> Void) async throws {
        let rig = Rig()
        try await withDaemon(configure: { c in c.networkService = { _ in rig.service() }; c.ruleCardWait = 1 }) { d, p in
            _ = try await d.router.network.rules.add(hostRule)
            _ = try await d.router.network.rules.add(appRule)
            let rec = TerminalRecord(id: UUID(), name: "agent", preset: .shell, command: nil, cwd: "/tmp", isShepherd: true)
            await d.router.n11Insert(rec)
            _ = await d.router.n11Panel(leashedTo: rec.id)
            let token = await d.router.auth.issue(for: rec.id)
            try await body(d, p) { cmd, args in
                try await send(p, Request(id: "t", terminalId: rec.id.uuidString, token: token, command: cmd, args: args, cwd: "/tmp"), timeoutSeconds: 30)
            }
        }
    }

    private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
    }

    // MARK: 1. visibility

    @Test func aTerminalWithAPanelDoesNotListTheHostRule() async throws {
        try await withAgent { d, p, agent in
            let r = try await agent("network.rule-list", [:])
            #expect(r.error == nil && ids(r) == ["a1"], "\(r)")
        }
    }

    @Test func theAdminListsTheHostRuleWithItsReach() async throws {
        try await withAgent { d, p, _ in
            let r = try await admin(d, p, "network.rule-list")
            #expect(Set(ids(r)) == ["h1", "a1"], "\(r)")
            guard case .array(let a)? = r.result else { Issue.record("no list"); return }
            let h = a.map { obj($0) }.first { $0["id"] == .string("h1") } ?? [:]
            #expect(h["reach"] == .string(NetworkService.reach(hostRule)!))
        }
    }

    @Test func aTerminalCannotEnableTheHostRuleNorGetACardForIt() async throws {
        try await withAgent { d, p, agent in
            let r = try await agent("network.rule-enable", ["id": "h1"])
            #expect(r.error?.code == .notFound, "\(r)")
            #expect(try await d.router.network.rules.rule("h1").enabled == false)
        }
    }

    @Test func aTerminalCannotDisableTheHostRule() async throws {
        try await withAgent { d, p, agent in
            try await d.router.network.rules.setEnabled("h1", true)
            let r = try await agent("network.rule-disable", ["id": "h1"])
            #expect(r.error?.code == .notFound, "\(r)")
            #expect(try await d.router.network.rules.rule("h1").enabled == true)
        }
    }

    @Test func aTerminalCannotRemoveTheHostRule() async throws {
        try await withAgent { d, p, agent in
            let r = try await agent("network.rule-remove", ["id": "h1"])
            #expect(r.error?.code == .notFound, "\(r)")
            #expect(await d.router.network.rules.all().contains { $0.id == "h1" })
        }
    }

    @Test func aTerminalsRuleClearRemovesOnlyWhatItSees() async throws {
        try await withAgent { d, p, agent in
            let r = try await agent("network.rule-clear", [:])
            #expect(r.error == nil, "\(r)")
            #expect(await d.router.network.rules.all().map(\.id) == ["h1"])
        }
    }

    @Test func aTerminalCannotAddFromAHostFlow() async throws {
        try await withAgent { d, p, agent in
            let r = try await agent("network.rule-add", ["from": "f1", "target": "host"])
            #expect(r.error?.code == .unauthorized, "\(r)")
            #expect(await d.router.network.rules.all().count == 2)
        }
        #expect(CommandRouter.defaultable(["host"], own: NetTarget.terminal(UUID()).id).isEmpty)   // --from never defaults to host
    }

    @Test func theAdminEnablesDisablesAndRemovesTheHostRule() async throws {
        try await withAgent { d, p, _ in
            let on = try await admin(d, p, "network.rule-enable", ["id": "h1"])
            #expect(obj(on.result)["enabled"] == .bool(true), "\(on)")
            let off = try await admin(d, p, "network.rule-disable", ["id": "h1"])
            #expect(obj(off.result)["enabled"] == .bool(false), "\(off)")
            let rm = try await admin(d, p, "network.rule-remove", ["id": "h1"])
            #expect(rm.error == nil, "\(rm)")
            #expect(await d.router.network.rules.all().map(\.id) == ["a1"])
        }
    }

    // MARK: 2. the card names the target

    @Test func aHostRulesCardSaysTheWholeMacInPtAndEn() {
        let me = TerminalRecord(id: UUID(), name: "agent", preset: .shell, command: nil, cwd: "/tmp", isShepherd: true)
        let pt = L10n.$override.withValue(.pt) { CommandRouter.ruleCard(hostRule, by: me, paddockName: "p").scope }
        let en = L10n.$override.withValue(.en) { CommandRouter.ruleCard(hostRule, by: me, paddockName: "p").scope }
        #expect(pt == "vale em: host (Mac inteiro)" && en == "applies on: host (the whole Mac)")
    }

    @Test func aRuleWithNoTargetNorOwnerKeepsTheN10Warning() {
        let me = TerminalRecord(id: UUID(), name: "agent", preset: .shell, command: nil, cwd: "/tmp", isShepherd: true)
        let pt = L10n.$override.withValue(.pt) { CommandRouter.ruleCard(appRule, by: me, paddockName: "p").scope ?? "" }
        let en = L10n.$override.withValue(.en) { CommandRouter.ruleCard(appRule, by: me, paddockName: "p").scope ?? "" }
        #expect(pt.contains("vale em todas as sessões") && en.contains("applies to every session"), "\(pt) / \(en)")
    }

    @Test func emulatorAndTerminalTargetsAreNamed() {
        var emu = appRule; emu.target = "emulator-5554"
        let id = UUID()
        var term = appRule; term.target = NetTarget.terminal(id).id; term.owner = id
        #expect(L10n.$override.withValue(.pt) { NetworkService.reach(emu) } == "alvo: emulator-5554")
        #expect(L10n.$override.withValue(.en) { NetworkService.reach(emu) } == "target: emulator-5554")
        #expect(L10n.$override.withValue(.pt) { NetworkService.reach(term, termName: "web") } == "alvo: term:web")
        #expect(L10n.$override.withValue(.en) { NetworkService.reach(term) } == "target: term:\(id.uuidString)")
        #expect(obj(NetworkService.ruleJSON(term, termName: "web"))["reach"] != nil)   // rule-list shows it
    }

    // MARK: 3. closing the last panel mid-attach

    @Test func closingTheLastPanelCancelsASimulatorAttachUnderWay() async throws {
        let rig = Rig(hold: true)
        try await withDaemon(configure: { c in c.networkService = { _ in rig.service() } }) { d, p in
            let net = d.router.network, sim = "sim:SIM-A"
            let panel = await d.router.n11Panel(leashedTo: nil)
            let attach = Task { try await admin(d, p, "network.attach", ["target": .string(sim)]) }
            #expect(await settle("the attach is under way") { rig.starts == 1 })
            #expect(await net.attachedOrAttaching == [sim])
            #expect(await net.attached.isEmpty)
            try await d.router.remove(panel)
            #expect(await settle("the attach under way was cancelled") { await net.attachedOrAttaching.isEmpty })
            rig.gate.open()   // the attach ends now: it must undo what it did
            let r = try await attach.value
            #expect(r.error != nil, "\(r)")
            #expect(await net.attached.isEmpty)
            #expect(!rig.macProxyOn, "the Mac's proxy stayed on")
            #expect(!FileManager.default.fileExists(atPath: rig.stage.path), "a stage was left")
            #expect(rig.allProxiesStopped)
        }
    }
}

private extension CommandRouter {
    func n11Insert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func n11Panel(leashedTo t: UUID?) -> Panel {
        let p = Panel(id: UUID(), name: "Rede", pluginId: "network", placement: .canvas, state: [:])
        ws.panels.append(p)
        if let t { ws.connections.append(Connection(a: t, b: p.id)) }
        return p
    }
}
