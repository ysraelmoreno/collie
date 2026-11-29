import Foundation
import CollieNetwork
import CollieProtocol
import CollieCore
import CollieDevice

/// The proxy a capture session runs through: `MitmProcess` in the daemon, a fake in tests.
protocol NetworkProxy: Sendable {
    var port: Int { get }
    var caCert: URL { get }
    /// The addon's lines; the consumer reports each one it took (`consumed`), which frees room in the bounded queue.
    var lines: AsyncStream<String> { get }
    func consumed(_ line: String)
    /// Lines lost (too long, or the queue was full).
    var dropped: Int { get }
    var exited: Int32? { get }
    /// What upstream servers are verified with (`UpstreamTrust.resolve`).
    var upstreamCA: UpstreamCA { get }
    /// A new proxy on the same port (this one stopped first).
    func restart() async throws(ProtocolError) -> any NetworkProxy
    func stop()
}
extension MitmProcess: NetworkProxy {
    func restart() async throws(ProtocolError) -> any NetworkProxy { try await restarted() }
}

/// Device side of a session: `DeviceNetworkSetup` in the daemon, a fake in tests.
protocol NetworkDevice: Sendable {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String]
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile
    /// `network.detach --purge`: also forget what the device keeps (a simulator's keychain); the same as `detach` elsewhere.
    func detach(serial: String, port: Int?, purge: Bool) async throws(ProtocolError) -> [String]
    /// n14: `check` runs before each change of the Mac's proxy (a simulator's, `host`'s); elsewhere the plain attach.
    func attach(serial: String, port: Int, caCert: URL, check: SimulatorNetworkSetup.Check) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult
}
extension NetworkDevice {
    func detach(serial: String, port: Int?, purge: Bool) async throws(ProtocolError) -> [String] { try await detach(serial: serial, port: port) }
    func attach(serial: String, port: Int, caCert: URL, check: SimulatorNetworkSetup.Check) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        try await attach(serial: serial, port: port, caCert: caCert)
    }
}
extension DeviceNetworkSetup: NetworkDevice {}

/// n3: a Collie terminal's side: nothing to set on a device (the proxy and CA go into its environment at launch,
/// `NetworkService.terminalEnv`), nothing to undo when it goes.
struct TerminalNetworkSide: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        .init(sdk: 0, hash: "", system: "", user: "", previousProxy: "", restartSuggested: [])
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
}

/// The booted iOS simulators (`simctl list devices -j`, booted only) for `network.targets`; a fake in tests.
typealias SimulatorLister = @Sendable () async -> [SimDevice]

