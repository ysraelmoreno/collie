import Testing
import Foundation
import os
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n10: the Mac's one system proxy (one stage for simulators and `host`, exclusion that sees pending detaches and the
/// stage), `host`'s own rules file, `host`'s own CA and confdir (trust removed by default, the pre-n10 shared CA
/// migrated), and the keychain never on the way that restores the Mac's proxy.
/// A fake Mac answers `networksetup`, `simctl` and `security` from its state (trust per CA file) and logs every call;
/// `security` can be blocked (a macOS prompt nobody answers). Nothing here touches this Mac.
private final class Gate: @unchecked Sendable {
    let stream: AsyncStream<Void>
    private let cont: AsyncStream<Void>.Continuation
    init() { (stream, cont) = AsyncStream.makeStream(of: Void.self) }
    func wait() async { for await _ in stream {} }
    func open() { cont.finish() }
}

private final class FakeMac: @unchecked Sendable {
    struct State {
        var web: [String: SimulatorNetworkSetup.Proxy] = [:], secure: [String: SimulatorNetworkSetup.Proxy] = [:]
        var trusted: Set<String> = [], denyRemove: Set<String> = []
        var failSets = false, blocked = false
        var log: [String] = []
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let gate = Gate()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-n10-\(UUID().uuidString)")
    var root: URL { dir.appendingPathComponent("root") }
    var stage: URL { root.appendingPathComponent("network/sim-stage.json") }
    var hostConfdir: URL { HostNetworkSetup.confdir(root: root) }
    var sharedConfdir: URL { HostNetworkSetup.sharedConfdir(root: root) }
    var hostCA: URL { MitmProcess.caCert(in: hostConfdir) }
    var legacyCA: URL { MitmProcess.caCert(in: sharedConfdir) }

    init(legacy: Bool = false) {
        let fm = FileManager.default
        try? MitmProcess.prepareConfdir(hostConfdir); try? MitmProcess.prepareConfdir(sharedConfdir)
        fm.createFile(atPath: hostCA.path, contents: Data("HOST CA".utf8))
        fm.createFile(atPath: hostConfdir.appendingPathComponent("mitmproxy-ca.pem").path, contents: Data("HOST KEY".utf8),
                      attributes: [.posixPermissions: 0o644])
        fm.createFile(atPath: legacyCA.path, contents: Data("SHARED CA".utf8))
        if legacy { set { $0.trusted.insert(self.legacyCA.path) } }
    }
    deinit { gate.open(); try? FileManager.default.removeItem(at: dir) }

    func set(_ f: @Sendable (inout State) -> Void) { state.withLock { f(&$0) } }
    var log: [String] { state.withLock { $0.log } }
    func proxy(_ secure: Bool) -> SimulatorNetworkSetup.Proxy? { state.withLock { secure ? $0.secure["Wi-Fi"] : $0.web["Wi-Fi"] } }
    func trusted(_ u: URL) -> Bool { state.withLock { $0.trusted.contains(u.path) } }

