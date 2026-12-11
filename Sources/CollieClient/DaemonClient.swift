import Foundation
import Observation
import CollieCore
import CollieProtocol

public enum ConnectionState: Sendable, Equatable { case connected, disconnected(reason: String) }

/// The app's view of the daemon: a workspace mirror (snapshot + events) that reconnects on its own,
/// admin commands, and per-terminal streams. Socket I/O runs off the main thread; state is published here.
@MainActor @Observable public final class DaemonClient {
    public private(set) var state: ConnectionState = .disconnected(reason: "not started")
    public private(set) var terminals: [TerminalRecord] = []
    public private(set) var connections: [Connection] = []
    public private(set) var badges: [UUID: StatusBadge] = [:]
    public private(set) var paddocks: [Paddock] = []
    public private(set) var panels: [Panel] = []
    public private(set) var lots: [Lot] = []
    /// The bays of every paddock (from the snapshot, then `bay`/`bayRemoved`); empty from an older daemon.
    public private(set) var bays: [Bay] = []
    /// Open access cards (sandbox denials and agents' requests), one per (terminal, op, folder).
    public private(set) var accessCards: [SandboxDenial] = []
    /// Shepherds' open leash requests (`collie leash request`): Conectar / Recusar on the Shepherd's node.
    public private(set) var leashRequests: [LeashRequest] = []
    /// Apps do cercado waiting for the user: approvals and confirm calls (oldest first).
    public private(set) var appCards: [AppCard] = []
    /// cd2-1: the cards agents showed (creation order; `agentCard` upserts, `agentCardRemoved` drops). Ephemeral.
    public private(set) var agentCards: [AgentCardFrame] = []
    /// l4-18: warnings of landing markers whose bay is gone (one per bay id); never bays.
    public private(set) var bayWarnings: [BayOrphanWarning] = []
    /// A phone waits for the Mac's click (remote API pairing): the confirmation dialog; nil when none.
    public private(set) var remotePairing: RemotePairingRequest?
    /// The user's sandbox grants (per terminal and per lot).
    public private(set) var grants: [SandboxGrant] = []
    /// Whether the daemon sees sandbox denials; false: "detecção indisponível"; nil: no watcher (sandbox off).
    public private(set) var detection: Bool?
    /// Why detection is off (pt-BR, short); nil when on, or from a daemon that predates it.
    public private(set) var detectionReason: String?
    /// `BuildID` of the connected daemon (nil: not connected yet, or a daemon that predates it).
    public private(set) var daemonBuild: String?
    /// The daemon's loaded external plug-ins (also this process's `PluginRegistry` external list).
    public private(set) var plugins: [PluginManifest] = []
    /// The `ui.host` role: `.replaced` when another Collie window took it (see `resumeHost()`).
    public private(set) var hostStatus: HostConnection.Status = .idle
    /// The default workspace's id (for plugin storage), read once connected.
    public private(set) var workspaceId: UUID?
    /// The paddock the canvas shows (nil = pasture). View state; the app persists it.
    public var currentPaddock: UUID? { didSet { if oldValue != currentPaddock { followWork() } } }
    /// The current paddock's active work (loop included) and last closed works, kept by `work.wait`.
    @ObservationIgnored public let workFeed = WorkFeed()

    /// Called (main actor) when a terminal starts waiting for the user: id and reason.
    @ObservationIgnored public var onAttention: ((UUID, String) -> Void)?
    /// Called (main actor) when a Shepherd runs `collie notify`: terminal id and message.
    /// A new grantable access card (not an update of an open one, not a refused one).
    @ObservationIgnored public var onAccessCard: ((SandboxDenial) -> Void)?
    @ObservationIgnored public var onNotify: ((UUID, String) -> Void)?
    /// A paired phone asks to show a terminal or open an artifact (`mac.reveal`): (terminal, artifact).
    @ObservationIgnored public var onRemoteReveal: ((UUID?, UUID?) -> Void)?
    /// (terminal, digest entry, rule title): a correction that is probably the user's waits for Confirmar.
    @ObservationIgnored public var onConfirmCorrection: ((UUID, UUID, String) -> Void)?
    /// Called (main actor) on `herd.applied`: applying terminal (nil = the app), anchor Shepherd, frames by node id,
    /// the paddock it created.
    @ObservationIgnored public var onHerdApplied: ((UUID?, UUID?, [String: HerdFrame], UUID?) -> Void)?

    /// Runs a plugin command for a panel (set by the app; the host forwards the daemon's calls here).
    public typealias PanelHandler = @MainActor @Sendable (_ panel: UUID, _ command: String, _ args: [String: JSONValue], _ timeoutSeconds: Double) async throws(ProtocolError) -> JSONValue
    @ObservationIgnored public var panelHandler: PanelHandler?

    /// Called (main actor) for every plugin event on `ui.events`: panel, name, payload (the app routes it to the panel's view).
    @ObservationIgnored public var pluginEventHandler: (@MainActor (UUID, String, JSONValue) -> Void)?

    private let paths: Paths
    @ObservationIgnored private var host: HostConnection?
    @ObservationIgnored private var hostWatch: Task<Void, Never>?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var events: StreamClient?
    /// Bumped by start() and stop(): a session from an older generation never touches published state.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored var openEventStreams = 0   // diagnostics/tests

    public init(paths: Paths = Paths()) {
        self.paths = paths
        workFeed.call = { [weak self] command, args, timeout in
            guard let self else { throw ProtocolError(code: .daemonUnavailable, message: "no client") }
            return try await self.adminCall(command, args, timeout: timeout)
        }
    }
    private func followWork() { workFeed.follow(paddock: currentPaddock, name: currentPaddockName) }

