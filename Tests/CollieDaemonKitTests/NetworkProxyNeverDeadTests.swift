import Testing
import Foundation
import os
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n14: the Mac never stays on a dead proxy of ours with no stage or no pending restore: a skipped detach keeps its
/// pending, a rollback that fails becomes pending, and `stop()` waits its turn in the system proxy's queue. A fake Mac
/// answers `networksetup`, `simctl` and `security` from its state, logs every call, fails calls on demand and parks one
/// (a pause point that, like a launched subprocess, ignores cancellation). Nothing touches this Mac.
private final class Gate: @unchecked Sendable {
    private let s = OSAllocatedUnfairLock(initialState: (open: false, waiters: [CheckedContinuation<Void, Never>]()))
    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = s.withLock { st -> Bool in
                if st.open { return true }
                st.waiters.append(c); return false
            }
            if now { c.resume() }
        }
    }
    func open() {
        let w = s.withLock { st -> [CheckedContinuation<Void, Never>] in st.open = true; defer { st.waiters = [] }; return st.waiters }
        w.forEach { $0.resume() }
    }
}

private final class FakeMac: @unchecked Sendable {
    struct State {
        var web: [String: SimulatorNetworkSetup.Proxy] = [:], secure: [String: SimulatorNetworkSetup.Proxy] = [:]
        var trusted: Set<String> = []
        /// Every networksetup call fails; `failFrom`: from the first call with this prefix on (that one included).
        var failAll = false, failFrom: String?
        /// A networksetup call parked until `pauseGate` opens (once).
        var pauseOn: String?
        /// The next proxy start parks until `startGate` opens, then fails if `failStart`.
        var parkStart = false, failStart = false
        /// Every security call parks until `keychainGate` opens.
        var blocked = false
        var log: [String] = []
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let pauseGate = Gate(), paused = Gate(), startGate = Gate(), startReached = Gate(), keychainGate = Gate()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-n14-\(UUID().uuidString)")
    var root: URL { dir.appendingPathComponent("root") }
    var stage: URL { root.appendingPathComponent("network/sim-stage.json") }
    var hostConfdir: URL { HostNetworkSetup.confdir(root: root) }
    var hostCA: URL { MitmProcess.caCert(in: hostConfdir) }

    init() {
        try? MitmProcess.prepareConfdir(hostConfdir)
        FileManager.default.createFile(atPath: hostCA.path, contents: Data("HOST CA".utf8))
    }
    deinit { pauseGate.open(); startGate.open(); keychainGate.open(); try? FileManager.default.removeItem(at: dir) }

    func set(_ f: @Sendable (inout State) -> Void) { state.withLock { f(&$0) } }
    func note(_ s: String) { state.withLock { $0.log.append(s) } }
    var log: [String] { state.withLock { $0.log } }
    func proxy(_ secure: Bool) -> SimulatorNetworkSetup.Proxy? { state.withLock { secure ? $0.secure["Wi-Fi"] : $0.web["Wi-Fi"] } }
    var stageOnDisk: Bool { FileManager.default.fileExists(atPath: stage.path) }
    /// The Mac points at a proxy of ours (loopback, on).
    var onOurs: Bool {
        [proxy(false), proxy(true)].contains { $0?.enabled == true && $0?.host == "127.0.0.1" }
    }