    var sim: SimulatorNetworkSetup {
        SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in try self.networksetup(a) },
                              simctl: { a throws(ProtocolError) in self.simctl(a) }, stage: stage)
    }
    var host: HostNetworkSetup {
        HostNetworkSetup(
            proxy: SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in try self.networksetup(a) },
                                         simctl: { _ throws(ProtocolError) in throw ProtocolError(code: .internal, message: "simctl used") },
                                         stage: stage),
            security: { a throws(ProtocolError) in try await self.security(a) },
            keychain: URL(fileURLWithPath: "/Users/me/Library/Keychains/login.keychain-db"), ca: hostCA,
            confdir: hostConfdir, legacyCA: legacyCA)
    }

    private func locked(_ f: (inout State) throws(ProtocolError) -> String) throws(ProtocolError) -> String {
        let r = state.withLockUnchecked { s -> Result<String, ProtocolError> in
            do throws(ProtocolError) { return .success(try f(&s)) } catch { return .failure(error) }
        }
        return try r.get()
    }

    private func networksetup(_ a: [String]) throws(ProtocolError) -> String {
        try locked { (s: inout State) throws(ProtocolError) -> String in
            s.log.append("ns " + a.joined(separator: " "))
            func show(_ p: SimulatorNetworkSetup.Proxy?) -> String {
                let p = p ?? .init(enabled: false, host: "", port: 0)
                return "Enabled: \(p.enabled ? "Yes" : "No")\nServer: \(p.host)\nPort: \(p.port)\n"
            }
            if a[0].hasPrefix("-set"), s.failSets { throw ProtocolError(code: .unavailable, message: "networksetup: no authorization") }
            switch a[0] {
            case "-listallnetworkservices": return "An asterisk (*) denotes that a network service is disabled.\nWi-Fi"
            case "-getinfo": return "IP address: 192.168.1.5\n"
            case "-getwebproxy": return show(s.web[a[1]])
            case "-getsecurewebproxy": return show(s.secure[a[1]])
            case "-setwebproxy": s.web[a[1]] = .init(enabled: true, host: a[2], port: Int(a[3])!); return ""
            case "-setsecurewebproxy": s.secure[a[1]] = .init(enabled: true, host: a[2], port: Int(a[3])!); return ""
            case "-setwebproxystate": s.web[a[1], default: .init(enabled: false, host: "", port: 0)].enabled = a[2] == "on"; return ""
            case "-setsecurewebproxystate": s.secure[a[1], default: .init(enabled: false, host: "", port: 0)].enabled = a[2] == "on"; return ""
            default: throw ProtocolError(code: .internal, message: "unexpected ns \(a)")
            }
        }
    }

    private func simctl(_ a: [String]) -> String {
        state.withLock { $0.log.append("simctl " + a.joined(separator: " ")) }
        if a.starts(with: ["list", "devices", "booted", "-j"]) {
            return #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-0":[{"udid":"SIM-A","name":"iPhone SIM-A","state":"Booted","isAvailable":true}]}}"#
        }
        return ""
    }

    private func security(_ a: [String]) async throws(ProtocolError) -> String {
        state.withLock { $0.log.append("security " + a.joined(separator: " ")) }
        if state.withLock({ $0.blocked }) { await gate.wait() }
        return try locked { (s: inout State) throws(ProtocolError) -> String in
            switch a[0] {
            case "verify-cert":
                guard s.trusted.contains(a[2]) else { throw ProtocolError(code: .unavailable, message: "CSSMERR_TP_NOT_TRUSTED") }
                return "...certificate verification successful."
            case "add-trusted-cert": s.trusted.insert(a.last!); return ""
            case "remove-trusted-cert":
                if s.denyRemove.contains(a[1]) { throw ProtocolError(code: .unavailable, message: "The authorization was canceled by the user.") }
                s.trusted.remove(a[1]); return ""
            default: throw ProtocolError(code: .internal, message: "unexpected security \(a)")
            }
        }
    }
}

private final class FakeProxy: NetworkProxy, @unchecked Sendable {
    let port: Int, caCert: URL
    let upstreamCA = UpstreamCA(url: URL(fileURLWithPath: "/tmp/fake-up.pem"), mode: .system, certs: nil, reason: nil)
    let lines: AsyncStream<String>
    private let cont: AsyncStream<String>.Continuation
    init(port: Int, ca: URL) { self.port = port; caCert = ca; (lines, cont) = AsyncStream.makeStream(of: String.self) }
    func consumed(_ line: String) {}
    var dropped: Int { 0 }
    var exited: Int32? { nil }
    func restart() async throws(ProtocolError) -> any NetworkProxy { FakeProxy(port: port, ca: caCert) }
    func stop() { cont.finish() }
}

private struct NoAdb: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        .init(sdk: 37, hash: "c8750f0d", system: "mounted", user: "added", previousProxy: "null", restartSuggested: [])
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
}

private func obj(_ v: JSONValue) -> [String: JSONValue] { if case .object(let o) = v { o } else { [:] } }
private func strings(_ v: JSONValue?) -> [String] {
    guard case .array(let a)? = v else { return [] }
    return a.compactMap { if case .string(let s) = $0 { s } else { nil } }
}
private func perms(_ u: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? NSNumber)?.intValue
}
private func activeRules(_ data: Data) -> [String] {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let rs = o["rules"] as? [[String: Any]] else { return [] }
    return rs.compactMap { $0["id"] as? String }
}