    /// Connects, mirrors `ui.events`, and reconnects with backoff 0.25 s → 2 s (each attempt re-reads admin.token).
    public func start() {
        guard loop == nil else { return }
        resumeHost()
        generation += 1
        let gen = generation
        loop = Task { [weak self] in
            var delay = 0.25
            while let self, self.live(gen) {
                let reason = await self.session(gen) { delay = 0.25 }
                guard self.live(gen) else { return }
                self.state = .disconnected(reason: reason)
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 2)
            }
        }
    }

    /// Stops reconnecting and closes the events stream. Owns the final `.disconnected("stopped")`.
    public func stop() {
        generation += 1
        loop?.cancel(); loop = nil
        events?.close(); events = nil
        hostWatch?.cancel(); hostWatch = nil
        host?.stop(); host = nil; hostStatus = .idle
        state = .disconnected(reason: "stopped")
    }

    /// Starts a fresh HostConnection (also the way to take the host role back after `.replaced`).
    public func resumeHost() {
        host?.stop()
        hostWatch?.cancel()
        let paths = paths
        let h = HostConnection(paths: paths, token: { try Self.readToken(paths) }) { [weak self] panel, command, args, timeout throws(ProtocolError) in
            guard let run = await self?.panelHandler else { throw ProtocolError(code: .unavailable, message: tr("Plug-in indisponível", "Plug-in unavailable")) }
            return try await run(panel, command, args, timeout)
        }
        host = h
        h.start()
        hostStatus = h.status
        // ponytail: polls (HostConnection has no callback); 0.5 s is plenty for a toolbar notice
        hostWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.host === h else { return }
                if self.hostStatus != h.status { self.hostStatus = h.status }
            }
        }
    }

    /// A plugin event for `panel` (dropped while the host is disconnected).
    public func emit(panel: UUID, name: String, payload: JSONValue) { host?.emit(panel: panel, name: name, payload: payload) }

    private func live(_ gen: Int) -> Bool { gen == generation && !Task.isCancelled }

    /// One connection: until the events stream ends. Returns why it ended. Opening and the snapshot do not observe
    /// cancellation, so every await is followed by a generation check before anything is published.
    private func session(_ gen: Int, onConnected: () -> Void) async -> String {
        do {
            let token = try adminToken()
            // Subscribe first, then snapshot: events emitted during the fetch wait in the stream and are applied on
            // top of the snapshot, in order. Every event is idempotent by id (upsert/remove), so the overlap is harmless
            // and nothing between the snapshot and the subscription is lost.
            let ev = try await StreamClient.open(Request(id: "events", token: token, command: "ui.events"), path: paths.socket)
            openEventStreams += 1
            defer { ev.close(); openEventStreams -= 1; if events === ev { events = nil } }
            guard live(gen) else { return "stopped" }
            events = ev
            let result = try await call("ui.snapshot", [:], token: token)
            guard live(gen) else { return "stopped" }
            guard let result else { return "empty snapshot" }
            apply(snapshot: try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(result)))
            workspaceId = (try? String(contentsOf: paths.root.appendingPathComponent("default-workspace"), encoding: .utf8))
                .flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            state = .connected
            followWork()
            onConnected()
            await refreshAccess()
            for await f in Self.frames(of: ev) {
                guard live(gen) else { return "stopped" }
                if case .event(let e) = f { apply(e) }
            }
            return "events stream closed"
        } catch let e as ProtocolError {
            return e.message
        } catch {
            return "\(error)"
        }
    }

    /// The events stream read on its own thread (long-lived blocking read; see `UnixSocketClient.offPool`).
    /// Ends when the stream closes (EOF, error, or `close()`).
    private nonisolated static func frames(of ev: StreamClient) -> AsyncStream<StreamFrame> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1024)) { cont in
            Thread {
                // A dropped event ends the stream: `session` returns, closes `ev`, and the reconnect re-snapshots.
                while let f = try? ev.nextBlocking(timeoutSeconds: forever) {
                    if case .dropped = cont.yield(f) { break }
                }
                cont.finish()
            }.start()
        }
    }

    /// The pairing dialog answered or gone (only that one: a newer request stays).
    public func clearRemotePairing(_ id: UUID) { if remotePairing?.pairingId == id { remotePairing = nil } }

    /// The mirror replaced by a (re)connect's snapshot. Internal: tests feed snapshots directly.
    func apply(snapshot snap: WorkspaceSnapshot) {
        terminals = snap.terminals
        connections = snap.connections
        paddocks = snap.paddocks
        panels = snap.panels
        lots = snap.lots
        bays = snap.bays
        bayWarnings = snap.bayWarnings
        daemonBuild = snap.build
        setPlugins(snap.plugins)
        if let c = currentPaddock, !paddocks.contains(where: { $0.id == c }) { currentPaddock = nil }   // deleted while away
        badges = Dictionary(uniqueKeysWithValues: snap.badges.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }

    func apply(_ e: WorkspaceEvent) {   // internal: tests feed events directly
        switch e {
        case .spawned(let r), .terminal(let r):
            if let i = terminals.firstIndex(where: { $0.id == r.id }) { terminals[i] = r } else { terminals.append(r) }
        case .exited(let id, _): badges[id] = .stopped
        case .removed(let id):
            terminals.removeAll { $0.id == id }
            connections.removeAll { $0.a == id || $0.b == id }
            badges[id] = nil
            for i in lots.indices { lots[i].members.removeAll { $0 == id } }   // the daemon's .lot follows; same result
        case .connected(let c): if !connections.contains(where: { same($0, c) }) { connections.append(c) }
        case .disconnected(let c): connections.removeAll { same($0, c) }
        case .status(let id, let b): badges[id] = b
        case .attention(let id, let why): onAttention?(id, why)   // the badge itself arrives as .status
        case .paddock(let f):
            if let i = paddocks.firstIndex(where: { $0.id == f.id }) { paddocks[i] = f } else { paddocks.append(f) }
        case .paddockRemoved(let id): paddocks.removeAll { $0.id == id }
        case .notify(let id, let message): onNotify?(id, message)
        case .panel(let p):
            if let i = panels.firstIndex(where: { $0.id == p.id }) { panels[i] = p } else { panels.append(p) }
        case .panelRemoved(let id):
            panels.removeAll { $0.id == id }
            connections.removeAll { $0.a == id || $0.b == id }
        case .pluginEvent(let panel, let name, let payload): pluginEventHandler?(panel, name, payload)
        case .lot(let l):
            if let i = lots.firstIndex(where: { $0.id == l.id }) { lots[i] = l } else { lots.append(l) }
        case .lotRemoved(let id): lots.removeAll { $0.id == id }
        case .herdApplied(let by, let anchor, let frames, let paddock): onHerdApplied?(by, anchor, frames, paddock)
        case .sandboxDenied(let d):
            if let i = accessCards.firstIndex(where: { Self.sameCard($0, d) }) { accessCards[i] = d }
            else { accessCards.append(d); if d.refusal == nil { onAccessCard?(d) } }
        case .sandboxDetection(let ok, let why): detection = ok; detectionReason = ok ? nil : why
        case .confirmCorrection(let t, let e, let title): onConfirmCorrection?(t, e, title)
        case .pluginsChanged(let ms): setPlugins(ms)
        case .leashRequest(let r): if !leashRequests.contains(where: { $0.id == r.id }) { leashRequests.append(r) }
        case .leashRequestRemoved(let id): leashRequests.removeAll { $0.id == id }
        case .appCard(let c): if !appCards.contains(where: { $0.id == c.id }) { appCards.append(c) }
        case .appCardRemoved(let id): appCards.removeAll { $0.id == id }
        case .agentCard(let c): if let i = agentCards.firstIndex(where: { $0.id == c.id }) { agentCards[i] = c } else { agentCards.append(c) }
        case .agentCardRemoved(let id): agentCards.removeAll { $0.id == id }
        case .remotePairing(let r): remotePairing = r
        case .remoteReveal(let t, let a, _): onRemoteReveal?(t, a)
        case .work(let id, let paddock): workFeed.workChanged(paddock: paddock, work: id)
        case .bay(let a):
            if let i = bays.firstIndex(where: { $0.id == a.id }) { bays[i] = a } else { bays.append(a) }
        case .bayRemoved(let id): bays.removeAll { $0.id == id }
        case .bayWarning(let w):
            if let i = bayWarnings.firstIndex(where: { $0.id == w.id }) { bayWarnings[i] = w } else { bayWarnings.append(w) }
        case .bayWarningRemoved(let id): bayWarnings.removeAll { $0.id == id }
        }
    }
    private func setPlugins(_ ms: [PluginManifest]) { guard ms != plugins else { return }; plugins = ms; PluginManifest.register(ms) }   // unchanged: the registry stays
    private func same(_ x: Connection, _ y: Connection) -> Bool { Set([x.a, x.b]) == Set([y.a, y.b]) }

    // MARK: commands

    /// `bay`: into that bay's worktree (the daemon puts the cwd, the paddock and the strict sandbox; `cwd` and the
    /// `paddock` given are not sent with it: w2-7, the bay's own paddock is, to tell apart one name in two repositories).
    public func spawn(name: String, preset: Preset, command: String?, cwd: String, shepherd: Bool, paddock: String? = nil,
                      sandbox: TerminalSandbox = .sandboxed, bay: Bay? = nil,
                      rules: String? = nil, rulesInheritProject: Bool? = nil) async throws -> UUID {
        var args = Self.spawnArgs(name: name, preset: preset, command: command, cwd: cwd, shepherd: shepherd, paddock: paddock,
                                  sandbox: sandbox, bay: bay)
        if let rules, !rules.isEmpty { args["rules"] = .string(rules) }
        if let rulesInheritProject { args["rulesInheritProject"] = .bool(rulesInheritProject) }
        guard case .object(let o)? = try await admin("admin.spawn", args),
              case .string(let s)? = o["id"], let id = UUID(uuidString: s) else {
            throw ProtocolError(code: .internal, message: "malformed spawn reply")
        }
        return id
    }
    /// Ask Collie: a sandboxed agent (not a Shepherd) in `paddock`, its first task typed by the daemon. Returns the
    /// `promptError` (the terminal is open, the task was not delivered) or nil.
    public func openAgent(name: String, preset: Preset, cwd: String, paddock: String, task: String) async throws -> String? {
        var args = Self.spawnArgs(name: name, preset: preset, command: nil, cwd: cwd, shepherd: false, paddock: paddock,
                                  sandbox: .sandboxed, bay: nil)
        args["prompt"] = .string(task)
        guard case .object(let o)? = try await admin("admin.spawn", args, timeout: 60), case .string? = o["id"] else {
            throw ProtocolError(code: .internal, message: "malformed spawn reply")
        }
        if case .string(let e)? = o["promptError"] { return e }
        return nil
    }
    /// Ask Collie: the plan for `request` (`admin.ask.plan`, already validated by the daemon).
    public func planAsk(_ request: String, folder: String?) async throws -> AskPlan {
        var args: [String: JSONValue] = ["request": .string(request)]
        if let folder { args["folder"] = .string(folder) }
        guard case .object(let o)? = try await admin("admin.ask.plan", args, timeout: 75), let p = o["plan"],
              let plan = try? JSONDecoder().decode(AskPlan.self, from: JSONEncoder().encode(p)) else {
            throw ProtocolError(code: .internal, message: "malformed admin.ask.plan reply")
        }
        return plan
    }
    /// Ends a pending `planAsk` (its late answer is the bar's to drop).
    public func cancelAsk() async { _ = try? await admin("admin.ask.cancel", [:]) }
    /// The `admin.spawn` arguments `spawn` sends.
    static func spawnArgs(name: String, preset: Preset, command: String?, cwd: String, shepherd: Bool, paddock: String?,
                          sandbox: TerminalSandbox, bay: Bay?) -> [String: JSONValue] {
        var args: [String: JSONValue] = ["name": .string(name), "preset": .string(preset.rawValue),
                                         "shepherd": .bool(shepherd), "sandbox": .string(sandbox.rawValue)]
        if let command { args["command"] = .string(command) }
        if let bay {
            args["bay"] = .string(bay.name); args["paddock"] = .string(bay.paddockId.uuidString)
        } else {
            args["cwd"] = .string(cwd)
            if let paddock { args["paddock"] = .string(paddock) }
        }
        return args
    }

    // MARK: bays (w2-1: the app's admin.bay.*)

    /// The rows of `admin.bay.list` for the paddock `paddock`.
    public func bayInfo(paddock: UUID) async throws -> [BayInfo] {
        BayInfo.rows(try await admin("admin.bay.list", ["paddock": .string(paddock.uuidString)], timeout: 30))
    }
    /// A new bay of `paddock`, cut from its HEAD (or `from`). The mirror gets it by the `bay` event too.
    public func newBay(paddock: UUID, name: String, from: String? = nil) async throws -> Bay {
        var args: [String: JSONValue] = ["paddock": .string(paddock.uuidString), "name": .string(name)]
        if let from { args["from"] = .string(from) }
        guard case .object(let o)? = try await admin("admin.bay.new", args, timeout: 120), let rec = o["record"],
              let a = try? JSONDecoder().decode(Bay.self, from: JSONEncoder().encode(rec)) else {
            throw ProtocolError(code: .internal, message: "malformed admin.bay.new reply")
        }
        return a
    }
    /// Drops a bay of `paddock` (its terminals dismissed, its work kept as a patch; `keepBranch`: its branch stays).
    /// Returns the patches kept (`wip`: the uncommitted work, `patch`: the commits), in that order.
    @discardableResult
    public func dropBay(paddock: UUID, name: String, keepBranch: Bool = false) async throws -> [String] {
        var args: [String: JSONValue] = ["paddock": .string(paddock.uuidString), "name": .string(name)]
        if keepBranch { args["keep-branch"] = .bool(true) }
        guard case .object(let o)? = try await admin("admin.bay.drop", args, timeout: 120) else { return [] }
        return ["wip", "patch"].compactMap { if case .string(let s)? = o[$0] { s } else { nil } }
    }

    public func leash(_ a: String, _ b: String) async throws { _ = try await admin("admin.leash", ["a": .string(a), "b": .string(b)]) }
    public func unleash(_ a: String, _ b: String) async throws { _ = try await admin("admin.unleash", ["a": .string(a), "b": .string(b)]) }
    /// `branch`: also what it summoned, leaves first (a sub-Shepherd's workers go before it).
    public func kill(_ name: String, branch: Bool = false) async throws {
        _ = try await admin("admin.kill", branch ? ["target": .string(name), "branch": .bool(true)] : ["target": .string(name)])
    }
    public func restart(_ name: String) async throws { _ = try await admin("admin.restart", ["name": .string(name)]) }
    /// What the terminal's Claude conversation taught, to memory now (the curator saves it).
    public func captureMemory(_ name: String) async throws { _ = try await admin("memory.capture", ["terminal": .string(name)]) }
    /// Edits a terminal; `restartNeeded`: launch settings changed under a running process.
    @discardableResult
    public func update(_ name: String, newName: String? = nil, shepherd: Bool? = nil, preset: Preset? = nil,
                       command: String? = nil, cwd: String? = nil, restart: Bool = false,
                       rules: String? = nil, rulesInheritProject: Bool? = nil) async throws -> (restartNeeded: Bool, restarted: Bool) {
        var args: [String: JSONValue] = ["name": .string(name), "restart": .bool(restart)]
        if let newName { args["newName"] = .string(newName) }
        if let shepherd { args["shepherd"] = .bool(shepherd) }
        if let preset { args["preset"] = .string(preset.rawValue) }
        if let command { args["command"] = .string(command) }
        if let cwd { args["cwd"] = .string(cwd) }
        if let rules { args["rules"] = .string(rules) }   // "" clears the terminal's rules
        if let rulesInheritProject { args["rulesInheritProject"] = .bool(rulesInheritProject) }
        guard case .object(let o)? = try await admin("admin.update", args),
              case .bool(let n)? = o["restartNeeded"], case .bool(let d)? = o["restarted"] else {
            throw ProtocolError(code: .internal, message: "malformed update reply")
        }
        return (n, d)
    }

    /// Rules.md text of a terminal (`scope: "terminal"`) or a paddock (`scope: "paddock"`); `target` is the terminal or paddock
    /// name (or uuid). "" when none. Applies at the next launch.
    public func rules(scope: String, target: String) async throws -> String {
        guard case .object(let o)? = try await admin("rules.get", ["scope": .string(scope), "target": .string(target)], timeout: 30),
              case .string(let t)? = o["text"] else {
            throw ProtocolError(code: .internal, message: "malformed rules.get reply")
        }
        return t
    }
    /// Replaces that Rules.md (empty text deletes it).
    public func setRules(scope: String, target: String, text: String) async throws {
        _ = try await admin("rules.set", ["scope": .string(scope), "target": .string(target), "text": .string(text)], timeout: 30)
    }

    /// `worktree`: a git worktree of `folder`'s repo; else a folder paddock on `folder` itself.
    /// `factory`: created marked cercado fábrica (A3; the daemon refuses it over a profile the doctor fails).
    /// Returns the created record (the reply): the mirror gets it from the event stream, maybe later.
    @discardableResult
    public func createPaddock(name: String, folder: String, worktree: Bool = true, factory: Bool = false) async throws -> Paddock {
        var args: [String: JSONValue] = ["name": .string(name), (worktree ? "repo" : "folder"): .string(folder)]
        if factory { args["factory"] = .bool(true) }
        guard let r = try await admin("paddock.create", args, timeout: 300) else {
            throw ProtocolError(code: .internal, message: "malformed paddock.create reply")
        }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode(Paddock.self, from: JSONEncoder().encode(r))
    }
    /// A3: `paddock factory <name> on|off` (the owner's admin path). A refusal comes back as the daemon's `ProtocolError`.
    public func setPaddockFactory(_ name: String, _ on: Bool) async throws {
        _ = try await admin("paddock.factory", ["name": .string(name), "state": .string(on ? "on" : "off")], timeout: 30)
    }
    /// A3: `factory doctor` over `terminal`'s project (the daemon finds the root through a terminal of the paddock).
    public func factoryDoctor(terminal: String) async throws -> FactoryDoctor.Report {
        guard case .object(let o)? = try await admin("factory.doctor", ["terminal": .string(terminal)], timeout: 30), let r = o["report"] else {
            throw ProtocolError(code: .internal, message: "malformed factory.doctor reply")
        }
        return try JSONDecoder().decode(FactoryDoctor.Report.self, from: JSONEncoder().encode(r))
    }
    public func setPaddockStatus(_ name: String, _ status: PaddockStatus) async throws {
        _ = try await admin("paddock.status", ["name": .string(name), "status": .string(status.rawValue)])
    }
    /// Can take minutes (git merge/rebase, push for `pr`).
    public func land(_ name: String, mode: LandMode, message: String? = nil) async throws -> LandResult {
        var args: [String: JSONValue] = ["name": .string(name), "mode": .string(mode.rawValue)]
        if let message { args["message"] = .string(message) }
        guard let r = try await admin("paddock.land", args, timeout: 900) else { throw ProtocolError(code: .internal, message: "malformed land reply") }
        return try JSONDecoder().decode(LandResult.self, from: JSONEncoder().encode(r))
    }
    public func deletePaddock(_ name: String, force: Bool) async throws {
        var args: [String: JSONValue] = ["name": .string(name)]
        if force { args["force"] = .bool(true) }
        _ = try await admin("paddock.delete", args, timeout: 300)
    }
    public func createLot(name: String, goal: String) async throws {
        _ = try await admin("lot.create", ["name": .string(name), "goal": .string(goal)])
    }
    /// `lot` nil: out of its lot.
    public func setLot(_ terminal: String, _ lot: String?) async throws {
        if let lot { _ = try await admin("lot.join", ["terminal": .string(terminal), "lot": .string(lot)]) }
        else { _ = try await admin("lot.leave", ["terminal": .string(terminal)]) }
    }
    public func deleteLot(_ name: String) async throws { _ = try await admin("lot.delete", ["lot": .string(name)]) }
    /// A lot's board, newest first (the newest `limit`).
    public func lotBoard(_ name: String, limit: Int = 200) async throws -> [LotPost] {
        guard let r = try await admin("lot.board", ["lot": .string(name), "limit": .number(Double(limit))]) else { return [] }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode([LotPost].self, from: JSONEncoder().encode(r))
    }
    // MARK: sandbox access (the user's click only)

    nonisolated static func sameCard(_ a: SandboxDenial, _ b: SandboxDenial) -> Bool {
        a.terminal == b.terminal && a.op == b.op && a.folder == b.folder
    }
    /// Cards, grants and the detection state, read again (on connect and after each access action).
    public func refreshAccess() async {
        guard case .object(let o)? = try? await admin("access.list", [:]) else { return }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        func decode<T: Decodable>(_ v: JSONValue?) -> T? { v.flatMap { try? d.decode(T.self, from: JSONEncoder().encode($0)) } }
        accessCards = decode(o["cards"]) ?? []
        grants = decode(o["grants"]) ?? []
        if case .bool(let b)? = o["detection"] { detection = b } else { detection = nil }
        if case .string(let s)? = o["detectionReason"], detection == false { detectionReason = s } else { detectionReason = nil }
        if let r = try? await admin("admin.leash.requests", [:]) { leashRequests = decode(r) ?? [] }
        if let r = try? await admin("admin.app.cards", [:]) { appCards = decode(r) ?? [] }
        if let r = try? await admin("card.list", [:]) { agentCards = decode(r) ?? [] }
    }
    /// **Aprovar** / **Permitir** (`allow`), **Permitir nesta sessão** (`allow` + `session`), **Sempre neste cercado**
    /// (`allow` + `always`, the loop card only) or **Negar** an app card.
    public func answerApp(_ c: AppCard, allow: Bool, session: Bool = false, always: Bool = false) async throws {
        appCards.removeAll { $0.id == c.id }
        _ = try await admin("admin.app.answer", ["id": .string(c.id.uuidString), "allow": .bool(allow), "session": .bool(session), "always": .bool(always)])
    }
    /// cd3-1: the user clicked node `node` of agent card `id` (only the app clicks: admin). `action`: the wire name of the
    /// card's own action there; `values`: JSON text (a form's `{field: value}`, a checklist's `{"checked": [ids]}`).
    /// The reply (cd4-2: a process card's `open-url` answers `{url}`; the app accepts it again before opening).
    @discardableResult
    public func actCard(id: UUID, node: String, action: String, button: String? = nil, values: String? = nil) async throws -> JSONValue? {
        var args: [String: JSONValue] = ["id": .string(id.uuidString.lowercased()), "node": .string(node), "action": .string(action)]
        if let button { args["button"] = .string(button) }
        if let values { args["values"] = .string(values) }
        return try await admin("card.act", args)
    }
    /// cd3-1: closes agent card `id`: its own `dismiss` button when it has one (the agent hears it), else `card.close`.
    public func dismissCard(id: UUID) async throws {
        if let frame = agentCards.first(where: { $0.id == id }), case .success(let spec) = AgentCardSpec.parse(Data(frame.spec.utf8)) {
            for n in spec.nodes {
                if case .buttons(let bs) = n.body, let b = bs.first(where: { $0.action == .dismiss }) {
                    try await actCard(id: id, node: n.id, action: "dismiss", button: b.id)
                    return
                }
            }
            if spec.process?.actions.contains(.dismiss) == true {
                try await actCard(id: id, node: "actions", action: "dismiss")
                return
            }
        }
        _ = try await admin("card.close", ["id": .string(id.uuidString.lowercased())])
    }
    /// **Conectar** (`allow`) / **Recusar** a Shepherd's leash request.
    public func answerLeash(_ r: LeashRequest, allow: Bool) async throws {
        leashRequests.removeAll { $0.id == r.id }
        _ = try await admin("admin.leash.answer", ["id": .string(r.id.uuidString), "allow": .bool(allow)])
    }
    /// **Liberar este caminho** / **Liberar a pasta** (`folder`), for the terminal or its lot. Restarts the terminal
    /// (resuming the conversation where its agent can). Returns whether it restarted.
    @discardableResult
    public func grant(_ card: SandboxDenial, folder: Bool, lot: Bool) async throws -> Bool {
        let args: [String: JSONValue] = ["terminal": .string(card.terminal.uuidString), "path": .string(card.path),
                                         "access": .string(card.access.rawValue), "scope": .string(lot ? "lot" : "terminal"),
                                         "folder": .bool(folder)]
        defer { Task { await refreshAccess() } }
        guard case .object(let o)? = try await admin("access.grant", args, timeout: 60), case .bool(let r)? = o["restarted"] else { return false }
        return r
    }
    /// **Negar**: the card goes; the same (terminal, op, folder) raises none again while the terminal lives.
    public func deny(_ card: SandboxDenial) async throws {
        accessCards.removeAll { Self.sameCard($0, card) }
        _ = try await admin("access.deny", ["terminal": .string(card.terminal.uuidString), "op": .string(card.op), "path": .string(card.path)])
    }
    /// **Dispensar**: denies every card in `cards`.
    /// Keeps going past a failure; throws at the end if any card could not be denied.
    public func denyAll(_ cards: [SandboxDenial]) async throws {
        var failed = 0
        for c in cards { do { try await deny(c) } catch { failed += 1 } }
        if failed > 0 { throw ProtocolError(code: .internal, message: tr("\(failed) de \(cards.count) acessos não foram dispensados", "\(failed) of \(cards.count) access requests were not dismissed")) }
    }
    /// Removes a grant; the running terminals it reached restart without it.
    public func revoke(_ grant: SandboxGrant) async throws {
        defer { Task { await refreshAccess() } }
        _ = try await admin("access.revoke", ["id": .string(grant.id.uuidString)], timeout: 120)
    }

    /// The lot `terminal` is in (at most one).
    public func lot(of terminal: UUID) -> Lot? { lots.first { $0.members.contains(terminal) } }
    /// Lots the user may delete: none of their members is still a terminal.
    public func isEmpty(_ lot: Lot) -> Bool { !lot.members.contains { m in terminals.contains { $0.id == m } } }

    public func usage() async throws -> [UsageReport] {
        guard let r = try await admin("ui.usage", [:], timeout: 130) else { return [] }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode([UsageReport].self, from: JSONEncoder().encode(r))
    }

    /// Name of a terminal or panel (leashes can end at either).
    public func nodeName(_ id: UUID) -> String? { terminals.first { $0.id == id }?.name ?? panels.first { $0.id == id }?.name }
    private var currentPaddockName: String? { paddocks.first { $0.id == currentPaddock }?.name }

    /// A canvas panel opens on the paddock being shown; a shut-down iOS Simulator boots first (up to ~2 min).
    /// Returns the new panel's id.
    @discardableResult
    public func openPanel(plugin: String, name: String?, placement: PanelPlacement, url: String?, storage: StorageScope,
                          serial: String? = nil, file: String? = nil, artifact: String? = nil) async throws -> UUID {
        var args: [String: JSONValue] = ["plugin": .string(plugin), "placement": .string(placement.rawValue), "storage": .string(storage.rawValue)]
        if let name, !name.isEmpty { args["name"] = .string(name) }
        if let url, !url.isEmpty { args["url"] = .string(url) }
        if placement == .canvas, let f = currentPaddockName { args["paddock"] = .string(f) }
        if let serial, !serial.isEmpty { args["serial"] = .string(serial) }
        if let file, !file.isEmpty { args["file"] = .string(file) }
        if let artifact, !artifact.isEmpty { args["artifact"] = .string(artifact) }
        // a design file's first open can start the design engine
        guard case .object(let o)? = try await admin("panel.open", args, timeout: serial != nil ? 190 : file != nil ? 60 : 10),
              case .string(let s)? = o["id"], let id = UUID(uuidString: s) else {
            throw ProtocolError(code: .internal, message: "malformed panel.open reply")
        }
        return id
    }
    /// A plug-in command's own timeout plus 5 s (the daemon times it out itself; its typed `.timeout` arrives first,
    /// as in the CLI); else 30 s.
    public nonisolated static func adminTimeout(_ command: String) -> Double {
        PluginRegistry.command(command)?.1.timeoutSeconds.map { $0 + 5 } ?? 30
    }
    /// A raw admin command for app-side plug-in views (`PanelHostContext.call`).
    /// `timeout` nil: `adminTimeout(command)`.
    public func adminCall(_ command: String, _ args: [String: JSONValue], timeout: Double? = nil) async throws(ProtocolError) -> JSONValue {
        do { return try await admin(command, args, timeout: timeout ?? Self.adminTimeout(command)) ?? .null }
        catch let e as ProtocolError { throw RestartHint.wrap(e, text: RestartHint.localized) }   // an older daemon: "reinicie o serviço para usar isto"
        catch { throw ProtocolError(code: .internal, message: "\(error)") }
    }
    /// An admin `ui.*` stream for app-side plug-in views (`PanelHostContext.openStream`, e.g. `ui.device`).
    public nonisolated func openAdminStream(_ command: String, _ args: [String: JSONValue]) async throws(ProtocolError) -> StreamClient {
        let token: String
        do { token = try Self.readToken(paths) } catch { throw (error as? ProtocolError) ?? ProtocolError(code: .daemonUnavailable, message: "\(error)") }
        return try await StreamClient.open(Request(id: UUID().uuidString, token: token, command: command, args: args), path: paths.socket)
    }
    // MARK: plug-ins (the user's, from Preferences)

    /// `plugin.list`: every installed external plug-in, loadable or not (errors verbatim from the daemon).
    public func listPlugins() async throws(ProtocolError) -> [PluginRow] {
        let r = try await adminCall("plugin.list", [:])
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        do { return try dec.decode([PluginRow].self, from: JSONEncoder().encode(r)) }
        catch { throw ProtocolError(code: .internal, message: "plugin.list: resposta inesperada") }
    }
    /// `id` + `version`: what the user confirmed (the daemon refuses a copy that differs); `replace`: they confirmed replacing.
    public func installPlugin(folder: URL, id: String, version: String, replace: Bool) async throws(ProtocolError) {
        _ = try await adminCall("plugin.install", ["path": .string(folder.path), "expectId": .string(id), "expectVersion": .string(version),
                                                   "replace": .bool(replace)], timeout: 125)
    }
    /// `plugin.catalog`: the signed catalog the daemon accepted (`refresh`: download it again first).
    public func pluginCatalog(refresh: Bool) async throws(ProtocolError) -> PluginCatalogView {
        let r = try await adminCall("plugin.catalog", ["refresh": .bool(refresh)], timeout: 65)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        do { return try dec.decode(PluginCatalogView.self, from: JSONEncoder().encode(r)) }
        catch { throw ProtocolError(code: .internal, message: "plugin.catalog: resposta inesperada") }
    }
    /// `plugin.install-catalog`: install or update `id` to the catalog's `version` (the daemon checks everything again).
    public func installFromCatalog(id: String, version: String) async throws(ProtocolError) {
        _ = try await adminCall("plugin.install-catalog", ["id": .string(id), "version": .string(version)], timeout: 305)
    }
    public func uninstallPlugin(_ id: String) async throws(ProtocolError) { _ = try await adminCall("plugin.uninstall", ["id": .string(id)]) }
    public func setPluginEnabled(_ id: String, _ on: Bool) async throws(ProtocolError) {
        _ = try await adminCall(on ? "plugin.enable" : "plugin.disable", ["id": .string(id)], timeout: 65)
    }

    public func closePanel(_ name: String) async throws { _ = try await admin("panel.close", ["name": .string(name)]) }
    public func movePanel(_ name: String, to placement: PanelPlacement) async throws {
        var args: [String: JSONValue] = ["name": .string(name), "placement": .string(placement.rawValue)]
        if placement == .canvas, let f = currentPaddockName { args["paddock"] = .string(f) }
        _ = try await admin("panel.move", args)
    }

    public func attach(_ id: UUID) -> TerminalStream {
        let paths = paths
        return TerminalStream(terminal: id, socket: paths.socket) { try? Self.readToken(paths) }
    }

    /// An admin command. The token is re-read per attempt: a restarted daemon rotates it (and briefly refuses
    /// the old one), so `.unauthorized` / `.daemonUnavailable` retry with backoff for up to ~4 s.
    private func admin(_ command: String, _ args: [String: JSONValue], timeout: Double = 10) async throws -> JSONValue? {
        var delay = 0.25
        let deadline = ContinuousClock.now + .seconds(4)
        while true {
            do { return try await call(command, args, token: try adminToken(), timeout: timeout) }
            catch let e as ProtocolError where [.unauthorized, .daemonUnavailable].contains(e.code)
                    && ContinuousClock.now + .seconds(delay) < deadline {
                try await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 2)
            }
        }
    }

    private func call(_ command: String, _ args: [String: JSONValue], token: String, timeout: Double = 10) async throws -> JSONValue? {
        let r = try await UnixSocketClient.send(Request(id: UUID().uuidString, token: token, command: command, args: args),
                                                to: paths.socket, timeoutSeconds: timeout)
        guard r.ok else { throw r.error ?? ProtocolError(code: .internal, message: "\(command) failed") }
        return r.result
    }

    private func adminToken() throws -> String { try Self.readToken(paths) }
    nonisolated static func readToken(_ paths: Paths) throws -> String {
        guard let t = try? String(contentsOf: paths.adminTokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else {
            throw ProtocolError(code: .daemonUnavailable, message: "no admin token (is collied running?)")
        }
        return t
    }
}


