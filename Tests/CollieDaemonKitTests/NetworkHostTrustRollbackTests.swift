import Testing
import Foundation
import os
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n16: the host CA is not left trusted after a `detach-host` during the trust prompt, nor after a failed attach. A fake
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
        var pauseOn: String?
        var blockOn: String?
        /// add/remove-trusted-cert running now, and the most seen at once.
        var inFlight = 0, maxInFlight = 0
        var log: [String] = []
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let pauseGate = Gate(), keychainGate = Gate(), paused = Gate(), keychainReached = Gate()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-n16-\(UUID().uuidString)")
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

@Suite(.serialized) struct NetworkHostTrustRollbackTests {
    private let charles = SimulatorNetworkSetup.Proxy(enabled: true, host: "10.0.0.2", port: 8888)

    private func service(_ mac: FakeMac) -> NetworkService {
        let rules = RuleStore(file: mac.dir.appendingPathComponent("rules/all.json"), active: mac.dir.appendingPathComponent("run/rules.json"))
        return NetworkService(pollInterval: .seconds(3600), rules: rules,
                              startProxy: { _ throws(ProtocolError) in FakeProxy(port: 42001, ca: mac.dir.appendingPathComponent("emu-ca.pem")) },
                              device: { NoAdb() }, onlineEmulators: { [] }, hostDevice: mac.host,
                              startHostProxy: { _ throws(ProtocolError) in FakeProxy(port: 40600, ca: mac.hostCA) },
                              emit: { _, _, _ in })
    }

    private func queued(_ s: NetworkService) async throws {
        var n = 0
        for _ in 0..<2000 { n = await s.systemProxyQueued; if n > 0 { break }; try await Task.sleep(for: .milliseconds(1)) }
        #expect(n > 0)
    }

    private func attachTask(_ s: NetworkService) -> Task<JSONValue, Error> {
        Task { () throws -> JSONValue in try await s.attachHost(only: ["api.x.com"]) }
    }

    private func failed(_ t: Task<JSONValue, Error>) async -> Bool { (try? await t.value) == nil }

    // MARK: detach-host during the trust prompt

