import Testing
import Foundation
import os
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n12: the Mac's system proxy stage made robust: ours is any port of the stage, one queue for every attach, detach,
/// reconcile and retry of the system proxy, a failed orphan restore retried, the watchdog for simulators too, and the
/// host CA's removal never racing a re-attach. A fake Mac answers `networksetup`, `simctl` and `security` from its state,
/// logs every call, can fail a given call and can park one (a pause point the test opens). Nothing touches this Mac.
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
        var trusted: Set<String> = []
        /// Calls that fail once each (prefix of the joined argv), and every networksetup call.
        var fail: [String] = [], failAll = false
        /// A networksetup call parked until `pauseGate` opens (once).
        var pauseOn: String?
        /// security calls parked until `keychainGate` opens: those with this prefix, or all.
        var blockOn: String?, blocked = false
        var failRestart = false
        /// d7-3: simctl calls that fail once each (prefix); `thenFailAll`: such a failure also fails every networksetup after.
        var failSimctl: [String] = [], thenFailAll = false
        var log: [String] = []
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let pauseGate = Gate(), keychainGate = Gate(), paused = Gate(), keychainReached = Gate()
    let proxies = OSAllocatedUnfairLock(initialState: [DyingProxy]())
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-n12-\(UUID().uuidString)")
    var root: URL { dir.appendingPathComponent("root") }
    var stage: URL { root.appendingPathComponent("network/sim-stage.json") }
    var hostConfdir: URL { HostNetworkSetup.confdir(root: root) }
    var hostCA: URL { MitmProcess.caCert(in: hostConfdir) }
    var legacyCA: URL { MitmProcess.caCert(in: HostNetworkSetup.sharedConfdir(root: root)) }

    init(legacy: Bool = false) {
        try? MitmProcess.prepareConfdir(hostConfdir); try? MitmProcess.prepareConfdir(HostNetworkSetup.sharedConfdir(root: root))
        FileManager.default.createFile(atPath: hostCA.path, contents: Data("HOST CA".utf8))
        FileManager.default.createFile(atPath: legacyCA.path, contents: Data("SHARED CA".utf8))
        if legacy { set { $0.trusted.insert(self.legacyCA.path) } }
    }
    deinit { pauseGate.open(); keychainGate.open(); try? FileManager.default.removeItem(at: dir) }

    func set(_ f: @Sendable (inout State) -> Void) { state.withLock { f(&$0) } }
    func note(_ s: String) { state.withLock { $0.log.append(s) } }
    var log: [String] { state.withLock { $0.log } }
    func proxy(_ secure: Bool) -> SimulatorNetworkSetup.Proxy? { state.withLock { secure ? $0.secure["Wi-Fi"] : $0.web["Wi-Fi"] } }
    func trusted(_ u: URL) -> Bool { state.withLock { $0.trusted.contains(u.path) } }
    var latest: DyingProxy? { proxies.withLock { $0.last } }

    var sim: SimulatorNetworkSetup {
        SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in try await self.networksetup(a) },
                              simctl: { a throws(ProtocolError) in try self.simctl(a) }, stage: stage)
    }
    var host: HostNetworkSetup {
        HostNetworkSetup(
            proxy: SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in try await self.networksetup(a) },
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

    private func networksetup(_ a: [String]) async throws(ProtocolError) -> String {
        let joined = a.joined(separator: " ")
        let park = state.withLock { s -> Bool in
            guard let p = s.pauseOn, joined.hasPrefix(p) else { return false }
            s.pauseOn = nil; s.log.append("paused " + joined); return true
        }
        if park { paused.open(); await pauseGate.wait() }
        return try locked { (s: inout State) throws(ProtocolError) -> String in
            s.log.append("ns " + joined)
            func show(_ p: SimulatorNetworkSetup.Proxy?) -> String {
                let p = p ?? .init(enabled: false, host: "", port: 0)
                return "Enabled: \(p.enabled ? "Yes" : "No")\nServer: \(p.host)\nPort: \(p.port)\n"
            }
            if let i = s.fail.firstIndex(where: { joined.hasPrefix($0) }) { s.fail.remove(at: i); throw ProtocolError(code: .unavailable, message: "networksetup: no authorization") }
            if s.failAll {
                throw ProtocolError(code: .unavailable, message: "networksetup: no authorization")
            }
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

    private func simctl(_ a: [String]) throws(ProtocolError) -> String {
        let joined = a.joined(separator: " ")
        note("simctl " + joined)
        let fails = state.withLock { s -> Bool in
            guard let i = s.failSimctl.firstIndex(where: { joined.hasPrefix($0) }) else { return false }
            s.failSimctl.remove(at: i); if s.thenFailAll { s.failAll = true }; return true
        }
        if fails { throw ProtocolError(code: .unavailable, message: "simctl: \(joined) failed") }
        if a.starts(with: ["list", "devices", "booted", "-j"]) {
            return #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-0":[{"udid":"SIM-A","name":"iPhone SIM-A","state":"Booted","isAvailable":true}]}}"#
        }
        return ""
    }

    private func security(_ a: [String]) async throws(ProtocolError) -> String {
        let joined = a.joined(separator: " ")
        note("security " + joined)
        let park = state.withLock { s in s.blocked || s.blockOn.map { joined.hasPrefix($0) } == true }
        if park { keychainReached.open(); await keychainGate.wait() }
        return try locked { (s: inout State) throws(ProtocolError) -> String in
            switch a[0] {
            case "verify-cert":
                guard s.trusted.contains(a[2]) else { throw ProtocolError(code: .unavailable, message: "CSSMERR_TP_NOT_TRUSTED") }
                return "...certificate verification successful."
            case "add-trusted-cert": s.trusted.insert(a.last!); return ""
            case "remove-trusted-cert": s.trusted.remove(a[1]); return ""
            default: throw ProtocolError(code: .internal, message: "unexpected security \(a)")
            }
        }
    }
}

/// A mitmdump that can die; its restart fails while the Mac says so.
private final class DyingProxy: NetworkProxy, @unchecked Sendable {
    let port: Int, caCert: URL
    let upstreamCA = UpstreamCA(url: URL(fileURLWithPath: "/tmp/fake-up.pem"), mode: .system, certs: nil, reason: nil)
    let lines: AsyncStream<String>
    private let cont: AsyncStream<String>.Continuation
    private let dead = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    unowned let mac: FakeMac
    init(port: Int, ca: URL, mac: FakeMac) { self.port = port; caCert = ca; self.mac = mac; (lines, cont) = AsyncStream.makeStream(of: String.self) }
    func consumed(_ line: String) {}
    var dropped: Int { 0 }
    var exited: Int32? { dead.withLock { $0 } }
    func die() { dead.withLock { $0 = 137 } }
    func restart() async throws(ProtocolError) -> any NetworkProxy {
        mac.note("restart")
        if mac.state.withLock({ $0.failRestart }) { throw ProtocolError(code: .internal, message: "mitmdump exited") }
        let p = DyingProxy(port: port, ca: caCert, mac: mac)
        mac.proxies.withLock { $0.append(p) }
        return p
    }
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

@Suite(.serialized) struct NetworkSystemProxyStageTests {
    private let charles = SimulatorNetworkSetup.Proxy(enabled: true, host: "10.0.0.2", port: 8888)
    private let squid = SimulatorNetworkSetup.Proxy(enabled: false, host: "10.0.0.3", port: 3128)
    private static let hostPort = 40600

    private func service(_ mac: FakeMac) -> NetworkService {
        let port = OSAllocatedUnfairLock(initialState: 42000), ca = mac.dir.appendingPathComponent("emu-ca.pem")
        let rules = RuleStore(file: mac.dir.appendingPathComponent("rules/all.json"), active: mac.dir.appendingPathComponent("run/rules.json"))
        return NetworkService(pollInterval: .seconds(3600), rules: rules,
                              startProxy: { _ throws(ProtocolError) in
                                  let p = DyingProxy(port: port.withLock { $0 += 1; return $0 }, ca: ca, mac: mac)
                                  mac.proxies.withLock { $0.append(p) }
                                  return p
                              },
                              device: { NoAdb() }, onlineEmulators: { [] }, simulatorDevice: mac.sim, hostDevice: mac.host,
                              startHostProxy: { _ throws(ProtocolError) in
                                  mac.note("host proxy start")
                                  let p = DyingProxy(port: Self.hostPort, ca: mac.hostCA, mac: mac)
                                  mac.proxies.withLock { $0.append(p) }
                                  return p
                              },
                              emit: { _, _, _ in })
    }

    /// Waits (bounded) until an operation is parked in the system proxy's queue.
    private func queued(_ s: NetworkService) async throws {
        var n = 0
        for _ in 0..<2000 { n = await s.systemProxyQueued; if n > 0 { break }; try await Task.sleep(for: .milliseconds(1)) }
        #expect(n > 0)
    }

    private func refusal(_ f: () async throws(ProtocolError) -> JSONValue) async -> String? {
        do throws(ProtocolError) { _ = try await f(); return nil } catch { return error.code == .invalidArgs ? error.message : nil }
    }

    // MARK: 1. ours is any port of the stage

    @Test func detachWithTheMacOnAnOlderPortOfTheStageRestoresTheOriginal() async throws {
        let mac = FakeMac()
        var st = SimulatorNetworkSetup.Stage(service: "Wi-Fi", port: 42002, web: charles, secure: squid)
        st.ports = [42001, 42002]
        try mac.sim.writeStage(st)
        mac.set { $0.web["Wi-Fi"] = SimulatorNetworkSetup.ours(42001); $0.secure["Wi-Fi"] = SimulatorNetworkSetup.ours(42001) }
        let log = try await mac.sim.detach(purge: false)
        #expect(!log.contains { $0.contains("not ours") }, "\(log)")
        #expect(mac.proxy(false) == charles && mac.proxy(true) == squid)
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path))
    }

    @Test func aRestoreThatFailsKeepsTheStageForTheRetry() async throws {
        let mac = FakeMac()
        var st = SimulatorNetworkSetup.Stage(service: "Wi-Fi", port: 42002, web: charles, secure: squid)
        st.ports = [42001, 42002]
        try mac.sim.writeStage(st)
        mac.set { $0.web["Wi-Fi"] = SimulatorNetworkSetup.ours(42001); $0.secure["Wi-Fi"] = SimulatorNetworkSetup.ours(42002) }
        mac.set { $0.fail = ["-setsecurewebproxy"] }
        await #expect(throws: ProtocolError.self) { try await mac.sim.detach(purge: false) }
        #expect(mac.sim.readStage() == st)   // the stage goes only after both are back
        mac.set { $0.fail = [] }
        _ = try await mac.sim.detach(purge: false)
        #expect(mac.proxy(false) == charles && mac.proxy(true) == squid)
    }

    @Test func anotherAppsProxyAndAnOffProxyOnOurPortAreLeftAlone() async throws {
        let mac = FakeMac()
        try mac.sim.writeStage(.init(service: "Wi-Fi", port: 42001, web: charles, secure: squid))
        let off = SimulatorNetworkSetup.Proxy(enabled: false, host: "127.0.0.1", port: 42001)
        let other = SimulatorNetworkSetup.Proxy(enabled: true, host: "10.9.9.9", port: 9090)
        mac.set { $0.web["Wi-Fi"] = other; $0.secure["Wi-Fi"] = off }
        let log = try await mac.sim.detach(purge: false)
        #expect(log.filter { $0.contains("left (not ours)") }.count == 2)
        #expect(mac.proxy(false) == other && mac.proxy(true) == off)
        #expect(!mac.log.contains { $0.hasPrefix("ns -set") })
    }

    @Test func aFirstAttachThatFailsHalfWayRestoresBothProxies() async throws {
        let mac = FakeMac()
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid; $0.fail = ["-setsecurewebproxy"] }
        await #expect(throws: ProtocolError.self) { try await mac.sim.attach(target: "sim:SIM-A", port: 42001, caCert: mac.hostCA) }
        #expect(mac.proxy(false) == charles && mac.proxy(true) == squid)
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path))
    }

    @Test func aPartialAttachOverAnOldStageRestoresBothToTheOriginal() async throws {
        let mac = FakeMac(), s = service(mac)
        try mac.sim.writeStage(.init(service: "Wi-Fi", port: 41000, web: charles, secure: squid, sims: ["SIM-A"]))
        mac.set { $0.web["Wi-Fi"] = SimulatorNetworkSetup.ours(41000); $0.secure["Wi-Fi"] = SimulatorNetworkSetup.ours(41000) }
        mac.set { $0.fail = ["-setsecurewebproxy"] }
        await #expect(throws: ProtocolError.self) { try await s.attach("sim:SIM-A") }   // web on 42001, secure still on 41000
        #expect(mac.proxy(false) == charles && mac.proxy(true) == squid)   // the other app's proxy, identical
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path))
        #expect(!(await s.isAttached("sim:SIM-A")))
    }

    @Test func mergeLegacyKeepsEveryPortAndTheOrphanReconcileRestores() async throws {
        let mac = FakeMac()
        let legacy = mac.root.appendingPathComponent("network/host-stage.json")
        let old = SimulatorNetworkSetup(networksetup: { _ in "" }, simctl: { _ in "" }, stage: legacy)
        try old.writeStage(.init(service: "Wi-Fi", port: 40600, web: charles, secure: squid))   // A: the original
        try mac.sim.writeStage(.init(service: "Wi-Fi", port: 42001, web: SimulatorNetworkSetup.ours(40600),
                                     secure: SimulatorNetworkSetup.ours(40600), sims: ["SIM-A"]))   // B: saw A as "before"
        SimulatorNetworkSetup.mergeLegacy(legacy, into: mac.stage)
        let st = try #require(mac.sim.readStage())
        #expect(Set(st.ports) == [40600, 42001] && st.web == charles && st.secure == squid)
        mac.set { $0.web["Wi-Fi"] = SimulatorNetworkSetup.ours(42001); $0.secure["Wi-Fi"] = SimulatorNetworkSetup.ours(42001) }   // B on the Mac
        await service(mac).reconcileAtStart()
        #expect(mac.proxy(false) == charles && mac.proxy(true) == squid)
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path))
    }

    @Test func mergeLegacyWithTheMacOnTheOtherPortRestoresToo() async throws {
        let mac = FakeMac()
        let legacy = mac.root.appendingPathComponent("network/host-stage.json")
        let old = SimulatorNetworkSetup(networksetup: { _ in "" }, simctl: { _ in "" }, stage: legacy)
        try old.writeStage(.init(service: "Wi-Fi", port: 40600, web: charles, secure: squid))
        try mac.sim.writeStage(.init(service: "Wi-Fi", port: 42001, web: SimulatorNetworkSetup.ours(40600),
                                     secure: SimulatorNetworkSetup.ours(40600), sims: ["SIM-A"]))
        SimulatorNetworkSetup.mergeLegacy(legacy, into: mac.stage)
        mac.set { $0.web["Wi-Fi"] = SimulatorNetworkSetup.ours(40600); $0.secure["Wi-Fi"] = SimulatorNetworkSetup.ours(42001) }
        await service(mac).reconcileAtStart()
        #expect(mac.proxy(false) == charles && mac.proxy(true) == squid)
    }

    // MARK: 2. one queue

    @Test func theOldPendingDetachRetryNeverRemovesTheStageOfANewAttach() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid }
        _ = try await s.attachHost(only: ["api.x.com"])
        mac.set { $0.failAll = true }
        await #expect(throws: ProtocolError.self) { try await s.detachHost(removeCA: false) }
        #expect(obj(await s.status("host"))["pendingDetach"] == .bool(true))
        mac.set { $0.failAll = false; $0.pauseOn = "-getwebproxy" }
        let retry = Task { await s.reconcileSessions() }   // the poller's retry of pendingDetach[host], parked mid-way
        await mac.paused.wait()
        let attach = Task { () throws(ProtocolError) -> JSONValue in try await s.attachHost(only: ["api.x.com"]) }
        try await queued(s)   // the attach waits for its turn
        mac.pauseGate.open()
        await retry.value
        _ = try await attach.value
        #expect(await s.isAttached("host"))
        let st = try #require(mac.sim.readStage())   // the live session has its stage
        #expect(st.web == charles && st.secure == squid && st.owner == "host")
        #expect(mac.proxy(false) == SimulatorNetworkSetup.ours(Self.hostPort))
        let log = mac.log
        let restore = try #require(log.firstIndex { $0 == "ns -setwebproxy Wi-Fi 10.0.0.2 8888" })
        let on = try #require(log.lastIndex { $0 == "ns -setwebproxy Wi-Fi 127.0.0.1 \(Self.hostPort)" })
        #expect(restore < on)   // the old detach ran whole, then the new attach
        _ = try await s.detachHost(removeCA: false)
        #expect(mac.proxy(false) == charles && mac.proxy(true) == squid)
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path))
    }

    @Test func aDetachAndAnAttachOfTheSameSimulatorTogetherEndConsistent() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attach("sim:SIM-A")
        mac.set { $0.pauseOn = "-getwebproxy" }
        let detach = Task { () throws(ProtocolError) -> JSONValue in try await s.detach("sim:SIM-A") }
        await mac.paused.wait()
        let attach = Task { () throws(ProtocolError) -> JSONValue in try await s.attach("sim:SIM-A") }
        try await queued(s)
        mac.pauseGate.open()
        _ = try await detach.value
        _ = try await attach.value
        #expect(await s.isAttached("sim:SIM-A"))
        #expect(mac.sim.readStage()?.web == charles)
        _ = try await s.detach("sim:SIM-A")
        #expect(mac.proxy(false) == charles && !FileManager.default.fileExists(atPath: mac.stage.path))
    }

    @Test func theOrphanCheckRunsInsideItsTurnNotBeforeTheAttachWaitingAhead() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.pauseOn = "-setsecurewebproxy " }
        let attach = Task { () throws(ProtocolError) -> JSONValue in try await s.attach("sim:SIM-A") }
        await mac.paused.wait()   // the attach holds the turn, its stage written
        let poll = Task { await s.reconcileSessions() }
        try await queued(s)
        mac.pauseGate.open()
        _ = try await attach.value
        await poll.value
        #expect(await s.isAttached("sim:SIM-A"))
        #expect(mac.sim.readStage() != nil && mac.proxy(true) == SimulatorNetworkSetup.ours(42001))
    }

    @Test func aCancelledAttachsUndoLeavesTheNewerAttachsStage() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.pauseOn = "-setwebproxy " }
        let first = Task { () throws(ProtocolError) -> JSONValue in try await s.attach("sim:SIM-A") }
        await mac.paused.wait()
        // the detach cancels the attach's task, which unparks its fake call: no queue to wait for, only the outcome
        let detach = Task { () throws(ProtocolError) -> JSONValue in try await s.detach("sim:SIM-A") }
        mac.pauseGate.open()
        await #expect(throws: ProtocolError.self) { try await first.value }
        _ = try await detach.value
        _ = try await s.attach("sim:SIM-A")
        #expect(mac.sim.readStage()?.web == charles && mac.proxy(false) == SimulatorNetworkSetup.ours(42002))
        _ = try await s.detach("sim:SIM-A")
        #expect(mac.proxy(false) == charles)
    }

    // MARK: 3. a failed orphan restore is retried

    @Test func aFailedOrphanRestoreAtStartIsPendingAndRetried() async throws {
        let mac = FakeMac()
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await service(mac).attachHost(only: ["api.x.com"])   // that daemon "crashes"
        let s = service(mac)
        mac.set { $0.failAll = true }
        await s.reconcileAtStart()
        #expect(obj(await s.status("host"))["pendingDetach"] == .bool(true))
        #expect(await s.polling)
        #expect(mac.sim.readStage() != nil)
        mac.set { $0.failAll = false }
        await s.reconcileSessions()
        #expect(mac.proxy(false) == charles && !FileManager.default.fileExists(atPath: mac.stage.path))
        #expect(obj(await s.status("host"))["pendingDetach"] == nil)
        #expect(!(await s.polling))
    }

    @Test func aSimulatorAttachIsRefusedWhileTheHostRestoreIsPending() async throws {
        let mac = FakeMac()
        _ = try await service(mac).attachHost(only: ["api.x.com"])
        let s = service(mac)
        mac.set { $0.failAll = true }
        await s.reconcileAtStart()
        mac.set { $0.failAll = false }
        let why = await refusal { () throws(ProtocolError) in try await s.attach("sim:SIM-A") }
        #expect(why?.contains("restauração pendente") == true || why?.contains("restore pending") == true, "\(why ?? "nil")")
        #expect(!mac.log.contains { $0.hasPrefix("simctl keychain") })
    }

    @Test func aSimulatorsFailedOrphanRestoreIsPendingUnderSimAll() async throws {
        let mac = FakeMac()
        mac.set { $0.secure["Wi-Fi"] = self.charles }
        _ = try await service(mac).attach("sim:SIM-A")
        let s = service(mac)
        mac.set { $0.failAll = true }
        await s.reconcileAtStart()
        #expect(obj(await s.status("sim:*"))["pendingDetach"] == .bool(true))
        mac.set { $0.failAll = false }
        let why = await refusal { () throws(ProtocolError) in try await s.attachHost(only: ["api.x.com"]) }
        #expect(why?.contains("restauração pendente") == true || why?.contains("restore pending") == true, "\(why ?? "nil")")
        await s.reconcileSessions()
        #expect(mac.proxy(true) == charles && !FileManager.default.fileExists(atPath: mac.stage.path))
    }

    // MARK: 4. the watchdog for both

    @Test func theWatchdogTurnsASimulatorsProxyOffBeforeRestarting() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attach("sim:SIM-A")
        let before = mac.log.count
        mac.latest?.die()
        await s.reconcileSessions()
        let after = Array(mac.log.dropFirst(before))
        let off = after.firstIndex { $0 == "ns -setwebproxy Wi-Fi 10.0.0.2 8888" }, restart = after.firstIndex(of: "restart")
        #expect(off != nil && restart != nil && off! < restart!, "\(after)")
        let live = await s.isAttached("sim:SIM-A")
        #expect(mac.proxy(false) == SimulatorNetworkSetup.ours(42001) && live)
    }

    @Test func theWatchdogWithAFailedRestartLeavesTheMacOffForSimulatorAndHost() async throws {
        for target in ["sim:SIM-A", "host"] {
            let mac = FakeMac(), s = service(mac)
            mac.set { $0.web["Wi-Fi"] = self.charles }
            if target == "host" { _ = try await s.attachHost(only: ["api.x.com"]) } else { _ = try await s.attach(target) }
            mac.set { $0.failRestart = true }
            mac.latest?.die()
            await s.reconcileSessions()
            #expect(mac.proxy(false) == charles && mac.proxy(true)?.enabled == false, "\(target)")
            await s.reconcileSessions()   // still dead: never turned back on
            #expect(mac.proxy(false) == charles, "\(target)")
        }
    }

    // MARK: 5. the CA's removal never races a re-attach

    @Test func aCARemovalUnderWayEndsBeforeTheHostsMitmdumpStarts() async throws {
        let mac = FakeMac(), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])
        mac.set { $0.blockOn = "remove-trusted-cert" }
        _ = try await s.detachHost(removeCA: true)
        await mac.keychainReached.wait()   // the prompt is open
        let attach = Task { () throws(ProtocolError) -> JSONValue in try await s.attachHost(only: ["api.x.com"]) }
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(mac.log.filter { $0 == "host proxy start" }.count == 1)   // not started on the confdir being deleted
        mac.keychainGate.open()   // the user accepts the prompt
        _ = try await attach.value
        let log = mac.log
        let removed = try #require(log.firstIndex { $0 == "security remove-trusted-cert \(mac.hostCA.path)" })
        let started = try #require(log.lastIndex(of: "host proxy start"))
        #expect(removed < started)
        let live = await s.isAttached("host")
        #expect(mac.trusted(mac.hostCA) && live)
        #expect(obj(await s.hostStatus())["caTrusted"] == .bool(true))
    }

    @Test func aQueuedCARemovalIsSkippedWhenHostIsOnAgain() async throws {
        let mac = FakeMac(legacy: true), s = service(mac)
        mac.set { $0.blockOn = "remove-trusted-cert \(mac.legacyCA.path)" }
        await s.reconcileAtStart()   // the legacy migration's prompt stays open, at the head of the keychain queue
        await mac.keychainReached.wait()
        _ = try await s.attachHost(only: ["api.x.com"])
        _ = try await s.detachHost(removeCA: true)   // its removal queued behind the open prompt
        _ = try await s.attachHost(only: ["api.x.com"])
        mac.keychainGate.open()
        await s.keychainSettled()
        #expect(!mac.log.contains("security remove-trusted-cert \(mac.hostCA.path)"))
        #expect(FileManager.default.fileExists(atPath: mac.hostCA.path) && mac.trusted(mac.hostCA))
        #expect(await s.isAttached("host"))
        #expect(obj(await s.status("host"))["caTrusted"] == .bool(true))
    }

    @Test func theStatusSaysWhatTheKeychainSays() async throws {
        let mac = FakeMac(), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])
        #expect(obj(await s.status("host"))["caTrusted"] == .bool(true))
        mac.set { $0.trusted.remove(mac.hostCA.path) }   // the trust taken away behind Collie's back
        #expect(obj(await s.hostStatus())["caTrusted"] == .bool(false))
        #expect(obj(await s.status("host"))["caTrusted"] == .bool(false))
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled()
        #expect(obj(await s.hostStatus())["caTrusted"] == .bool(false))
    }

    // MARK: n10 still holds: a keychain stuck forever never keeps the Mac on our proxy

    @Test func aStuckKeychainNeverHoldsDetachHostStopOrTheWatchdog() async throws {
        for way in ["detach-host", "stop", "watchdog"] {
            let mac = FakeMac(), s = service(mac)
            defer { mac.keychainGate.open() }
            mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid }
            _ = try await s.attachHost(only: ["api.x.com"])
            await s.keychainSettled()
            mac.set { $0.blocked = true; $0.failRestart = true }
            switch way {
            case "detach-host": _ = try await s.detachHost(removeCA: true)
            case "stop": await s.stop()
            default: mac.latest?.die(); await s.reconcileSessions()
            }
            #expect(mac.proxy(false) == charles && mac.proxy(true) == squid, "\(way)")
        }
    }
}

