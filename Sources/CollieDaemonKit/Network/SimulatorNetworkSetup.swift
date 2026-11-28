import Foundation
import CollieCore
import CollieDevice
import CollieNetwork
import CollieProtocol

/// Points an iOS simulator at the local mitmdump, and undoes it. A simulator has no proxy of its own: it uses the Mac's,
/// so `attach` turns on the web and secure proxies of the Mac's active network service (`networksetup`) at
/// `127.0.0.1:<port>`, and trusts the mitm CA in that simulator only (`simctl keychain <udid> add-root-cert`, nothing in
/// the Mac's keychain). Every Mac app that honours the system proxy goes through it too (`"coverage":"system-proxy"`),
/// and so does every booted simulator: with more than one booted, only `sim:*` (`--all-sims`) attaches.
/// The proxy settings found before the first attach (enabled, host, port; nothing else) live in `stage` (0600, under the
/// daemon's root), written before any change, so a daemon that crashed can still restore them (`reconcile`).
/// `networksetup` and `simctl` are seams (argv after the tool's name → stdout): fakes in tests, nothing touches the Mac.
/// The manual check on a real Mac: `scripts/spike/network/README.md`, "iOS simulator".
struct SimulatorNetworkSetup: Sendable {
    typealias Run = @Sendable ([String]) async throws(ProtocolError) -> String
    /// n14: run before each change of the Mac's proxy; throws once the attach is no longer the one under way.
    typealias Check = @Sendable () async throws(ProtocolError) -> Void
    /// `networksetup <args>`.
    let networksetup: Run
    /// `xcrun simctl <args>`.
    let simctl: Run
    let stage: URL

    /// One proxy setting of a network service, as `-getwebproxy` shows it.
    struct Proxy: Codable, Equatable, Sendable {
        var enabled: Bool, host: String, port: Int
    }

    /// What `detach` needs to put the Mac back: the service touched, our port, the two settings before us, and the
    /// simulators given the CA (for `--purge`). Unknown fields (a newer build) are ignored; a missing `sims` is none.
    /// n10: simulators and `host` share one stage (the Mac has one system proxy). `owner`: whose it is, by kind (a
    /// simulator's gave the CA to some simulator; `host` gives none). `ports`: every port of ours it pointed the Mac at,
    /// written only once there is more than the current one (a previous setting on one of them is never put back: it is
    /// a dead proxy of ours, restored as off).
    struct Stage: Codable, Equatable, Sendable {
        var v = 1
        var service: String, port: Int
        var web: Proxy, secure: Proxy
        var sims: [String] = []
        var ports: [Int] = []

        static let hostOwner = "host", simOwner = "sim"
        var owner: String { sims.isEmpty ? Self.hostOwner : Self.simOwner }
        static func owner(of target: String) -> String { target == NetTarget.host.id ? hostOwner : simOwner }

        private enum CodingKeys: String, CodingKey { case v, service, port, web, secure, sims, ports }

        init(service: String, port: Int, web: Proxy, secure: Proxy, sims: [String] = []) {
            self.service = service; self.port = port; self.web = web; self.secure = secure; self.sims = sims; self.ports = [port]
        }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            v = try c.decodeIfPresent(Int.self, forKey: .v) ?? 1
            service = try c.decode(String.self, forKey: .service); port = try c.decode(Int.self, forKey: .port)
            web = try c.decode(Proxy.self, forKey: .web); secure = try c.decode(Proxy.self, forKey: .secure)
            sims = try c.decodeIfPresent([String].self, forKey: .sims) ?? []
            ports = (try? c.decodeIfPresent([Int].self, forKey: .ports)) ?? []
            if !ports.contains(port) { ports.append(port) }
        }
        func encode(to e: Encoder) throws {
            var c = e.container(keyedBy: CodingKeys.self)
            try c.encode(v, forKey: .v); try c.encode(service, forKey: .service); try c.encode(port, forKey: .port)
            try c.encode(web, forKey: .web); try c.encode(secure, forKey: .secure); try c.encode(sims, forKey: .sims)
            if ports != [port] { try c.encode(ports, forKey: .ports) }
        }