/// Runs the `network.*` commands: HTTP(S) capture of an Android emulator through mitmdump.
/// Sessions are keyed by target id (`NetTarget.id`; an emulator's is its serial, so `serial` below reads "target id").
/// Only emulators attach for now (`guardEmulator`); the other targets are listed by `targets` as unavailable.
/// **One mitmdump per serial**: with `adb reverse` every device reaches the proxy as 127.0.0.1, so a shared one could not
/// tell whose flow is whose (the addon only sees the client address). Each session owns its proxy, its `FlowStore` and
/// the reader turning the addon's lines into flows; every flow change goes out as `network.flow` (a `FlowSummary` plus
/// `serial`, never a body) to the network panels.
/// The poller (every `pollInterval`, while there is a session or a pending detach) restarts a dead mitmdump, reconciles
/// each live session's device (reverse lost on reconnect, CA gone after a reboot) and retries detaches that failed (adb
/// gone, device offline). At daemon start every online emulator with no session is reconciled (a crashed daemon's
/// leftovers are undone so the device gets its network back). `stop()` detaches every device: a stopped daemon must not
/// leave a device pointing at a proxy that is gone.
/// Every `await` may interleave with another command: sessions carry an id, and whatever was read before an await is
/// checked again after it.
actor NetworkService {
    struct Session {
        let id = UUID()
        var proxy: any NetworkProxy
        var store: FlowStore
        var reader: Task<Void, Never>
        var attach: DeviceNetworkSetup.AttachResult
    }

    private var sessions: [String: Session] = [:]
    /// serial → attach in progress: concurrent attaches share it; a detach removes it, and the attach then undoes itself.
    private var attaching: [String: (id: UUID, task: Task<Void, Error>)] = [:]
    /// serial → port of a detach whose device side failed: retried by the poller until the device is clean.
    private var pendingDetach: [String: Int?] = [:]
    private var poller: Task<Void, Never>?
    nonisolated let startProxy: @Sendable (String) async throws(ProtocolError) -> any NetworkProxy
    private let device: @Sendable () async throws(ProtocolError) -> any NetworkDevice
    private let onlineEmulators: @Sendable () async -> [String]
    private let simulators: SimulatorLister
    /// The iOS simulator side (`SimulatorNetworkSetup`): nil, simulators do not attach (`targets` says unavailable).
    private let simulatorDevice: (any NetworkDevice)?
    /// n5: the whole Mac (`host`): its device side and its proxy (`startHostProxy(allowHostsRegex)`); nil: not offered.
    let hostDevice: HostNetworkSetup?
    nonisolated let startHostProxy: (@Sendable (String) async throws(ProtocolError) -> any NetworkProxy)?
    /// The `host` session's allowlist (`--only`), set by `attachHost`, cleared by `detachHost`.
    private var hostAllow: (globs: [String], regex: String)?
    /// n10: the keychain's queue (`security` may wait up to 180 s on a macOS prompt): every trust removal and the legacy
    /// migration run here, one after the other, never on the way that restores the Mac's proxy (`detach-host`, `stop`,
    /// the watchdog, the start reconcile restore first and only then queue). Their outcome only updates the status.
    private var keychain: Task<Void, Never>?
    /// n10: the pre-n10 shared CA is still trusted (its removal failed or was refused): status and banner say so.
    private var legacyCATrusted = false
    private var legacyMigrated = false
    /// n12: the host CA's removal running now (past its check): an `attach-host` waits (`forgetWaiters`) for it before
    /// starting mitmdump on the confdir it deletes.
    private var forgetting = false
    private var forgetWaiters: [CheckedContinuation<Void, Never>] = []
    /// n16: the host CA's own turn (FIFO): an attach's trust (its macOS prompt) and a removal of that CA never run at the
    /// same time; a `detach-host` during the prompt removes the trust once the prompt ends. Not the keychain queue
    /// itself: an attach must not wait behind the legacy migration's prompt (another CA).
    private var hostCABusy = false
    private var hostCAWaiters: [CheckedContinuation<Void, Never>] = []
    /// n16: the attach (id) whose trust added the host CA; it takes the trust away again if it does not end attached.
    private var hostTrustAddedBy: UUID?
    /// n16: a removal of the host CA failed with the CA still trusted: `hostStatus` warns, the poller retries it.
    private var pendingForget = false
    /// n18: the pending removal's tries so far (at most `forgetMaxAttempts`, then only the warning) and when the next may
    /// run (the poller's next pass after the first failure, `forgetBackoff` after the second). A refusal by the user
    /// (`HostNetworkSetup.refused`) stops the retries at once: a macOS prompt is never reopened by itself. A new
    /// `detach-host` starts over.
    private var forgetAttempts = 0
    private var forgetRetryAt: ContinuousClock.Instant?
    private var forgetStalled = false
    static let forgetMaxAttempts = 3
    private let forgetBackoff: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    /// n12: whether the host CA is trusted, as last seen (the trust of an attach, a removal, `hostStatus`'s check).
    private var hostCATrusted = false
    /// n12: the system proxy's one queue (FIFO), for the one stage simulators and `host` share: every attach, detach,
    /// reconcile and retry of their proxy runs alone, and checks sessions/attaching/pendingDetach inside its turn.
    // ponytail: continuations instead of a chained Task, so each turn keeps its typed error and actor isolation
    private var systemProxyBusy = false
    private var systemProxyWaiters: [CheckedContinuation<Void, Never>] = []
    /// n14: `stop()` ran: no poller starts again (a rollback that fails after it leaves its stage on disk for the next start).
    private var stopped = false
    private let emit: @Sendable (String, String, JSONValue) async -> Void
    private let pollInterval: Duration
    private let capacity: Int
    private let stopBudget: Duration
    /// The map rules every proxy applies (one file for all: rules are global, not per serial).
    nonisolated let rules: RuleStore

    /// `emit(serial, name, payload)` reaches the network panels. `startProxy(serial)` returns a proxy that already
    /// listens with its CA on disk.
    init(capacity: Int = 2000, pollInterval: Duration = .seconds(5), stopBudget: Duration = .seconds(15),
         rules: RuleStore = RuleStore(file: URL(fileURLWithPath: "/tmp/collie-rules-\(UUID().uuidString)/all.json"),
                                      active: URL(fileURLWithPath: "/tmp/collie-rules-\(UUID().uuidString)/active.json")),
         startProxy: @escaping @Sendable (String) async throws(ProtocolError) -> any NetworkProxy,
         device: @escaping @Sendable () async throws(ProtocolError) -> any NetworkDevice,
         onlineEmulators: @escaping @Sendable () async -> [String],
         simulators: @escaping SimulatorLister = { [] },
         simulatorDevice: (any NetworkDevice)? = nil,
         hostDevice: HostNetworkSetup? = nil,
         startHostProxy: (@Sendable (String) async throws(ProtocolError) -> any NetworkProxy)? = nil,
         forgetBackoff: Duration = .seconds(60), now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         emit: @escaping @Sendable (String, String, JSONValue) async -> Void) {
        self.forgetBackoff = forgetBackoff; self.now = now
        self.capacity = capacity; self.pollInterval = pollInterval; self.stopBudget = stopBudget; self.rules = rules
        self.startProxy = startProxy; self.device = device; self.onlineEmulators = onlineEmulators; self.simulators = simulators
        self.simulatorDevice = simulatorDevice; self.hostDevice = hostDevice; self.startHostProxy = startHostProxy; self.emit = emit
    }

    /// The daemon's: mitmdump from `mitmdump()` (looked up per use: it may be installed while the daemon runs), its CA in
    /// `<root>/network/mitm`, adb through `devices`.
    /// `proxy`: tests' fake mitmdump (nil: the real one).
    init(root: URL, runDir: URL, devices: DeviceService, mitmdump: @escaping @Sendable () -> URL?,
         proxy: (@Sendable (String) async throws(ProtocolError) -> any NetworkProxy)? = nil,
         emit: @escaping @Sendable (String, String, JSONValue) async -> Void) {
        let confdir = HostNetworkSetup.sharedConfdir(root: root), hostConfdir = HostNetworkSetup.confdir(root: root)
        // n10: one system-proxy stage for simulators and host (the pre-n10 host stage merged into it once)
        let stage = root.appendingPathComponent("network/sim-stage.json")
        SimulatorNetworkSetup.mergeLegacy(root.appendingPathComponent("network/host-stage.json"), into: stage)
        let rules = RuleStore(file: root.appendingPathComponent("network/rules.json"), active: runDir.appendingPathComponent("network/rules.json"))
        let bundle = root.appendingPathComponent("network/upstream-ca.pem")
        // c8-1: typed locals, never a typed-throws closure literal inside `??` or the argument list (Swift 6.3.3's SILGen crashed on it)
        let upstreamCA: @Sendable () -> UpstreamCA = {
            UpstreamTrust.resolve(confdir: confdir, out: bundle, snapshot: UpstreamTrust.systemSnapshot,
                                  log: { FileHandle.standardError.write(Data(("collied: " + $0 + "\n").utf8)) })
        }
        let startMitm: @Sendable (String) async throws(ProtocolError) -> any NetworkProxy = { target throws(ProtocolError) in
            try await NetworkService.startMitmdump(target: target, mitmdump: mitmdump, confdir: confdir, runDir: runDir, rules: rules, upstreamCA: upstreamCA)
        }
        let startHostMitm: @Sendable (String) async throws(ProtocolError) -> any NetworkProxy = { allow throws(ProtocolError) in
            try await NetworkService.startHostMitmdump(allow: allow, mitmdump: mitmdump, hostConfdir: hostConfdir, runDir: runDir, rules: rules,
                                                       upstreamCA: upstreamCA)
        }
        self.init(
            rules: rules,
            startProxy: proxy ?? startMitm,
            device: { () throws(ProtocolError) in DeviceNetworkSetup(adb: try await devices.tool()) },
            onlineEmulators: { ((try? await devices.devices()) ?? []).filter { $0.state == "device" && $0.serial.hasPrefix("emulator-") }.map(\.serial) },
            simulators: { ((try? await devices.simulators()) ?? []).filter { $0.state == "booted" } },
            simulatorDevice: SimulatorNetworkSetup(
                networksetup: { a throws(ProtocolError) in try await SimulatorNetworkSetup.system(a) },
                simctl: { a throws(ProtocolError) in try await devices.sim.simctl(a, timeout: .seconds(60), cap: 8 << 20).stdout },
                stage: stage),
            hostDevice: HostNetworkSetup(
                proxy: SimulatorNetworkSetup(
                    networksetup: { a throws(ProtocolError) in try await SimulatorNetworkSetup.system(a) },
                    simctl: { _ throws(ProtocolError) in throw ProtocolError(code: .internal, message: "host uses no simulator") },
                    stage: stage),
                security: { a throws(ProtocolError) in try await HostNetworkSetup.system(a) },
                keychain: HostNetworkSetup.loginKeychain(), ca: MitmProcess.caCert(in: hostConfdir),
                confdir: hostConfdir, legacyCA: MitmProcess.caCert(in: confdir)),
            startHostProxy: proxy ?? startHostMitm,
            emit: emit)
    }

    /// The daemon's proxy for `target`: mitmdump from `mitmdump()` (missing: `MitmTool.missing`), with `target`'s rules.
    static func startMitmdump(target: String, mitmdump: @Sendable () -> URL?, confdir: URL, runDir: URL, rules: RuleStore,
                              upstreamCA: @escaping @Sendable () -> UpstreamCA) async throws(ProtocolError) -> any NetworkProxy {
        guard let u = mitmdump() else { throw MitmTool.missing }
        let file = await rules.active(for: target)
        return try await MitmProcess.start(tool: MitmTool(url: u), addonSource: AddonScript.source, confdir: confdir, runDir: runDir,
                                           rules: file, target: target, upstreamCA: upstreamCA)
    }

    /// The daemon's `host` proxy: TLS opened only for `allow`; n10: its own confdir, so its own CA (the upstream trust
    /// still reads the user's config in the shared one), locked down once listening.
    static func startHostMitmdump(allow: String, mitmdump: @Sendable () -> URL?, hostConfdir: URL, runDir: URL, rules: RuleStore,
                                  upstreamCA: @escaping @Sendable () -> UpstreamCA) async throws(ProtocolError) -> any NetworkProxy {
        guard let u = mitmdump() else { throw MitmTool.missing }
        let target = NetTarget.host.id
        let file = await rules.active(for: target)
        let p = try await MitmProcess.start(tool: MitmTool(url: u), addonSource: AddonScript.source, confdir: hostConfdir, runDir: runDir,
                                            rules: file, target: target, allowHosts: allow, upstreamCA: upstreamCA)
        HostNetworkSetup.lockDown(hostConfdir)
        return p
    }

    static let cancelled = ProtocolError(code: .internal, message: "attach cancelled by a detach")

    // MARK: commands

    /// Starts capturing `serial` (idempotent: an attached serial is re-checked, its device repaired if needed).
    func attach(_ serial: String) async throws(ProtocolError) -> JSONValue {
        try guardTarget(serial)
        return try await attachAny(serial)
    }

    /// n5: the whole Mac, the owner's alone (`admin.network.attach-host`; `attach` refuses `host`). `only`: the
    /// allowlist, required; mitmdump opens TLS only for it (`allow_hosts`) and no other host's flow is kept. Attached
    /// already: the same list is a re-check, another one is refused (detach first).
    func attachHost(only: [String]) async throws(ProtocolError) -> JSONValue {
        guard hostDevice != nil, startHostProxy != nil else {
            throw ProtocolError(code: .unavailable, message: tr("modo host indisponível neste daemon", "host mode is not available in this daemon"))
        }
        let globs: [String], regex: String
        do throws(HostAllowlist.Invalid) { globs = try HostAllowlist.normalize(only); regex = try HostAllowlist.regex(globs) } catch {
            throw ProtocolError(code: .invalidArgs, message: tr("--only é obrigatório no modo host (hosts permitidos, glob: api.x.com,*.dev): ",
                                                                "--only is required in host mode (allowed hosts, glob: api.x.com,*.dev): ") + error.message)
        }
        let host = NetTarget.host.id
        if let cur = hostAllow, sessions[host] != nil || attaching[host] != nil, cur.globs != globs {
            throw ProtocolError(code: .invalidArgs, message: tr(
                "host já está ligado com outra lista (\(cur.globs.joined(separator: ","))); desligue antes (admin.network.detach-host)",
                "host is already on with another list (\(cur.globs.joined(separator: ","))); turn it off first (admin.network.detach-host)"))
        }
        hostAllow = (globs, regex)
        migrateLegacyCA()   // n10: queued, never awaited here
        do { return try await attachAny(host) } catch {
            if sessions[host] == nil, attaching[host] == nil { hostAllow = nil }
            throw error
        }
    }

    /// `admin.network.detach-host`: the Mac's proxy restored; `removeCA` (n10: the default, `--keep-ca` keeps it): then the
    /// host CA's trust removed and its key and CA deleted (also with no session). B: the proxy first; the keychain is
    /// queued after (`keychain`) and never awaited here: a macOS prompt must not keep the Mac on a dead proxy.
    func detachHost(removeCA: Bool) async throws(ProtocolError) -> JSONValue {
        guard hostDevice != nil else { throw ProtocolError(code: .unavailable, message: tr("modo host indisponível neste daemon", "host mode is not available in this daemon")) }
        // n16: --keep-ca: the owner keeps it, a pending removal too goes; n18: and no attach takes it away later
        if !removeCA { pendingForget = false; hostTrustAddedBy = nil }
        defer { if sessions[NetTarget.host.id] == nil, attaching[NetTarget.host.id] == nil { hostAllow = nil } }
        defer {
            if removeCA, sessions[NetTarget.host.id] == nil, attaching[NetTarget.host.id] == nil {
                onKeychain { s, h in await s.forgetUnlessAttached(h, retry: false) }   // n18: asked again: tries start over
                migrateLegacyCA()
            }
        }
        guard case .object(var o) = try await detachAny(NetTarget.host.id, purge: false) else { return .null }
        if removeCA, case .array(let steps)? = o["steps"] { o["steps"] = .array(steps + [.string("ca: removal queued")]) }
        return .object(o)
    }

    /// `network.status --target host`: the live status, or (off) whether the CA is still trusted. n10: `caWarnings` says
    /// when a CA of Collie is still trusted with `host` off (`--keep-ca`, a failed removal) or the pre-n10 one is.
    /// While the keychain queue is busy (a prompt open) nothing is asked: `keychain: "pending"`.
    func hostStatus() async -> JSONValue {
        let host = NetTarget.host.id
        guard let d = hostDevice, case .object(var o) = status(host) else { return status(host) }
        if sessions[host] != nil {   // n12: on, the trust as the keychain says it (not checked while a prompt is open)
            guard keychain == nil else { return .object(o) }
            hostCATrusted = await d.caTrusted(d.ca)
            o["caTrusted"] = .bool(hostCATrusted)
            return .object(o)
        }
        let pending: [JSONValue] = pendingForget ? [.string(forgetStalled ? Self.caRemovalStalled : Self.caRemovalPending)] : []   // n16, n18
        if keychain != nil {
            o["keychain"] = .string("pending")
            if !pending.isEmpty { o["caWarnings"] = .array(pending) }
            return .object(o)
        }
        let trusted = await d.caTrusted(d.ca)
        o["caTrusted"] = .bool(trusted)
        if trusted { o["caWarnings"] = .array([.string(Self.caStillTrusted)] + pending + Self.warnings(legacy: legacyCATrusted)) }
        return .object(o)
    }

    static var caStillTrusted: String { tr("CA do Collie ainda confiada", "Collie's CA still trusted") }
    static var caRemovalPending: String { tr("remoção da CA do Collie pendente (tentando de novo)", "removal of Collie's CA pending (retrying)") }
    static var caRemovalStalled: String {
        tr("remoção da CA do Collie pendente (recusada ou falhou \(forgetMaxAttempts) vezes; desligue o host de novo para tentar: admin.network.detach-host)",
           "removal of Collie's CA pending (refused or failed \(forgetMaxAttempts) times; turn host off again to retry: admin.network.detach-host)")
    }
    static var legacyStillTrusted: String { tr("CA do Collie ainda confiada (antiga)", "Collie's CA still trusted (old one)") }
    static func warnings(legacy: Bool) -> [JSONValue] { legacy ? [.string(legacyStillTrusted)] : [] }

    /// Waits until the keychain queue is empty (tests; nothing on a restore path calls it).
    func keychainSettled() async {
        while let t = keychain { await t.value; if keychain == t { keychain = nil } }
    }

    /// Queued after whatever keychain work is under way.
    private func onKeychain(_ op: @escaping @Sendable (isolated NetworkService, HostNetworkSetup) async -> Void) {
        guard let h = hostDevice else { return }
        let prev = keychain
        let t = Task { await prev?.value; await op(self, h) }
        keychain = t
        Task { await t.value; self.keychainDone(t) }
    }

    private func keychainDone(_ t: Task<Void, Never>) { if keychain == t { keychain = nil } }

    /// Restriction A: the pre-n10 shared CA's trust removed, once (again on the next start or `attach-host` until it works).
    private func migrateLegacyCA() {
        guard let h = hostDevice, h.legacyCA != nil, !legacyMigrated else { return }
        onKeychain { s, h in
            let still = await h.migrateLegacy()
            s.legacyChecked(still: still)
        }
    }

    private func legacyChecked(still: Bool) { legacyCATrusted = still; legacyMigrated = !still }

    /// n12: `detach-host`'s CA removal, in the keychain queue: skipped while `host` is on again (a session or an attach
    /// under way; it would untrust the CA and delete the confdir under a live mitmdump), and the next `detach-host` asks
    /// again. An attach that starts while it runs waits for it (`forgetting`).
    /// n16: in the host CA's turn (after an attach's prompt under way); a removal that fails with the CA still trusted
    /// stays pending (`hostStatus` warns, the poller queues it again). Never on a restore path.
    /// n18: `retry` (the poller's): one more try of the same removal; otherwise a new one (the tries start over). A skip
    /// for an attach under way hands it the trust (`hostTrustAddedBy`): its rollback removes the CA if it fails.
    private func forgetUnlessAttached(_ h: HostNetworkSetup, retry: Bool) async {
        let host = NetTarget.host.id
        if !retry { forgetAttempts = 0; forgetStalled = false; forgetRetryAt = nil }
        _ = try? await onHostCA { () throws(ProtocolError) in
            guard sessions[host] == nil, attaching[host] == nil else {
                FileHandle.standardError.write(Data("collied: host CA removal skipped: host is on again\n".utf8))
                if let a = attaching[host] { hostTrustAddedBy = a.id }   // n18: the attach under way owns the trust now
                pendingForget = false
                return
            }
            forgetting = true
            var failure: ProtocolError?
            do throws(ProtocolError) { _ = try await h.forget() } catch { failure = error }
            forgetting = false
            forgetWaiters.forEach { $0.resume() }; forgetWaiters = []
            guard let failure else { hostCATrusted = false; pendingForget = false; forgetAttempts = 0; return }
            // not trusted at all (never was): nothing to retry
            pendingForget = await h.caTrusted(h.ca)
            guard pendingForget else { return }
            forgetAttempts += 1
            // n18: a refusal is never asked again by itself; a failure, at most forgetMaxAttempts tries in all
            forgetStalled = HostNetworkSetup.refused(failure) || forgetAttempts >= Self.forgetMaxAttempts
            forgetRetryAt = forgetStalled ? nil : now() + (forgetAttempts == 1 ? .zero : forgetBackoff)
            if !forgetStalled { startPolling() }
        }
    }

    /// n16: one turn of the host CA (FIFO): its trust and its removal, one after the other.
    private func onHostCA<T>(_ op: () async throws(ProtocolError) -> T) async throws(ProtocolError) -> T {
        if hostCABusy { await withCheckedContinuation { hostCAWaiters.append($0) } } else { hostCABusy = true }
        defer { if hostCAWaiters.isEmpty { hostCABusy = false } else { hostCAWaiters.removeFirst().resume() } }
        return try await op()
    }

    /// n16: an attach that added the host CA's trust and ended neither attached nor cancelled by a detach (which queues
    /// its own removal, or keeps the CA with `--keep-ca`; `stop()` leaves it to the status): the trust goes again.
    private func trustRolledBack(_ id: UUID, _ error: ProtocolError?) {
        guard hostTrustAddedBy == id else { return }
        hostTrustAddedBy = nil
        guard !stopped else { return }
        if error == Self.cancelled {   // n18: re-attached meanwhile: the attach under way owns the trust now
            if let a = attaching[NetTarget.host.id], a.id != id { hostTrustAddedBy = a.id }
            return
        }
        onKeychain { s, h in await s.forgetUnlessAttached(h, retry: false) }
    }

    private func attachAny(_ serial: String) async throws(ProtocolError) -> JSONValue {
        if Self.systemProxy(serial), let other = systemProxyHolder(besides: serial) {
            let off = other == NetTarget.host.id ? "admin.network.detach-host" : "network.detach --target \(other)"
            // n12: a restore that failed (a detach, or the start's orphan) is retried by the poller; said as such
            let pending = pendingDetach[other] != nil ? tr(" (restauração pendente)", " (restore pending)") : ""
            throw ProtocolError(code: .invalidArgs, message: tr(
                "\(other) já usa o proxy do Mac (sessão, ligação em curso, desligamento pendente ou estágio)\(pending); desligue-o antes (\(off))",
                "\(other) already uses the Mac's proxy (session, attach under way, pending detach or stage)\(pending); detach it first (\(off))"))
        }
        if let s = sessions[serial] {
            _ = try await onTarget(serial) { () throws(ProtocolError) -> DeviceNetworkSetup.Reconcile in
                guard sessions[serial]?.id == s.id else { return DeviceNetworkSetup.Reconcile.none }
                return try await dev(serial).reconcile(serial: serial, activePort: s.proxy.port, caCert: s.proxy.caCert)
            }
            return status(serial)
        }
        let t: Task<Void, Error>
        if let cur = attaching[serial] { t = cur.task } else {   // another attach under way: its outcome is ours
            let id = UUID()
            // the task itself installs the session (or undoes itself), so every caller sees the same outcome when it returns
            t = Task {
                let s: Session
                do { s = try await self.startSession(serial, id: id) } catch {
                    if self.attaching[serial]?.id == id { self.attaching[serial] = nil }
                    self.trustRolledBack(id, error as? ProtocolError)
                    throw error
                }
                guard self.attaching[serial]?.id == id else {   // detached (or stopped) meanwhile: undo what this attach did
                    s.reader.cancel(); s.proxy.stop()
                    _ = try? await self.devDetach(serial, port: s.proxy.port, purge: false)
                    self.trustRolledBack(id, Self.cancelled)
                    throw Self.cancelled
                }
                if self.hostTrustAddedBy == id { self.hostTrustAddedBy = nil }
                if serial == NetTarget.host.id { self.pendingForget = false }   // n16: its CA is in use again
                self.attaching[serial] = nil
                self.pendingDetach[serial] = nil
                self.sessions[serial] = s
                self.startPolling()
            }
            attaching[serial] = (id, t)
        }
        do { try await t.value } catch let e as ProtocolError { throw e } catch { throw ProtocolError(code: .internal, message: "\(error)") }
        // the hint belongs to this attach's answer only (the panel shows it once), not to every later status
        guard case .object(var o) = status(serial), let hint = sessions[serial]?.attach.restartSuggested, !hint.isEmpty else { return status(serial) }
        o["restartSuggested"] = .array(hint.map { .string($0) })
        return .object(o)
    }

    /// The proxy, then the device. A device attach that fails is rolled back (it may have mounted the CA or set the
    /// proxy before failing) and the proxy stopped.
    /// n12: the system proxy's part runs in its queue, and only if this attach (`id`) is still the one under way;
    /// `host`'s CA is trusted before, outside the queue, after any CA removal under way has finished.
    private func startSession(_ serial: String, id: UUID) async throws(ProtocolError) -> Session {
        let proxy: any NetworkProxy, host = serial == NetTarget.host.id
        if host, forgetting { await withCheckedContinuation { forgetWaiters.append($0) } }   // n12: never mitmdump on a confdir being deleted
        if host {   // n5: only with its allowlist, never a plain mitmdump on the whole Mac
            guard let start = startHostProxy, let allow = hostAllow else {
                throw ProtocolError(code: .invalidArgs, message: tr("host precisa de --only", "host needs --only"))
            }
            proxy = try await start(allow.regex)
        } else { proxy = try await startProxy(serial) }
        let d: any NetworkDevice
        do { d = try await dev(serial) } catch { proxy.stop(); throw error }
        do {
            if host, let h = hostDevice {
                try await onHostCA { () throws(ProtocolError) in   // n16: never alongside a removal of this CA
                    try stillAttaching(serial, id)   // detached while waiting: no prompt
                    // n18: a trust that lands after a detach is the detach's to remove (or keep, --keep-ca), not this attach's
                    if try await h.trust(proxy.caCert), attaching[serial]?.id == id { hostTrustAddedBy = id }
                    hostCATrusted = true
                }
            }
            // n14: checked again right before each -set of the Mac's proxy: a target stopped or replaced aborts (and rolls back)
            let check: SimulatorNetworkSetup.Check = { () throws(ProtocolError) in try await self.stillAttaching(serial, id) }
            let r = try await onTarget(serial) { () throws(ProtocolError) -> DeviceNetworkSetup.AttachResult in
                try stillAttaching(serial, id)
                do throws(ProtocolError) {
                    if host, let h = hostDevice { return try await h.attachProxy(port: proxy.port, caCert: proxy.caCert, check: check) }
                    return try await d.attach(serial: serial, port: proxy.port, caCert: proxy.caCert, check: check)
                } catch {
                    // n14: a rollback that fails (the same flaky networksetup) never leaves the Mac on a dead proxy unseen
                    do throws(ProtocolError) { _ = try await d.detach(serial: serial, port: proxy.port) } catch let undo {
                        FileHandle.standardError.write(Data("collied: \(serial): rollback failed, pending: \(undo.message)\n".utf8))
                        if !Self.systemProxy(serial) || stageOnDisk { pendingDetach.updateValue(proxy.port, forKey: serial); startPolling() }
                    }
                    throw error
                }
            }
            return Session(proxy: proxy, store: FlowStore(capacity: capacity, serial: serial, target: serial), reader: read(serial, proxy), attach: r)
        } catch {
            proxy.stop()
            throw error
        }
    }

    /// Stops capturing `serial` and restores its device; an attach under way is cancelled (it undoes itself). Flows are
    /// dropped with the session. When the device side fails (adb gone, device offline) the error is returned and the
    /// detach stays pending: the poller retries it.
    func detach(_ serial: String, purge: Bool = false) async throws(ProtocolError) -> JSONValue {
        try guardTarget(serial)
        return try await detachAny(serial, purge: purge)
    }

    private func detachAny(_ serial: String, purge: Bool) async throws(ProtocolError) -> JSONValue {
        attaching.removeValue(forKey: serial)?.task.cancel()
        let s = sessions.removeValue(forKey: serial)
        s?.reader.cancel(); s?.proxy.stop()
        let port = s?.proxy.port ?? pendingDetach[serial] ?? nil
        let log = try await devDetach(serial, port: port, purge: purge)   // a failure or a skip stays pending (devDetach)
        stopPollingIfIdle()
        return .object(["serial": .string(serial), "target": .string(serial), "attached": .bool(false), "steps": .array(log.map { .string($0) })])
    }

    func status(_ serial: String) -> JSONValue {
        guard let s = sessions[serial] else {
            var o: [String: JSONValue] = ["serial": .string(serial), "target": .string(serial), "attached": .bool(false)]
            if pendingDetach[serial] != nil { o["pendingDetach"] = .bool(true) }
            return .object(o)
        }
        let up = s.proxy.upstreamCA
        var o: [String: JSONValue] = [
            "serial": .string(serial), "target": .string(serial), "attached": .bool(true), "port": .number(Double(s.proxy.port)),
            "flows": .number(Double(s.store.summaries.count)), "sdk": .number(Double(s.attach.sdk)), "ca": .string(s.attach.hash),
            "proxyRunning": .bool(s.proxy.exited == nil), "dropped": .number(Double(s.proxy.dropped)),
            "upstreamCA": .string(up.mode.rawValue),
        ]
        if let n = up.certs { o["certs"] = .number(Double(n)) }
        if NetTarget(id: serial)?.kind == "terminal" {   // its environment: only what honours the proxy variables
            o["coverage"] = .string("environment"); o["sdk"] = nil; o["ca"] = nil
        }
        if Self.isSim(serial) {   // the Mac's proxy: only traffic that honours it is seen; no Android sdk or CA hash
            o["coverage"] = .string("system-proxy"); o["sdk"] = nil; o["ca"] = nil
        }
        if serial == NetTarget.host.id {   // n5: the Mac's proxy, and only the allowed hosts are opened and kept
            o["coverage"] = .string("system-proxy, allowlist"); o["sdk"] = nil; o["ca"] = nil
            o["hosts"] = .array((hostAllow?.globs ?? []).map { .string($0) }); o["caTrusted"] = .bool(hostCATrusted)   // n12: as last seen
            if legacyCATrusted { o["caWarnings"] = .array(Self.warnings(legacy: true)) }
        }
        return .object(o)
    }

    /// The newest `limit` summaries (oldest first), those whose host contains `host` when given.
    func list(_ serial: String, limit: Int = 100, host: String? = nil) throws(ProtocolError) -> JSONValue {
        var all = try session(serial).store.summaries
        if let host, !host.isEmpty { all = all.filter { $0.host.localizedCaseInsensitiveContains(host) } }
        return Self.json(Array(all.suffix(limit)))
    }

    /// The whole flow, dates in epoch seconds. Bodies as captured (`data`: base64, still content-encoded) plus, when the
    /// encoding can be undone and the result is UTF-8, `reqBodyText`/`resBodyText` (JSON pretty-printed).
    /// `mask`: an agent's answer, `Authorization`/`Cookie` values hidden (`masked`).
    func get(_ serial: String, id: String, mask: Bool = false) throws(ProtocolError) -> JSONValue {
        let f = mask ? Self.masked(try flow(serial, id)) : try flow(serial, id)
        guard case .object(var o) = Self.json(f) else { return .null }
        for (key, body) in [("reqBodyText", f.reqBody), ("resBodyText", f.resBody)] {
            if let body, let data = BodyDecoder.decode(body), let text = BodyDecoder.prettyJSON(data) ?? String(data: data, encoding: .utf8) {
                o[key] = .string(text)
            }
        }
        return .object(o)
    }

    func curl(_ serial: String, id: String, mask: Bool = false) throws(ProtocolError) -> JSONValue {
        let f = try flow(serial, id)
        return .object(["curl": .string(Curl.render(mask ? Self.masked(f) : f))])
    }

    /// Headers that carry credentials; an agent sees `masked` in their place unless it reveals its own terminal's.
    static let secretHeaders: Set<String> = ["authorization", "proxy-authorization", "cookie", "set-cookie"]
    static let maskedValue = MapRule.maskedValue

    /// n15: also `*-token` and `*-key` (X-Auth-Token, X-Api-Key).
    static func isSecretHeader(_ name: String) -> Bool {
        let n = name.lowercased()
        return secretHeaders.contains(n) || n.hasSuffix("-token") || n.hasSuffix("-key")
    }

    static func hideSecrets(_ hs: [Header]) -> [Header] {
        hs.map { isSecretHeader($0.name) ? Header(name: $0.name, value: maskedValue) : $0 }
    }

    /// n19: the response-header allowlist, the omitted value and the shape of a body live in `MapRule` (n20: the rules
    /// file reduces an old copied rule with them).
    static func isShapeHeader(_ name: String) -> Bool { MapRule.isShapeHeader(name) }
    static let omittedValue = MapRule.omittedValue
    static func shapeOnly(_ d: Data) -> Data { MapRule.shapeOnly(d) }

    /// n19: what the card and `rule-list` say of a rule copied from another session's flow.
    static func copiedNote(_ from: String) -> String {
        tr("copiada de \(from) (só a forma; valores omitidos; use --file ou o app para o corpo real)",
           "copied from \(from) (shape only; values omitted; use --file or the app for the real body)")
    }

    /// n20: the note of a copied rule that does not hold only its shape (n15 kept the real body).
    static func realCopiedNote(_ from: String) -> String {
        tr("leva respostas reais copiadas de \(from) (regra antiga; num term: vai só a forma)",
           "carries real responses copied from \(from) (old rule; a term: gets only the shape)")
    }

    /// n20: the note the stored rule earns (`MapRule.isShapeOnly`), never a fixed text. nil: not copied.
    static func copiedNote(for r: MapRule) -> String? {
        r.copiedFrom.map { r.isShapeOnly ? copiedNote($0) : realCopiedNote($0) }
    }

    static func masked(_ f: Flow) -> Flow {
        var f = f
        f.reqHeaders = hideSecrets(f.reqHeaders); f.resHeaders = hideSecrets(f.resHeaders)
        return f
    }

    func clear(_ serial: String) throws(ProtocolError) -> JSONValue {
        try session(serial)
        sessions[serial]?.store.clear()
        return .object(["serial": .string(serial), "target": .string(serial), "flows": .number(0)])
    }

    // MARK: map rules

    /// A rule from `network.rule-add`'s args. `from` (a flow of `serial`) gives status, headers (no content-encoding,
    /// content-length or transfer-encoding) and the decoded body; the other args override it. `bodyFile`: the bytes of
    /// `--body-file`, read by the router (which checks the caller may read it). No Content-Type given: guessed from the body.
    /// n19 `shapeOnly`: a terminal copying another session's flow keeps the status, the allowlisted headers
    /// (`isShapeHeader`) and the body's shape (`shapeOnly`); the rule keeps where it came from (`copiedFrom`).
    /// What the caller passes itself (`--header`, `--body`, `--file`) stays as given.
    func makeRule(_ a: [String: JSONValue], bodyFile: Data?, serial: String?, shapeOnly: Bool = false) throws(ProtocolError) -> MapRule {
        func s(_ k: String) -> String? { if case .string(let v)? = a[k], !v.isEmpty { v } else { nil } }
        func on(_ k: String) -> Bool { a[k] == .bool(true) }
        var status = 200, headers: [Header] = [], body: Data?
        if let id = s("from") {
            guard let serial else { throw ProtocolError(code: .invalidArgs, message: "--from needs a captured emulator") }
            let f = try flow(serial, id)
            guard let st = f.status else { throw ProtocolError(code: .invalidArgs, message: "Flow '\(id)' has no response yet") }
            status = st
            headers = f.resHeaders.filter { !["content-encoding", "content-length", "transfer-encoding"].contains($0.name.lowercased()) }
            if let b = f.resBody {
                guard let d = BodyDecoder.decode(b) else {
                    throw ProtocolError(code: .invalidArgs, message: "Flow '\(id)': its body was cut or cannot be decoded; pass --body or --body-file")
                }
                body = d
            }
            if shapeOnly { headers = headers.filter { Self.isShapeHeader($0.name) }; body = body.map(Self.shapeOnly) }
        }
        if let st = try DeviceService.int(a, "status", 0...999) { status = st }
        for h in try Self.headerArgs(a["header"]) {
            headers.removeAll { $0.name.lowercased() == h.name.lowercased() }
            headers.append(h)
        }
        for k in ["host", "path"] {   // given but blank: refused, never a silent "match any"
            if case .string(let v)? = a[k], v.trimmingCharacters(in: .whitespaces).isEmpty {
                throw ProtocolError(code: .invalidArgs, message: "--\(k) cannot be empty; leave it out to match any \(k)")
            }
        }
        let text: String? = if case .string(let t)? = a["body"] { t } else { nil }   // "" = an empty body, not the captured one
        switch (text, bodyFile) {
        case (_?, _?): throw ProtocolError(code: .invalidArgs, message: "Pass --body or --body-file, not both")
        case (let t?, nil): body = Data(t.utf8)
        case (nil, let d?): body = d
        case (nil, nil): break
        }
        if let b = body, !b.isEmpty, !headers.contains(where: { $0.name.lowercased() == "content-type" }) {
            headers.append(Header(name: "Content-Type", value: MapRule.guessedContentType(b)))
        }
        var query: [String: String] = [:]
        for pair in Self.listArg(a["query"]) {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2, !kv[0].isEmpty else { throw ProtocolError(code: .invalidArgs, message: "--query takes k=v, got '\(pair)'") }
            query[String(kv[0])] = String(kv[1])
        }
        let match = MapRule.Match(method: s("method"), host: s("host"), path: s("path"), query: query)
        var action: MapRule.Action = on("drop") ? .drop : .local(status: status, headers: headers, bodyB64: body?.base64EncodedString())
        if let url = s("remote") {   // n4: another destination; nothing of a response goes with it
            let given = ["drop", "status", "header", "body", "from"].filter { a[$0] != nil } + (bodyFile != nil ? ["file"] : [])
            if let k = given.first {
                throw ProtocolError(code: .invalidArgs, message: tr("--remote não combina com --\(k): a requisição vai ao outro destino como está",
                                                                    "--remote does not go with --\(k): the request goes to the other destination as is"))
            }
            action = try Self.remoteAction(url)
        }
        return MapRule(id: MapRule.makeID(), name: s("name"), enabled: !on("disabled"), match: match, action: action,
                       delayMs: try DeviceService.int(a, "delay", 0...MapRule.maxDelayMs) ?? 0,
                       copiedFrom: shapeOnly && s("from") != nil ? serial : nil)
    }

    /// `--remote`: `https://localhost:3000/v2`, or `localhost:3000` (the request's scheme kept). A path other than `/` is
    /// put before the request's.
    static func remoteAction(_ text: String) throws(ProtocolError) -> MapRule.Action {
        let bad = ProtocolError(code: .invalidArgs, message: tr(
            "--remote recebe esquema://host[:porta][/prefixo] ou host[:porta], não '\(text)'",
            "--remote takes scheme://host[:port][/prefix] or host[:port], not '\(text)'"))
        guard let c = URLComponents(string: text.contains("://") ? text : "//" + text), c.query == nil, c.fragment == nil,
              c.user == nil, c.password == nil, let host = c.host, !host.isEmpty else { throw bad }
        let scheme = c.scheme?.lowercased(), prefix = c.path.isEmpty || c.path == "/" ? nil : c.path
        do throws(MapRuleError) { try MapRule.validateRemote(scheme: scheme, host: host, port: c.port, pathPrefix: prefix) }
        catch { throw ProtocolError(code: .invalidArgs, message: error.message) }
        return .remote(scheme: scheme, host: host, port: c.port, pathPrefix: prefix)
    }

    /// Every rule, in order, without bodies (`bodySize` instead).
    func ruleList() async -> JSONValue { .array(await rules.all().map { Self.ruleJSON($0) }) }

    /// `mask`: credentials in the response headers hidden (for a terminal: a rule copied `--from` a flow keeps them).
    static func ruleJSON(_ r: MapRule, mask: Bool = false, termName: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(r.id), "enabled": .bool(r.enabled), "delayMs": .number(Double(r.delayMs)),
                                      "match": json(r.match), "empty": .bool(r.match.isEmpty)]
        if let n = r.name { o["name"] = .string(n) }
        if let t = r.target { o["target"] = .string(t) }
        if let w = r.owner { o["owner"] = .string(w.uuidString) }
        if let c = r.creator { o["creator"] = .string(c.uuidString) }
        if let f = r.copiedFrom { o["copiedFrom"] = .string(f); o["copied"] = copiedNote(for: r).map(JSONValue.string) }
        if let reach = reach(r, termName: termName) { o["reach"] = .string(reach) }
        o["action"] = .string(r.action.kind)
        switch r.action {
        case .drop, .unknown: break
        case .local(let status, let headers, _):
            o["status"] = .number(Double(status)); o["headers"] = json(mask ? hideSecrets(headers) : headers)
            o["bodySize"] = .number(Double(r.body?.count ?? 0))
        case .remote(let scheme, let host, let port, let prefix):
            var d: [String: JSONValue] = [:]
            if let scheme { d["scheme"] = .string(scheme) }
            if let host { d["host"] = .string(host) }
            if let port { d["port"] = .number(Double(port)) }
            if let prefix { d["pathPrefix"] = .string(prefix) }
            o["remote"] = .object(d)
        }
        return .object(o)
    }

    /// n10 (7): what a rule with no owner and no target reaches, for its card and `rule-list` (nil: owned, untargeted).
    /// n11: a targeted rule names its target (`host` says it is the whole Mac); `termName` labels a `term:` target.
    static func reach(_ r: MapRule, termName: String? = nil) -> String? {
        if let t = r.target {
            if t == NetTarget.host.id { return tr("vale em: host (Mac inteiro)", "applies on: host (the whole Mac)") }
            let label = NetTarget(id: t)?.kind == "terminal" ? "term:" + (termName ?? String(t.dropFirst(5))) : t
            return tr("alvo: \(label)", "target: \(label)")
        }
        guard r.owner == nil else { return nil }
        return r.creator == nil
            ? tr("vale em todas as sessões, inclusive terminais de outros agentes; no host, não (lá só regras --target host)",
                 "applies to every session, other agents' terminals included; not on host (only --target host rules there)")
            : tr("vale em todas as sessões de emulador e simulador; nunca no host nem em terminais de outros agentes",
                 "applies to every emulator and simulator session; never on host nor on other agents' terminals")
    }

    /// Repeated values: an array (MCP, the app), or the CLI's comma-joined string.
    static func listArg(_ v: JSONValue?) -> [String] {
        switch v {
        case .array(let a)?: a.compactMap { if case .string(let s) = $0 { s } else { nil } }
        case .string(let s)?: s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        default: []
        }
    }

    /// `"Name: value"` each. The CLI joins repeats with commas, which header values may hold too: a joined string is
    /// split only where a new `Name:` starts.
    // ponytail: a value holding ", Word: x" is cut there; pass an array (MCP, the app) for such values
    static func headerArgs(_ v: JSONValue?) throws(ProtocolError) -> [Header] {
        let items: [String]
        switch v {
        case .array?: items = listArg(v)
        case .string(let s)?: items = s.replacing(/,\s*(?=[!#$%&'*+.^_`|~0-9A-Za-z-]+:)/, with: "\u{0}").split(separator: "\u{0}").map(String.init)
        default: items = []
        }
        return try items.map { (h: String) throws(ProtocolError) -> Header in
            guard let c = h.firstIndex(of: ":"), !h[..<c].trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ProtocolError(code: .invalidArgs, message: "--header takes \"Name: value\", got '\(h)'")
            }
            return Header(name: h[..<c].trimmingCharacters(in: .whitespaces), value: h[h.index(after: c)...].trimmingCharacters(in: .whitespaces))
        }
    }

    /// Serials being captured.
    var attached: [String] { Array(sessions.keys).sorted() }
    /// n11: captured or with an attach under way (closing the last panel cancels both).
    var attachedOrAttaching: [String] { Set(sessions.keys).union(attaching.keys).sorted() }

    /// `network.targets`: what could be captured now, each `{id, kind, label, state, reason?}`; lists, attaches nothing.
    /// Emulators online (and any attached one gone offline), booted simulators, the given live terminals, and `host`.
    /// Only emulators attach today: the rest is `unavailable` with the reason.
    func targets(terminals: [(id: UUID, name: String)], owner: Bool = false) async -> JSONValue {
        func row(_ t: NetTarget, _ label: String, reason: String?) -> JSONValue {
            var o: [String: JSONValue] = ["id": .string(t.id), "kind": .string(t.kind), "label": .string(label)]
            if sessions[t.id] != nil || attaching[t.id] != nil { o["state"] = .string("attached") }
            else if let reason { o["state"] = .string("unavailable"); o["reason"] = .string(reason) }
            else { o["state"] = .string("available") }
            return .object(o)
        }
        var out: [JSONValue] = []
        let emulators = Set(await onlineEmulators()).union(sessions.keys.filter { NetTarget(id: $0)?.kind == "emulator" })
        for e in emulators.sorted() { if let t = NetTarget(id: e), case .emulator = t { out.append(row(t, e, reason: nil)) } }
        let later = tr("captura ainda não disponível para este alvo", "capture not available for this target yet")
        for d in await simulators() where NetTarget(id: "sim:" + d.udid) != nil {
            out.append(row(.simulator(d.udid), "\(d.name) (\(d.runtime))", reason: simulatorDevice == nil ? later : nil))
        }
        let restart = tr("reinicie o terminal com --net (summon --net)", "restart the terminal with --net (summon --net)")
        for t in terminals { out.append(row(.terminal(t.id), t.name, reason: restart)) }
        out.append(row(.host, tr("Este computador", "This computer"),
                       reason: hostDevice == nil ? tr("só o dono, pelo app; ainda não disponível", "owner only, from the app; not available yet")
                           : owner ? nil : tr("só o dono, pelo app (admin.network.attach-host)", "owner only, from the app (admin.network.attach-host)")))
        return .array(out)
    }

    // MARK: terminals (n3)

    /// The session `term:<id>` (started if needed, idempotent) and the variables its terminal is launched with: the
    /// proxy and the CA. `ca`: where the terminal can read the CA (a sandboxed terminal's `files/`); the proxy's own
    /// file is copied there. nil: the proxy's file as is.
    func terminalEnv(_ id: UUID, ca: URL?) async throws(ProtocolError) -> [String: String] {
        let target = NetTarget.terminal(id).id
        _ = try await attach(target)
        guard let s = sessions[target] else { throw ProtocolError(code: .unavailable, message: "\(target): no capture session") }
        var cert = s.proxy.caCert
        if let ca {
            do {
                try FileManager.default.createDirectory(at: ca.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try? FileManager.default.removeItem(at: ca)
                try FileManager.default.copyItem(at: cert, to: ca)
                cert = ca
            } catch { throw ProtocolError(code: .unavailable, message: "cannot hand the CA to the terminal: \(error.localizedDescription)") }
        }
        return Self.proxyEnv(port: s.proxy.port, ca: cert)
    }

    /// What `summon --net` adds to a terminal's environment: every common spelling of the proxy (localhost direct) and
    /// of the CA bundle (OpenSSL, Node, Python requests, curl, git).
    static func proxyEnv(port: Int, ca: URL) -> [String: String] {
        let proxy = "http://127.0.0.1:\(port)", none = "localhost,127.0.0.1,::1"
        var e: [String: String] = [:]
        for k in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"] { e[k] = proxy; e[k.lowercased()] = proxy }
        e["NO_PROXY"] = none; e["no_proxy"] = none
        for k in ["SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "GIT_SSL_CAINFO"] { e[k] = ca.path }
        e["COLLIE_NET"] = "1"   // `collie mcp` lists the network tools (the daemon still checks every call)
        return e
    }

    /// The terminal closed: its session goes (no device to restore) and so do its rules.
    func terminalGone(_ id: UUID) async {
        let target = NetTarget.terminal(id).id
        if sessions[target] != nil || attaching[target] != nil { _ = try? await detach(target) }
        await rules.removeOwned(by: id)
    }

    func isAttached(_ target: String) -> Bool { sessions[target] != nil }

    // MARK: lifecycle

    /// Daemon start: undo what a previous daemon left on the online emulators (no session survives a restart). Each
    /// serial is checked again right before its reconcile: an attach may have started meanwhile.
    func reconcileAtStart() async {
        await reconcileOrphanSystemProxy()
        migrateLegacyCA()   // B: after the Mac's proxy is back, queued, never awaited
        guard let d = try? await device() else { return }   // no adb: nothing to undo
        for serial in await onlineEmulators() {
            guard sessions[serial] == nil, attaching[serial] == nil else { continue }
            _ = try? await d.reconcile(serial: serial, activePort: nil, caCert: nil)
        }
    }

    /// One poller pass: a dead mitmdump is restarted on its port, each live session's device reconciled, each pending
    /// detach retried (a reconcile with no session undoes whatever is left).
    func reconcileSessions() async {
        for serial in Array(sessions.keys) {
            guard let s = sessions[serial] else { continue }
            var proxy = s.proxy
            if proxy.exited != nil {
                // n5 watchdog, n12 for simulators too: the Mac's proxy off before the restart (its reconcile turns it back on)
                let host = Self.systemProxy(serial), dead = proxy.port
                if host {
                    _ = try? await onSystemProxy { () throws(ProtocolError) -> [String] in
                        guard sessions[serial]?.id == s.id else { return [] }
                        return try await dev(serial).detach(serial: serial, port: dead)
                    }
                    guard sessions[serial]?.id == s.id else { continue }
                }
                if let fresh = try? await proxy.restart() {
                    guard var now = sessions[serial], now.id == s.id else { fresh.stop(); continue }   // detached/replaced meanwhile
                    now.reader.cancel()
                    now.proxy = fresh; now.reader = read(serial, fresh)
                    sessions[serial] = now
                    proxy = fresh
                } else if host { continue }   // still dead: the Mac stays off our proxy until a restart works
            }
            guard sessions[serial]?.id == s.id else { continue }
            let live = proxy
            _ = try? await onTarget(serial) { () throws(ProtocolError) -> DeviceNetworkSetup.Reconcile in
                guard sessions[serial]?.id == s.id else { return DeviceNetworkSetup.Reconcile.none }
                return try await dev(serial).reconcile(serial: serial, activePort: live.port, caCert: live.caCert)
            }
        }
        for serial in Array(pendingDetach.keys) where sessions[serial] == nil && attaching[serial] == nil {
            _ = try? await onTarget(serial) { () throws(ProtocolError) in   // n12: checked again inside the turn
                guard sessions[serial] == nil, attaching[serial] == nil, pendingDetach[serial] != nil else { return }
                // d7-3: another system proxy target holds the Mac: its session owns the stage now (no longer ours, the
                // Mac untouched); its attach under way: wait for its outcome
                if Self.systemProxy(serial), let other = (Array(sessions.keys) + Array(attaching.keys)).first(where: { $0 != serial && Self.systemProxy($0) }) {
                    if sessions[other] != nil { pendingDetach[serial] = nil }
                    return
                }
                _ = try await dev(serial).reconcile(serial: serial, activePort: nil, caCert: nil)
                pendingDetach[serial] = nil
            }
        }
        await reconcileOrphanSystemProxy()
        let host = NetTarget.host.id   // n16: a failed CA removal, queued again (one at a time); n18: bounded, with backoff
        if forgetRetryable, keychain == nil, !hostCABusy, forgetRetryAt.map({ now() >= $0 }) ?? true,
           sessions[host] == nil, attaching[host] == nil { onKeychain { s, h in await s.forgetUnlessAttached(h, retry: true) } }
        stopPollingIfIdle()
    }

    /// Daemon stop: every proxy stopped, every device detached in parallel, all within `stopBudget` (a hung adb must
    /// not hold the daemon's exit; what is left is undone by the next daemon's start reconcile).
    /// n14: the system proxy's detaches run in its queue, after an attach turn under way (which, its target gone, aborts
    /// before its next -set and rolls back). Past the budget the stage stays on disk: the next start restores it.
    func stop() async {
        stopped = true
        poller?.cancel(); poller = nil
        var targets = pendingDetach; pendingDetach = [:]
        for serial in attaching.keys where Self.systemProxy(serial) && !targets.keys.contains(serial) { targets.updateValue(nil, forKey: serial) }
        attaching.values.forEach { $0.task.cancel() }; attaching = [:]
        let all = sessions; sessions = [:]
        for (serial, s) in all { s.reader.cancel(); s.proxy.stop(); targets[serial] = s.proxy.port }
        targets = targets.filter { NetTarget(id: $0.key)?.kind != "terminal" }   // nothing on a device to undo
        guard !targets.isEmpty else { return }
        let host = NetTarget.host.id
        let emulator = targets.keys.contains { !Self.isSim($0) && $0 != host } ? try? await device() : nil
        // unstructured: a task group would wait for its children, and an adb call does not stop when cancelled
        let (done, cont) = AsyncStream.makeStream(of: Void.self)
        for (serial, port) in targets {
            let d: (any NetworkDevice)? = Self.isSim(serial) ? simulatorDevice : serial == host ? hostDevice : emulator
            Task { await self.stopDetach(serial, port: port, device: d); cont.yield() }
        }
        let budget = stopBudget, timer = Task { try? await Task.sleep(for: budget); cont.finish() }
        var n = 0
        for await _ in done { n += 1; if n == targets.count { break } }
        timer.cancel()
    }

    private func stopDetach(_ serial: String, port: Int?, device: (any NetworkDevice)?) async {
        guard let device else { return }
        do throws(ProtocolError) {
            _ = try await onTarget(serial) { () throws(ProtocolError) -> [String] in try await device.detach(serial: serial, port: port) }
        } catch {   // the stage (if any) stays on disk: the next daemon's start reconcile restores it
            FileHandle.standardError.write(Data("collied: stop: \(serial) not restored: \(error.message)\n".utf8))
        }
    }

    // MARK: internals

    /// n14: this attach (`id`) is still the one under way (system proxy targets; the others are not checked here).
    private func stillAttaching(_ serial: String, _ id: UUID) throws(ProtocolError) {
        guard !Self.systemProxy(serial) || attaching[serial]?.id == id else { throw Self.cancelled }
    }

    /// The system proxy's stage is on disk (unknown: a simulator side that keeps its own state, as in tests).
    private var stageOnDisk: Bool {
        (hostDevice?.proxy ?? simulatorDevice as? SimulatorNetworkSetup).map { $0.readStage() != nil } ?? true
    }

    /// The system proxy's stage on disk (nil: none, or a simulator side that keeps its own state, as in tests).
    private var systemProxyStage: SimulatorNetworkSetup.Stage? {
        (hostDevice?.proxy ?? simulatorDevice as? SimulatorNetworkSetup)?.readStage()
    }

    /// n10: who else holds the Mac's one system proxy: a session, an attach under way, a pending detach, or the stage on
    /// disk of the other kind (a simulator's while `host` attaches, and the reverse).
    private func systemProxyHolder(besides serial: String) -> String? {
        let busy = Array(sessions.keys) + Array(attaching.keys) + Array(pendingDetach.keys)
        if let other = busy.first(where: { Self.systemProxy($0) && $0 != serial }) { return other }
        guard let st = hostDevice?.proxy.readStage(), st.owner != SimulatorNetworkSetup.Stage.owner(of: serial) else { return nil }
        return st.owner == SimulatorNetworkSetup.Stage.hostOwner ? NetTarget.host.id : tr("um simulador", "a simulator")
    }

    static func isSim(_ id: String) -> Bool { NetTarget(id: id)?.kind == "simulator" }
    /// Simulators and `host`: the Mac has one system proxy, so one of them at a time.
    static func systemProxy(_ id: String) -> Bool { isSim(id) || id == NetTarget.host.id }

    /// Emulators, terminals, and simulators when the simulator side is wired.
    private func guardTarget(_ serial: String) throws(ProtocolError) {
        if serial == NetTarget.host.id {   // n5: never network.attach/detach, from anyone: the owner's admin commands only
            throw ProtocolError(code: .unauthorized, message: tr(
                "o modo host (o Mac inteiro) só liga e desliga pelo app do dono (admin.network.attach-host/detach-host)",
                "host mode (the whole Mac) is turned on and off only from the owner's app (admin.network.attach-host/detach-host)"))
        }
        if Self.isSim(serial), simulatorDevice != nil { return }
        if NetTarget(id: serial)?.kind == "terminal" { return }
        try DeviceNetworkSetup.guardEmulator(serial)
    }

    /// The device side of `serial`'s target.
    private func dev(_ serial: String) async throws(ProtocolError) -> any NetworkDevice {
        if NetTarget(id: serial)?.kind == "terminal" { return TerminalNetworkSide() }
        if serial == NetTarget.host.id {
            guard let h = hostDevice else { throw ProtocolError(code: .unavailable, message: "host mode is not available") }
            return h
        }
        if Self.isSim(serial) {
            guard let s = simulatorDevice else { throw ProtocolError(code: .invalidArgs, message: "Network capture works on emulators only (got \(serial))") }
            return s
        }
        return try await device()
    }

    /// The Mac's proxy left on by a simulator or `host` session that is gone (a crashed daemon, a failed detach):
    /// restored from the one stage (n10), only while no simulator nor `host` holds it. Reads only the stage file when
    /// there is nothing to undo. The keychain is never touched here.
    /// n12: in the system proxy's queue; a restore that fails becomes the stage owner's `pendingDetach` (`host` or
    /// `sim:*`), retried by the poller until it works (meanwhile the other kind's attach is refused).
    private func reconcileOrphanSystemProxy() async {
        let host = NetTarget.host.id, sims = NetTarget.allSims.id
        _ = try? await onSystemProxy { () throws(ProtocolError) in
            guard !(Array(sessions.keys) + Array(attaching.keys) + Array(pendingDetach.keys)).contains(where: Self.systemProxy) else { return }
            let owners: [String]
            if let setup = hostDevice?.proxy ?? simulatorDevice as? SimulatorNetworkSetup {
                guard let st = setup.readStage() else { return }   // nothing to undo
                // either side restores the one stage: the owner's when wired
                owners = [st.owner == SimulatorNetworkSetup.Stage.hostOwner ? (hostDevice != nil ? host : sims) : (simulatorDevice != nil ? sims : host)]
            } else { owners = simulatorDevice != nil ? [sims] : [] }   // a simulator side that keeps its own state (tests)
            for owner in owners {
                do { _ = try await dev(owner).reconcile(serial: owner, activePort: nil, caCert: nil) } catch {
                    pendingDetach.updateValue(nil, forKey: owner)
                    startPolling()
                }
            }
        }
    }

    /// n12: one turn of the system proxy's queue (FIFO); the next starts when this one returns or throws.
    private func onSystemProxy<T>(_ op: () async throws(ProtocolError) -> T) async throws(ProtocolError) -> T {
        if systemProxyBusy { await withCheckedContinuation { systemProxyWaiters.append($0) } } else { systemProxyBusy = true }
        defer { if systemProxyWaiters.isEmpty { systemProxyBusy = false } else { systemProxyWaiters.removeFirst().resume() } }
        return try await op()
    }

    /// The system proxy's targets in its queue; every other target as before, at once.
    private func onTarget<T>(_ serial: String, _ op: () async throws(ProtocolError) -> T) async throws(ProtocolError) -> T {
        Self.systemProxy(serial) ? try await onSystemProxy(op) : try await op()
    }

    /// Turns waiting in the system proxy's queue (tests: an operation is parked behind another).
    var systemProxyQueued: Int { systemProxyWaiters.count }
    /// The poller is running (tests).
    var polling: Bool { poller != nil }
    /// n18: the attach under way owns the host CA's trust (its rollback removes it) (tests).
    var hostTrustOwnedByAttach: Bool { hostTrustAddedBy != nil && hostTrustAddedBy == attaching[NetTarget.host.id]?.id }

    /// A detach's device side. n12: the system proxy's in its queue, and only while nothing re-attached the target (a
    /// session or an attach under way owns the stage then: undoing it would leave a live session with no stage).
    /// n14: `pendingDetach` goes only once the device side really ran; skipped for an attach not yet installed, or
    /// failed, it stays (with the poller): that attach clears it if it works, the retry restores if it fails.
    private func devDetach(_ serial: String, port: Int?, purge: Bool) async throws(ProtocolError) -> [String] {
        do {
            return try await onTarget(serial) { () throws(ProtocolError) -> [String] in
                if Self.systemProxy(serial), sessions[serial] != nil || attaching[serial] != nil {
                    if sessions[serial] == nil { pendingDetach.updateValue(port, forKey: serial); startPolling() }
                    return ["skipped: \(serial) is attached again"]
                }
                // d7-1: checked inside the turn; another target holds the Mac: the Mac and the stage are left alone, not an error
                // d7-3: a skip never drops a pending detach and never leaves the poller off; skipped for another's attach under
                // way, it becomes pending: the retry undoes the stage if that attach fails without taking it
                if Self.systemProxy(serial) {
                    let st = systemProxyStage, live = Array(sessions.keys) + Array(attaching.keys)
                    if !SystemProxyOwnership.mayDetach(stage: st, target: serial, liveTargets: live) {
                        if attaching.keys.contains(where: { $0 != serial && Self.systemProxy($0) }), pendingDetach[serial] == nil {
                            pendingDetach.updateValue(port, forKey: serial)
                        }
                        startPolling()
                        let who = SystemProxyOwnership.holder(stage: st, target: serial, liveTargets: live)
                        return [tr("skipped: \(serial) não é dono do proxy do Mac (\(who))", "skipped: \(serial) does not own the Mac's proxy (\(who))")]
                    }
                }
                let log = try await dev(serial).detach(serial: serial, port: port, purge: purge)
                if sessions[serial] == nil { pendingDetach[serial] = nil }
                return log
            }
        } catch {
            if sessions[serial] == nil { pendingDetach.updateValue(port, forKey: serial); startPolling() }
            throw error
        }
    }

    private func startPolling() {
        guard poller == nil, !stopped else { return }
        let interval = pollInterval
        // n18: a cancelled poller makes no last pass (it would queue a keychain retry nobody asked for)
        poller = Task { while (try? await Task.sleep(for: interval)) != nil { await self.reconcileSessions() } }
    }

    private func stopPollingIfIdle() {
        if sessions.isEmpty && pendingDetach.isEmpty && !forgetRetryable && !orphanStage { poller?.cancel(); poller = nil }
    }

    /// d7-3: the system proxy's stage on disk with no simulator nor `host` session: the poller's orphan reconcile restores it.
    private var orphanStage: Bool { !sessions.keys.contains(where: Self.systemProxy) && systemProxyStage != nil }

    /// n18: a pending CA removal the poller still tries (not refused, tries left).
    private var forgetRetryable: Bool { pendingForget && !forgetStalled }

    /// The addon's lines → flows → `network.flow`. Ends with the proxy's stdout (a restart starts a new reader).
    private func read(_ serial: String, _ proxy: any NetworkProxy) -> Task<Void, Never> {
        Task {
            for await line in proxy.lines {
                proxy.consumed(line)
                guard !Task.isCancelled else { return }
                guard let event = FlowEvent.decode(line: line) else { continue }
                await self.ingest(serial, event)
            }
        }
    }

    private func ingest(_ serial: String, _ event: FlowEvent) async {
        // n5: a host off the allowlist is never kept, even if mitmdump handed it over (its responses then find no flow)
        if serial == NetTarget.host.id, case .request(let r) = event, !Self.allowed(r.url, regex: hostAllow?.regex) { return }
        guard let summary = sessions[serial]?.store.apply(event), case .object(var o) = Self.json(summary) else { return }
        if case .emulator? = NetTarget(id: serial) { o["serial"] = .string(serial) }
        o["target"] = .string(serial)
        await emit(serial, "network.flow", .object(o))
    }

    /// The request's host is on the allowlist `regex`; no regex: nothing is.
    static func allowed(_ url: String, regex: String?) -> Bool {
        guard let regex, let host = URLComponents(string: url)?.host, !host.isEmpty else { return false }
        return HostAllowlist.matches(host, regex: regex)
    }

    @discardableResult
    private func session(_ serial: String) throws(ProtocolError) -> Session {
        guard let s = sessions[serial] else {
            throw ProtocolError(code: .notFound, message: "\(serial) is not being captured; run network.attach first")
        }
        return s
    }

    private func flow(_ serial: String, _ id: String) throws(ProtocolError) -> Flow {
        guard let f = try session(serial).store.flow(id) else { throw ProtocolError(code: .notFound, message: "No flow '\(id)' on \(serial)") }
        return f
    }

    static func json(_ v: some Encodable) -> JSONValue {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        guard let d = try? e.encode(v), let j = try? JSONDecoder().decode(JSONValue.self, from: d) else { return .null }
        return j
    }
}
