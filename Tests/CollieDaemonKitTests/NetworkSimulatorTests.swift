import Testing
import Foundation
import os
import CollieProtocol
import CollieNetwork
import CollieCore
import CollieDevice
@testable import CollieDaemonKit

/// A fake Mac for `SimulatorNetworkSetup`: its network services and their proxies, the booted simulators, every call.
/// Nothing here runs the real tool: the seams answer from this state.
private final class FakeMac: @unchecked Sendable {
    struct State {
        var services: [(name: String, enabled: Bool, ip: String?)] = [("Wi-Fi", true, "192.168.1.5")]
        var web: [String: SimulatorNetworkSetup.Proxy] = [:], secure: [String: SimulatorNetworkSetup.Proxy] = [:]
        var booted: [String] = ["SIM-A"]
        var failAddCert = false
        var calls: [String] = []
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let stage: URL
    init() {
        stage = FileManager.default.temporaryDirectory.appendingPathComponent("collie-sim-\(UUID().uuidString)/network/sim-stage.json")
    }
    func set(_ f: @Sendable (inout State) -> Void) { state.withLock { f(&$0) } }
    var calls: [String] { state.withLock { $0.calls } }
    var changes: [String] { calls.filter { $0.contains("-set") || $0.contains("add-root-cert") || $0.contains("reset") } }
    func proxy(_ secure: Bool, _ svc: String = "Wi-Fi") -> SimulatorNetworkSetup.Proxy? { state.withLock { secure ? $0.secure[svc] : $0.web[svc] } }