@Suite(.serialized) struct NetworkHostMigrationTests {
    private let charles = SimulatorNetworkSetup.Proxy(enabled: true, host: "10.0.0.2", port: 8888)
    private let squid = SimulatorNetworkSetup.Proxy(enabled: false, host: "10.0.0.3", port: 3128)

    private func service(_ mac: FakeMac, rules: RuleStore? = nil) -> NetworkService {
        let port = OSAllocatedUnfairLock(initialState: 42000), ca = mac.dir.appendingPathComponent("emu-ca.pem")
        let r = rules ?? RuleStore(file: mac.dir.appendingPathComponent("rules/all.json"), active: mac.dir.appendingPathComponent("run/rules.json"))
        return NetworkService(pollInterval: .seconds(3600), rules: r,
                              startProxy: { _ throws(ProtocolError) in FakeProxy(port: port.withLock { $0 += 1; return $0 }, ca: ca) },
                              device: { NoAdb() }, onlineEmulators: { [] }, simulatorDevice: mac.sim, hostDevice: mac.host,
                              startHostProxy: { _ throws(ProtocolError) in FakeProxy(port: 40600, ca: mac.hostCA) },
                              emit: { _, _, _ in })
    }

    private func refused(_ f: () async throws(ProtocolError) -> JSONValue) async -> Bool {
        do throws(ProtocolError) { _ = try await f(); return false } catch { return error.code == .invalidArgs && error.message.contains("proxy") }
    }

    // MARK: 4. one system proxy