/// d7-1: a detach undoes the Mac's system proxy only when its target owns the stage (the fakes above: file-private).
@Suite(.serialized) struct SystemProxyOwnershipTests {
    private typealias Stage = SimulatorNetworkSetup.Stage
    private let off = SimulatorNetworkSetup.Proxy(enabled: false, host: "", port: 0)
    private let charles = SimulatorNetworkSetup.Proxy(enabled: true, host: "10.0.0.2", port: 8888)
    private func stage(sims: [String]) -> Stage { Stage(service: "Wi-Fi", port: 42001, web: off, secure: off, sims: sims) }
    private func may(_ st: Stage?, _ target: String, _ live: [String] = []) -> Bool {
        SystemProxyOwnership.mayDetach(stage: st, target: target, liveTargets: live)
    }

    // MARK: pure

    // d7-3: the stage's owner is no longer asked: alone, either kind undoes it
    @Test func aSimulatorsStageHostAloneMayUndo() { #expect(may(stage(sims: ["A"]), "host")) }
    @Test func hostsStageASimulatorAloneMayUndo() { #expect(may(stage(sims: []), "sim:A")) }
    @Test func theSimulatorThatOwnsItAloneMayDetach() { #expect(may(stage(sims: ["A"]), "sim:A")) }
    @Test func hostAloneMayDetachItsOwn() { #expect(may(stage(sims: []), "host", ["emulator-5554", "term:x"])) }
    @Test func anotherSimulatorWhileAIsLiveMayNot() { #expect(!may(stage(sims: ["A"]), "sim:B", ["sim:A"])) }
    @Test func noStageNothingToUndo() { #expect(may(nil, "host", ["sim:A"]) && may(nil, "sim:A", ["host"])) }
    @Test func theOwnerWithAnotherSystemTargetLiveMayNot() {
        #expect(!may(stage(sims: ["A"]), "sim:A", ["sim:*"]))
        #expect(!may(stage(sims: []), "host", ["sim:A"]))
    }
    @Test func itsOwnPendingDetachDoesNotCount() { #expect(may(stage(sims: ["A"]), "sim:A", ["sim:A"])) }
    @Test func theHolderNamesTheLiveTargetElseTheStagesOwner() {
        #expect(SystemProxyOwnership.holder(stage: stage(sims: ["A"]), target: "host", liveTargets: ["emulator-5554", "sim:A"]) == "sim:A")
        #expect(SystemProxyOwnership.holder(stage: stage(sims: ["A"]), target: "host", liveTargets: []) == "sim:A")
        #expect(SystemProxyOwnership.holder(stage: stage(sims: []), target: "sim:B", liveTargets: []) == "host")
    }

    // MARK: with NetworkService

    private func service(_ mac: FakeMac) -> NetworkService {
        let port = OSAllocatedUnfairLock(initialState: 42000), ca = mac.dir.appendingPathComponent("emu-ca.pem")
        let rules = RuleStore(file: mac.dir.appendingPathComponent("rules/all.json"), active: mac.dir.appendingPathComponent("run/rules.json"))
        return NetworkService(pollInterval: .seconds(3600), rules: rules,
                              startProxy: { _ throws(ProtocolError) in
                                  let p = DyingProxy(port: port.withLock { $0 += 1; return $0 }, ca: ca, mac: mac)
                                  mac.proxies.withLock { $0.append(p) }
                                  return p
                              },
                              device: { NoAdb() }, onlineEmulators: { [] }, simulatorDevice: mac.sim, hostDevice: mac.host,
                              startHostProxy: { _ throws(ProtocolError) in
                                  let p = DyingProxy(port: 40600, ca: mac.hostCA, mac: mac)
                                  mac.proxies.withLock { $0.append(p) }
                                  return p
                              },
                              emit: { _, _, _ in })
    }

    private func steps(_ v: JSONValue) -> [String] {
        guard case .array(let a)? = obj(v)["steps"] else { return [] }
        return a.compactMap { if case .string(let s) = $0 { s } else { nil } }
    }

    private func nsSets(_ mac: FakeMac) -> Int { mac.log.filter { $0.hasPrefix("ns -set") }.count }

    @Test func detachHostWithASimulatorAttachedLeavesTheMacAlone() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attach("sim:SIM-A")
        let before = nsSets(mac), st = mac.sim.readStage()
        let out = try await s.detachHost(removeCA: false)
        #expect(nsSets(mac) == before)
        #expect(mac.sim.readStage() == st && st != nil)
        #expect(await s.isAttached("sim:SIM-A"))
        #expect(steps(out).contains { $0.hasPrefix("skipped: host") && $0.contains("sim:SIM-A") }, "\(steps(out))")
        #expect(mac.proxy(false) == SimulatorNetworkSetup.ours(42001))
    }

    @Test func aSimulatorsDetachWithHostAttachedLeavesTheMacAlone() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attachHost(only: ["api.x.com"])
        let before = nsSets(mac), st = mac.sim.readStage()
        let out = try await s.detach("sim:SIM-A")
        #expect(nsSets(mac) == before)
        #expect(mac.sim.readStage() == st && st?.owner == "host")
        #expect(await s.isAttached("host"))
        #expect(steps(out).contains { $0.hasPrefix("skipped: sim:SIM-A") && $0.contains("host") }, "\(steps(out))")
        #expect(obj(await s.status("sim:SIM-A"))["pendingDetach"] == nil)
        _ = try await s.detachHost(removeCA: false)
        #expect(mac.proxy(false) == charles && mac.sim.readStage() == nil)
    }

    @Test func theSimulatorAloneRestoresAndRemovesAsBefore() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attach("sim:SIM-A")
        let out = try await s.detach("sim:SIM-A")
        #expect(steps(out).contains("stage: removed"), "\(steps(out))")
        #expect(mac.proxy(false) == charles && mac.sim.readStage() == nil)
    }

    @Test func twoRacingDetachesOnlyTheOwnerTouchesTheStage() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attachHost(only: ["api.x.com"])
        async let h = s.detachHost(removeCA: false)
        async let sim = s.detach("sim:SIM-A")
        let (ho, so) = try await (h, sim)
        // d7-3: no owner asked: whichever runs with nobody else live restores, the other finds the stage gone or skips
        #expect([steps(ho), steps(so)].filter { $0.contains("stage: removed") }.count == 1, "\(steps(ho)) \(steps(so))")
        #expect(mac.proxy(false) == charles && mac.sim.readStage() == nil)
        #expect(mac.log.filter { $0 == "ns -setwebproxy Wi-Fi 10.0.0.2 8888" }.count == 1)
    }
}

/// d7-3: a skipped detach never leaves the Mac on a dead proxy: no owner inferred from the stage, a pending detach never
/// dropped by a skip, a skip for another's attach under way pending itself, and the poller kept (the fakes above).
@Suite(.serialized) struct SystemProxyOwnershipRecoveryTests {
    private typealias Stage = SimulatorNetworkSetup.Stage
    private let off = SimulatorNetworkSetup.Proxy(enabled: false, host: "", port: 0)
    private let charles = SimulatorNetworkSetup.Proxy(enabled: true, host: "10.0.0.2", port: 8888)
    private func may(_ sims: [String], _ target: String, _ live: [String] = []) -> Bool {
        SystemProxyOwnership.mayDetach(stage: Stage(service: "Wi-Fi", port: 42001, web: off, secure: off, sims: sims), target: target, liveTargets: live)
    }

    // MARK: pure

    @Test func aStageInferredAsHostsASimulatorAloneMayUndo() { #expect(may([], "sim:A")) }
    @Test func aSimulatorWithHostLiveMayNot() { #expect(!may([], "sim:A", ["host"])) }
    @Test func hostWithASimulatorLiveMayNot() { #expect(!may(["A"], "host", ["sim:A"])) }
    @Test func aSimulatorWithAnotherAttachingMayNot() { #expect(!may(["A"], "sim:A", ["sim:B"])) }

    // MARK: with NetworkService

    /// `sim:SIM-B`'s mitmdump start parks on `gate` (after opening `reached`), then fails.
    private func service(_ mac: FakeMac, gate: Gate = Gate(), reached: Gate = Gate()) -> NetworkService {
        let port = OSAllocatedUnfairLock(initialState: 42000), ca = mac.dir.appendingPathComponent("emu-ca.pem")
        let rules = RuleStore(file: mac.dir.appendingPathComponent("rules/all.json"), active: mac.dir.appendingPathComponent("run/rules.json"))
        return NetworkService(pollInterval: .seconds(3600), rules: rules,
                              startProxy: { target throws(ProtocolError) in
                                  if target == "sim:SIM-B" {
                                      reached.open(); await gate.wait()
                                      throw ProtocolError(code: .internal, message: "mitmdump exited")
                                  }
                                  let p = DyingProxy(port: port.withLock { $0 += 1; return $0 }, ca: ca, mac: mac)
                                  mac.proxies.withLock { $0.append(p) }
                                  return p
                              },
                              device: { NoAdb() }, onlineEmulators: { [] }, simulatorDevice: mac.sim, hostDevice: mac.host,
                              startHostProxy: { _ throws(ProtocolError) in
                                  let p = DyingProxy(port: 40600, ca: mac.hostCA, mac: mac)
                                  mac.proxies.withLock { $0.append(p) }
                                  return p
                              },
                              emit: { _, _, _ in })
    }

    private func queued(_ s: NetworkService) async throws {
        var n = 0
        for _ in 0..<2000 { n = await s.systemProxyQueued; if n > 0 { break }; try await Task.sleep(for: .milliseconds(1)) }
        #expect(n > 0)
    }

    private func steps(_ v: JSONValue) -> [String] {
        guard case .array(let a)? = obj(v)["steps"] else { return [] }
        return a.compactMap { if case .string(let s) = $0 { s } else { nil } }
    }

    private func pending(_ s: NetworkService, _ t: String) async -> Bool { obj(await s.status(t))["pendingDetach"] == .bool(true) }

    @Test func aHalfAttachedSimulatorsDetachRestoresTheMacThoughTheStageLooksHosts() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.failSimctl = ["keychain SIM-A add-root-cert"]; $0.thenFailAll = true }
        await #expect(throws: ProtocolError.self) { try await s.attach("sim:SIM-A") }   // -set done, cert and both undos fail
        #expect(await pending(s, "sim:SIM-A"))
        #expect(mac.sim.readStage()?.sims == [])   // "host's" by inference
        mac.set { $0.failAll = false; $0.thenFailAll = false }
        let out = try await s.detach("sim:SIM-A")
        #expect(!steps(out).contains { $0.hasPrefix("skipped") }, "\(steps(out))")
        #expect(steps(out).contains("stage: removed"), "\(steps(out))")
        #expect(mac.proxy(false) == charles && mac.sim.readStage() == nil)
        #expect(!(await pending(s, "sim:SIM-A")))
        _ = try await s.attach("sim:SIM-A")
        #expect(await s.isAttached("sim:SIM-A"))
    }

    /// A's reconcile holds the queue, A's detach waits behind it, B's attach starts and parks in its mitmdump start.
    private func raceWithB(_ mac: FakeMac, _ s: NetworkService, reached: Gate) async throws -> Task<JSONValue, any Error> {
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attach("sim:SIM-A")
        mac.set { $0.pauseOn = "-getwebproxy" }
        let poll = Task { await s.reconcileSessions() }
        await mac.paused.wait()
        let detach = Task { () throws(ProtocolError) -> JSONValue in try await s.detach("sim:SIM-A") }
        try await queued(s)
        let b = Task { () throws(ProtocolError) -> JSONValue in try await s.attach("sim:SIM-B") }
        await reached.wait()   // attaching[B] posted
        mac.pauseGate.open()
        await poll.value
        let out = try await detach.value
        #expect(steps(out).contains { $0.hasPrefix("skipped: sim:SIM-A") && $0.contains("sim:SIM-B") }, "\(steps(out))")
        return b
    }

    @Test func aDetachSkippedForAnAttachThatFailsIsRestoredByThePoller() async throws {
        let mac = FakeMac(), gate = Gate(), reached = Gate(), s = service(mac, gate: gate, reached: reached)
        let b = try await raceWithB(mac, s, reached: reached)
        #expect(await pending(s, "sim:SIM-A"))
        #expect(await s.polling)
        gate.open()
        await #expect(throws: ProtocolError.self) { try await b.value }
        #expect(mac.proxy(false) == SimulatorNetworkSetup.ours(42001))   // still on A's dead port
        await s.reconcileSessions()   // the poller's pass
        #expect(mac.proxy(false) == charles && mac.sim.readStage() == nil)
        #expect(!(await pending(s, "sim:SIM-A")))
        #expect(!(await s.polling))
    }

    @Test func aSkipNeverDropsAPendingDetachAndKeepsThePoller() async throws {
        let mac = FakeMac(), gate = Gate(), reached = Gate(), s = service(mac, gate: gate, reached: reached)
        let b = try await raceWithB(mac, s, reached: reached)
        let again = try await s.detach("sim:SIM-A")   // B still attaching: skipped again
        #expect(steps(again).contains { $0.hasPrefix("skipped") }, "\(steps(again))")
        #expect(await pending(s, "sim:SIM-A"))
        #expect(await s.polling)
        await s.reconcileSessions()   // B still under way: the pending waits, the Mac untouched
        let still = await pending(s, "sim:SIM-A")
        #expect(still && mac.sim.readStage() != nil)
        gate.open()
        await #expect(throws: ProtocolError.self) { try await b.value }
        await s.reconcileSessions()
        #expect(mac.proxy(false) == charles && mac.sim.readStage() == nil)
    }

    @Test func detachHostWithASimulatorLiveIsSkippedAndPendsNothing() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attach("sim:SIM-A")
        let st = mac.sim.readStage()
        let out = try await s.detachHost(removeCA: false)
        #expect(steps(out).contains { $0.hasPrefix("skipped: host") }, "\(steps(out))")
        let on = await s.isAttached("sim:SIM-A"), ph = await pending(s, "host"), pa = await pending(s, "sim:SIM-A")
        #expect(mac.sim.readStage() == st && st != nil && on)
        #expect(!ph && !pa)
    }

    @Test func aNeverAttachedSimulatorsDetachWithHostLiveIsSkipped() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attachHost(only: ["api.x.com"])
        let out = try await s.detach("sim:SIM-A")
        #expect(steps(out).contains { $0.hasPrefix("skipped: sim:SIM-A") }, "\(steps(out))")
        let on = await s.isAttached("host")
        #expect(on && mac.sim.readStage()?.owner == "host")
        #expect(!(await pending(s, "sim:SIM-A")))
    }
}
