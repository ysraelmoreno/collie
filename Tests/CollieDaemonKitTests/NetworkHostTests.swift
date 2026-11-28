import Testing
import Foundation
import os
import CollieProtocol
import CollieNetwork
import CollieCore
@testable import CollieDaemonKit

/// n5: the whole Mac (`host`). A fake Mac answers `networksetup` and `security` from its state and logs every call, in
/// order, together with the fake mitmdump's restarts: nothing here runs the real tools, nothing touches this Mac.
private final class FakeMac: @unchecked Sendable {
    struct State {
        var web: [String: SimulatorNetworkSetup.Proxy] = [:], secure: [String: SimulatorNetworkSetup.Proxy] = [:]
        var trusted = false, denyPrompt = false, failRestart = false
        var log: [String] = []
        var regexes: [String] = []
        var proxies: [HostProxy] = []
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let stage = FileManager.default.temporaryDirectory.appendingPathComponent("collie-host-\(UUID().uuidString)/network/host-stage.json")
    let keychain = URL(fileURLWithPath: "/Users/me/Library/Keychains/login.keychain-db")
    let ca = URL(fileURLWithPath: "/tmp/collie-host-ca.pem")

    func set(_ f: @Sendable (inout State) -> Void) { state.withLock { f(&$0) } }
    func note(_ s: String) { state.withLock { $0.log.append(s) } }
    var log: [String] { state.withLock { $0.log } }
    var changes: [String] { log.filter { $0.contains("-set") || $0.contains("-trusted-cert") || $0 == "restart" } }
    func proxy(_ secure: Bool) -> SimulatorNetworkSetup.Proxy? { state.withLock { secure ? $0.secure["Wi-Fi"] : $0.web["Wi-Fi"] } }
    var latest: HostProxy? { state.withLock { $0.proxies.last } }

    var host: HostNetworkSetup {
        HostNetworkSetup(
            proxy: SimulatorNetworkSetup(networksetup: { a throws(ProtocolError) in try self.networksetup(a) },
                                         simctl: { _ throws(ProtocolError) in throw ProtocolError(code: .internal, message: "simctl used") },
                                         stage: stage),
            security: { a throws(ProtocolError) in try self.security(a) }, keychain: keychain, ca: ca)
    }

    func start(_ regex: String) -> HostProxy {
        let p = HostProxy(port: 40500, mac: self)
        state.withLock { $0.regexes.append(regex); $0.proxies.append(p) }
        return p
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

    private func security(_ a: [String]) throws(ProtocolError) -> String {
        try locked { (s: inout State) throws(ProtocolError) -> String in
            s.log.append("security " + a.joined(separator: " "))
            switch a[0] {
            case "verify-cert":
                guard s.trusted else { throw ProtocolError(code: .unavailable, message: "CSSMERR_TP_NOT_TRUSTED") }
                return "...certificate verification successful."
            case "add-trusted-cert":
                if s.denyPrompt { throw ProtocolError(code: .unavailable, message: "SecTrustSettingsSetTrustSettings: The authorization was canceled by the user.") }
                s.trusted = true; return ""
            case "remove-trusted-cert": s.trusted = false; return ""
            default: throw ProtocolError(code: .internal, message: "unexpected security \(a)")
            }
        }
    }
}

private final class HostProxy: NetworkProxy, @unchecked Sendable {
    let port: Int
    let caCert = URL(fileURLWithPath: "/tmp/collie-host-ca.pem")
    let upstreamCA = UpstreamCA(url: URL(fileURLWithPath: "/tmp/fake-up.pem"), mode: .system, certs: nil, reason: nil)
    let lines: AsyncStream<String>
    private let cont: AsyncStream<String>.Continuation
    private let dead = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    unowned let mac: FakeMac
    init(port: Int, mac: FakeMac) { self.port = port; self.mac = mac; (lines, cont) = AsyncStream.makeStream(of: String.self) }
    func consumed(_ line: String) {}
    var dropped: Int { 0 }
    var exited: Int32? { dead.withLock { $0 } }
    func die() { dead.withLock { $0 = 137 } }
    func send(_ line: String) { cont.yield(line) }
    func restart() async throws(ProtocolError) -> any NetworkProxy {
        mac.note("restart")
        if mac.state.withLock({ $0.failRestart }) { throw ProtocolError(code: .internal, message: "mitmdump exited") }
        let p = HostProxy(port: port, mac: mac)
        mac.set { $0.proxies.append(p) }
        return p
    }
    func stop() { cont.finish() }
}

private struct NoAdb: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        throw ProtocolError(code: .internal, message: "emulator path used")
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
}

private func request(_ id: String, _ url: String) -> String {
    #"{"type":"request","id":"\#(id)","ts":1730000000.1,"method":"GET","url":"\#(url)","httpVersion":"HTTP/1.1","headers":[{"name":"Authorization","value":"Bearer s3cret"}],"body":null,"tls":null}"#
}
private func response(_ id: String) -> String {
    #"{"type":"response","id":"\#(id)","ts":1730000000.3,"status":200,"headers":[],"body":null}"#
}

private func settle(_ cond: () async -> Bool) async -> Bool {
    for _ in 0..<20_000 { if await cond() { return true }; await Task.yield() }
    return await cond()
}

private func obj(_ v: JSONValue) -> [String: JSONValue] { if case .object(let o) = v { o } else { [:] } }

private extension CommandRouter {
    func nhInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
}

@Suite(.serialized) struct NetworkHostTests {
    private let charles = SimulatorNetworkSetup.Proxy(enabled: true, host: "10.0.0.2", port: 8888)