        /// A previous setting that is one of our own proxies (loopback, on a port this stage used).
        func isOurs(_ p: Proxy) -> Bool {
            ["127.0.0.1", "localhost", "::1"].contains(p.host.lowercased()) && ports.contains(p.port)
        }
    }

    enum Kind: String, CaseIterable {
        case web, secure
        var get: String { self == .web ? "-getwebproxy" : "-getsecurewebproxy" }
        var set: String { self == .web ? "-setwebproxy" : "-setsecurewebproxy" }
        var state: String { self == .web ? "-setwebproxystate" : "-setsecurewebproxystate" }
    }

    static func ours(_ port: Int) -> Proxy { Proxy(enabled: true, host: "127.0.0.1", port: port) }

    /// Turns both proxies on at our port and gives the CA to the target's simulators; returns what it changed (empty:
    /// nothing was missing). A first attach that fails part way restores the proxies and removes the stage.
    @discardableResult
    func attach(target: String, port: Int, caCert: URL, check: Check = { () throws(ProtocolError) in }) async throws(ProtocolError) -> [String] {
        let sims = try await self.sims(for: target)
        let existing = readStage()
        var st: Stage
        if let existing { st = existing } else {
            let service = try await activeService()
            st = Stage(service: service, port: port, web: try await get(.web, service), secure: try await get(.secure, service))
        }
        st.port = port
        if !st.ports.contains(port) { st.ports = Array((st.ports + [port]).suffix(32)) }
        try writeStage(st)   // before any change: a crash from here on can still be undone
        var log: [String] = []
        do {
            for k in Kind.allCases {
                guard try await get(k, st.service) != Self.ours(port) else { continue }
                try await check()   // n14: never a -set for a target stopped or replaced meanwhile
                _ = try await networksetup([k.set, st.service, "127.0.0.1", String(port)])
                try await check()
                _ = try await networksetup([k.state, st.service, "on"])
                log.append("\(k.rawValue): 127.0.0.1:\(port)")
            }
            for u in sims where !st.sims.contains(u) {
                _ = try await simctl(["keychain", u, "add-root-cert", caCert.path])
                st.sims.append(u)
                try writeStage(st)
                log.append("ca: \(u)")
            }
        } catch {
            // nothing left half done; n14: if this undo fails the stage stays, and the caller's rollback (NetworkService)
            // tries again and turns a failure into its pendingDetach
            if existing == nil { _ = try? await detach(purge: false) }
            throw error
        }
        return log
    }

    /// Puts back each proxy that is still ours (on, at one of the stage's ports; one someone changed since is left
    /// alone), then removes the stage (only once both are back: a restore that fails keeps it for the retry).
    /// `purge`: also `simctl keychain <udid> reset` on every simulator given the CA.
    @discardableResult
    func detach(purge: Bool) async throws(ProtocolError) -> [String] {
        guard let st = readStage() else { return ["stage: absent"] }
        var log: [String] = []
        for k in Kind.allCases {
            var prev = k == .web ? st.web : st.secure
            // n12: ours is any port of the stage (`ports`), not only the latest: a partial attach or a merged stage leaves
            // the Mac on an older one, which is still ours to put back
            let cur = try await get(k, st.service)
            // n14: a restore cut between `-set…proxy` (which turns it on) and its `…state off` is still ours to finish
            let halfRestored = !prev.enabled && !st.isOurs(prev) && cur.host == prev.host && cur.port == prev.port
            guard cur.enabled, st.isOurs(cur) || halfRestored else { log.append("\(k.rawValue): left (not ours)"); continue }
            if st.isOurs(prev) {   // n10: a dead proxy of ours recorded as "before" (an older build): off, and said
                log.append(tr("\(k.rawValue): o anterior era um proxy nosso (127.0.0.1:\(prev.port)), desligado",
                              "\(k.rawValue): the previous one was a proxy of ours (127.0.0.1:\(prev.port)), turned off"))
                FileHandle.standardError.write(Data("collied: system proxy \(k.rawValue): previous 127.0.0.1:\(prev.port) was ours; restored as off\n".utf8))
                prev = Proxy(enabled: false, host: "", port: 0)
            }
            // ponytail: a previous empty server stays 127.0.0.1 (off): networksetup cannot set an empty one
            if !prev.host.isEmpty { _ = try await networksetup([k.set, st.service, prev.host, String(prev.port)]) }
            _ = try await networksetup([k.state, st.service, prev.enabled ? "on" : "off"])
            log.append("\(k.rawValue): restored \(prev.enabled ? "on" : "off")")
        }
        if purge {
            for u in st.sims { _ = try await simctl(["keychain", u, "reset"]); log.append("keychain: reset \(u)") }
        }
        try? FileManager.default.removeItem(at: stage)
        log.append("stage: removed")
        return log
    }

    /// No live session (`activePort` nil): a stage left behind is undone (our proxy restored, the stage removed); no
    /// stage reads nothing else. A live one: `attach` again, which repairs only what is missing.
    func reconcile(target: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile {
        guard let active = activePort else {
            guard readStage() != nil else { return .none }
            try await detach(purge: false)
            return .detached
        }
        guard let caCert else { throw ProtocolError(code: .invalidArgs, message: "reconcile needs the CA to re-attach \(target)") }
        return try await attach(target: target, port: active, caCert: caCert).isEmpty ? .none : .reattached
    }

    // MARK: steps

    /// The UDIDs a target covers: `sim:<udid>` only when it is the one booted, `sim:*` every booted one.
    /// n5: `host` covers none (only the Mac's proxy; `HostNetworkSetup`), and lists nothing.
    func sims(for target: String) async throws(ProtocolError) -> [String] {
        if target == NetTarget.host.id { return [] }
        let booted = SimCtl.devices(Data(try await simctl(["list", "devices", "booted", "-j"]).utf8)).filter { $0.state == "booted" }
        switch NetTarget(id: target) {
        case .allSims?:
            guard !booted.isEmpty else { throw ProtocolError(code: .notFound, message: tr("Nenhum simulador ligado", "No simulator booted")) }
            return booted.map(\.udid)
        case .simulator(let udid)?:
            guard booted.count <= 1 else {
                throw ProtocolError(code: .invalidArgs, message: tr(
                    "\(booted.count) simuladores ligados usam o mesmo proxy do Mac; desligue os outros ou passe --all-sims (alvo sim:*)",
                    "\(booted.count) booted simulators share the Mac's proxy; shut the others down or pass --all-sims (target sim:*)"))
            }
            guard booted.first?.udid == udid else {
                throw ProtocolError(code: .notFound, message: tr("Simulador \(udid) não está ligado", "Simulator \(udid) is not booted"))
            }
            return [udid]
        default: throw ProtocolError(code: .invalidArgs, message: "Not a simulator target: \(target)")
        }
    }

    /// The first enabled service (`*` marks a disabled one) with an IP address.
    func activeService() async throws(ProtocolError) -> String {
        for line in NetShell.lines(try await networksetup(["-listallnetworkservices"])) where !line.hasPrefix("*") && !line.contains("asterisk") {
            let ip = NetShell.value("IP address", in: try await networksetup(["-getinfo", line]))
            if let ip, !ip.isEmpty, ip.lowercased() != "none" { return line }
        }
        throw ProtocolError(code: .unavailable, message: tr(
            "Nenhum serviço de rede ativo no Mac (networksetup -listallnetworkservices: nenhum habilitado com IP); conecte o Wi-Fi ou o cabo",
            "No active network service on the Mac (networksetup -listallnetworkservices: none enabled with an IP); connect Wi-Fi or Ethernet"))
    }

    func get(_ k: Kind, _ service: String) async throws(ProtocolError) -> Proxy {
        let out = try await networksetup([k.get, service])
        return Proxy(enabled: NetShell.value("Enabled", in: out) == "Yes", host: NetShell.value("Server", in: out) ?? "",
                     port: NetShell.value("Port", in: out).flatMap { Int($0) } ?? 0)
    }

    /// n10: before one shared stage, `host` kept its own (`legacy`). Moved into `stage` once, at daemon start: alone, as
    /// is; both there (one attached while the other's detach failed), the one whose previous settings are not a proxy of
    /// ours is kept, with every port of both (so the other's port is never put back).
    static func mergeLegacy(_ legacy: URL, into stage: URL) {
        let a = SimulatorNetworkSetup(networksetup: { _ in "" }, simctl: { _ in "" }, stage: legacy)
        let b = SimulatorNetworkSetup(networksetup: { _ in "" }, simctl: { _ in "" }, stage: stage)
        guard let old = a.readStage() else { return }
        var keep = old
        if let cur = b.readStage() {
            let ports = Array(Set(old.ports + cur.ports)).sorted()
            var o = old; o.ports = ports
            keep = o.isOurs(o.web) || o.isOurs(o.secure) ? cur : old
            keep.ports = ports; keep.sims = Array(Set(old.sims + cur.sims)).sorted()
        }
        if (try? b.writeStage(keep)) != nil { try? FileManager.default.removeItem(at: legacy) }
    }

    /// nil: none, or unreadable (then nothing can be undone from it; it is left for the owner to look at).
    func readStage() -> Stage? {
        (try? Data(contentsOf: stage)).flatMap { try? JSONDecoder().decode(Stage.self, from: $0) }
    }

    /// Written to a 0600 temporary file, then renamed over the stage.
    func writeStage(_ st: Stage) throws(ProtocolError) {
        let fm = FileManager.default, tmp = stage.appendingPathExtension("tmp")
        try? fm.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: tmp)
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        guard let d = try? enc.encode(st), fm.createFile(atPath: tmp.path, contents: d, attributes: [.posixPermissions: 0o600]),
              rename(tmp.path, stage.path) == 0 else {
            throw ProtocolError(code: .internal, message: "Cannot write \(stage.path)")
        }
    }

    /// The daemon's `networksetup`: `/usr/sbin/networksetup`, argv only. It prints some errors (no authorization, unknown
    /// service) on stdout and still exits 0: those fail too.
    static func system(_ args: [String]) async throws(ProtocolError) -> String {
        let r = try await BoundedProcess.run(executable: URL(fileURLWithPath: "/usr/sbin/networksetup"), args: args,
                                             in: URL(fileURLWithPath: "/"), env: [:], timeout: .seconds(30))
        let out = r.stdout + r.stderr
        guard r.status == 0, !out.contains("** Error") else {
            throw ProtocolError(code: .unavailable, message: "networksetup \(args.first ?? "") failed: \(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))")
        }
        return r.stdout
    }
}

/// The `NetworkService` side: a simulator session is keyed `sim:<udid>` or `sim:*` like any target.
extension SimulatorNetworkSetup: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        try await attach(serial: serial, port: port, caCert: caCert, check: { () throws(ProtocolError) in })
    }
    func attach(serial: String, port: Int, caCert: URL, check: Check) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        try await attach(target: serial, port: port, caCert: caCert, check: check)
        return .init(sdk: 0, hash: "", system: "system-proxy", user: "", previousProxy: "")
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { try await detach(purge: false) }
    func detach(serial: String, port: Int?, purge: Bool) async throws(ProtocolError) -> [String] { try await detach(purge: purge) }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile {
        try await reconcile(target: serial, activePort: activePort, caCert: caCert)
    }
}
