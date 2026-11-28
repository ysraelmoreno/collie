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
/// n10: `host` has a CA of its own, in its own `confdir` (`<root>/network/host-mitm`, 0700, files 0600; under Collie's
/// root, which no agent sandbox reads), never the emulator's and simulator's (`network/mitm`). `legacyCA` is that shared
/// CA: a Mac that used `host` before n10 trusts it in the login keychain, and `migrateLegacy` takes that trust away.
struct HostNetworkSetup: Sendable {
    /// The system proxy side (n10: the same stage as the simulators', `network/sim-stage.json`).
    let proxy: SimulatorNetworkSetup
    /// `security <args>`.
    let security: SimulatorNetworkSetup.Run
    /// The user's login keychain.
    let keychain: URL
    /// The host's mitm CA (`MitmProcess.caCert(in: confdir)`), for `--remove-ca` when no session is left.
    let ca: URL
    /// n10: the host's own confdir (deleted with the key once the trust is gone); nil: none to delete (tests).
    var confdir: URL? = nil
    /// n10: the CA shared with emulators and simulators, trusted by a pre-n10 `host`; nil: nothing to migrate.
    var legacyCA: URL? = nil

    /// The host's confdir under the daemon's `root`, and the shared one of emulators and simulators.
    static func confdir(root: URL) -> URL { root.appendingPathComponent("network/host-mitm") }
    static func sharedConfdir(root: URL) -> URL { root.appendingPathComponent("network/mitm") }

    /// The confdir 0700 and every file in it 0600 (mitmdump writes the key 0600; the rest is made so too).
    static func lockDown(_ dir: URL) {
        let fm = FileManager.default
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dir.appendingPathComponent(f).path)
        }
    }

    /// `detach-host` (by default): the host CA's trust removed, then its key and CA deleted (the confdir goes: the next
    /// `attach-host` makes a new CA). A CA file already gone: its removal may fail, nothing is left to untrust by path.
    /// The trust removal failing otherwise keeps the files.
    func forget() async throws(ProtocolError) -> [String] {
        var log: [String] = []
        do { log.append(try await removeCA(ca)) } catch where !FileManager.default.fileExists(atPath: ca.path) { log.append("ca: file gone") }
        if let confdir { try? FileManager.default.removeItem(at: confdir); log.append("confdir: removed") }
        return log
    }

    /// n10 migration: the shared CA trusted by a pre-n10 `host` loses its trust (only that file: never another CA).
    /// Returns whether it is still trusted (the removal failed or was refused): the status says so until it works.
    /// Idempotent: not trusted (or no such file), nothing is asked.
    func migrateLegacy() async -> Bool {
        guard let legacyCA, legacyCA.standardizedFileURL != ca.standardizedFileURL,
              FileManager.default.fileExists(atPath: legacyCA.path), await caTrusted(legacyCA) else { return false }
        return (try? await removeCA(legacyCA)) == nil
    }

    /// Trusted for SSL by this user: `security verify-cert` passes with local certificates only (no network).
    func caTrusted(_ ca: URL) async -> Bool {
        (try? await security(["verify-cert", "-c", ca.path, "-p", "ssl", "-L"])) != nil
    }

    /// Adds the CA to the login keychain with SSL trust, unless it is trusted already. Asks macOS once.
    /// n16: true when this call added the trust (its attach takes it away again if it does not end attached).
    @discardableResult
    func trust(_ ca: URL) async throws(ProtocolError) -> Bool {
        if await caTrusted(ca) { return false }
        do { _ = try await security(["add-trusted-cert", "-r", "trustRoot", "-p", "ssl", "-k", keychain.path, ca.path]) } catch {
            throw ProtocolError(code: .unavailable, message: tr(
                "A CA do Collie não foi confiada (pedido do macOS negado ou indisponível: \(error.message.prefix(200))). O proxy do Mac não foi ligado. Para confiar à mão: security add-trusted-cert -r trustRoot -p ssl -k \(keychain.path) \(ca.path), e ligue de novo.",
                "Collie's CA was not trusted (the macOS prompt was refused or unavailable: \(error.message.prefix(200))). The Mac's proxy was not turned on. To trust it by hand: security add-trusted-cert -r trustRoot -p ssl -k \(keychain.path) \(ca.path), then attach again."))
        }
        return true
    }

    /// n18: the user said no to the macOS prompt (`errAuthorizationCanceled`, -128): never asked again by itself.
    static func refused(_ e: ProtocolError) -> Bool {
        let m = e.message.lowercased()
        return m.contains("canceled by the user") || m.contains("cancelled by the user") || m.contains("-128")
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
        return try await attachProxy(port: port, caCert: caCert)
    }
    /// n12: the system proxy half of `attach` (the CA trusted already). `NetworkService` runs it inside the system
    /// proxy's queue and the trust outside it, so a macOS prompt never holds a detach (n16: the trust in the host CA's
    /// queue, with its removal).
    func attachProxy(port: Int, caCert: URL, check: SimulatorNetworkSetup.Check = { () throws(ProtocolError) in }) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        try await proxy.attach(target: NetTarget.host.id, port: port, caCert: caCert, check: check)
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