    private func service(_ mac: FakeMac, emitted: OSAllocatedUnfairLock<[String]>? = nil) -> NetworkService {
        NetworkService(pollInterval: .seconds(3600),
                       startProxy: { _ throws(ProtocolError) in throw ProtocolError(code: .internal, message: "plain proxy used for host") },
                       device: { NoAdb() }, onlineEmulators: { [] },
                       hostDevice: mac.host, startHostProxy: { rx throws(ProtocolError) in mac.start(rx) },
                       emit: { target, _, _ in emitted?.withLock { $0.append(target) } })
    }

    // MARK: who may

    @Test func adminCommandsAreOwnerOnlyAndNeverMCP() {
        for name in ["admin.network.attach-host", "admin.network.detach-host"] {
            let spec = Commands.all.first { $0.name == name }
            #expect(spec?.shepherdOnly == true && spec?.exposedToMCP == false, "\(name)")
        }
        #expect(Commands.all.first { $0.name == "admin.network.attach-host" }?.params.first { $0.name == "only" }?.required == true)
    }

    @Test func aTerminalCannotTurnHostOnOffNorReadIt() async throws {
        try await withDaemon { d, p in
            let rec = TerminalRecord(id: UUID(), name: "agent", preset: .shell, command: nil, cwd: "/tmp", isShepherd: true)
            await d.router.nhInsert(rec)
            let token = await d.router.auth.issue(for: rec.id)
            func call(_ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
                try await send(p, Request(id: "t", terminalId: rec.id.uuidString, token: token, command: cmd, args: args, cwd: "/tmp"), timeoutSeconds: 30)
            }
            for (cmd, args) in [("admin.network.attach-host", ["only": JSONValue.string("api.x.com")]), ("admin.network.detach-host", [:]),
                                ("network.attach", ["target": .string("host")]), ("network.detach", ["target": .string("host")]),
                                ("network.list", ["target": .string("host")]), ("network.status", ["target": .string("host")])] {
                let r = try await call(cmd, args)
                #expect(r.error?.code == .unauthorized, "\(cmd): \(r)")
            }
            #expect(await d.router.network.isAttached("host") == false)
        }
    }

    @Test func networkAttachAndDetachRefuseHostEvenForTheOwner() async throws {
        let mac = FakeMac(), s = service(mac)
        await #expect(throws: ProtocolError.self) { try await s.attach("host") }
        await #expect(throws: ProtocolError.self) { try await s.detach("host") }
        #expect(mac.log.isEmpty && mac.latest == nil)
    }

    @Test func hostIsNeverADefaultTarget() {
        #expect(CommandRouter.defaultable(["emulator-5554", "host"]) == ["emulator-5554"])
        #expect(CommandRouter.defaultable(["host"]).isEmpty)
    }

    // MARK: allowlist