    @Test func aDetachHostDuringThePromptRemovesTheTrustOnceThePromptEnds() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.blockOn = "add-trusted-cert" }
        let attach = attachTask(s)
        await mac.keychainReached.wait()   // the macOS prompt is open
        _ = try await s.detachHost(removeCA: true)
        #expect(mac.proxy(false) == charles)   // the Mac's proxy never waits for the prompt
        mac.keychainGate.open()   // the user accepts it after all
        #expect(await failed(attach))
        await s.keychainSettled()
        #expect(!mac.caTrusted && !mac.confdirExists, "\(mac.log)")
        #expect(mac.proxy(false) == charles && mac.proxy(true)?.enabled != true)
        #expect(obj(await s.hostStatus())["caWarnings"] == nil)
        let on = await s.isAttached("host")
        #expect(!on)
    }

    @Test func withKeepCATheTrustAcceptedAfterTheDetachStays() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.blockOn = "add-trusted-cert" }
        let attach = attachTask(s)
        await mac.keychainReached.wait()
        _ = try await s.detachHost(removeCA: false)
        mac.keychainGate.open()
        #expect(await failed(attach))
        await s.keychainSettled()
        #expect(mac.caTrusted && mac.confdirExists)
        #expect(!mac.log.contains { $0.hasPrefix("security remove-trusted-cert") })
        #expect(mac.proxy(false) == charles)
    }

    // MARK: a failed or cancelled attach after the trust

    @Test func anAttachProxyThatFailsAfterTheTrustTakesTheTrustAway() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.fail = ["-setwebproxy"] }
        #expect(await failed(attachTask(s)))
        await s.keychainSettled()
        #expect(mac.log.contains("security add-trusted-cert -r trustRoot -p ssl -k /Users/me/Library/Keychains/login.keychain-db \(mac.hostCA.path)"))
        #expect(!mac.caTrusted && !mac.confdirExists, "\(mac.log)")
        #expect(mac.proxy(false) == charles)
    }

    @Test func anAttachCancelledAfterTheTrustTakesTheTrustAway() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.pauseOn = "-setwebproxy" }
        let attach = attachTask(s)
        await mac.paused.wait()   // trusted, its turn of the Mac's proxy under way
        #expect(mac.caTrusted)
        let detach = Task { () throws -> JSONValue in try await s.detachHost(removeCA: true) }
        try await queued(s)
        mac.pauseGate.open()
        #expect(await failed(attach))
        _ = try await detach.value
        await s.keychainSettled()
        #expect(!mac.caTrusted && !mac.confdirExists, "\(mac.log)")
        #expect(mac.proxy(false) == charles && mac.proxy(true)?.enabled != true)
    }

    @Test func aTrustThatWasThereBeforeIsNeverTakenAwayByAFailedAttach() async throws {
        let mac = FakeMac(), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])   // adds the trust, ends attached
        _ = try await s.detachHost(removeCA: false)
        mac.set { $0.fail = ["-setwebproxy"] }
        #expect(await failed(attachTask(s)))   // this attach found the CA trusted already
        await s.keychainSettled()
        #expect(mac.caTrusted && mac.confdirExists)
        #expect(!mac.log.contains { $0.hasPrefix("security remove-trusted-cert") })
        // and an attach that ends attached never takes it away either
        _ = try await s.attachHost(only: ["api.x.com"])
        await s.keychainSettled()
        let live = await s.isAttached("host")
        #expect(mac.caTrusted && live)
    }

    // MARK: a removal that fails stays pending

    @Test func aFailedRemovalStaysPendingAndThePollerFinishesIt() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.fail = ["-setwebproxy"]; $0.failSecurity = ["remove-trusted-cert"] }
        #expect(await failed(attachTask(s)))   // the rollback's removal fails
        await s.keychainSettled()
        #expect(mac.caTrusted && mac.confdirExists)
        let warnings = obj(await s.hostStatus())["caWarnings"]
        #expect(warnings == .array([.string(NetworkService.caStillTrusted), .string(NetworkService.caRemovalPending)]), "\(String(describing: warnings))")
        let polling = await s.polling
        #expect(polling)
        await s.reconcileSessions()   // the poller's next pass
        await s.keychainSettled()
        #expect(!mac.caTrusted && !mac.confdirExists, "\(mac.log)")
        #expect(obj(await s.hostStatus())["caWarnings"] == nil)
        await s.reconcileSessions()
        let idle = await !s.polling
        #expect(idle)
        #expect(mac.proxy(false) == charles)
    }

    @Test func aFailedDetachHostRemovalIsRetriedToo() async throws {
        let mac = FakeMac(), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])
        mac.set { $0.failSecurity = ["remove-trusted-cert"] }
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled()
        #expect(mac.caTrusted)
        #expect(obj(await s.hostStatus())["caWarnings"] == .array([.string(NetworkService.caStillTrusted), .string(NetworkService.caRemovalPending)]))
        await s.reconcileSessions()
        await s.keychainSettled()
        #expect(!mac.caTrusted && !mac.confdirExists)
    }

    // MARK: the trust and the removal never at once

    @Test func theTrustAndTheRemovalRunOneAfterTheOtherInOrder() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.blockOn = "add-trusted-cert" }
        let attach = attachTask(s)
        await mac.keychainReached.wait()
        _ = try await s.detachHost(removeCA: true)
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!mac.log.contains { $0.hasPrefix("security remove-trusted-cert") }, "\(mac.log)")   // waits for the open prompt
        mac.keychainGate.open()
        _ = await failed(attach)
        await s.keychainSettled()
        let log = mac.log
        let added = try #require(log.firstIndex(of: "end add-trusted-cert"))
        let removed = try #require(log.firstIndex { $0.hasPrefix("security remove-trusted-cert") })
        #expect(added < removed, "\(log)")
        #expect(mac.state.withLock { $0.maxInFlight } == 1)
        #expect(!mac.caTrusted)
    }
}