/// One row of `admin.bay.list`: `commits` past its base (nil: git could not count), its open terminals' names,
/// `missing` when its worktree is gone from disk; bl-4: `contained` when its work is already in the base (computed by the
/// daemon at each list, false when absent).
public struct BayInfo: Sendable, Equatable {
    public var name: String, branch: String, state: Bay.State, commits: Int?, terminals: [String], missing: Bool
    public var contained = false
    /// bl-2: why its land is off (the daemon's `landBlock`): `short` under the button, `message` its help; nil: free.
    public var landBlock: (short: String, message: String)? {
        get { landShort.map { ($0, landMessage ?? $0) } }
        set { landShort = newValue?.short; landMessage = newValue?.message }
    }
    private var landShort: String?, landMessage: String?
    public init(name: String, branch: String, state: Bay.State, commits: Int?, terminals: [String], missing: Bool, contained: Bool = false) {
        self.name = name; self.branch = branch; self.state = state; self.commits = commits; self.terminals = terminals; self.missing = missing
        self.contained = contained
    }
    /// bl-4: the chip of a contained bay, in place of its state.
    public static var containedLabel: String { tr("já está na base", "already in the base") }
    /// bl-4: why its land is gone and the discard offered.
    public static var containedHint: String { tr("o trabalho dessa baia já está na base: descarte-a", "this bay's work is already in the base: discard it") }
    /// One row; nil without a name (a row this build cannot read is skipped, the others stay).
    public init?(_ v: JSONValue) {
        guard case .object(let o) = v, case .string(let n)? = o["name"] else { return nil }
        func s(_ k: String) -> String? { if case .string(let x)? = o[k] { return x }; return nil }
        name = n; branch = s("branch") ?? ""
        state = s("state").flatMap(Bay.State.init(rawValue:)) ?? .ativo
        if case .number(let c)? = o["commits"] { commits = Int(c) } else { commits = nil }
        if case .array(let ts)? = o["terminals"] { terminals = ts.compactMap { if case .string(let x) = $0 { return x }; return nil } } else { terminals = [] }
        missing = o["missing"] == .bool(true)
        contained = o["contained"] == .bool(true)
        if case .object(let b)? = o["landBlock"], case .string(let sh)? = b["short"] {
            landShort = sh
            if case .string(let m)? = b["message"] { landMessage = m }
        }
    }
    /// The rows of an `bay.list` reply (`{"bays": [...]}`).
    public static func rows(_ v: JSONValue?) -> [BayInfo] {
        guard case .object(let o)? = v, case .array(let rows)? = o["bays"] else { return [] }
        return rows.compactMap(BayInfo.init)
    }
}