    @Test func withoutOnlyRefusesAndTouchesNothing() async throws {
        let mac = FakeMac(), s = service(mac)
        for only in [[], [""], ["  ", ","]] {
            await #expect(throws: ProtocolError.self) { try await s.attachHost(only: only) }
        }
        #expect(mac.log.isEmpty && mac.latest == nil && !FileManager.default.fileExists(atPath: mac.stage.path))
    }

    @Test func starDevStaysInsideOneLabel() throws {
        let rx = try HostAllowlist.regex(["*.dev"])
        for h in ["x.dev", "my-app.dev", "X.DEV", "x.dev:443"] { #expect(HostAllowlist.matches(h, regex: rx), "\(h)") }
        for h in ["x.y.dev", "dev", "xdev", "x.dev.evil.com", "evil.com/x.dev", "x.dev:", "x_y.dev"] { #expect(!HostAllowlist.matches(h, regex: rx), "\(h)") }
    }

    @Test func exactHostEscapesItsDots() throws {
        let rx = try HostAllowlist.regex(["api.x.com"])
        #expect(HostAllowlist.matches("api.x.com", regex: rx) && HostAllowlist.matches("API.X.com:8443", regex: rx))
        for h in ["apiaxbcom", "api-x.com", "a.api.x.com", "api.x.com.evil", "api.x.co", "api.x.comm", ""] {
            #expect(!HostAllowlist.matches(h, regex: rx), "\(h)")
        }
        #expect(rx == #"^(?:api\.x\.com)(?::[0-9]+)?$"#)
    }

    @Test func specialCharactersAndRegexAttemptsAreRefused() {
        for g in ["a+b.com", "(.*)", ".*", "api.x.com|evil.com", "^api.x.com$", "a b.com", "a..b", ".a.com", "[a-z].com", "a?.com",
                  "a\\.com", "é.com", "*", "*.*", "**.*", String(repeating: "a", count: 64) + ".com"] {
            #expect(throws: HostAllowlist.Invalid.self, "\(g)") { try HostAllowlist.regex([g]) }
        }
        #expect(throws: HostAllowlist.Invalid.self) { try HostAllowlist.regex([]) }
        #expect(throws: HostAllowlist.Invalid.self) { try HostAllowlist.regex(Array(repeating: "a.com", count: 51).enumerated().map { "h\($0.offset).com" }) }
    }

    @Test func aListNeverMatchesAHostOffIt() throws {
        let list = ["api.example.com", "*.example.dev", "local-*.test"]
        let rx = try HostAllowlist.regex(list)
        for h in ["api.example.com", "a.example.dev", "local-1.test", "local-.test"] { #expect(HostAllowlist.matches(h, regex: rx), "\(h)") }
        for h in ["example.com", "x.api.example.com", "example.dev", "a.b.example.dev", "local.test", "xlocal-1.test", "google.com",
                  "api.example.com.attacker.io", "attacker.io#api.example.com", "api.example.com\nx.io"] {
            #expect(!HostAllowlist.matches(h, regex: rx), "\(h)")
        }
        #expect(try HostAllowlist.normalize([" API.Example.com. ", "api.example.com"]) == ["api.example.com"])
    }

    @Test func mitmdumpGetsAllowHostsOnlyWhenGiven() {
        let base = MitmProcess.args(port: 1, confdir: URL(fileURLWithPath: "/c"), addon: URL(fileURLWithPath: "/a.py"))
        #expect(!base.contains { $0.hasPrefix("allow_hosts") })
        let with = MitmProcess.args(port: 1, confdir: URL(fileURLWithPath: "/c"), addon: URL(fileURLWithPath: "/a.py"), allowHosts: "^(?:a\\.b)$")
        #expect(with.suffix(2) == ["--set", "allow_hosts=^(?:a\\.b)$"])
    }

    // MARK: attach

    @Test func attachTrustsTheCAInTheLoginKeychainThenTurnsTheProxyOn() async throws {
        let mac = FakeMac(), s = service(mac)
        let st = obj(try await s.attachHost(only: ["api.x.com", "*.dev"]))
        let trust = mac.log.firstIndex { $0.hasPrefix("security add-trusted-cert") }, proxyOn = mac.log.firstIndex { $0.hasPrefix("ns -setwebproxy ") }
        #expect(trust != nil && proxyOn != nil && trust! < proxyOn!)
        #expect(mac.log.contains("security add-trusted-cert -r trustRoot -p ssl -k \(mac.keychain.path) \(mac.ca.path)"))
        #expect(!mac.log.contains { $0.contains("System.keychain") || $0.contains("-d ") })
        #expect(mac.proxy(false) == SimulatorNetworkSetup.ours(40500) && mac.proxy(true) == SimulatorNetworkSetup.ours(40500))
        #expect(mac.state.withLock { $0.regexes } == [try HostAllowlist.regex(["api.x.com", "*.dev"])])
        #expect(st["coverage"] == .string("system-proxy, allowlist") && st["hosts"] == .array([.string("api.x.com"), .string("*.dev")]))
        #expect(st["caTrusted"] == .bool(true) && st["attached"] == .bool(true))
        let attrs = try FileManager.default.attributesOfItem(atPath: mac.stage.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func aTrustedCAIsNotAskedAgain() async throws {
        let mac = FakeMac(); mac.set { $0.trusted = true }
        _ = try await service(mac).attachHost(only: ["api.x.com"])
        #expect(!mac.log.contains { $0.hasPrefix("security add-trusted-cert") })
    }

    @Test func aDeniedPromptIsAnErrorAndTheProxyStaysOff() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.denyPrompt = true }
        do { _ = try await s.attachHost(only: ["api.x.com"]); Issue.record("attached") } catch {
            #expect(error.code == .unavailable && error.message.contains("security add-trusted-cert"), "\(error)")
        }
        #expect(!mac.log.contains { $0.hasPrefix("ns -set") })
        #expect(mac.log.filter { $0.hasPrefix("security add-trusted-cert") }.count == 1)   // asked once, no loop
        #expect(mac.proxy(false) == charles && mac.proxy(true) == nil)
        let live = await s.isAttached("host")
        #expect(!live && !FileManager.default.fileExists(atPath: mac.stage.path))
        await s.reconcileSessions()
        #expect(mac.log.filter { $0.hasPrefix("security add-trusted-cert") }.count == 1)
    }

    @Test func anotherListWhileOnIsRefusedTheSameOneIsARecheck() async throws {
        let mac = FakeMac(), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])
        await #expect(throws: ProtocolError.self) { try await s.attachHost(only: ["*.evil.com"]) }
        _ = try await s.attachHost(only: ["api.x.com"])
        #expect(mac.state.withLock { $0.regexes.count } == 1)
        #expect(obj(await s.status("host"))["hosts"] == .array([.string("api.x.com")]))
    }

    // MARK: flows

    @Test func aHostOffTheListLeavesNoFlow() async throws {
        let mac = FakeMac(), emitted = OSAllocatedUnfairLock<[String]>(initialState: [])
        let s = service(mac, emitted: emitted)
        _ = try await s.attachHost(only: ["api.x.com"])
        let p = try #require(mac.latest)
        p.send(request("evil", "https://bank.example.org/login")); p.send(response("evil"))
        p.send(request("ip", "http://10.0.0.1/x"))
        p.send(request("ok", "https://api.x.com/v1/me")); p.send(response("ok"))
        #expect(await settle { emitted.withLock { $0.count } >= 2 })
        guard case .array(let rows) = try await s.list("host") else { Issue.record("no list"); return }
        #expect(rows.map { obj($0)["id"] } == [.string("ok")])
        #expect(emitted.withLock { $0.count } == 2)   // the allowed request and its response; nothing of the others
        await #expect(throws: ProtocolError.self) { try await s.get("host", id: "evil") }
        #expect(NetworkService.allowed("https://api.x.com:8443/a", regex: try HostAllowlist.regex(["api.x.com"])))
        #expect(!NetworkService.allowed("https://api.x.com/a", regex: nil))
    }

    // MARK: never without network

    @Test func watchdogTurnsTheProxyOffBeforeRestarting() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await s.attachHost(only: ["api.x.com"])
        let before = mac.log.count
        mac.latest?.die()
        await s.reconcileSessions()
        let after = Array(mac.log.dropFirst(before))
        let restore = after.firstIndex { $0 == "ns -setwebproxy Wi-Fi 10.0.0.2 8888" }, restart = after.firstIndex(of: "restart")
        let back = after.lastIndex { $0 == "ns -setwebproxy Wi-Fi 127.0.0.1 40500" }
        #expect(restore != nil && restart != nil && back != nil && restore! < restart! && restart! < back!, "\(after)")
        let live = await s.isAttached("host")
        #expect(mac.proxy(false) == SimulatorNetworkSetup.ours(40500) && live)
    }

