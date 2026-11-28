import Testing
import Foundation
import os
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n18: a pending removal of the host CA is retried a bounded number of times (never a loop of macOS prompts, never
/// after the user says no), and a trust is never left with no owner when `host` is attached again during the prompt.
/// The fake Mac of n16 (`NetworkHostTrustRollbackTests`), plus `security` calls that always fail or are refused. A fake
/// Mac answers `networksetup` and `security` from its state, logs every call (and the end of each `security` one), can
/// fail a call once and park one (a pause point the test opens; like the macOS prompt of a launched `security`, it ignores
/// cancellation). Nothing touches this Mac.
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
        /// networksetup / security calls that fail once each (prefix of the joined argv).
        var fail: [String] = [], failSecurity: [String] = []
        /// n18: security calls that fail every time, and those the user refuses every time (prefix of the joined argv).
        var failAlways: [String] = [], refuse: [String] = []
        var pauseOn: String?
        var blockOn: String?
        /// add/remove-trusted-cert running now, and the most seen at once.
        var inFlight = 0, maxInFlight = 0
        var log: [String] = []
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let pauseGate = Gate(), keychainGate = Gate(), paused = Gate(), keychainReached = Gate()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-n18-\(UUID().uuidString)")
    var root: URL { dir.appendingPathComponent("root") }
    var stage: URL { root.appendingPathComponent("network/sim-stage.json") }
    var hostConfdir: URL { HostNetworkSetup.confdir(root: root) }
    var hostCA: URL { MitmProcess.caCert(in: hostConfdir) }

    init() {
        try? MitmProcess.prepareConfdir(hostConfdir)
        FileManager.default.createFile(atPath: hostCA.path, contents: Data("HOST CA".utf8))
    }
    deinit { pauseGate.open(); keychainGate.open(); try? FileManager.default.removeItem(at: dir) }

    func set(_ f: @Sendable (inout State) -> Void) { state.withLock { f(&$0) } }
    var log: [String] { state.withLock { $0.log } }
    func proxy(_ secure: Bool) -> SimulatorNetworkSetup.Proxy? { state.withLock { secure ? $0.secure["Wi-Fi"] : $0.web["Wi-Fi"] } }
    var caTrusted: Bool { state.withLock { $0.trusted.contains(hostCA.path) } }
    var confdirExists: Bool { FileManager.default.fileExists(atPath: hostConfdir.path) }

    var host: HostNetworkSetup {
        HostNetworkSetup(
            proxy: SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in try await self.networksetup(a) },
                                         simctl: { _ throws(ProtocolError) in throw ProtocolError(code: .internal, message: "simctl used") },
                                         stage: stage),
            security: { a throws(ProtocolError) in try await self.security(a) },
            keychain: URL(fileURLWithPath: "/Users/me/Library/Keychains/login.keychain-db"), ca: hostCA, confdir: hostConfdir)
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
            s.pauseOn = nil; return true
        }
        if park { paused.open(); await pauseGate.wait() }
        return try locked { (s: inout State) throws(ProtocolError) -> String in
            s.log.append("ns " + joined)
            func show(_ p: SimulatorNetworkSetup.Proxy?) -> String {
                let p = p ?? .init(enabled: false, host: "", port: 0)
                return "Enabled: \(p.enabled ? "Yes" : "No")\nServer: \(p.host)\nPort: \(p.port)\n"
            }
            if let i = s.fail.firstIndex(where: { joined.hasPrefix($0) }) { s.fail.remove(at: i); throw ProtocolError(code: .unavailable, message: "networksetup: no authorization") }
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

    private func security(_ a: [String]) async throws(ProtocolError) -> String {
        let joined = a.joined(separator: " "), changes = a[0] != "verify-cert"
        let park = state.withLock { s -> Bool in
            s.log.append("security " + joined)
            if changes { s.inFlight += 1; s.maxInFlight = max(s.maxInFlight, s.inFlight) }
            return s.blockOn.map { joined.hasPrefix($0) } == true
        }
        if park { keychainReached.open(); await keychainGate.wait() }
        defer { state.withLock { s in if changes { s.inFlight -= 1 }; s.log.append("end " + a[0]) } }
        return try locked { (s: inout State) throws(ProtocolError) -> String in
            if let i = s.failSecurity.firstIndex(where: { joined.hasPrefix($0) }) {
                s.failSecurity.remove(at: i); throw ProtocolError(code: .unavailable, message: "security: user interaction is not allowed")
            }
            if s.failAlways.contains(where: { joined.hasPrefix($0) }) {
                throw ProtocolError(code: .unavailable, message: "security remove-trusted-cert failed: SecTrustSettingsRemoveTrustSettings: errSecInternalComponent")
            }
            if s.refuse.contains(where: { joined.hasPrefix($0) }) {
                throw ProtocolError(code: .unavailable, message: "security remove-trusted-cert failed: SecTrustSettingsRemoveTrustSettings: The authorization was canceled by the user.")
            }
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

/// n18: the injected clock: moves only when the test says so.
private final class Clock: @unchecked Sendable {
    private let base = ContinuousClock.now
    private let offset = OSAllocatedUnfairLock(initialState: Duration.zero)
    var now: ContinuousClock.Instant { base + offset.withLock { $0 } }
    func advance(_ d: Duration) { offset.withLock { $0 += d } }
}

@Suite(.serialized) struct NetworkHostCaRetryTests {
    private let charles = SimulatorNetworkSetup.Proxy(enabled: true, host: "10.0.0.2", port: 8888)

    private func service(_ mac: FakeMac, _ clock: Clock = Clock()) -> NetworkService {
        let rules = RuleStore(file: mac.dir.appendingPathComponent("rules/all.json"), active: mac.dir.appendingPathComponent("run/rules.json"))
        return NetworkService(pollInterval: .seconds(3600), rules: rules,
                              startProxy: { _ throws(ProtocolError) in FakeProxy(port: 42001, ca: mac.dir.appendingPathComponent("emu-ca.pem")) },
                              device: { NoAdb() }, onlineEmulators: { [] }, hostDevice: mac.host,
                              startHostProxy: { _ throws(ProtocolError) in FakeProxy(port: 40600, ca: mac.hostCA) },
                              forgetBackoff: .seconds(60), now: { clock.now },
                              emit: { _, _, _ in })
    }

    private func attachTask(_ s: NetworkService) -> Task<JSONValue, Error> {
        Task { () throws -> JSONValue in try await s.attachHost(only: ["api.x.com"]) }
    }
    private func failed(_ t: Task<JSONValue, Error>) async -> Bool { (try? await t.value) == nil }
    private func removals(_ mac: FakeMac) -> Int { mac.log.filter { $0.hasPrefix("security remove-trusted-cert") }.count }
    private func warnings(_ s: NetworkService) async -> JSONValue? { obj(await s.hostStatus())["caWarnings"] }

    /// One poller pass, and the keychain work it queued.
    private func pass(_ s: NetworkService) async {
        await s.reconcileSessions()
        await s.keychainSettled()
    }

    /// Until `host` has an attach under way (the second one, parked behind the open prompt).
    private func attaching(_ s: NetworkService) async throws {
        var on = false
        for _ in 0..<2000 { on = await s.attachedOrAttaching.contains("host"); if on { break }; try await Task.sleep(for: .milliseconds(1)) }
        #expect(on)
    }

    // MARK: bounded retry

    @Test func aRemovalThatAlwaysFailsIsTriedAtMostThreeTimesWithBackoff() async throws {
        let mac = FakeMac(), clock = Clock(), s = service(mac, clock)
        _ = try await s.attachHost(only: ["api.x.com"])
        mac.set { $0.failAlways = ["remove-trusted-cert"] }
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled()
        #expect(removals(mac) == 1)
        await pass(s)   // the first retry: the poller's next pass
        #expect(removals(mac) == 2)
        for _ in 0..<5 { await pass(s) }   // in backoff: nothing asked
        #expect(removals(mac) == 2, "\(mac.log)")
        clock.advance(.seconds(59)); await pass(s)
        #expect(removals(mac) == 2)
        clock.advance(.seconds(2)); await pass(s)
        #expect(removals(mac) == 3)
        for _ in 0..<10 { clock.advance(.seconds(3600)); await pass(s) }
        #expect(removals(mac) == 3, "\(mac.log)")
        #expect(mac.caTrusted)
        #expect(await warnings(s) == .array([.string(NetworkService.caStillTrusted), .string(NetworkService.caRemovalStalled)]))
        let polling = await s.polling
        #expect(!polling)   // nothing left to retry: the poller rests
    }

    @Test func aRemovalTheUserRefusesIsNotAskedAgainUntilTheOwnerDetachesAgain() async throws {
        let mac = FakeMac(), clock = Clock(), s = service(mac, clock)
        _ = try await s.attachHost(only: ["api.x.com"])
        mac.set { $0.refuse = ["remove-trusted-cert"] }
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled()
        for _ in 0..<5 { clock.advance(.seconds(3600)); await pass(s) }
        #expect(removals(mac) == 1, "\(mac.log)")
        #expect(await warnings(s) == .array([.string(NetworkService.caStillTrusted), .string(NetworkService.caRemovalStalled)]))
        #expect(mac.proxy(true)?.enabled != true)   // the Mac's proxy was restored at once all the same
        // the owner asks again: one more try, which the user accepts this time
        mac.set { $0.refuse = [] }
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled()
        #expect(removals(mac) == 2)
        #expect(!mac.caTrusted && !mac.confdirExists)
        #expect(await warnings(s) == nil)
    }

    @Test func aNewDetachHostStartsTheTriesOver() async throws {
        let mac = FakeMac(), clock = Clock(), s = service(mac, clock)
        _ = try await s.attachHost(only: ["api.x.com"])
        mac.set { $0.failAlways = ["remove-trusted-cert"] }
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled(); await pass(s); clock.advance(.seconds(61)); await pass(s)
        #expect(removals(mac) == 3)
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled(); await pass(s)
        #expect(removals(mac) == 5)
        #expect(await warnings(s) == .array([.string(NetworkService.caStillTrusted), .string(NetworkService.caRemovalPending)]))
    }

    @Test func thePollerNeverQueuesARetryWhileOneIsUnderWay() async throws {
        let mac = FakeMac(), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])
        mac.set { $0.failSecurity = ["remove-trusted-cert"] }
        _ = try await s.detachHost(removeCA: true)   // the first try fails
        await s.keychainSettled()
        mac.set { $0.blockOn = "remove-trusted-cert" }
        await s.reconcileSessions()   // the retry: its macOS prompt stays open
        await mac.keychainReached.wait()
        for _ in 0..<5 { await s.reconcileSessions() }   // one under way: none queued
        mac.keychainGate.open()
        await s.keychainSettled()
        #expect(removals(mac) == 2, "\(mac.log)")
        #expect(mac.state.withLock { $0.maxInFlight } == 1)
        #expect(!mac.caTrusted)
    }

    // MARK: who owns the trust when host is attached again during the prompt

    @Test func aReAttachDuringThePromptThatFailsLeavesTheCARemoved() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.blockOn = "add-trusted-cert" }
        let a = attachTask(s)
        await mac.keychainReached.wait()   // A's macOS prompt is open
        _ = try await s.detachHost(removeCA: true)   // the removal waits behind the prompt
        #expect(mac.proxy(false) == charles)   // restored at once, no prompt on the way
        mac.set { $0.fail = ["-setwebproxy"] }   // B's networksetup fails
        let b = attachTask(s)
        try await attaching(s)
        mac.keychainGate.open()   // the user accepts A's prompt
        #expect(await failed(a))
        #expect(await failed(b))
        await s.keychainSettled()
        #expect(!mac.caTrusted && !mac.confdirExists, "\(mac.log)")
        #expect(mac.proxy(false) == charles && mac.proxy(true)?.enabled != true)
        #expect(await warnings(s) == nil)
        #expect(mac.state.withLock { $0.maxInFlight } == 1)   // never two add/remove-trusted-cert at once
    }

    @Test func aSkippedRemovalHandsTheTrustToTheAttachUnderWay() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.blockOn = "add-trusted-cert" }
        let a = attachTask(s)
        await mac.keychainReached.wait()
        _ = try await s.detachHost(removeCA: true)
        mac.set { $0.pauseOn = "-setwebproxy"; $0.fail = ["-setwebproxy"] }   // B parks on the Mac's proxy, then fails
        let b = attachTask(s)
        try await attaching(s)
        mac.keychainGate.open()
        #expect(await failed(a))
        await mac.paused.wait()
        await s.keychainSettled()   // the removal ran and skipped: B is under way
        let owned = await s.hostTrustOwnedByAttach
        #expect(owned)
        #expect(mac.caTrusted)
        mac.pauseGate.open()
        #expect(await failed(b))
        await s.keychainSettled()
        #expect(!mac.caTrusted && !mac.confdirExists, "\(mac.log)")
    }

    @Test func aReAttachDuringThePromptThatWorksKeepsTheCATrustedOwnedByIt() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.blockOn = "add-trusted-cert" }
        let a = attachTask(s)
        await mac.keychainReached.wait()
        _ = try await s.detachHost(removeCA: true)
        mac.set { $0.pauseOn = "-setwebproxy" }
        let b = attachTask(s)
        try await attaching(s)
        mac.keychainGate.open()
        #expect(await failed(a))
        await mac.paused.wait()
        await s.keychainSettled()
        let owned = await s.hostTrustOwnedByAttach
        #expect(owned)   // B owns the trust A added
        mac.pauseGate.open()
        _ = try await b.value
        await s.keychainSettled()
        let on = await s.isAttached("host")
        #expect(on && mac.caTrusted && mac.confdirExists)
        #expect(!mac.log.contains { $0.hasPrefix("security remove-trusted-cert") }, "\(mac.log)")
        // B's session is the CA's user now: the next detach-host removes it
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled()
        #expect(!mac.caTrusted && !mac.confdirExists)
    }

    // MARK: --keep-ca and a trust that was there before

    @Test func withKeepCAAReAttachThatFailsNeverTakesTheTrustAway() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.blockOn = "add-trusted-cert" }
        let a = attachTask(s)
        await mac.keychainReached.wait()
        _ = try await s.detachHost(removeCA: false)
        mac.set { $0.fail = ["-setwebproxy"] }
        let b = attachTask(s)
        try await attaching(s)
        mac.keychainGate.open()
        #expect(await failed(a))
        #expect(await failed(b))
        await s.keychainSettled()
        #expect(mac.caTrusted && mac.confdirExists)
        #expect(removals(mac) == 0, "\(mac.log)")
    }

    @Test func aCATrustedBeforeIsNeverRemovedByAFailedAttachNorByThePoller() async throws {
        let mac = FakeMac(), clock = Clock(), s = service(mac, clock)
        mac.set { $0.trusted.insert(mac.hostCA.path); $0.fail = ["-setwebproxy"] }
        #expect(await failed(attachTask(s)))
        await s.keychainSettled()
        for _ in 0..<3 { clock.advance(.seconds(3600)); await pass(s) }
        #expect(mac.caTrusted && removals(mac) == 0)
        _ = try await s.attachHost(only: ["api.x.com"])
        _ = try await s.detachHost(removeCA: false)
        await s.keychainSettled()
        for _ in 0..<3 { clock.advance(.seconds(3600)); await pass(s) }
        #expect(mac.caTrusted && removals(mac) == 0)
    }
}