public struct LandResult: Codable, Sendable, Equatable {
    public var mode: LandMode
    public var commit: String?
    public var prURL: String?
}

/// Terminals shown on a paddock (nil = pasture).
public func visibleTerminals(_ terminals: [TerminalRecord], paddock: UUID?) -> [TerminalRecord] {
    terminals.filter { $0.paddockId == paddock }
}

/// Result of "Reiniciar todos": names restarted, Shepherds left alone, and failures with their error text.
public struct RestartAllResult: Sendable {
    public var restarted: [String] = [], skipped: [String] = [], failed: [(name: String, error: String)] = []
}

/// Restarts, one by one, every terminal of `paddock` (nil = pasture) except Shepherds: restarting the Shepherd would
/// end the conversation that is orchestrating the others (restart it on its own node). A failure never stops the rest.
public func restartAll(_ terminals: [TerminalRecord], paddock: UUID?, isolation: isolated (any Actor)? = #isolation,
                       restart: (String) async throws -> Void) async -> RestartAllResult {
    var r = RestartAllResult()
    for t in visibleTerminals(terminals, paddock: paddock) {
        if t.isShepherd { r.skipped.append(t.name); continue }
        do { try await restart(t.name); r.restarted.append(t.name) } catch { r.failed.append((t.name, "\(error)")) }
    }
    return r
}