    @Test func watchdogWithAFailedRestartLeavesTheMacOffOurProxy() async throws {
        let mac = FakeMac(), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])
        mac.set { $0.failRestart = true }
        mac.latest?.die()
        await s.reconcileSessions()
        #expect(mac.proxy(false)?.enabled == false && mac.proxy(true)?.enabled == false)
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path))
        await s.reconcileSessions()   // still dead: never turned back on
        #expect(mac.proxy(false)?.enabled == false)
    }

    @Test func detachPutsBackExactlyWhatWasThereIncludingAnotherAppsProxy() async throws {
        let mac = FakeMac(), s = service(mac)
        let secureBefore = SimulatorNetworkSetup.Proxy(enabled: false, host: "10.0.0.3", port: 3128)
        mac.set { $0.web["Wi-Fi"] = self.charles; $0.secure["Wi-Fi"] = secureBefore }
        _ = try await s.attachHost(only: ["api.x.com"])
        _ = try await s.detachHost(removeCA: false)
        #expect(mac.proxy(false) == charles && mac.proxy(true) == secureBefore)
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path) && !mac.log.contains { $0.hasPrefix("security remove-trusted-cert") })
        let st = obj(await s.hostStatus())
        #expect(mac.state.withLock { $0.trusted } && st["caTrusted"] == .bool(true))
    }

    @Test func removeCARemovesTheTrustEvenWithNoSession() async throws {
        let mac = FakeMac(), s = service(mac)
        _ = try await s.attachHost(only: ["api.x.com"])
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled()   // n10 B: the trust is removed after the proxy, off the detach's way
        #expect(mac.log.contains("security remove-trusted-cert \(mac.ca.path)") && !mac.state.withLock { $0.trusted })
        #expect(obj(await s.hostStatus())["caTrusted"] == .bool(false))
        mac.set { $0.trusted = true }
        _ = try await s.detachHost(removeCA: true)
        await s.keychainSettled()
        #expect(!mac.state.withLock { $0.trusted })
    }

    @Test func stopRestoresTheMac() async throws {
        let mac = FakeMac(), s = service(mac)
        mac.set { $0.secure["Wi-Fi"] = self.charles }
        _ = try await s.attachHost(only: ["api.x.com"])
        await s.stop()
        #expect(mac.proxy(true) == charles && mac.proxy(false)?.enabled == false)
        let live = await s.isAttached("host")
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path) && !live)
    }

    @Test func reconcileAtStartRestoresWhatACrashedDaemonLeft() async throws {
        let mac = FakeMac()
        mac.set { $0.web["Wi-Fi"] = self.charles }
        _ = try await service(mac).attachHost(only: ["api.x.com"])   // that daemon "crashes": no detach
        #expect(mac.proxy(false) == SimulatorNetworkSetup.ours(40500))
        let next = service(mac)
        await next.reconcileAtStart()
        #expect(mac.proxy(false) == charles && mac.proxy(true)?.enabled == false)
        #expect(!FileManager.default.fileExists(atPath: mac.stage.path))
        let n = mac.log.count
        await next.reconcileAtStart()   // nothing left: only reads
        #expect(!mac.log.dropFirst(n).contains { $0.hasPrefix("ns -set") })
    }

    @Test func targetsOfferHostToTheOwnerOnly() async {
        let mac = FakeMac(), s = service(mac)
        func hostRow(_ v: JSONValue) -> [String: JSONValue] {
            guard case .array(let a) = v else { return [:] }
            return a.map(obj).first { $0["id"] == .string("host") } ?? [:]
        }
        #expect(hostRow(await s.targets(terminals: [], owner: true))["state"] == .string("available"))
        #expect(hostRow(await s.targets(terminals: []))["state"] == .string("unavailable"))
    }
}