    var sim: SimulatorNetworkSetup {
        SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in try await self.networksetup(a) },
                              simctl: { a throws(ProtocolError) in self.simctl(a) }, stage: stage)
    }
    var host: HostNetworkSetup {
        HostNetworkSetup(
            proxy: SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in try await self.networksetup(a) },
                                         simctl: { _ throws(ProtocolError) in throw ProtocolError(code: .internal, message: "simctl used") },
                                         stage: stage),
            security: { a throws(ProtocolError) in try await self.security(a) },
            keychain: URL(fileURLWithPath: "/Users/me/Library/Keychains/login.keychain-db"), ca: hostCA, confdir: hostConfdir)
    }

    /// A proxy start; parks and fails on demand.
    func start() async throws(ProtocolError) {
        let park = state.withLock { s -> Bool in defer { s.parkStart = false }; return s.parkStart }
        if park { startReached.open(); await startGate.wait() }
        if state.withLock({ $0.failStart }) { throw ProtocolError(code: .internal, message: "mitmdump exited at start") }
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
            if let p = s.failFrom, joined.hasPrefix(p) { s.failAll = true; s.failFrom = nil }
            if s.failAll { throw ProtocolError(code: .unavailable, message: "networksetup: timed out") }
            func show(_ p: SimulatorNetworkSetup.Proxy?) -> String {
                let p = p ?? .init(enabled: false, host: "", port: 0)
                return "Enabled: \(p.enabled ? "Yes" : "No")\nServer: \(p.host)\nPort: \(p.port)\n"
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

    private func simctl(_ a: [String]) -> String {
        note("simctl " + a.joined(separator: " "))
        if a.starts(with: ["list", "devices", "booted", "-j"]) {
            return #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-0":[{"udid":"SIM-A","name":"iPhone SIM-A","state":"Booted","isAvailable":true}]}}"#
        }
        return ""
    }

    private func security(_ a: [String]) async throws(ProtocolError) -> String {
        note("security " + a.joined(separator: " "))
        if state.withLock({ $0.blocked }) { await keychainGate.wait() }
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

@Suite(.serialized) struct NetworkProxyNeverDeadTests {
    private let charles = SimulatorNetworkSetup.Proxy(enabled: true, host: "10.0.0.2", port: 8888)
    private let squid = SimulatorNetworkSetup.Proxy(enabled: false, host: "10.0.0.3", port: 3128)
    private static let hostPort = 40600
    private static let targets = ["sim:SIM-A", "host"]

    private func service(_ mac: FakeMac, stopBudget: Duration = .seconds(15)) -> NetworkService {
        let port = OSAllocatedUnfairLock(initialState: 42000), ca = mac.dir.appendingPathComponent("emu-ca.pem")
        let rules = RuleStore(file: mac.dir.appendingPathComponent("rules/all.json"), active: mac.dir.appendingPathComponent("run/rules.json"))
        return NetworkService(pollInterval: .seconds(3600), stopBudget: stopBudget, rules: rules,
                              startProxy: { _ throws(ProtocolError) in
                                  try await mac.start()
                                  return FakeProxy(port: port.withLock { $0 += 1; return $0 }, ca: ca)
                              },
                              device: { NoAdb() }, onlineEmulators: { [] }, simulatorDevice: mac.sim, hostDevice: mac.host,
                              startHostProxy: { _ throws(ProtocolError) in
                                  try await mac.start()
                                  return FakeProxy(port: Self.hostPort, ca: mac.hostCA)
                              },
                              emit: { _, _, _ in })
    }

    @discardableResult
    private func attach(_ s: NetworkService, _ target: String) async throws(ProtocolError) -> JSONValue {
        target == "host" ? try await s.attachHost(only: ["api.x.com"]) : try await s.attach(target)
    }
    @discardableResult
    private func detach(_ s: NetworkService, _ target: String) async throws(ProtocolError) -> JSONValue {
        target == "host" ? try await s.detachHost(removeCA: false) : try await s.detach(target)
    }
    private func other(_ target: String) -> String { target == "host" ? "sim:SIM-A" : "host" }

    /// Waits (bounded) until an operation is parked in the system proxy's queue.
    private func queued(_ s: NetworkService) async throws {
        var n = 0
        for _ in 0..<2000 { n = await s.systemProxyQueued; if n > 0 { break }; try await Task.sleep(for: .milliseconds(1)) }
        #expect(n > 0)
    }

    private func pending(_ s: NetworkService, _ target: String) async -> Bool {
        obj(await s.status(target))["pendingDetach"] == .bool(true)
    }

    /// The property: the Mac on a proxy of ours only with the stage on disk and either a live session or a pending restore.
    private func neverDead(_ mac: FakeMac, _ s: NetworkService, _ target: String, _ why: String) async {
        guard mac.onOurs else { return }
        let live = await s.isAttached(target), pend = await pending(s, "\(target)")
        #expect(mac.stageOnDisk && (live || pend), "dead proxy, \(why): stage \(mac.stageOnDisk) live \(live) pending \(pend)")
    }

    private func restored(_ mac: FakeMac, _ why: String) {
        #expect(mac.proxy(false) == charles && mac.proxy(true) == squid, "\(why): \(String(describing: mac.proxy(false))) \(String(describing: mac.proxy(true)))")
        #expect(!mac.stageOnDisk, "\(why): stage left")
    }

    // MARK: 1. "skipped: attached again" keeps the pending

    /// id1 in its turn, a detach, then an attach id2 that fails before its turn: the skipped detach (and id1's own undo)
    /// leave `pendingDetach` and the poller; the retry restores, and the other target attaches again.
    private func skippedDetachThenFailedReattach(_ target: String) async throws {
        let mac = FakeMac(), s = service(mac)
        // a simulator's stage reads as its own only once a simulator got the CA (`sims`); a fresh one reads as host's (n10)
        if target != "host" { try mac.sim.writeStage(.init(service: "Wi-Fi", port: 41000, web: charles, secure: squid, sims: ["SIM-A"])) }
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid; $0.pauseOn = "-setsecurewebproxystate" }
        let id1 = Task { () throws(ProtocolError) -> JSONValue in try await attach(s, "\(target)") }
        await mac.paused.wait()   // id1 past its last check, its last -set parked (a subprocess already launched)
        let off = Task { () throws(ProtocolError) -> JSONValue in try await detach(s, "\(target)") }
        try await queued(s)
        mac.set { $0.parkStart = true; $0.failStart = true }
        let id2 = Task { () throws(ProtocolError) -> JSONValue in try await attach(s, "\(target)") }
        await mac.startReached.wait()   // id2 under way, before its turn
        mac.pauseGate.open()
        _ = try await off.value   // skipped: id2 is under way
        await #expect(throws: ProtocolError.self) { try await id1.value }   // its own undo skipped too
        mac.startGate.open()
        await #expect(throws: ProtocolError.self) { try await id2.value }
        #expect(mac.onOurs && mac.stageOnDisk, "\(target)")
        #expect(await pending(s, target), "\(target): the pending must survive the skip")
        #expect(await s.polling, "\(target)")
        await neverDead(mac, s, target, "after id2 failed")
        mac.set { $0.failStart = false }
        await s.reconcileSessions()
        restored(mac, "\(target)")
        let left = await pending(s, target), polls = await s.polling
        #expect(!left && !polls, "\(target)")
        try await attach(s, other(target))   // the other kind attaches again
        #expect(await s.isAttached(other(target)))
    }

    @Test func aSkippedDetachKeepsThePendingWhenTheSimulatorsReattachFails() async throws {
        try await skippedDetachThenFailedReattach("sim:SIM-A")
    }

    @Test func aSkippedDetachKeepsThePendingWhenTheHostsReattachFails() async throws {
        try await skippedDetachThenFailedReattach("host")
    }

    @Test func aSkippedDetachWhoseReattachWorksLeavesNoPending() async throws {
        let mac = FakeMac(), s = service(mac)
        try mac.sim.writeStage(.init(service: "Wi-Fi", port: 41000, web: charles, secure: squid, sims: ["SIM-A"]))
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid; $0.pauseOn = "-setsecurewebproxystate" }
        let id1 = Task { () throws(ProtocolError) -> JSONValue in try await s.attach("sim:SIM-A") }
        await mac.paused.wait()
        let off = Task { () throws(ProtocolError) -> JSONValue in try await s.detach("sim:SIM-A") }
        try await queued(s)
        mac.set { $0.parkStart = true }
        let id2 = Task { () throws(ProtocolError) -> JSONValue in try await s.attach("sim:SIM-A") }
        await mac.startReached.wait()
        mac.pauseGate.open()
        _ = try await off.value
        _ = await id1.result
        mac.startGate.open()
        _ = try await id2.value
        let live = await s.isAttached("sim:SIM-A"), left = await pending(s, "sim:SIM-A")
        #expect(live && !left)
        #expect(mac.sim.readStage()?.web == charles && mac.proxy(true) == SimulatorNetworkSetup.ours(42002))
        try await detach(s, "sim:SIM-A")
        restored(mac, "after the last detach")
        #expect(!(await s.polling))
    }

    // MARK: 2. a rollback that fails becomes pending

    private func failedRollback(_ target: String) async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid; $0.failFrom = "-setsecurewebproxy " }
        await #expect(throws: ProtocolError.self) { try await attach(s, target) }   // web on ours, then networksetup times out
        #expect(mac.proxy(false) == SimulatorNetworkSetup.ours(target == "host" ? Self.hostPort : 42001), "\(target)")
        #expect(mac.stageOnDisk, "\(target)")
        #expect(await pending(s, target), "\(target): the failed rollback must be pending")
        #expect(await s.polling, "\(target)")
        await reconcileWhileBroken(mac, s, "\(target)")
        mac.set { $0.failAll = false }
        await s.reconcileSessions()
        restored(mac, "\(target)")
        let left = await pending(s, target), polls = await s.polling
        #expect(!left && !polls, "\(target)")
    }

    private func reconcileWhileBroken(_ mac: FakeMac, _ s: NetworkService, _ target: String) async {
        await s.reconcileSessions()   // still broken: still pending, never dropped
        #expect(await pending(s, target), "\(target)")
        await neverDead(mac, s, target, "retry while broken")
    }

    @Test func aSimulatorRollbackThatFailsIsPendingAndRetried() async throws { try await failedRollback("sim:SIM-A") }

    @Test func aHostRollbackThatFailsIsPendingAndRetried() async throws { try await failedRollback("host") }

    // MARK: 3. stop() in the queue

    @Test func stopWaitsForTheAttachTurnWhichAbortsBeforeItsNextSet() async throws {
        for target in Self.targets {
            let mac = FakeMac(), s = service(mac)
            mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid; $0.pauseOn = "-getsecurewebproxy" }
            let a = Task { () throws(ProtocolError) -> JSONValue in try await attach(s, "\(target)") }
            await mac.paused.wait()   // web already on ours, the secure one next
            let stop = Task { await s.stop() }
            try await queued(s)   // the stop's restore waits for the turn under way
            mac.pauseGate.open()
            await stop.value
            await #expect(throws: ProtocolError.self) { try await a.value }
            #expect(!mac.log.contains { $0.hasPrefix("ns -setsecurewebproxy Wi-Fi 127.0.0.1") }, "\(target): a -set after stop")
            restored(mac, "\(target)")
        }
    }

    @Test func stopPastItsBudgetLeavesTheStageForTheNextStart() async throws {
        for target in Self.targets {
            let mac = FakeMac(), s = service(mac, stopBudget: .milliseconds(50))
            mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid; $0.pauseOn = "-setsecurewebproxy " }
            let a = Task { () throws(ProtocolError) -> JSONValue in try await attach(s, "\(target)") }
            await mac.paused.wait()   // a -set stuck (networksetup hung)
            await s.stop()   // returns within its budget, nothing removed under the stuck -set
            #expect(mac.stageOnDisk, "\(target): the stage must stay on disk")
            #expect(mac.sim.readStage()?.web == charles, "\(target)")
            // the daemon is gone; its stuck -set lands later anyway
            mac.set { $0.secure["Wi-Fi"] = SimulatorNetworkSetup.ours(target == "host" ? Self.hostPort : 42001) }
            await service(mac).reconcileAtStart()   // the next daemon
            restored(mac, "\(target)")
            a.cancel()
        }
    }

    @Test func stopWithTheKeychainStuckStillRestoresTheProxy() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid }
        try await attach(s, "host")
        await s.keychainSettled()
        mac.set { $0.blocked = true }
        await s.stop()
        restored(mac, "stop with the keychain stuck")
    }

    // MARK: 4. the property, under a matrix of failures

    private static let attachSteps = ["-listallnetworkservices", "-getinfo", "-getwebproxy", "-setwebproxy ", "-setwebproxystate",
                                      "-getsecurewebproxy", "-setsecurewebproxy ", "-setsecurewebproxystate"]

    @Test func everyFailureDuringAnAttachEndsRestoredOrPending() async throws {
        for target in Self.targets {
            for step in Self.attachSteps {
                let mac = FakeMac(), s = service(mac), why = "\(target) attach, failing from \(step)"
                mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid; $0.failFrom = step }
                await #expect(throws: ProtocolError.self, "\(why)") { try await attach(s, "\(target)") }
                await neverDead(mac, s, target, why)
                if !mac.onOurs { #expect(mac.proxy(false) == charles && mac.proxy(true) == squid, "\(why)") }
                mac.set { $0.failAll = false }
                await s.reconcileSessions()
                restored(mac, why)
                try await attach(s, other(target))   // never left refusing the other kind
                try await detach(s, other(target))
                restored(mac, why + ", the other kind after")
            }
        }
    }

    private static let detachSteps = ["-getwebproxy", "-setwebproxy ", "-setwebproxystate", "-getsecurewebproxy",
                                      "-setsecurewebproxy ", "-setsecurewebproxystate"]

    @Test func everyFailureDuringADetachEndsRestoredOrPending() async throws {
        for target in Self.targets {
            for step in Self.detachSteps {
                let mac = FakeMac(), s = service(mac), why = "\(target) detach, failing from \(step)"
                mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = self.squid }
                try await attach(s, "\(target)")
                mac.set { $0.failFrom = step }
                await #expect(throws: ProtocolError.self, "\(why)") { try await detach(s, "\(target)") }
                #expect(await pending(s, target), "\(why)")
                await neverDead(mac, s, target, why)
                mac.set { $0.failAll = false }
                await s.reconcileSessions()
                restored(mac, why)
                #expect(!(await pending(s, target)), "\(why)")
            }
        }
    }
}