/// Canvas panels of this paddock (nil = pasture), plus every docked panel (docks show on every paddock).
public func visiblePanels(_ panels: [Panel], paddock: UUID?) -> [Panel] {
    panels.filter { $0.placement != .canvas || $0.paddockId == paddock }
}

/// What the edit form changed against `original`; unchanged fields are nil (not sent). Text is trimmed.
/// `command` only counts for the custom preset (the daemon needs it there and ignores it elsewhere).
public func editArgs(original: TerminalRecord, name: String, shepherd: Bool, preset: Preset, command: String, cwd: String)
    -> (newName: String?, shepherd: Bool?, preset: Preset?, command: String?, cwd: String?) {
    let n = name.trimmingCharacters(in: .whitespaces), c = command.trimmingCharacters(in: .whitespaces)
    let d = cwd.trimmingCharacters(in: .whitespaces)
    return (n != original.name ? n : nil, shepherd != original.isShepherd ? shepherd : nil,
            preset != original.preset ? preset : nil,
            preset == .custom && c != (original.command ?? "") ? c : nil,
            !d.isEmpty && d != original.cwd ? d : nil)
}

/// A `plugin.list` row. `name`, `author`, `license`, `commands`: from the manifest when it loads (else the id, none).
public struct PluginRow: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var version: String
    public var author: String?
    public var license: String?
    public var enabled: Bool
    public var error: String?
    public var commands: [String]?
    public var installedAt: Date?
    /// Agent events the plug-in's helper takes, and what that lets it do (`PluginManifest.permissionLines`).
    public var hooks: [String]?
    public var permissions: [String]?
    /// nil = from a folder; a recalled version stays off (`plugin.enable` refuses it) until updated or removed.
    public var source: InstalledPlugin.Source?
    public var recalled: PluginCatalog.Recall?
    public init(id: String, name: String, version: String, author: String? = nil, license: String? = nil, enabled: Bool = true,
                error: String? = nil, commands: [String]? = nil, installedAt: Date? = nil, hooks: [String]? = nil, permissions: [String]? = nil,
                source: InstalledPlugin.Source? = nil, recalled: PluginCatalog.Recall? = nil) {
        self.id = id; self.name = name; self.version = version; self.author = author; self.license = license
        self.enabled = enabled; self.error = error; self.commands = commands; self.installedAt = installedAt
        self.hooks = hooks; self.permissions = permissions; self.source = source; self.recalled = recalled
    }
}