    var setup: SimulatorNetworkSetup {
        SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in try self.fakeNetworksetup(a) },
                              simctl: { a throws(ProtocolError) in try self.fakeSimctl(a) }, stage: stage)
    }

    private func locked(_ f: (inout State) throws(ProtocolError) -> String) throws(ProtocolError) -> String {
        let r = state.withLockUnchecked { s -> Result<String, ProtocolError> in
            do throws(ProtocolError) { return .success(try f(&s)) } catch { return .failure(error) }
        }
        return try r.get()
    }

    private func fakeNetworksetup(_ a: [String]) throws(ProtocolError) -> String {
        try locked { (s: inout State) throws(ProtocolError) -> String in
            s.calls.append("ns " + a.joined(separator: " "))
            func show(_ p: SimulatorNetworkSetup.Proxy?) -> String {
                let p = p ?? .init(enabled: false, host: "", port: 0)
                return "Enabled: \(p.enabled ? "Yes" : "No")\nServer: \(p.host)\nPort: \(p.port)\nAuthenticated Proxy Enabled: 1\n"
            }
            switch a[0] {
            case "-listallnetworkservices":
                return "An asterisk (*) denotes that a network service is disabled.\n"
                    + s.services.map { ($0.enabled ? "" : "*") + $0.name }.joined(separator: "\n")
            case "-getinfo":
                let ip = s.services.first { $0.name == a[1] }?.ip ?? "none"
                return "Manual Configuration\nIP address: \(ip)\nSubnet mask: 255.255.255.0\n"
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

    private func fakeSimctl(_ a: [String]) throws(ProtocolError) -> String {
        try locked { (s: inout State) throws(ProtocolError) -> String in
            s.calls.append("simctl " + a.joined(separator: " "))
            if a.starts(with: ["list", "devices", "booted", "-j"]) {
                let devs = s.booted.map { #"{"udid":"\#($0)","name":"iPhone \#($0)","state":"Booted","isAvailable":true}"# }
                return #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-0":[\#(devs.joined(separator: ","))]}}"#
            }
            if a.count == 4, a[0] == "keychain", a[2] == "add-root-cert" {
                if s.failAddCert { throw ProtocolError(code: .internal, message: "simctl keychain failed") }
                return ""
            }
            if a.count == 3, a[0] == "keychain", a[2] == "reset" { return "" }
            throw ProtocolError(code: .internal, message: "unexpected simctl \(a)")
        }
    }
}

private final class StillProxy: NetworkProxy {
    let port: Int
    let caCert = URL(fileURLWithPath: "/tmp/fake-ca.pem")
    let upstreamCA = UpstreamCA(url: URL(fileURLWithPath: "/tmp/fake-up.pem"), mode: .system, certs: nil, reason: nil)
    let lines: AsyncStream<String>
    private let cont: AsyncStream<String>.Continuation
    init(port: Int) { self.port = port; (lines, cont) = AsyncStream.makeStream(of: String.self) }
    func consumed(_ line: String) {}
    var dropped: Int { 0 }
    var exited: Int32? { nil }
    func restart() async throws(ProtocolError) -> any NetworkProxy { StillProxy(port: port) }
    func stop() { cont.finish() }
}

private struct NoAdb: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        throw ProtocolError(code: .internal, message: "emulator path used")
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
}

@Suite struct NetworkSimulatorTests {
    private let ca = URL(fileURLWithPath: "/tmp/collie-ca.pem")
    private let ours = SimulatorNetworkSetup.ours(40100)
    private let charles = SimulatorNetworkSetup.Proxy(enabled: true, host: "10.0.0.2", port: 8888)

    private func service(_ mac: FakeMac) -> NetworkService {
        NetworkService(pollInterval: .seconds(3600), startProxy: { _ throws(ProtocolError) in StillProxy(port: 40100) },
                       device: { NoAdb() }, onlineEmulators: { [] }, simulators: { [] },
                       simulatorDevice: mac.setup, emit: { _, _, _ in })
    }

    // MARK: attach

    @Test func twoBootedWithoutAllSimsRefusesAndTouchesNothing() async throws {
        let mac = FakeMac(); mac.set { $0.booted = ["SIM-A", "SIM-B"] }
        do { try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca); Issue.record("attached") }
        catch { #expect(error.code == .invalidArgs && error.message.contains("--all-sims")) }
        #expect(mac.changes.isEmpty && mac.setup.readStage() == nil)
    }

    @Test func allSimsWithTwoBootedGivesTheCAToEach() async throws {
        let mac = FakeMac(); mac.set { $0.booted = ["SIM-A", "SIM-B"] }
        try await mac.setup.attach(target: "sim:*", port: 40100, caCert: ca)
        #expect(mac.calls.contains("simctl keychain SIM-A add-root-cert /tmp/collie-ca.pem"))
        #expect(mac.calls.contains("simctl keychain SIM-B add-root-cert /tmp/collie-ca.pem"))
        #expect(mac.setup.readStage()?.sims == ["SIM-A", "SIM-B"])
    }

    @Test func oneBootedSetsWebAndSecureAndWritesTheStage() async throws {
        let mac = FakeMac(); mac.set { $0.web["Wi-Fi"] = charles }
        let log = try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        #expect(mac.proxy(false) == ours && mac.proxy(true) == ours)
        #expect(log == ["web: 127.0.0.1:40100", "secure: 127.0.0.1:40100", "ca: SIM-A"])
        let st = try #require(mac.setup.readStage())
        #expect(st.service == "Wi-Fi" && st.port == 40100 && st.web == charles && st.secure == .init(enabled: false, host: "", port: 0))
    }

    @Test func aSecondAttachChangesNothing() async throws {
        let mac = FakeMac()
        try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        let before = mac.changes.count
        let log = try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        #expect(log.isEmpty && mac.changes.count == before)
        #expect(mac.setup.readStage()?.web == .init(enabled: false, host: "", port: 0))   // "previous" is never our own value
    }

    @Test func aSecondAttachRepairsOnlyWhatIsMissing() async throws {
        let mac = FakeMac()
        try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        mac.set { $0.secure["Wi-Fi"]?.enabled = false; $0.calls = [] }   // the owner switched HTTPS off in System Settings
        let log = try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        #expect(log == ["secure: 127.0.0.1:40100"] && mac.proxy(true) == ours)
        #expect(!mac.changes.contains { $0.contains("-setwebproxy ") || $0.contains("add-root-cert") })
    }

    @Test func picksTheFirstEnabledServiceWithAnIP() async throws {
        let mac = FakeMac()
        mac.set { $0.services = [("Ethernet", false, "10.1.1.1"), ("Thunderbolt Bridge", true, nil), ("Wi-Fi", true, "192.168.1.5")] }
        try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        #expect(mac.setup.readStage()?.service == "Wi-Fi" && mac.proxy(false) == ours && mac.proxy(false, "Ethernet") == nil)
    }

    @Test func noActiveServiceIsUnavailableAndTouchesNothing() async throws {
        let mac = FakeMac(); mac.set { $0.services = [("Wi-Fi", false, "192.168.1.5"), ("Ethernet", true, nil)] }
        do { try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca); Issue.record("attached") }
        catch { #expect(error.code == .unavailable && error.message.contains("-listallnetworkservices")) }
        #expect(mac.changes.isEmpty && mac.setup.readStage() == nil)
    }

    @Test func aSimulatorNotBootedIsNotFound() async throws {
        let mac = FakeMac()
        do { try await mac.setup.attach(target: "sim:OTHER", port: 40100, caCert: ca); Issue.record("attached") }
        catch { #expect(error.code == .notFound) }
        #expect(mac.changes.isEmpty)
    }

    @Test func simctlFailingMidAttachUndoesTheProxy() async throws {
        let mac = FakeMac(); mac.set { $0.web["Wi-Fi"] = self.charles; $0.failAddCert = true }
        do { try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca); Issue.record("attached") }
        catch { #expect(error.message.contains("keychain")) }
        #expect(mac.proxy(false) == charles && mac.proxy(true)?.enabled == false)
        #expect(mac.setup.readStage() == nil)
    }

    // MARK: detach

    @Test func detachRestoresAnotherAppsProxy() async throws {
        let mac = FakeMac(); mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.charles }
        try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        try await mac.setup.detach(purge: false)
        #expect(mac.proxy(false) == charles && mac.proxy(true) == charles)
        #expect(mac.setup.readStage() == nil && !mac.calls.contains { $0.contains("reset") })
    }

    @Test func detachRestoresAProxyThatWasOff() async throws {
        let off = SimulatorNetworkSetup.Proxy(enabled: false, host: "proxy.corp", port: 3128)
        let mac = FakeMac(); mac.set { $0.web["Wi-Fi"] = off }
        try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        try await mac.setup.detach(purge: false)
        #expect(mac.proxy(false) == off && mac.proxy(true)?.enabled == false)
    }

    @Test func detachLeavesAProxySomeoneChangedSince() async throws {
        let mac = FakeMac()
        try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        let log = try await mac.setup.detach(purge: false)
        #expect(mac.proxy(false) == charles && mac.proxy(true)?.enabled == false && log.contains("web: left (not ours)"))
    }

    @Test func purgeResetsTheSimulatorsKeychain() async throws {
        let mac = FakeMac()
        try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        try await mac.setup.detach(purge: true)
        #expect(mac.calls.contains("simctl keychain SIM-A reset"))
    }

    // MARK: reconcile

    @Test func reconcileUndoesAnOrphanProxy() async throws {
        let mac = FakeMac(); mac.set { $0.secure["Wi-Fi"] = self.charles }
        try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)   // a daemon that then crashed
        #expect(try await mac.setup.reconcile(target: "sim:*", activePort: nil, caCert: nil) == .detached)
        #expect(mac.proxy(true) == charles && mac.proxy(false)?.enabled == false && mac.setup.readStage() == nil)
    }

    @Test func reconcileDropsAnOrphanStage() async throws {
        let mac = FakeMac()
        try mac.setup.writeStage(.init(service: "Wi-Fi", port: 40100, web: charles, secure: charles))   // proxy never set
        #expect(try await mac.setup.reconcile(target: "sim:*", activePort: nil, caCert: nil) == .detached)
        #expect(mac.setup.readStage() == nil && mac.changes.isEmpty)
    }

    @Test func reconcileWithNoStageRunsNothing() async throws {
        let mac = FakeMac()
        #expect(try await mac.setup.reconcile(target: "sim:*", activePort: nil, caCert: nil) == .none)
        #expect(mac.calls.isEmpty)
    }

    // MARK: stage

    @Test func theStageHoldsOnlyWhatIsNeededAndIs0600() async throws {
        let mac = FakeMac(); mac.set { $0.web["Wi-Fi"] = self.charles; $0.services.append(("VPN", true, "10.8.0.2")) }
        try await mac.setup.attach(target: "sim:SIM-A", port: 40100, caCert: ca)
        let attrs = try FileManager.default.attributesOfItem(atPath: mac.stage.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let o = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: mac.stage)) as? [String: Any])
        #expect(Set(o.keys) == ["v", "service", "port", "web", "secure", "sims"])
        #expect(Set((o["web"] as? [String: Any])?.keys ?? [:].keys) == ["enabled", "host", "port"])   // no auth, no bypass list
        #expect(!String(decoding: try Data(contentsOf: mac.stage), as: UTF8.self).contains("VPN"))
    }

    @Test func aStageFromANewerBuildStillDecodes() throws {
        let mac = FakeMac()
        try FileManager.default.createDirectory(at: mac.stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"v":2,"service":"Wi-Fi","port":1,"web":{"enabled":false,"host":"","port":0},"secure":{"enabled":false,"host":"","port":0},"bypass":"x"}"#.utf8)
            .write(to: mac.stage)
        #expect(mac.setup.readStage()?.sims == [] && mac.setup.readStage()?.port == 1)
    }

    // MARK: NetworkService

    @Test func serviceAttachSaysSystemProxyCoverageAndStopRestores() async throws {
        let mac = FakeMac(); mac.set { $0.web["Wi-Fi"] = self.charles }
        let s = service(mac)
        guard case .object(let o) = try await s.attach("sim:SIM-A") else { Issue.record("not an object"); return }
        #expect(o["coverage"] == .string("system-proxy") && o["target"] == .string("sim:SIM-A") && o["sdk"] == nil)
        #expect(mac.proxy(false) == ours)
        await s.stop()
        #expect(mac.proxy(false) == charles && mac.setup.readStage() == nil)
    }

    @Test func serviceDetachPurgeResets() async throws {
        let mac = FakeMac()
        let s = service(mac)
        _ = try await s.attach("sim:SIM-A")
        _ = try await s.detach("sim:SIM-A", purge: true)
        #expect(mac.calls.contains("simctl keychain SIM-A reset") && mac.proxy(true)?.enabled == false)
        #expect(await s.attached.isEmpty)
    }

    @Test func serviceRefusesASecondSimulatorSession() async throws {
        let mac = FakeMac(); mac.set { $0.booted = ["SIM-A", "SIM-B"] }
        let s = service(mac)
        _ = try await s.attach("sim:*")
        mac.set { $0.booted = ["SIM-A"] }
        do { _ = try await s.attach("sim:SIM-A"); Issue.record("attached") } catch { #expect(error.code == .invalidArgs) }
        #expect(await s.attached == ["sim:*"])
        await s.stop()
    }

    @Test func serviceStartUndoesWhatACrashedDaemonLeft() async throws {
        let mac = FakeMac(); mac.set { $0.web["Wi-Fi"] = self.charles }
        try await mac.setup.attach(target: "sim:SIM-A", port: 40099, caCert: ca)
        await service(mac).reconcileAtStart()
        #expect(mac.proxy(false) == charles && mac.setup.readStage() == nil)
    }

    @Test func serviceListsSimulatorsAsAvailableWhenWired() async throws {
        let s = NetworkService(pollInterval: .seconds(3600), startProxy: { _ throws(ProtocolError) in StillProxy(port: 1) },
                               device: { NoAdb() }, onlineEmulators: { [] },
                               simulators: { [SimDevice(udid: "SIM-A", name: "iPhone 16", state: "booted", runtime: "iOS 26.0")] },
                               simulatorDevice: FakeMac().setup, emit: { _, _, _ in })
        guard case .array(let rows) = await s.targets(terminals: []) else { Issue.record("not an array"); return }
        let sim = rows.first { if case .object(let o) = $0 { o["id"] == .string("sim:SIM-A") } else { false } }
        guard case .object(let o)? = sim else { Issue.record("no sim row"); return }
        #expect(o["state"] == .string("available") && o["reason"] == nil)
    }
}