    @Test func aSimulatorsPendingDetachRefusesAttachHost() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attach("sim:SIM-A")
        mac.set { $0.failSets = true }
        await #expect(throws: ProtocolError.self) { try await s.detach("sim:SIM-A") }
        mac.set { $0.failSets = false }
        #expect(await refused { () throws(ProtocolError) in try await s.attachHost(only: ["api.x.com"]) })
        #expect(!mac.log.contains { $0.hasPrefix("security add-trusted-cert") })
        #expect(mac.sim.readStage()?.web == charles && mac.sim.readStage()?.owner == "sim")
        _ = try await s.detach("sim:SIM-A")
        #expect(mac.proxy(false) == charles)
    }

    @Test func hostsPendingDetachRefusesASimulatorAttach() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.secure["Wi-Fi"] = self.charles }
        _ = try await s.attachHost(only: ["api.x.com"])
        mac.set { $0.failSets = true }
        await #expect(throws: ProtocolError.self) { try await s.detachHost(removeCA: false) }
        mac.set { $0.failSets = false }
        #expect(await refused { () throws(ProtocolError) in try await s.attach("sim:SIM-A") })
        #expect(!mac.log.contains { $0.hasPrefix("simctl keychain") })
        _ = try await s.detachHost(removeCA: false)
        #expect(mac.proxy(true) == charles)
    }

    @Test func anotherTargetsStageOnDiskRefusesTheAttach() async throws {
        let mac = FakeMac(), s = service(mac)
        var st = SimulatorNetworkSetup.Stage(service: "Wi-Fi", port: 40600, web: charles, secure: squid)   // host's: no simulator
        try mac.sim.writeStage(st)
        #expect(await refused { () throws(ProtocolError) in try await s.attach("sim:SIM-A") })
        st.sims = ["SIM-A"]; try mac.sim.writeStage(st)
        #expect(await refused { () throws(ProtocolError) in try await s.attachHost(only: ["api.x.com"]) })
        #expect(!mac.log.contains { $0.hasPrefix("ns -set") })
    }

    @Test func anOrphanStageWhosePreviousIsADeadPortOfOursRestoresOff() async throws {
        let mac = FakeMac()
        var st = SimulatorNetworkSetup.Stage(service: "Wi-Fi", port: 42001, web: SimulatorNetworkSetup.ours(41000), secure: squid)
        st.ports = [41000, 42001]
        try mac.sim.writeStage(st)
        mac.set { $0.web["Wi-Fi"] = SimulatorNetworkSetup.ours(42001); $0.secure["Wi-Fi"] = SimulatorNetworkSetup.ours(42001) }
        await service(mac).reconcileAtStart()
        #expect(mac.proxy(false)?.enabled == false && mac.proxy(true) == squid)
        #expect(!mac.log.contains("ns -setwebproxy Wi-Fi 127.0.0.1 41000"))
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path))
    }

    @Test func anotherAppsProxyComesBackIdenticalAfterCrossedAttachesAndDetaches() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid }
        _ = try await s.attach("sim:SIM-A")
        _ = try await s.detach("sim:SIM-A")
        _ = try await s.attachHost(only: ["api.x.com"])
        #expect(mac.sim.readStage()?.web == charles && mac.sim.readStage()?.owner == "host")
        _ = try await s.detachHost(removeCA: false)
        _ = try await s.attach("sim:SIM-A")
        #expect(mac.sim.readStage()?.web == charles && mac.sim.readStage()?.secure == squid)
        _ = try await s.detach("sim:SIM-A")
        #expect(mac.proxy(false) == charles && mac.proxy(true) == squid)
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path))
    }

    @Test func thePreN10HostStageIsMergedKeepingTheOriginalPrevious() async throws {
        let mac = FakeMac()
        let legacy = mac.root.appendingPathComponent("network/host-stage.json")
        let old = SimulatorNetworkSetup(networksetup: { _ in "" }, simctl: { _ in "" }, stage: legacy)
        try old.writeStage(.init(service: "Wi-Fi", port: 40600, web: SimulatorNetworkSetup.ours(42001), secure: SimulatorNetworkSetup.ours(42001)))
        try mac.sim.writeStage(.init(service: "Wi-Fi", port: 42001, web: charles, secure: squid, sims: ["SIM-A"]))
        SimulatorNetworkSetup.mergeLegacy(legacy, into: mac.stage)
        let st = try #require(mac.sim.readStage())
        #expect(st.web == charles && st.secure == squid && Set(st.ports) == [40600, 42001] && st.sims == ["SIM-A"])
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        mac.set { $0.web["Wi-Fi"] = SimulatorNetworkSetup.ours(42001); $0.secure["Wi-Fi"] = SimulatorNetworkSetup.ours(42001) }
        await service(mac).reconcileAtStart()
        #expect(mac.proxy(false) == charles && mac.proxy(true) == squid)
    }

    // MARK: 5. host's own rules file

    @Test func untargetedOwnedAndAgentRulesNeverEnterTheHostFile() async throws {
        let agent = UUID()
        let m = MapRule.Match(host: "api.x.com")
        let rules = [
            MapRule(id: "free", name: nil, enabled: true, match: m, action: .drop),
            MapRule(id: "owned", name: nil, enabled: true, match: m, action: .drop, owner: agent, target: "host"),
            MapRule(id: "agent", name: nil, enabled: true, match: m, action: .drop, target: "host", creator: agent),
            MapRule(id: "mine", name: nil, enabled: true, match: m, action: .drop, target: "host"),
            MapRule(id: "off", name: nil, enabled: false, match: m, action: .drop, target: "host"),
        ]
        #expect(activeRules(MapRule.activeFile(rules, target: "host")) == ["mine"])
        #expect(!activeRules(MapRule.activeFile(rules)).contains("mine"))   // the shared file never has a host rule
    }

    @Test func theHostSessionReadsItsOwnFileFromTheStore() async throws {
        let mac = FakeMac()
        let store = RuleStore(file: mac.dir.appendingPathComponent("rules/all.json"), active: mac.dir.appendingPathComponent("run/rules.json"))
        _ = try await store.add(MapRule(id: "free", name: nil, enabled: true, match: .init(), action: .drop))
        _ = try await store.add(MapRule(id: "mine", name: nil, enabled: true, match: .init(host: "api.x.com"), action: .drop, target: "host"))
        let url = await store.active(for: "host")
        #expect(url != store.active)
        #expect(activeRules(try Data(contentsOf: url)) == ["mine"])
        _ = try await store.add(MapRule(id: "late", name: nil, enabled: true, match: .init(), action: .drop))
        #expect(activeRules(try Data(contentsOf: url)) == ["mine"])
    }

    @Test func emulatorsAndSimulatorsStillApplyUntargetedRules() {
        let agent = UUID(), other = UUID()
        let rules = [MapRule(id: "app", name: nil, enabled: true, match: .init(), action: .drop),
                     MapRule(id: "agent", name: nil, enabled: true, match: .init(), action: .drop, creator: agent)]
        #expect(activeRules(MapRule.activeFile(rules)) == ["app", "agent"])   // emulators and simulators: as before
        #expect(activeRules(MapRule.activeFile(rules, target: "term:" + agent.uuidString)) == ["app", "agent"])
        #expect(activeRules(MapRule.activeFile(rules, target: "term:" + other.uuidString)) == ["app"])   // never another agent's
    }

    // MARK: 6. host's own CA and confdir

    @Test func theHostConfdirIsItsOwn0700WithTheKey0600() throws {
        let mac = FakeMac()
        #expect(mac.hostConfdir.standardizedFileURL != mac.sharedConfdir.standardizedFileURL)
        #expect(mac.host.ca != MitmProcess.caCert(in: mac.sharedConfdir) && mac.host.ca == mac.hostCA)
        #expect(mac.hostConfdir.path.hasPrefix(mac.root.path))
        HostNetworkSetup.lockDown(mac.hostConfdir)
        #expect(perms(mac.hostConfdir) == 0o700 && perms(mac.hostConfdir.appendingPathComponent("mitmproxy-ca.pem")) == 0o600)
        #expect(perms(mac.hostCA) == 0o600)
    }

    @Test func theAgentSandboxNeverReadsTheHostConfdir() {
        let root = URL(fileURLWithPath: "/Users/me/Library/Application Support/Collie"), home = URL(fileURLWithPath: "/Users/me")
        let dir = HostNetworkSetup.confdir(root: root)
        #expect(SandboxGrantStore.readRefusal(dir.path, home: home, collie: root) != nil)
        #expect(SandboxGrantStore.readRefusal(dir.appendingPathComponent("mitmproxy-ca.pem").path, home: home, collie: root) != nil)
        #expect(!dir.path.contains("/sandbox/") && !dir.path.contains(AgentNaming.reviewDir))   // never a re-opened area
    }

    @Test func theDaemonsHostUsesItsOwnCAAndKnowsTheSharedOne() async throws {
        try await withDaemon { d, p in
            let h = try #require(await d.router.network.hostDevice)
            #expect(h.ca == MitmProcess.caCert(in: HostNetworkSetup.confdir(root: p.root)))
            #expect(h.legacyCA == MitmProcess.caCert(in: HostNetworkSetup.sharedConfdir(root: p.root)) && h.ca != h.legacyCA)
            #expect(h.proxy.stage.lastPathComponent == "sim-stage.json")
        }
    }

    @Test func detachHostRemovesTheTrustAndDeletesKeyAndCA() async throws {
        let mac = FakeMac(), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])
        #expect(mac.trusted(mac.hostCA) && !mac.trusted(mac.legacyCA))
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled()
        #expect(!mac.trusted(mac.hostCA) && mac.log.contains("security remove-trusted-cert \(mac.hostCA.path)"))
        #expect(!FileManager.default.fileExists(atPath: mac.hostConfdir.path))
        #expect(FileManager.default.fileExists(atPath: mac.legacyCA.path))   // the emulator's CA is never deleted
        let st = obj(await s.hostStatus())
        #expect(st["caTrusted"] == .bool(false) && st["caWarnings"] == nil)
    }

    @Test func keepCAKeepsTheTrustAndTheStatusWarns() async throws {
        let mac = FakeMac(), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])
        _ = try await s.detachHost(removeCA: false)
        await s.keychainSettled()
        #expect(mac.trusted(mac.hostCA) && FileManager.default.fileExists(atPath: mac.hostCA.path))
        let st = obj(await s.hostStatus())
        #expect(st["caTrusted"] == .bool(true) && strings(st["caWarnings"]).contains(NetworkService.caStillTrusted))
        #expect(L10n.$override.withValue(.pt) { NetworkService.caStillTrusted } == "CA do Collie ainda confiada")
    }

    @Test func theRouterRemovesTheCAByDefaultAndKeepsItWithKeepCA() async throws {
        let mac = FakeMac()
        try await withDaemon(configure: { c in c.networkService = { _ in self.service(mac) } }) { d, p in
            func admin(_ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
                try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
            }
            let on = try await admin("admin.network.attach-host", ["only": .string("api.x.com")])
            #expect(on.error == nil, "\(on)")
            let kept = try await admin("admin.network.detach-host", ["keep-ca": .bool(true)])
            #expect(kept.error == nil, "\(kept)")
            await d.router.network.keychainSettled()
            #expect(mac.trusted(mac.hostCA))
            let off = try await admin("admin.network.detach-host")
            #expect(off.error == nil, "\(off)")
            await d.router.network.keychainSettled()
            #expect(!mac.trusted(mac.hostCA))
        }
        #expect(Commands.all.first { $0.name == "admin.network.detach-host" }?.params.contains { $0.name == "keep-ca" } == true)
    }

    // MARK: 7. the rule card

    @Test func aRuleWithNoOwnerNorTargetSaysWhereItAppliesInPtAndEn() {
        let app = MapRule(id: "r1", name: nil, enabled: false, match: .init(host: "api.x.com"), action: .drop)
        var agent = app; agent.creator = UUID()
        let me = TerminalRecord(id: UUID(), name: "agent", preset: .shell, command: nil, cwd: "/tmp", isShepherd: true)
        let pt = L10n.$override.withValue(.pt) { CommandRouter.ruleCard(agent, by: me, paddockName: "p").scope ?? "" }
        let en = L10n.$override.withValue(.en) { CommandRouter.ruleCard(agent, by: me, paddockName: "p").scope ?? "" }
        #expect(pt.contains("nunca no host nem em terminais de outros agentes"), "\(pt)")
        #expect(en.contains("never on host nor on other agents' terminals"), "\(en)")
        let appPt = L10n.$override.withValue(.pt) { NetworkService.reach(app) ?? "" }
        let appEn = L10n.$override.withValue(.en) { NetworkService.reach(app) ?? "" }
        #expect(appPt.contains("vale em todas as sessões, inclusive terminais de outros agentes"), "\(appPt)")
        #expect(appEn.contains("applies to every session, other agents' terminals included"), "\(appEn)")
        #expect(obj(NetworkService.ruleJSON(app))["reach"] == .string(NetworkService.reach(app)!))   // rule-list shows it too
        var targeted = app; targeted.target = "emulator-5554"
        // n11: a targeted rule names its target instead
        let tPt = L10n.$override.withValue(.pt) { NetworkService.reach(targeted) }
        #expect(tPt == "alvo: emulator-5554" && L10n.$override.withValue(.pt) { CommandRouter.ruleCard(targeted, by: me, paddockName: "p").scope } == tPt)
        #expect(CommandRouter.cardText(agent).split(separator: "\n").count == 2)   // the request and response lines as before
    }

    @Test func anAgentsUntargetedRuleIsBornOffMarkedAsItsAndNeverOnHost() async throws {
        let mac = FakeMac()
        try await withDaemon(configure: { c in c.networkService = { _ in self.service(mac) }; c.ruleCardWait = 1 }) { d, p in
            let rec = TerminalRecord(id: UUID(), name: "agent", preset: .shell, command: nil, cwd: "/tmp", isShepherd: true)
            await d.router.nhmInsert(rec)
            _ = await d.router.nhmPanel(leashedTo: rec.id)
            let token = await d.router.auth.issue(for: rec.id)
            let r = try await send(p, Request(id: "t", terminalId: rec.id.uuidString, token: token, command: "network.rule-add",
                                              args: ["host": .string("api.x.com"), "drop": .bool(true), "disabled": .bool(true)], cwd: "/tmp"), timeoutSeconds: 30)
            #expect(r.error == nil, "\(r)")
            let rule = obj(r.result ?? .null)
            #expect(rule["enabled"] == .bool(false) && rule["creator"] == .string(rec.id.uuidString) && rule["reach"] != nil)
            let all = await d.router.network.rules.all()
            #expect(activeRules(MapRule.activeFile(all.map { var x = $0; x.enabled = true; return x }, target: "host")).isEmpty)
        }
    }

    // MARK: A. the pre-n10 CA

    @Test func theSharedCATrustedByAnOldHostIsMigratedAtStartOnce() async throws {
        let mac = FakeMac(legacy: true), s = service(mac)
        await s.reconcileAtStart()
        await s.keychainSettled()
        #expect(!mac.trusted(mac.legacyCA) && mac.log.contains("security remove-trusted-cert \(mac.legacyCA.path)"))
        #expect(!mac.log.contains { $0.hasPrefix("security remove-trusted-cert") && !$0.hasSuffix(mac.legacyCA.path) })   // never another CA
        let n = mac.log.count
        await s.reconcileAtStart(); await s.keychainSettled()
        #expect(mac.log.count == n)   // idempotent: done once, nothing asked again
        await service(mac).reconcileAtStart()
        #expect(!mac.log.dropFirst(n).contains { $0.hasPrefix("security remove-trusted-cert") })
    }

    @Test func aRefusedMigrationIsShownUntilItWorks() async throws {
        let mac = FakeMac(legacy: true), s = service(mac)
        let legacy = mac.legacyCA.path
        mac.set { $0.denyRemove.insert(legacy) }
        await s.reconcileAtStart(); await s.keychainSettled()
        #expect(mac.trusted(mac.legacyCA))
        _ = try await s.attachHost(only: ["api.x.com"])   // retried here, still refused
        await s.keychainSettled()
        let on = obj(await s.status("host"))
        #expect(strings(on["caWarnings"]).contains(NetworkService.legacyStillTrusted))
        #expect(L10n.$override.withValue(.pt) { NetworkService.legacyStillTrusted } == "CA do Collie ainda confiada (antiga)")
        mac.set { $0.denyRemove = [] }
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled()
        #expect(!mac.trusted(mac.legacyCA))
        #expect(!strings(obj(await s.hostStatus())["caWarnings"]).contains(NetworkService.legacyStillTrusted))
    }

    @Test func theFirstAttachHostMigratesToo() async throws {
        let mac = FakeMac(legacy: true), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])
        await s.keychainSettled()
        #expect(!mac.trusted(mac.legacyCA) && mac.trusted(mac.hostCA))
    }

    // MARK: B. never the keychain on the way back

    @Test func detachHostWithABlockedKeychainReturnsWithTheProxyRestored() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attachHost(only: ["api.x.com"])
        await s.keychainSettled()
        mac.set { $0.blocked = true }
        defer { mac.gate.open() }
        let n0 = mac.log.count
        let r = obj(try await s.detachHost(removeCA: true))
        #expect(r["attached"] == .bool(false) && mac.proxy(false) == charles && mac.proxy(true)?.enabled == false)
        let st = obj(await s.hostStatus())   // never waits on the stuck keychain either
        #expect(st["keychain"] == .string("pending"))
        // no keychain call of the detach before the restore (its keychain task may not have started yet)
        let log = mac.log
        let restore = try #require(log[n0...].firstIndex { $0.hasPrefix("ns -setwebproxy Wi-Fi 10.0.0.2") })
        #expect(!log[n0..<restore].contains { $0.hasPrefix("security") })
    }

    @Test func reconcileAtStartRestoresTheProxyBeforeAStuckMigration() async throws {
        let mac = FakeMac(legacy: true)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await service(mac).attachHost(only: ["api.x.com"])   // that daemon "crashes"
        mac.set { $0.blocked = true }
        defer { mac.gate.open() }
        await service(mac).reconcileAtStart()
        #expect(mac.proxy(false) == charles && !FileManager.default.fileExists(atPath: mac.stage.path))
    }

    @Test func stopWithABlockedKeychainRestoresTheMac() async throws {
        let mac = FakeMac(legacy: true), s = service(mac)
        mac.set { $0.secure["Wi-Fi"] = self.charles }
        mac.set { $0.denyRemove.insert(mac.legacyCA.path) }
        _ = try await s.attachHost(only: ["api.x.com"])
        await s.keychainSettled()
        mac.set { $0.blocked = true }   // any keychain call stuck on a prompt from now on
        defer { mac.gate.open() }
        await s.stop()
        #expect(mac.proxy(true) == charles && mac.proxy(false)?.enabled == false)
    }
}

private extension CommandRouter {
    func nhmInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func nhmPanel(leashedTo t: UUID) -> Panel {
        let p = Panel(id: UUID(), name: "Rede", pluginId: "network", placement: .canvas, state: [:])
        ws.panels.append(p)
        ws.connections.append(Connection(a: t, b: p.id))
        return p
    }
}