/// `plugin.catalog`'s reply: `state` ok / stale (over 30 days) / unavailable (not loaded; `reason` says why).
public struct PluginCatalogView: Decodable, Sendable, Equatable {
    public var state: String
    public var reason: String?
    public var generatedAt: Date?
    public var items: [Item]
    public struct Item: Decodable, Sendable, Equatable, Identifiable {
        public var id, name, publisher, publisherName, summary: String
        public var kind: PluginCatalog.Kind
        /// nil: no version this Collie can install.
        public var latest: Latest?
        public var installed: Installed?
        public var update: Bool
        public var recalled: Reason?
        public init(id: String, name: String, publisher: String = "collie", publisherName: String = "Collie", summary: String = "",
                    kind: PluginCatalog.Kind = .agent, latest: Latest? = nil, installed: Installed? = nil, update: Bool = false, recalled: Reason? = nil) {
            self.id = id; self.name = name; self.publisher = publisher; self.publisherName = publisherName; self.summary = summary
            self.kind = kind; self.latest = latest; self.installed = installed; self.update = update; self.recalled = recalled
        }
    }
    public struct Latest: Decodable, Sendable, Equatable {
        public var version: String
        public var size: Int
        public var permissions: [String: JSONValue]
        public var hooks: [String]
        public var helperTeamId: String?
        public init(version: String, size: Int = 0, permissions: [String: JSONValue] = [:], hooks: [String] = [], helperTeamId: String? = nil) {
            self.version = version; self.size = size; self.permissions = permissions; self.hooks = hooks; self.helperTeamId = helperTeamId
        }
        public var permissionLines: [String] { PluginManifest.permissionLines(hooks: hooks, permissions: permissions) }
    }
    public struct Installed: Decodable, Sendable, Equatable {
        public var version, source: String
        public init(version: String, source: String = "catalog") { self.version = version; self.source = source }
    }
    public struct Reason: Decodable, Sendable, Equatable {
        public var reason: String
        public init(reason: String) { self.reason = reason }
    }
    public init(state: String = "ok", reason: String? = nil, generatedAt: Date? = nil, items: [Item]) {
        self.state = state; self.reason = reason; self.generatedAt = generatedAt; self.items = items
    }
}
