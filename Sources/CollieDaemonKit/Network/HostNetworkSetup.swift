import Foundation
import CollieCore
import CollieNetwork
import CollieProtocol

/// n5: the whole Mac (`host`) through the local mitmdump, and back. The system proxy is the simulator's code
/// (`SimulatorNetworkSetup` with no simulator: the same stage, active service, web + secure, restore), on its own stage
/// file. The CA goes into the **user's** login keychain, trusted for SSL only, with the macOS prompt
/// (`security add-trusted-cert -r trustRoot -p ssl -k <login.keychain-db>`); never the system keychain, never around
/// the prompt. A refused prompt is `unavailable` with the manual step, asked once (no retry loop), and the proxy is never
/// turned on without the CA trusted. `security` is a seam (argv → stdout): a fake in tests, nothing touches the Mac.
/// The manual check on a real Mac: `scripts/spike/network/README.md`, "Whole Mac (host)".
struct HostNetworkSetup: Sendable {
    /// The system proxy side (its `stage` is the host's own, `network/host-stage.json`).
    let proxy: SimulatorNetworkSetup
    /// `security <args>`.
    let security: SimulatorNetworkSetup.Run
    /// The user's login keychain.
    let keychain: URL
    /// The mitm CA (`MitmProcess.caCert(in: confdir)`), for `--remove-ca` when no session is left.
    let ca: URL

    /// Trusted for SSL by this user: `security verify-cert` passes with local certificates only (no network).
    func caTrusted(_ ca: URL) async -> Bool {
        (try? await security(["verify-cert", "-c", ca.path, "-p", "ssl", "-L"])) != nil
    }

    /// Adds the CA to the login keychain with SSL trust, unless it is trusted already. Asks macOS once.
    func trust(_ ca: URL) async throws(ProtocolError) {
        if await caTrusted(ca) { return }
        do { _ = try await security(["add-trusted-cert", "-r", "trustRoot", "-p", "ssl", "-k", keychain.path, ca.path]) } catch {
            throw ProtocolError(code: .unavailable, message: tr(
                "A CA do Collie não foi confiada (pedido do macOS negado ou indisponível: \(error.message.prefix(200))). O proxy do Mac não foi ligado. Para confiar à mão: security add-trusted-cert -r trustRoot -p ssl -k \(keychain.path) \(ca.path), e ligue de novo.",
                "Collie's CA was not trusted (the macOS prompt was refused or unavailable: \(error.message.prefix(200))). The Mac's proxy was not turned on. To trust it by hand: security add-trusted-cert -r trustRoot -p ssl -k \(keychain.path) \(ca.path), then attach again."))
        }
    }

    /// `detach-host --remove-ca`: the trust setting goes (`security remove-trusted-cert`).
    func removeCA(_ ca: URL) async throws(ProtocolError) -> String {
        _ = try await security(["remove-trusted-cert", ca.path])
        return "ca: removed"
    }

    /// The daemon's `security`: `/usr/bin/security`, argv only. `add-trusted-cert` waits for the user's answer.
    static func system(_ args: [String]) async throws(ProtocolError) -> String {
        let r = try await BoundedProcess.run(executable: URL(fileURLWithPath: "/usr/bin/security"), args: args,
                                             in: URL(fileURLWithPath: "/"), env: [:], timeout: .seconds(180))
        guard r.status == 0 else {
            throw ProtocolError(code: .unavailable, message: "security \(args.first ?? "") failed: \((r.stdout + r.stderr).trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))")
        }
        return r.stdout
    }

    static func loginKeychain() -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Keychains/login.keychain-db")
    }
}

/// The `NetworkService` side, session `host`. `attach`: the CA first (a refused prompt leaves the proxy off), then the
/// system proxy. `reconcile` touches only the proxy: the keychain is asked on an attach, never by the poller.
/// `purge` (`detach-host --remove-ca`): the CA's trust goes too.
extension HostNetworkSetup: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        try await trust(caCert)
        try await proxy.attach(target: NetTarget.host.id, port: port, caCert: caCert)
        return .init(sdk: 0, hash: "", system: "system-proxy", user: "login-keychain", previousProxy: "")
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { try await proxy.detach(purge: false) }
    func detach(serial: String, port: Int?, purge: Bool) async throws(ProtocolError) -> [String] {
        var log = try await proxy.detach(purge: false)
        if purge { log.append(try await removeCA(ca)) }
        return log
    }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile {
        try await proxy.reconcile(target: NetTarget.host.id, activePort: activePort, caCert: caCert)
    }
}
