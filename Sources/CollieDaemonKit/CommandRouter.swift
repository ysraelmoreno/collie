import Foundation
import CollieCore
import CollieEmulatorGrpc
import CollieProtocol
import CollieTerminal

private final class WeakRouter: @unchecked Sendable { weak var router: CommandRouter? }   // set once, in init

actor CommandRouter {
    let config: DaemonConfig
    let auth: AuthRegistry
    let registry: TerminalRegistry
    private let store: WorkspaceStore
    let asks: AskCoordinator
    /// `ask --no-wait` replies, per asker.
    let inbox: AskInbox
    let hub: StreamHub
    let usage: UsageService
    var ws: Workspace
    /// Names (lowercased) mid-launch: the launch awaits let a concurrent spawn/summon of the same name in.
    var launching: Set<String> = []
    /// Prévias a non-Shepherd terminal is opening right now (`panel.open`, `artifact new`), one token each: counted in its
    /// cap until the panel is registered (then it counts as open).
    var previewsOpening: [UUID: Set<UUID>] = [:]
    /// Paddock names (lowercased) with a create/land/delete in flight; git awaits let other callers in.
    var paddockBusy: Set<String> = []
    /// C2: the tests' seam: the save after a land's merge fails (`landPaddockKeepingLate`), as a full disk would.
    var landSaveFails = false
    /// C4a: the tests' seams: the persist of an auto-land's record fails (`recordAutoLand`); the land throws after its merge.
    var landRecordFails = false, landFailsAfterMerge = false
    /// Paddocks whose delete is in flight: a launch into one that finishes meanwhile is undone (`ensurePaddock`).
    var paddockDeleting: Set<UUID> = []
    /// Each paddock's last computed status (PaddockAutoStatus); in memory: after a restart the first computation applies.
    var paddockComputed: [UUID: PaddockStatus] = [:]
    /// A design system scope change (`design.system.use`/`undo`, a paddock's delete) in flight: one at a time.
    var designScopeBusy = false
    /// Recent plugin events per panel (ring of `panelEventCap`) and the last sequence number handed out.
    var panelEvents: [UUID: [PanelEvent]] = [:]
    var eventSeq = 0
    /// M3c.2: the requests each terminal has open in the daemon (by the id it sent: a forged id only adds), and, by work,
    /// its `work.wait`/`work.status` on its own active work (counted after the caller is checked).
    /// M3d.1: each wait keeps its client's pid and when it began (`activitySeq`), against the terminal's last tool call.
    var openRequests: [UUID: Int] = [:], ownWaits: [UUID: [UUID: OwnWait]] = [:]
    /// F2 R4: the loops' reviewer terminals, alive: never counted as someone working in the paddock (`loopOthersWorking`).
    var loopReviewers: Set<UUID> = []
    /// The loops' attempt agents, alive (`noteLoopTerminal`): `WorkLoop.talk` waits for their background shells, so
    /// `IdleWatch` leaves them alone.
    var loopTerminalIds: Set<UUID> = []
    /// Leashed agents idle on a background shell (see `IdleWatch`), looked at every `IdleWatch.pollEvery`.
    var idleWatch = IdleWatch()
    /// Set by `Daemon.stop` before it kills the terminals: those exits keep `running`.
    var stopping = false
    /// Resumed terminals whose agent hasn't told its session yet.
    var unprovenResumes: Set<UUID> = []
    /// `memory.engine` hooks, per terminal: the session's edited files and what it was already asked for.
    var engineSessions: [UUID: EngineSession] = [:]
    /// F3: one integrator per paddock (the loop's lanes and the fields share its FIFO queue), and the fields landing.
    let integrators = PaddockIntegrators()
    /// w3-9: the machine's limit of checks at once, one for every loop of every paddock and bay (capacity 1 until a
    /// loop approved with `bays.maxChecks` starts).
    nonisolated let checkGate = CheckGate()
    /// w3-9: the tests' window: what runs the checks of the loops this router starts (nil: `RouterLoopHost.runCheck`).
    var loopCheckRunner: CheckRunner?
    /// c10-3: the tests' window: the poll and prompt-retry wait of the engines this router starts (nil: the engine's
    /// defaults, 15 s and 20 s, as in production).
    var loopTiming: (poll: Duration, promptRetryWait: Duration)?
    /// p3-3: the tests' window: the clock of a queued loop's approval (`approvedAt`); the wall clock in production.
    var loopNow: @Sendable () -> Date = { Date() }
    /// d7-2: the tests' window into a `field land`: runs inside the call's hold, just before the land (nil: nothing).
    var fieldLandProbe: (@Sendable () async -> Void)?
    /// F5: `ask --check`s in flight per field agent (its turn's end makes it `ready` only with none).
    var fieldChecks: [UUID: Int] = [:]
    /// F5: the last field notices sent to Shepherds. ponytail: 20 lines, read by the tests only for now.
    var fieldNoticeLog: [String] = []
    /// The HEAD a passing `ask --check` judged, per field agent: the land merges that sha, never a later tip.
    var fieldJudged: [UUID: String] = [:]
    /// The most a field's wip patch holds (`git diff` output); past it the worktree stays.
    var fieldWipCap = 64 << 20
    /// x1: the bays being dropped (marked before the drop's first await): `summon --bay` and a second drop refused.
    var bayDropping: Set<UUID> = []
    /// p6-3: the bays whose branch `admin.bay.pr` is pushing (marked before its first await): land, ready, answer and
    /// drop refused meanwhile, so no flow moves the bay under the push.
    var bayPushing: Set<UUID> = []
    /// c12-1: the bays whose card `admin.bay.answer` is answering (marked before its first await, to the end of its
    /// landing): a second answer meanwhile is a `conflict`, never the bl-4 "already in the base" refusal.
    var bayAnswering: Set<UUID> = []
    /// x4: bay id → summons into it in flight (`bayWanted` to the end of `summon`): `bay drop` refuses meanwhile.
    var baySummoning: [UUID: Int] = [:]
    /// x4: paddock ids with an `bay new` in flight: `paddock.delete` refuses meanwhile.
    var bayCreating: [UUID: Int] = [:]
    /// l4-6: the land flow in flight per bay (`bay.land`, `admin.bay.land`): one per bay; `bay.cancel` cancels it.
    var bayLandTasks: [UUID: Task<JSONValue, any Error>] = [:]
    /// l4-9: this daemon's run, on the markers of its landings (`BayLandMarker.daemon`).
    let bayRun = UUID()
    /// l4-6: the tests' window: what runs the pre-check's test command (nil: `RouterLoopHost.runCheck` in a `CheckGate` slot).
    var bayCheckRunner: (any BayCheckRunner)?
    /// r5-4: the tests' window: the landing's curator (nil: `BayCurator.judge` on the land flow's host).
    var bayCurator: (@Sendable (Bay, Paddock, BayPrecheck, BayDiffStats?) async -> BayCurator.Verdict)?
    /// x4: one in-flight mark (`baySummoning`, `bayCreating`) off; the key leaves at zero.
    static func unmark(_ d: inout [UUID: Int], _ k: UUID) { d[k] = d[k].flatMap { $0 > 1 ? $0 - 1 : nil } }
    /// Tests only: called at a field step ("drop", "rebase.reset") with the step's lock held.
    var fieldProbe: (@Sendable (String) async -> Void)?
    var activitySeq = 0, lastToolCall: [UUID: Int] = [:]
    nonisolated let host = PluginHost()
    nonisolated let memory: MemoryService
    /// a3: bay worktree → its paddock's, for `memory.bayHome`; refreshed on every `persist()`.
    nonisolated let bayHomes: BayHomes
    nonisolated let devices: DeviceService
    /// w3-5: the gate around a device panel's "decide + open" (the lease itself is the open panels).
    nonisolated let deviceLease = DeviceLease()
    /// One per daemon: its init clears an orphan staging dir, and `busy` is its own state.
    let android: AndroidInstaller
    let agents: AgentInstaller
    /// HTTP(S) capture of Android emulators (`network.*`), through mitmdump.
    nonisolated let network: NetworkService
    /// The design engine's server; started by the first design command.
    nonisolated let figcraft: FigcraftServer
    /// The engine this build accepts (`figcraft-engine.json`; nil: none can be downloaded or run from `<root>/figcraft`).
    nonisolated let figcraftPin: FigcraftPin?
    /// Which engine would run now (`FigcraftEngine.resolve`), and why none does.
    nonisolated let resolveEngine: @Sendable () -> FigcraftEngine?
    nonisolated let engineState: @Sendable () -> EngineState
    /// Downloads and swaps the engine (`design.engine.*`, the app alone).
    nonisolated let engineInstaller: FigcraftInstaller
    /// One heavy job at a time on Collie's data: backup, import, the updater's download.
    nonisolated let maintenance = Maintenance()
    /// The app updater's daemon side (`app.update.*`, the app alone).
    nonisolated let updates: UpdateChecker
    /// Design files and the callers' figcraft clients.
    nonisolated let design: DesignService
    /// Design systems: published libraries of design files.
    nonisolated let systems: DesignSystemService
    /// Pages Collie keeps: html exports and agents' pages.
    nonisolated let artifacts: ArtifactStore
    /// External plug-ins the user installed (`<root>/plugins`).
    nonisolated let plugins: PluginStore
    /// The signed plug-in catalog: listing, installing from it, recalls (`<root>/plugins/catalog.json`).
    nonisolated let pluginCatalog: PluginCatalogService
    /// What each terminal's agent is doing (`<root>/work`).
    nonisolated let work: WorkStore
    /// The work chat of this workspace (`<root>/work/work-chat-<workspace>.jsonl`).
    nonisolated let chat: ChatLog
    /// Lots' boards (`<root>/lots/<id>/board.jsonl`).
    nonisolated let boards: LotBoards
    /// Users' comments on pages (`<root>/comments`).
    nonisolated let comments: CommentStore
    /// Saved herds (`<root>/herds`).
    nonisolated let herds: HerdStore
    /// The on-device model's rewrites of work summaries.
    nonisolated let assistant: WorkAssistant
    var jobSweeper: Task<Void, Never>?
    /// `collie work run`: the loops running now, by work id (`stopping`: `work.stop` was asked).
    var workLoops: [UUID: (engine: WorkLoop, task: Task<Void, Never>, stopping: Bool)] = [:]
    /// Loop contexts (w3-1: a paddock, or a bay of one) with a loop, from `work.run`'s first line (before any await)
    /// to the loop's end: one loop per context.
    var loopContexts: Set<UUID> = []
    nonisolated let fabState: FabState
    var fabStarters: [String: UUID] = [:]
    var fabCards: [String: UUID] = [:]
    var fabAskDenials: [String: [UUID: Int]] = [:]
    var fabRunner: FabRunner?
    /// Loops waiting for the owner's card: work id → card id (`work.stop` withdraws it).
    var loopCards: [UUID: UUID] = [:]
    /// C5c, tests only: awaited by `work.run` while it holds the paddock's reservation, before anything starts (nil: none).
    var workRunHeld: (@Sendable () async -> Void)?
    var consolidator: Task<Void, Never>?
    /// The work store failed and was logged; reset by the next good read.
    var workStoreBroken = false
    /// Works whose proposals are being captured (MemoryCapture): one capture a work at a time.
    var capturing: Set<UUID> = []
    /// Each Claude terminal's transcript (from its own hooks) and its pending idle capture (ConversationCapture).
    var conversations = ConversationTriggers()
    /// `check` for Claude: each terminal's vetted transcript and hook signals (`ClaudeTranscripts`).
    var claudeChecks = ClaudeTranscripts()
    // ponytail: not persisted. After a restart a closed work written again can be saved a second time (re-marking the
    // record unreviewed), and a crash between the close and the save loses that summary. Persist it if that matters.
    // ponytail: savedClose grows by one entry per closed work for the daemon's lifetime (tiny); prune with the works
    var savedClose: [UUID: Date] = [:]   // work -> closedAt whose summary went to Memory
    var closeCwd: [UUID: String] = [:]   // work -> its terminal's cwd when the terminal was removed on close
    var summaryDecisions: [String] = []  // what keepSummary decided each time (empty|no-repo|saved|failed), for tests
    /// An `admin.data.export` in flight: one at a time.
    var exportBusy = false
    /// Shepherds whose rerail of themselves is queued: one at a time.
    var selfRerails: Set<UUID> = []
    /// The user's interactive-shell environment, for agent launches.
    nonisolated let userEnv: UserEnvironment
    /// The memory curator's queue (`<root>/curator`), run by `config.curatorRunner` or the headless `claude`.
    nonisolated let curator: Curator
    /// The last 500 characters of each terminal's last turn (`turn.completed`): a bare "não" answering a question is a
    /// correction. ponytail: one string per terminal, never pruned (tiny).
    var lastTurn: [UUID: String] = [:]
    /// Turns each terminal ended (`turn.completed`, not continued): `wait` sees one end. ponytail: never pruned (tiny).
    var turnEnds: [UUID: Int] = [:]
    /// M5.5: when each terminal's Stop last gave the large-context advice. ponytail: never pruned (tiny).
    var contextAdvisedAt: [UUID: ContextAdvice.Advised] = [:]
    /// Files each Claude terminal wrote this turn, for the plug-ins' `stop` event (`pluginHook`; dropped with the terminal).
    var pluginTurn = PluginTurn()
    /// M2: turns and tool calls per terminal, read by the rotation driver (two dictionary increments, always counted).
    var counters = TurnCounters(enabled: true)
    /// Token cost visualizer: each Stop's transcript usage into `<root>/metrics/tokens.jsonl` (TokenCapture.swift).
    lazy var tokenCapture = TokenCapture(ledger: TokenLedger(root: config.paths.root))
    /// h4: each Claude session's harness state (Stop blocks, pre-check), by `<terminal>/<session_id>`. ponytail: cleared at 500.
    var harnessSessions: [String: HarnessHook.Session] = [:]
    /// h4: the harness's check runner and card (tests pass fakes); nil: the terminal's sandboxed check runner, and no card yet.
    var harnessRun: HarnessHook.Runner?
    /// hb5: each terminal's `harness.check` results (by tree), and its tree's state at the start of the current turn.
    var harnessEvidence = HarnessEvidence.Store()
    var harnessTurnStart: [UUID: HarnessEvidence.Snapshot] = [:]
    var harnessAsk: HarnessHook.Asker?
    /// Turn notices waiting for each Shepherd to be idle, typed as one block (`noticeTurnEnded`).
    var turnNotices: [UUID: [String]] = [:]
    /// `ask --no-wait` tasks that will type the reply notice, by ask id: `ask result` cancels the notice (the reply was read).
    var askNotices: [String: Task<Void, Never>] = [:]
    /// Shepherds' open leash requests (cards), oldest first. ponytail: in memory, a restart drops them (asked again).
    var leashRequests: [LeashRequest] = []
    /// Apps do cercado: open cards (approvals, confirm calls), the confirm calls waiting on them, and the approved apps
    /// whose files still match their pin, by paddock then id (`refreshApps`). ponytail: cards in memory, as leashRequests.
    var appCards: [AppCard] = []
    /// cd2-1: the cards agents show (`card.*`). ponytail: memory only, as appCards; a restart drops them.
    var agentCards = AgentCards(now: { Date() })
    /// cd2-4: the scheduled flush of each card (at most one, `claimFlush`), until it wakes (`cardFlushesSettled`).
    var cardFlushes: [UUID: Task<Void, Never>] = [:]
    var appWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    var appManifests: [UUID: [String: PluginManifest]] = [:]
    /// `plugin.specs`' version: bumped by every `publishPlugins` (installed plug-ins and paddock apps alike, so a
    /// paddock's own manifests changing moves it too). ponytail: starts at random so a restarted daemon's count
    /// doesn't meet a version `collie mcp` kept from the last one.
    var pluginsVersion = Int.random(in: 1...(1 << 40))
    /// "Permitir nesta sessão": a confirm command allowed without a card, per caller, app, command and pin (`AppSessionAllow`).
    var appSessionAllows: [AppSessionAllow] = []
    /// Slice 2: SSE subscriptions by panel; app-event notices waiting per terminal, and when each terminal got its last.
    var appStreams: [UUID: AppStream] = [:]
    var appNotices: [UUID: [PaddockApps.TerminalNotice]] = [:]
    /// cm-1 test seams for `terminalNotice`: the wait before typing (nil: `noticeGap` since the last, then out of turn) and
    /// the typing itself (nil: `asks.inject`). Tests set fakes; production never does.
    var noticeWait: (@Sendable (UUID) async -> Void)?
    var noticeSend: (@Sendable (UUID, String) async throws -> Void)?
    /// cm-1 "Avisar o agente quando eu comentar" (`admin.comments`, Collie-wide); off: comments reach it on its next prompt.
    var commentsNotifyAgent = true
    /// `since=last` of app reads: per terminal, paddock, app and command, the last item of each list it read (memory only).
    var appReadCursors: [String: [String: JSONValue]] = [:]
    var appNoticeAt: [UUID: ContinuousClock.Instant] = [:]
    /// cd2-4: this router's minimum time between two notices to one terminal (state, not a global: a test sets its own
    /// daemon's with `setNoticeGap`, never another suite's).
    private(set) var noticeGap: Duration = PaddockApps.defaultNoticeGap
    func setNoticeGap(_ gap: Duration) { noticeGap = gap }
    /// Slice 3: what the user is looking at in each app panel (`collie.context`), and when the page set it.
    var appContexts: [UUID: (value: JSONValue, at: Date)] = [:]
    /// Slice 5: the services the daemon runs for approved apps (by paddock/app), and their idle sweep.
    var appServices: [String: AppService] = [:]
    var appSweep: Task<Void, Never>?
    /// R14: when each terminal's correction jobs were queued (the last hour's).
    var correctionsAt: [String: [Date]] = [:]   // "<terminal>|<user>"
    /// Artifacts being imported into a design now (in memory: an import does not outlive the daemon).
    var importingArtifacts: Set<UUID> = []
    /// claude.ai links the app sent a terminal to import, with the folder it chose: that terminal's `artifact add --source`
    /// may put the link there. ponytail: in memory, one entry per link (a later send replaces it), never pruned.
    var claudeImports: [String: (terminal: UUID, folder: String?, nonce: String)] = [:]
    /// The app's `import-claude --mine` asks: nonce → the terminal asked (its `import-list` is the only one taken).
    var claudeLists: [String: UUID] = [:]
    /// `--source` links being added now: one at a time per link.
    var addingSources: Set<String> = []
    /// A `herd.apply` in flight: one at a time, the next waits.
    var applyingHerd = false
    /// `font.add`: one at a time; the terminals' adds in the last hour.
    var addingFont = false
    var fontAdds: [ContinuousClock.Instant] = []
    /// The user's sandbox grants (`<root>/sandbox/grants.json`), the pending access cards, the terminals whose profile
    /// this daemon rendered (a denial's tag must name one), whether denials are seen (nil: no watcher), the watcher.
    var sandboxGrants: [SandboxGrant]
    var accessCards = SandboxCards()
    var sandboxKnown: Set<UUID> = []
    var sandboxDetection: Bool?
    var sandboxDetectionReason: String?
    var sandboxWatch: Task<Void, Never>?
    /// The Collie-wide sandbox mode (`<root>/preferences.json`); nil: `config.defaultSandboxMode`.
    var sandboxPref: SandboxMode?
    /// `admin.language` (`<root>/preferences.json`, resolved): what terminals get as `COLLIE_LANG`.
    var language = Lang.pt
    /// Preferências → "Baixar fontes do Google Fonts" (`<root>/preferences.json`; on unless turned off).
    var googleFonts = true
    /// The remote listener (off unless the user turned it on) and its TLS identity, loaded once needed.
    nonisolated let remote: RemoteGateway
    nonisolated let remoteDevices: RemoteDevices
    nonisolated let remotePairing: RemotePairing
    nonisolated let remoteEvents: RemoteEventBus
    nonisolated let remoteAudit: RemoteAudit
    nonisolated let remoteLimits = RemoteLimits()
    var remoteIdentity: RemoteIdentity?
    func setImporting(_ id: UUID, _ on: Bool) { if on { importingArtifacts.insert(id) } else { importingArtifacts.remove(id) } }

    init(config: DaemonConfig, auth: AuthRegistry, registry: TerminalRegistry, store: WorkspaceStore,
         asks: AskCoordinator, hub: StreamHub, workspace: Workspace, userEnv: UserEnvironment) {
        self.config = config; self.auth = auth; self.registry = registry; self.store = store; self.userEnv = userEnv
        self.inbox = AskInbox(file: config.paths.root.appendingPathComponent("asks/inbox.json"), changed: asks.changed)   // DX backlog 14
        self.asks = asks; self.hub = hub; self.ws = workspace
        // R26: every stored grant passes the refusals again (an edited grants.json, a rule added since): refused ones go
        let home = config.sandboxHome ?? URL(fileURLWithPath: NSHomeDirectory()), root = config.paths.root
        self.sandboxGrants = SandboxGrantStore(root: root).load()
            .filter { SandboxGrantStore.refusal($0.path, op: $0.access.rawValue, home: home, collie: root,
                                                app: SandboxInput.appBundle(of: config.collieExecutable)) == nil }
        self.usage = UsageService(dir: config.paths.root.appendingPathComponent("usage/providers"))
        let bayHomes = BayHomes(workspace)
        self.bayHomes = bayHomes
        self.memory = MemoryService(globalDir: config.paths.root.appendingPathComponent("memory"), embedder: config.embedder,
                                    bayHome: { bayHomes.home(of: $0) }, disclosure: config.contextEngine)
        let events = memory.events
        asks.askEvents.set { events.emit($0) }   // ask delivery/end in the memory event log (memory_task obedience)
        let me = WeakRouter()   // the service's events go through this router, which exists only once init is done
        let cursorEnds = asks.cursorTurnEnds
        Task { for await t in cursorEnds { await me.router?.cursorStop(t) } }   // D1: a Cursor turn ended: the plug-ins' `stop`
        let adbPath = config.adbPath, axePath = config.axePath, emulatorPath = config.emulatorPath, helperApk = config.helperApk
        self.devices = DeviceService(root: config.paths.root, runDir: config.paths.runDir, pollInterval: config.devicePollInterval,
            scrcpyServer: config.scrcpyServer, grace: config.deviceGrace,
            adb: { adbPath ?? Adb.locate(env: ProcessInfo.processInfo.environment, home: NSHomeDirectory()) },
            emulator: { emulatorPath ?? Emulator.locate(env: ProcessInfo.processInfo.environment, home: NSHomeDirectory()) }, emulatorBoot: config.emulatorBoot, emulatorEnv: config.emulatorEnv,
            avdManager: config.avdManager ?? { AvdManager.locate(env: ProcessInfo.processInfo.environment, home: NSHomeDirectory()) },
            xcrun: config.xcrunPath, axe: { axePath ?? Simulator.locateAXe(env: ProcessInfo.processInfo.environment) },
            crashReports: config.crashReportsDir, logCap: config.deviceLogCap, helperApk: { helperApk }, simhid: config.simhidHelper, ocr: config.ocr,
            emulatorDirs: config.emulatorDiscoveryDirs,
            emulatorLink: config.emulatorLink ?? { try EmulatorGrpcLink.local(port: $0.port, token: $0.token) },
            emit: { p, n, pl in await me.router?.pluginEmitted(panel: p, name: n, payload: pl) })
        self.android = config.androidInstaller ?? AndroidInstaller(root: config.paths.root, env: ProcessInfo.processInfo.environment,
                                                                   home: NSHomeDirectory(), runDir: config.paths.runDir)
        self.agents = config.agentInstaller ?? AgentInstaller(env: { await userEnv.current() }, home: NSHomeDirectory())
        let mitmdumpPath = config.mitmdumpPath
        let networkEmit: @Sendable (String, String, JSONValue) async -> Void = { s, n, pl in await me.router?.networkEmitted(serial: s, name: n, payload: pl) }
        if let make = config.networkService { self.network = make(networkEmit) } else {   // no `??`: its autoclosure captures self
            self.network = NetworkService(root: config.paths.root, runDir: config.paths.runDir, devices: devices,
                mitmdump: { mitmdumpPath ?? MitmTool.locate(env: ProcessInfo.processInfo.environment) },
                proxy: config.networkProxy, emit: networkEmit)
        }
        FigcraftEngine.cleanStaging(root: config.paths.root)   // an install a daemon death left behind (the throwaway side)
        let pin = config.figcraftPinFile.flatMap(FigcraftPin.load)
        let engineDirs = (env: config.figcraftDir, bundle: config.figcraftBundleDir, vendor: config.figcraftVendorDir,
                          appSupport: config.paths.root.appendingPathComponent("figcraft"))
        let resolve: @Sendable () -> FigcraftEngine? = {
            FigcraftEngine.resolve(env: engineDirs.env, bundle: engineDirs.bundle, appSupport: engineDirs.appSupport,
                                   vendor: engineDirs.vendor, pin: pin)
        }
        self.figcraftPin = pin
        self.resolveEngine = resolve
        self.engineState = { FigcraftEngine.state(running: resolve(), appSupport: engineDirs.appSupport, pin: pin) }
        let signed = config.figcraftSignatureCheck ?? FigcraftInstaller.signedByTeam
        // a downloaded engine is checked again at each start (TOCTOU against the same user accepted, spec §4)
        let verify: @Sendable (FigcraftEngine) -> Bool = { e in
            guard let pin else { return false }
            return ["figcraft-server", "figcraft-cli"].allSatisfy { signed(e.dir.appendingPathComponent("bin/\($0)"), $0, pin.teamId) }
        }
        let figcraft = FigcraftServer(engine: resolve, state: engineState, verify: verify,
            dataDir: config.paths.root.appendingPathComponent("design/server"), runDir: config.paths.runDir,
            port: config.figcraftPort ?? 47900)   // FigcraftServer's default
        self.figcraft = figcraft
        self.design = DesignService(server: figcraft, root: config.paths.root,
                                    runDir: config.paths.runDir, idle: config.designIdle,
                                    timeoutCap: config.designTimeoutCap)
        self.engineInstaller = FigcraftInstaller(root: config.paths.root, pin: pin,
            fetch: config.figcraftFetch ?? AndroidDownload.fetch, signature: signed,
            busy: { [maintenance] in
                if await figcraft.isHeld { return true }
                return await maintenance.active != nil
            },
            swap: { op in
                guard let r = me.router else { throw ProtocolError(code: .unavailable, message: "daemon stopping") }
                try await r.swapEngine(op)
            })
        let ua = ["User-Agent": "Collie/\(config.version ?? "dev")"]
        let release = URL(string: "https://github.com/ysraelmoreno/collie/releases/latest/download/update.json")!
        let updateRoot = config.paths.root
        self.updates = UpdateChecker(root: updateRoot, installedVersion: config.version ?? "dev",
            manifestURL: config.updateManifestOverride ?? release,
            fetch: config.updateFetch ?? { url, to, limit, progress in
                try await AndroidDownload.fetch(url, to: to, limit: limit, headers: ua, progress: progress)
            },
            dmgCheck: config.updateDmgCheck ?? { CodeSignature.dmgNotarized($0, teamId: CodeSignature.team) },
            freeSpace: AndroidInstaller.free, maintenance: maintenance,
            enabled: { CollieSettings.load(updateRoot).updates?.auto ?? true })
        self.systems = DesignSystemService(design: design, root: config.paths.root)
        self.artifacts = ArtifactStore(root: config.paths.root)
        let plugins = PluginStore(root: config.paths.root); self.plugins = plugins
        self.pluginCatalog = PluginCatalogService(root: config.paths.root, store: plugins,
            collie: config.version.flatMap { $0.first?.isNumber == true ? $0 : nil } ?? "9999",
            onRecall: { _ in await me.router?.publishPlugins() })
        let workDir = config.paths.root.appendingPathComponent("work")
        let remoteEvents = RemoteEventBus(); self.remoteEvents = remoteEvents
        self.work = WorkStore(dir: workDir, namer: { w in await me.router?.archiveNames(w) ?? (nil, nil) }) { id in
            Task { await me.router?.workChanged(id) }
            remoteEvents.publish(.object(["t": .string("work"), "id": .string(id.uuidString.lowercased())]))   // re-read with work.get
        }
        self.chat = ChatLog(dir: workDir, name: "work-chat-\(config.workspaceId.uuidString.lowercased())")
        self.boards = LotBoards(lotsDir: config.paths.root.appendingPathComponent("lots"))
        self.herds = HerdStore(dir: config.paths.root.appendingPathComponent("herds"))
        self.fabState = FabState(dir: config.paths.root.appendingPathComponent("fab"), now: { Date() })
        self.comments = CommentStore(dir: config.paths.root.appendingPathComponent("comments"))
        self.assistant = WorkAssistant(model: config.localModel)
        let curatorDir = config.paths.root.appendingPathComponent("curator")
        let runners = config.curatorRunners ?? config.curatorRunner.map { [$0.info.provider: $0] }
            ?? [.claude: ClaudeCuratorRunner(root: config.paths.root, home: home, env: { await userEnv.current() }),
                // Minha chamada 1: limited trust in v1 (no native schema, a model that varies)
                .cursor: CursorCuratorRunner(root: config.paths.root, path: { await userEnv.current()["PATH"] ?? "" }, trust: .limited)]
        self.curator = Curator(dir: curatorDir, runners: runners, events: memory.events, installed: { p in
            BinaryLocator.locate(p.binary, env: await userEnv.current(), home: NSHomeDirectory()) != nil })
        // L3: one Collie-wide preference; a workspace's value (before) moves there once
        let settings = CollieSettings.load(root)
        let remoteDevices = RemoteDevices(dir: root.appendingPathComponent("remote")), remotePairing = RemotePairing()
        self.remoteDevices = remoteDevices; self.remotePairing = remotePairing
        let remoteAudit = RemoteAudit(dir: root.appendingPathComponent("remote")); self.remoteAudit = remoteAudit
        self.remote = RemoteGateway(allowLoopback: config.remoteAllowLoopback, deps: .init(
            devices: remoteDevices, pairing: remotePairing, macName: Self.computerName(), version: config.version ?? "dev", build: config.build ?? "dev",
            helloDeadline: config.remoteHelloDeadline, onClaim: { r in Task { await hub.emit(.remotePairing(r)) } },
            handle: { r, dev, via, address in
                await me.router?.remoteRequest(r, device: dev, via: via, address: address)
                    ?? Response(id: r.id, ok: false, error: ProtocolError(code: .daemonUnavailable, message: "daemon stopping"))
            }, events: remoteEvents, eventQueueBytes: config.remoteEventQueueBytes, hub: hub,
            audit: remoteAudit, limits: remoteLimits))
        self.language = Lang.resolve(.parse(settings.language))
        if config.setsProcessLanguage { L10n.set(language) }
        self.sandboxPref = settings.terminalSandbox
        self.googleFonts = settings.googleFonts ?? true
        self.commentsNotifyAgent = settings.commentsNotifyAgent ?? true
        if sandboxPref == nil, let w = workspace.terminalSandbox {
            sandboxPref = w
            var s = settings; s.terminalSandbox = w
            try? s.save(root)
        }
        self.ws.terminalSandbox = nil
        me.router = self
        #if COLLIE_INTERNAL
        if config.debug { Debug.shared.setOn(true); Task { await me.router?.debugStartSampler() } }   // #27 Debug Mode
        #endif
        Task {   // a leashed agent idle on a background shell is woken (`IdleWatch`); ends with the router
            while !Task.isCancelled {
                await WorkLoop.nap(IdleWatch.pollEvery)
                guard let router = me.router else { return }
                await router.idleWatchTick()
            }
        }
        let approvals = asks.approvalEvents
        Task { for await e in approvals { await me.router?.approvalChanged(e); await me.router?.remoteApproval(e) } }
        Task {   // remote API events, in order; terminal events also recompute the paddocks' statuses
            for await e in await hub.tapEvents() {
                await me.router?.remoteWorkspaceEvent(e)
                switch e {
                case .status, .exited, .spawned, .terminal, .removed: await me.router?.refreshPaddockStatuses()
                default: break
                }
            }
        }
        let chat = chat
        Task { await chat.setOnAppend { m in remoteEvents.publish(.object(["t": .string("chat"), "message": RemoteSurface.chat(m)])) } }
    }

    /// `ui.*` streams (admin only). nil: accepted, the connection is now a stream; otherwise the refusal.
    func stream(_ req: Request, peer: pid_t, conn: StreamConn) async -> Response? {
        do {
            try preflight(req)
            try await adminOnly(req, peer: peer)
            let ok = Response(id: req.id, ok: true, result: .object([:]))
            switch req.command {
            case "ui.attach":
                guard let id = UUID(uuidString: try need(req, "terminal")) else {
                    throw ProtocolError(code: .invalidArgs, message: "'terminal' must be a terminal id")
                }
                guard await hub.attach(id, conn, ok: ok) else {
                    throw ProtocolError(code: .notFound, message: "Terminal \(id) is not running")
                }
            case "ui.events": await hub.listen(conn, ok: ok)
            case "ui.host":
                await host.attach(conn, ok: ok) { [weak self] p, n, pl in await self?.pluginEmitted(panel: p, name: n, payload: pl) }
            case "ui.device":
                guard let id = UUID(uuidString: try need(req, "panel")),
                      let p = ws.panels.first(where: { $0.id == id && $0.pluginId == "device" }) else {
                    throw ProtocolError(code: .notFound, message: "No device panel '\(str(req, "panel") ?? "")'")
                }
                // de-2: `video: false` = the panel shows the simulator's IOSurface itself (CollieSimScreen.xpc): input only, no axe stream-video
                await devices.attach(panel: p, conn: conn, ok: ok, flowLog: flowLog(p.paddockId), video: req.args["video"] != .bool(false))
            case "ui.snapshot": return Response(id: req.id, ok: true, result: try await snapshot())
            case "ui.usage":
                let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
                let reports = await usage.reports()
                return Response(id: req.id, ok: true, result: try JSONDecoder().decode(JSONValue.self, from: enc.encode(reports)))
            default: throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(req.command)'")
            }
            return nil
        } catch let e as ProtocolError {
            return Response(id: req.id, ok: false, error: e)
        } catch {
            return Response(id: req.id, ok: false, error: ProtocolError(code: .internal, message: "\(error)"))
        }
    }

    private func snapshot() async throws -> JSONValue {
        var badges: [String: StatusBadge] = [:]
        let live = await hub.currentBadges
        for t in ws.terminals {   // records reloaded after a restart have no process: stopped
            let running = await registry.process(t.id)?.isRunning == true
            badges[t.id.uuidString] = running ? live[t.id] : .stopped
        }
        let snap = WorkspaceSnapshot(terminals: ws.terminals, connections: ws.connections, badges: badges, paddocks: ws.paddocks, panels: ws.panels, lots: ws.lots, build: config.build,
                                     plugins: await pluginManifests(), bays: ws.bays,
                                     bayWarnings: BayOrphanWarning.all(daemonRoot: config.paths.root))
        return try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(snap))
    }

    private func preflight(_ req: Request) throws(ProtocolError) {
        guard req.v == Protocol.version else {
            throw ProtocolError(code: .unsupportedVersion, message: "Unsupported protocol version \(req.v)")
        }
        guard Commands.spec(req.command) != nil else {
            throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(req.command)'")
        }
    }

    func adminOnly(_ req: Request, peer: pid_t) async throws(ProtocolError) {
        guard let t = req.token, constantTimeEqual(t, auth.adminToken) else {
            throw ProtocolError(code: .unauthorized, message: "Invalid admin token")
        }
        // agents can read admin.token too; refuse callers inside a terminal we spawned (each runs in its own session:
        // POSIX_SPAWN_SETSID, so the terminal's pid is its session id) or inside a daemon-run child (git hooks, usage
        // providers: agent-writable code). A peer we can't identify (pid unknown, gone before the check) is refused.
        // ponytail: closes the trivial paths (cat admin.token, unset COLLIE_TOKEN, background/double-fork), not same-uid
        // isolation: a process that leaves the session (setsid + double fork -> reparented to launchd) passes. Real
        // isolation needs agents under another uid/sandbox.
        let terminals = await registry.livePids()
        if insideManaged(peer, sessions: terminals, ancestors: terminals.union(BoundedProcess.livePids())) {
            throw ProtocolError(code: .unauthorized, message: "the admin token can't be used from inside a Collie terminal")
        }
    }

    /// `peer`: pid of the connecting process (0 = unknown).
    /// `queued`: Debug Mode's `router.wait`, begun when the request was read; it ends here, the first thing on the actor.
    func handle(_ req: Request, peer: pid_t = 0, queued: Debug.Handle? = nil) async -> Response {
        Debug.end(queued)
        // R4: the daemon's git for an open terminal's request runs under its profile (a forged id only narrows)
        let caller = req.terminalId.flatMap(UUID.init(uuidString:)).flatMap { id in ws.terminals.first { $0.id == id } }
        let profile = caller.flatMap { startedOpen($0) && sandboxed($0) ? SandboxLaunch.profileFile($0.id, root: config.paths.root) : nil }
        if let id = caller?.id { requestBegan(id) }
        defer { if let id = caller?.id { requestEnded(id) } }
        #if COLLIE_INTERNAL   // #27: the span names a terminal only once its token checks out (a forged id names no one)
        var named: String?
        if config.debug, let c = caller, let t = req.token, await auth.verify(terminal: c.id, token: t) { named = c.name }
        #else
        let named: String? = nil
        #endif
        return await Debug.command(req, terminal: named) {   // #27: one span per command (a no-op without Debug Mode)
            let resp = await GitRunner.$sandbox.withValue(profile) { await Self.$requestPeer.withValue(peer) { await route(req, peer: peer) } }
            return wrapOutput(req, resp, caller: caller)   // C2: a large read comes back as summary + ref (OutputWrap.swift)
        }
    }

    /// r5-7: the client pid of the request in flight (0: unknown), for what holds past the request's own reach (the
    /// Shepherd's `bay.land` hold, whose flow runs in a `Task` that inherits it).
    @TaskLocal static var requestPeer: pid_t = 0
    #if COLLIE_INTERNAL   // #27: Debug Mode's sampler (started in `init` only with `config.debug`; `debug.top` reads it on demand)
    lazy var debugSampler = DebugSampler(sources: .live(root: config.paths.root, terminals: { [weak self] in await self?.debugTerminalPids() ?? [:] }))
    #endif

    private func route(_ req: Request, peer: pid_t) async -> Response {
        do {
            if req.command == "harness.init" {   // i1: the owner's CLI writes the file itself; the daemon never does
                throw ProtocolError(code: .unauthorized, message: tr("harness init só no CLI do dono", "harness init only in the owner's CLI"))
            }
            try preflight(req)
            #if COLLIE_INTERNAL
            if req.command.hasPrefix("debug.") {   // #27: the user's alone, and absent unless the daemon runs Debug Mode
                return Response(id: req.id, ok: true, result: try await debugCommand(req, peer: peer))
            }
            #endif
            if req.command.hasPrefix("admin.") {
                try await adminOnly(req, peer: peer)
                return Response(id: req.id, ok: true, result: try await admin(req))
            }
            if req.command == "rules.get" || req.command == "rules.set" {   // the app's alone: an agent never edits its own rules
                try await adminOnly(req, peer: peer)
                return Response(id: req.id, ok: true, result: try await rulesCommand(req))
            }
            if req.command == "factory.bait.run" {   // i3: runs the repository's gate (agent-written text): the owner's alone, never a terminal
                try await adminOnly(req, peer: peer)
                return Response(id: req.id, ok: true, result: try await factoryBaitRun(req))
            }
            if req.command.hasPrefix("paddock.") {   // admin or terminal principal; rules per command
                return Response(id: req.id, ok: true, result: try await paddockCommand(req, peer: peer))
            }
            if req.command.hasPrefix("panel.") || req.command == "events" {   // same principal rules as paddock.*
                return Response(id: req.id, ok: true, result: try await panelCommand(req, peer: peer))
            }
            if req.command.hasPrefix("result.") {   // a terminal of the paddock that stored it (C1); rules in resultCommand
                return Response(id: req.id, ok: true, result: try await resultCommand(req, peer: peer))
            }
            if req.command.hasPrefix("state.") {   // the caller's active work's AgentState (M2), always on (D9)
                return Response(id: req.id, ok: true, result: try await stateCommand(req, peer: peer))
            }
            if req.command == "report" {   // a loop worker's report of its own attempt (M3), always on (D9)
                return Response(id: req.id, ok: true, result: try await reportCommand(req, peer: peer))
            }
            if req.command.hasPrefix("tokens.") || req.command == "token.usage" {   // reads: any terminal; clear/pause: the app's alone
                return Response(id: req.id, ok: true, result: try await tokensCommand(req, peer: peer))
            }
            if req.command.hasPrefix("memory.") {   // admin or terminal; admin-only ones checked in memoryCommand
                let out = try await memoryCommand(req, peer: peer)
                if !Self.memoryReads.contains(req.command) { await refreshSkills() }   // a procedure may have changed
                return Response(id: req.id, ok: true, result: out)
            }
            if req.command.hasPrefix("work.chat.") || req.command == "work.approvals" || req.command == "work.approve" || req.command == "work.approval.dismiss" {   // the app's alone
                try await adminOnly(req, peer: peer)
                return Response(id: req.id, ok: true, result: try await chatCommand(req))
            }
            if (req.command.hasPrefix("work.") && req.command != "work.hook") || req.command == "factory.doctor" || req.command == "harness.explain" || req.command.hasPrefix("factory.ratchet.") || req.command.hasPrefix("factory.bait.") || req.command == "factory.verify" {   // admin or terminal; reach rules in workCommand
                return Response(id: req.id, ok: true, result: try await workCommand(req, peer: peer))
            }
            if req.command.hasPrefix("lot.") {   // admin or terminal; reach rules in lotCommand
                return Response(id: req.id, ok: true, result: try await lotCommand(req, peer: peer))
            }
            if req.command.hasPrefix("comment.") {   // add/message/resolve: the app alone; reply: the addressee; rules in commentCommand
                return Response(id: req.id, ok: true, result: try await commentCommand(req, peer: peer))
            }
            if req.command == "model" {   // the app, or a terminal leashed to the target
                return Response(id: req.id, ok: true, result: try await modelCommand(req, peer: peer))
            }
            if req.command.hasPrefix("access.") {   // request/list: a terminal; grant/deny/revoke: the app alone
                return Response(id: req.id, ok: true, result: try await accessCommand(req, peer: peer))
            }
            if req.command.hasPrefix("design.engine.") {   // the app's alone; before the design plug-in's commands
                return Response(id: req.id, ok: true, result: try await designEngineCommand(req, peer: peer))
            }
            if req.command.hasPrefix("app.update.") {   // the app's alone; before the paddock apps' `app.*` and the plug-ins
                return Response(id: req.id, ok: true, result: try await updateCommand(req, peer: peer))
            }
            if req.command.hasPrefix("android.") {   // the app's alone
                return Response(id: req.id, ok: true, result: try await androidCommand(req, peer: peer))
            }
            if req.command.hasPrefix("agents.") {   // the app's alone
                return Response(id: req.id, ok: true, result: try await agentsCommand(req, peer: peer))
            }
            if req.command.hasPrefix("font.") {   // add/list: admin or terminal; remove: the app's
                return Response(id: req.id, ok: true, result: try await fontCommand(req, peer: peer))
            }
            if req.command.hasPrefix("herd.") {   // admin or Shepherd; app-only ones checked in herdCommand
                return Response(id: req.id, ok: true, result: try await herdCommand(req, peer: peer))
            }
            if req.command.hasPrefix("item.") {
                return Response(id: req.id, ok: true, result: try await fabItemCommand(req, peer: peer))
            }
            if req.command.hasPrefix("fab.") {   // admin or Shepherd; app-only ones checked in fabCommand
                return Response(id: req.id, ok: true, result: try await fabCommand(req, peer: peer))
            }
            if req.command.hasPrefix("plugin."), req.command != "plugin.hook" {   // install/uninstall/enable/disable: admin only; list/specs: terminals too
                return Response(id: req.id, ok: true, result: try await pluginAdminCommand(req, peer: peer))
            }
            if req.command == "terminal.chat" || req.command == "terminal.chat.list" {   // the app reads a Claude terminal's conversation (chat panel, slice 1)
                return Response(id: req.id, ok: true, result: try await terminalChatCommand(req, peer: peer))
            }
            if req.command.hasPrefix("card.") {   // cd2-1: a terminal's own cards; the user (admin) sees and closes all
                return Response(id: req.id, ok: true, result: try await cardCommand(req, peer: peer))
            }
            if req.command.hasPrefix("app.") {   // list/attach: admin or terminal; approve: admin only
                return Response(id: req.id, ok: true, result: try await appCommand(req, peer: peer))
            }
            if req.command == "device.run" {   // d6: the plan executor; reach as the device commands
                return Response(id: req.id, ok: true, result: try await deviceRunCommand(req, peer: peer))
            }
            if req.command == "device.flow" {   // on: the user only; off/status: a terminal of the paddock too
                return Response(id: req.id, ok: true, result: try await deviceFlowCommand(req, peer: peer))
            }
            if let (plugin, spec) = PluginRegistry.command(req.command) {   // admin or terminal; reach rules in resolvePanel
                let http = plugin.source == .builtIn ? nil : try await appHTTPCommand(req, plugin: plugin, peer: peer)
                let result = if let http { http }
                    else if plugin.id == "design" { try await designCommand(req, peer: peer) }
                    else if plugin.id == "artifacts" { try await artifactCommand(req, peer: peer) }
                    else if plugin.id == "network" { try await networkCommand(req, peer: peer) }
                    else if plugin.runsInDaemon { try await deviceCommand(req, peer: peer) }
                    else { try await pluginCommand(req, plugin: plugin, spec: spec, peer: peer) }
                // R6: an external plug-in's file comes only from its own plugins-out dir, for every caller (and --out)
                let vetted = plugin.source != .builtIn && spec.outputFile ? try vetPluginOutput(result, plugin: plugin.id) : result
                return Response(id: req.id, ok: true, result: await handedOver(vetted, for: req))
            }
            guard let idStr = req.terminalId, let tid = UUID(uuidString: idStr), let t = req.token,
                  await auth.verify(terminal: tid, token: t) else {
                throw ProtocolError(code: .unauthorized, message: "Invalid terminal credentials")
            }
            switch req.command {
            case "list": return Response(id: req.id, ok: true, result: await list(from: tid, all: flag(req, "all")))
            case "open":   // the sandbox's `open` shim (R4): URLs and installed apps only, opened outside the sandbox
                let home = config.sandboxHome ?? URL(fileURLWithPath: NSHomeDirectory())
                try await config.opener(try OpenCommand.arguments(target: str(req, "target"), app: str(req, "app"), cwd: req.cwd, home: home))
                return Response(id: req.id, ok: true, result: .object([:]))
            case "ask":
                let t = try ConnectionGraph.resolve(name: try need(req, "target"), from: tid, in: ws)
                guard await registry.process(t.id)?.isRunning == true else {   // also covers records reloaded after restart
                    throw ProtocolError(code: .notRunning, message: "Terminal '\(t.name)' is not running")
                }
                let envelope = try await askEnvelopePrompt(req, from: tid)   // nil: a plain ask, its `prompt` exactly as today
                let prompt = try envelope ?? need(req, "prompt"), raw = flag(req, "raw"), timeout = Duration.seconds(try num(req, "timeout", min: asks.limits.minTimeoutSeconds, max: 86_400) ?? 1800)
                if let e = ClaudeModel.slashRefusal(prompt, target: t) { throw e }   // DX backlog 20: no turn, no reply
                let gate = try askGate(req, target: t)
                if let gate { try await gate.refuseIfGreen(run: askCheckRunner(for: t)) }   // C2: before anything is sent
                if flag(req, "no-wait") { return Response(id: req.id, ok: true, result: await askNoWait(from: tid, to: t, prompt: prompt, raw: raw, timeout: timeout, gate: gate, framed: envelope != nil)) }
                let busy = await targetBusy(t.id)
                let r: AskResult
                if let gate {
                    fieldCheckBegin(t.id)
                    defer { fieldCheckEnd(t.id) }
                    var g = try await asks.askGated(from: tid, to: t.id, prompt: prompt, raw: raw, timeout: timeout, gate: gate, run: askCheckRunner(for: t))
                    g.check = await fieldAfterCheck(t.id, g.check)   // F5: a passing check lands the field, after the ask
                    r = g
                }
                else { r = try await asks.ask(from: tid, to: t.id, prompt: prompt, raw: raw, timeout: timeout) }
                if let c = r.check, c.status == .failed {
                    throw ProtocolError(code: .conflict, message: tr("\(c.failure). Fim da saída:\n\(c.tail)", "\(c.failure). End of output:\n\(c.tail)"))
                }
                var o: [String: JSONValue] = ["output": .string(envelope == nil ? r.output : framedAskReply(r.output, helper: t.name)), "source": .string(r.source.rawValue), "truncated": .bool(r.truncated),
                                              "targetBusy": .bool(busy)]
                if let c = r.check { o["check"] = c.json }
                if envelope != nil { o["envelope"] = .bool(true) }   // only an envelope ask's reply is bounded (`wrapOutput`)
                return Response(id: req.id, ok: true, result: .object(o))
            case "ask.result":   // the asker's own asks only: another terminal's id is notFound
                guard let id = str(req, "id") else { return Response(id: req.id, ok: true, result: .array(await inbox.recent(from: tid).map(AskInbox.json))) }
                guard let e = await inbox.markRead(id: id, from: tid) else { throw ProtocolError(code: .notFound, message: "No ask '\(id)'") }
                if e.status != .pending { askNotices.removeValue(forKey: id)?.cancel() }   // read: the notice would only cost a turn
                return Response(id: req.id, ok: true, result: AskInbox.json(e))
            case "reply":
                try await asks.reply(terminal: tid, message: try need(req, "message"))
                return Response(id: req.id, ok: true, result: .object([:]))
            case "check":
                let t = try ConnectionGraph.resolve(name: try need(req, "target"), from: tid, in: ws)
                let model: [String: JSONValue] = t.model.map { ["model": .string($0)] } ?? [:]
                if flag(req, "screen") { return Response(id: req.id, ok: true, result: .object(model.merging(["output": .string(try await screen(t))]) { $1 })) }
                let n = Int(try num(req, "lines", max: 1_000_000) ?? 200)
                if let text = try await claudeCheck(t, lines: n, since: str(req, "since")) {   // Claude: its transcript, never the screen
                    return Response(id: req.id, ok: true, result: .object(model.merging(["output": .string(text), "truncated": .bool(false)]) { $1 }))
                }
                let s = await checkTail(t.id, lines: n)
                return Response(id: req.id, ok: true, result: .object(model.merging(["output": .string(s.text), "truncated": .bool(s.truncated)]) { $1 }))
            case "diagnose":   // same reach as `check`: an agent you are leashed to
                let t = try ConnectionGraph.resolve(name: try need(req, "target"), from: tid, in: ws)
                let n = Int(try num(req, "lines", max: 1_000) ?? 30)
                return Response(id: req.id, ok: true, result: .object(["output": .string(await diagnosis(t, from: tid, screenLines: n, rules: flag(req, "rules")))]))
            case "wait":
                let t = try ConnectionGraph.resolve(name: try need(req, "target"), from: tid, in: ws)
                return Response(id: req.id, ok: true, result: try await waitTurn(t, from: tid, timeout: .seconds(try num(req, "timeout", min: asks.limits.minTimeoutSeconds, max: 86_400) ?? 1800)))
            case "turn.completed":
                if let id = str(req, "session") { await noteAgentSession(tid, id: id) }
                if let tr = str(req, "transcript") {
                    conversationTurnEnded(tid, transcript: tr)   // restarts the idle capture
                    Task { await captureTokens(tid, transcript: tr, session: str(req, "session")) }   // queued: the hook never waits on the read
                }
                // `continued`: Claude goes on because a Stop hook blocked; the turn the ask waits for has not ended
                let continued = flag(req, "continued"), capture = flag(req, "capture") && !continued
                // a capture Stop holds the queue first: the ask it completes must not let the next one be typed before the decision
                let hold = capture ? await asks.holdForCapture(tid) : nil
                if continued {
                    await asks.turnContinued(terminal: tid)
                    Debug.mark("session.turnContinued", ["terminal": tid.uuidString])
                    await captureContinued(tid)
                } else {
                    await claudeHook(tid, transcript: str(req, "transcript"), .stop)
                    if let m = str(req, "message") { lastTurn[tid] = String(m.suffix(500)); await memory.noteTurnCitations(tid, message: m) }
                    let asker = await asks.turnCompleted(terminal: tid, message: str(req, "message"))
                    turnEnds[tid, default: 0] += 1; counters.turnEnded(tid)
                    Debug.mark("session.turnEnd", ["terminal": tid.uuidString, "capture": String(capture), "asked": String(asker != nil)])
                    Task { await rotationAdvice(tid) }   // S6: Codex's count advice (advice only); Claude and Cursor return at once
                    noticeTurnEnded(tid, message: str(req, "message"), askedBy: asker)
                    Task { await fieldTurnEnded(tid) }   // F5: ready, or the rebase it owed
                }
                guard capture else {
                    Task { await workTurnEnded(tid) }   // git runs detached: never delays or fails the hook
                    return Response(id: req.id, ok: true, result: .object([:]))
                }
                // Claude's Stop may ask once per chunk: the turn's commits count, so git first (at most 3 s, then it goes on detached)
                let (done, finish) = AsyncStream<Void>.makeStream()
                Task { await workTurnEnded(tid); finish.finish() }
                Task { try? await Task.sleep(for: .seconds(3)); finish.finish() }
                await Debug.span("session.turnGitWait", ["terminal": tid.uuidString]) { for await _ in done {} }
                let ask = await Debug.span("session.stopAsk", ["terminal": tid.uuidString]) { await stopAsk(tid) }
                if let hold { if ask == nil { await asks.releaseCapture(tid, hold) } else { await asks.captureBlocked(tid, hold) } }
                // M5.5: never in the same Stop as the memory ask; shown to the user (systemMessage), it costs the agent no turn
                if ask == nil, let advice = await contextAdvice(tid, transcript: str(req, "transcript"), memoryAsked: false) {
                    return Response(id: req.id, ok: true, result: .object(["advice": .string(advice)]))
                }
                return Response(id: req.id, ok: true, result: .object(ask.map { ["ask": .string($0)] } ?? [:]))
            case "work.hook":
                if str(req, "hook") == "tool" { toolCalled(tid); counters.toolCalled(tid) }   // M3d.1: a turn beyond any wait the terminal has open
                // FIX-F P9: the model Claude names in the payload, so the metrics of the commands that follow carry it
                if let m = HookPayload.claudeModel(stdinJSON: Data((str(req, "payload") ?? "").utf8)) { await noteModel(tid, m) }
                if str(req, "hook") == "notification", let m = HookPayload.claudePermissionMessage(stdinJSON: Data((str(req, "payload") ?? "").utf8)) {
                    await asks.hookPermission(tid, message: String(m.prefix(500)))
                }
                await workHook(req, from: tid)
                return Response(id: req.id, ok: true, result: .object([:]))
            case "plugin.hook":
                return Response(id: req.id, ok: true, result: await pluginHook(req, from: tid))
            case "guard.hook":
                return Response(id: req.id, ok: true, result: await harnessHook(req, from: tid))
            case "harness.git":
                return Response(id: req.id, ok: true, result: try await harnessGit(req, from: tid))
            case "harness.doctor":
                return Response(id: req.id, ok: true, result: await harnessDoctor(from: tid))
            case "harness.check":
                return Response(id: req.id, ok: true, result: try await harnessCheck(req, from: tid))
            default:
                guard Commands.spec(req.command)?.shepherdOnly == true else {
                    throw ProtocolError(code: .internal, message: "'\(req.command)' not implemented yet")
                }
                return Response(id: req.id, ok: true, result: try await shepherd(req, from: tid))
            }
        } catch let e as ProtocolError {
            return Response(id: req.id, ok: false, error: e)
        } catch {
            return Response(id: req.id, ok: false, error: ProtocolError(code: .internal, message: "\(error)"))
        }
    }

    /// `ask --no-wait`: the same ask, detached; its reply is kept in the inbox and typed into the asker once it is idle
    /// (claude/codex/cursor only: a shell would run it).
    private func askNoWait(from: UUID, to t: TerminalRecord, prompt: String, raw: Bool, timeout: Duration, gate: AskGate? = nil, framed: Bool = false) async -> JSONValue {
        let busy = await targetBusy(t.id)
        let id = await inbox.open(from: from, target: t.name, targetBusy: busy, envelope: framed)
        let asks = asks, inbox = inbox, target = t.id
        let typed = ws.terminals.first { $0.id == from }.map { Self.isAgent($0) } ?? false
        let run = gate == nil ? nil : askCheckRunner(for: t)
        askNotices[id] = Task {
            var r: Result<AskResult, ProtocolError>
            let delivered: @Sendable () -> Void = { Task { await inbox.delivered(id: id) } }
            do throws(ProtocolError) {
                if let gate, let run {
                    await self.fieldCheckBegin(target)
                    let res: Result<AskResult, ProtocolError>
                    do throws(ProtocolError) { res = .success(try await asks.askGated(from: from, to: target, prompt: prompt, raw: raw, timeout: timeout, gate: gate, run: run,
                                                                detached: true, askId: id, onDelivered: delivered)) }
                    catch { res = .failure(error) }
                    await self.fieldCheckEnd(target)
                    var g = try res.get()
                    g.check = await self.fieldAfterCheck(target, g.check)
                    r = .success(g)
                } else {
                    r = .success(try await asks.ask(from: from, to: target, prompt: prompt, raw: raw, timeout: timeout, detached: true, askId: id, onDelivered: delivered))
                }
            } catch { r = .failure(error) }
            // phase 2: an envelope ask's reply is the helper's, named and unverified (the plain ask's is untouched)
            if framed, case .success(var ok) = r { ok.output = self.framedAskReply(ok.output, helper: t.name); r = .success(ok) }
            // C1: out of tries is the ask's failure, its output's tail kept in `check`
            let check = (try? r.get())?.check
            if let c = check, c.status == .failed { r = .failure(ProtocolError(code: .conflict, message: c.failure)) }
            // nil: the asker was removed meanwhile — nothing to type
            // an approval prompt on the asker holds the reply until it is resolved; after 30 min it stays only in the inbox
            defer { Task { await self.noticeDone(id) } }
            guard let e = await inbox.close(id: id, r, check: check), typed, e.readAt == nil, !Task.isCancelled else { return }
            try? await asks.inject(to: from, prompt: AskInbox.message(e), hold: .seconds(1800), afterQuiet: true)
        }
        return .object(["askId": .string(id), "target": .string(t.name), "targetBusy": .bool(busy)])
    }

    private func noticeDone(_ id: String) { askNotices[id] = nil }

    /// C1: `ask --check`'s gate: nil without `--check`. The check runs in the target's own folder.
    private func askGate(_ req: Request, target t: TerminalRecord) throws(ProtocolError) -> AskGate? {
        guard let command = str(req, "check"), !command.isEmpty else {
            guard str(req, "spec") == nil, req.args["tries"] == nil, req.args["check-timeout"] == nil, !flag(req, "green-ok") else {
                throw ProtocolError(code: .invalidArgs, message: "--spec, --tries, --check-timeout and --green-ok need --check")
            }
            return nil
        }
        var g = AskGate(command: command, spec: str(req, "spec"), tries: Int(try num(req, "tries", max: 10) ?? 3),
                        checkTimeout: .seconds(try num(req, "check-timeout", max: 3600) ?? 600), dir: URL(fileURLWithPath: t.cwd),
                        greenOk: flag(req, "green-ok"))
        if let f = t.field { let dir = URL(fileURLWithPath: f.path), id = t.id; g.dirty = { await self.fieldJudge(id, dir) } }   // F5, answer 4
        return g
    }

    /// C1: the judge: the loop's own `runCheck`, under the target's sandbox profile and `checkEnv` (no COLLIE_*). A sandboxed
    /// target whose profile is gone runs nothing: the check never runs unsandboxed.
    func askCheckRunner(for t: TerminalRecord) -> AskCheckRun {
        let sandboxed = sandboxed(t), root = config.paths.root, home = config.sandboxHome, shell = config.shell
        let profile = sandboxed ? SandboxLaunch.profileFile(t.id, root: root) : nil
        let id = t.id
        return { [self] (command: String, dir: URL, timeout: Duration) async throws(ProtocolError) -> ProcessResult in
            if let profile, !FileManager.default.fileExists(atPath: profile.path) {
                throw ProtocolError(code: .unavailable, message: "the target's sandbox profile is gone; the check does not run unsandboxed")
            }
            let env = RouterLoopHost.checkEnv(await loopUserEnv(), sandbox: home.flatMap { h in sandboxed ? (id, root, shell, h) : nil })
            return try await RouterLoopHost.runCheck(command, in: dir, profile: profile, env: env, timeout: timeout)
        }
    }

    /// The target is in a turn (its badge `working`, or an ask, capture or Claude turn holds it): a prompt waits in its queue.
    func targetBusy(_ id: UUID) async -> Bool {
        if await hub.currentBadges[id] == .working { return true }
        return await asks.commandState(id)?.busy ?? false
    }

    /// `check`: the last `lines` lines of the terminal's output, its noise out (P3). FIX-F P13: read off the rendered grid
    /// (the daemon's `transcriptRenderer`, at the terminal's size) when there is one, so redraws keep their words; else
    /// `CheckText` reads the stream. FIX-H P29: the grid holds the history on the alternate screen too, the stream is not
    /// read for it. `truncated` when older output was evicted and all that is left fits.
    func checkTail(_ id: UUID, lines: Int) async -> (text: String, truncated: Bool) {
        guard let snap = await registry.scrollback(id)?.snapshot() else { return ("", false) }
        let size = await registry.process(id)?.size ?? (120, 40)
        return Self.checkTail(snap.data, evicted: snap.truncated, lines: lines, rendered: config.transcriptRenderer?(snap.data, size.cols, size.rows))
    }
    static func checkTail(_ raw: Data, evicted: Bool, lines: Int, rendered: [String]? = nil) -> (text: String, truncated: Bool) {
        let all = rendered.map(CheckText.clean) ?? CheckText.lines(raw), n = max(0, lines)
        return (all.suffix(n).joined(separator: "\n"), evicted && all.count <= n)
    }

    /// `diagnose`: the facts that say why `t` looks busy or stuck, in one text: badge and since when, the ask coordinator's
    /// state, the asks `from` sent it, the rules it got (size; the text with `rules`) and the end of its screen.
    func diagnosis(_ t: TerminalRecord, from: UUID, screenLines: Int, rules: Bool) async -> String {
        var out = ["terminal: \(t.name), \(t.preset)\(t.model.map { ", model \($0)" } ?? ""), cwd \(t.cwd)"]
        let badge = await hub.currentBadges[t.id], since = await hub.since(t.id)
        out.append("badge: \((badge ?? .stopped).rawValue) for \(Int(Date().timeIntervalSince(since))) s")
        out += await asks.diagnosis(t.id)
        let mine = await inbox.recent(from: from).filter { $0.target == t.name }
        out.append("asks you sent it: \(mine.count)")
        for e in mine.suffix(8) {
            func secs(_ d: Date?) -> String { d.map { "\(Int($0.timeIntervalSince(e.askedAt))) s" } ?? "-" }
            out.append("  \(e.id) \(e.status.rawValue), via \(e.source.map { "\($0)" } ?? "-"), delivered after \(secs(e.deliveredAt)), closed after \(secs(e.completedAt))")
        }
        let r = rulesText(t)
        out.append("rules: \(r.utf8.count) B, \(r.split(separator: "\n", omittingEmptySubsequences: false).count) lines" + (r.isEmpty ? " (none)" : ""))
        if rules, !r.isEmpty { out.append(r) }
        let shown = ((try? await screen(t)) ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            .filter { !$0.allSatisfy { $0 == " " } }.suffix(max(0, screenLines))
        out.append("screen (last \(shown.count) non-empty lines):")
        out += shown
        return out.joined(separator: "\n")
    }

    /// `check --screen`: the terminal's screen as drawn now (its output replayed into an emulator of its size).
    func screen(_ t: TerminalRecord) async throws(ProtocolError) -> String {
        guard let render = config.screenRenderer else {
            throw ProtocolError(code: .unavailable, message: "This daemon can't render screens; use `collie check` without --screen")
        }
        let p = await registry.process(t.id), sb = await registry.scrollback(t.id)
        let size = p?.size ?? (120, 40)
        return render(sb?.snapshot().data ?? Data(), size.cols, size.rows)
    }

    /// `wait`: an idle agent answers at once with its last turn; a working one when its turn ends (Stop hook), or when its
    /// badge leaves `working` (hookless agents, an approval prompt).
    /// While it waits, `from -> t` is an edge of the asks' deadlock graph (a crossed blocking ask or wait is refused).
    private func waitTurn(_ t: TerminalRecord, from: UUID, timeout: Duration) async throws(ProtocolError) -> JSONValue {
        func reply(idle: Bool, _ badge: StatusBadge?) -> JSONValue {
            var o: [String: JSONValue] = ["idle": .bool(idle), "badge": .string((badge ?? .stopped).rawValue)]
            if let m = lastTurn[t.id] { o["message"] = .string(m) }
            return .object(o)
        }
        let ends = turnEnds[t.id] ?? 0, deadline = ContinuousClock.now + timeout
        // A3: a Cursor whose prompt is queued or not yet confirmed is not idle, whatever its badge says
        if let b = await hub.currentBadges[t.id], b != .working, !(await asks.cursorUnsent(t.id)) { return reply(idle: true, b) }
        let edge = try await asks.beginWait(from: from, to: t.id)
        var done: JSONValue?
        // ponytail: 200 ms polling of the turn count and the hub's badge (itself polled 4/s)
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { break }
            let b = await hub.currentBadges[t.id]
            let unsent = await asks.cursorUnsent(t.id)
            if (turnEnds[t.id] ?? 0) != ends || (b != .working && !unsent) { done = reply(idle: false, b); break }
        }
        await asks.endWait(edge)
        if let done { return done }
        throw ProtocolError(code: .timeout, message: "'\(t.name)' is still working after \(timeout.components.seconds)s")
    }

    /// DX backlog 3: a leashed agent ended a turn that wasn't the answer to its Shepherd's own ask: the Shepherd is told,
    /// once it is idle, one line per agent (`collie check` for the rest).
    private func noticeTurnEnded(_ tid: UUID, message: String?, askedBy asker: UUID?) {
        guard let me = ws.terminals.first(where: { $0.id == tid }), !me.isShepherd else { return }
        let flat = (message ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let summary = flat.isEmpty ? "(no message)" : flat.count <= 200 ? flat : String(flat.prefix(200)) + "…"
        let line = "[collie] \(me.name) ended its turn: \(summary) (collie check \(me.name))"
        for s in ConnectionGraph.reachable(from: tid, in: ws)
        where s.isShepherd && s.id != asker && Self.isAgent(s) {
            turnNotices[s.id, default: []].append(line)
            if turnNotices[s.id]?.count == 1 { Task { await flushTurnNotices(s.id) } }
        }
    }

    /// One look at every leashed Claude agent (summoned, no custom command): the footer's background shells, and whether
    /// it is in a turn. What `IdleWatch` answers is typed to the agent (once it is quiet) or told to its Shepherd.
    func idleWatchTick() async {
        if stopping { return }
        var seen: [IdleWatch.Seen] = []
        for t in ws.terminals where t.summonedBy != nil && t.preset == .claude && t.command == nil {
            guard let shells = await asks.backgroundShells(t.id) else { continue }
            seen.append(.init(id: t.id, working: await targetBusy(t.id), shells: shells,
                              inLoop: loopTerminalIds.contains(t.id) || loopReviewers.contains(t.id)))
        }
        for action in idleWatch.tick(now: .now, agents: seen) {
            switch action {
            case .nudgeDone(let id): try? await asks.inject(to: id, prompt: WorkLoop.shellDonePrompt, afterQuiet: true)
            case .nudgeStuck(let id): try? await asks.inject(to: id, prompt: IdleWatch.stuckPrompt, afterQuiet: true)
            case .tellShepherd(let id, let minutes):
                guard let me = ws.terminals.first(where: { $0.id == id }), let boss = me.summonedBy else { continue }
                turnNotices[boss, default: []].append(IdleWatch.shepherdLine(name: me.name, minutes: minutes))
                if turnNotices[boss]?.count == 1 { Task { await flushTurnNotices(boss) } }
            }
        }
    }

    /// Waits for the Shepherd to stop working (notices arriving meanwhile join the block), then types them.
    private func flushTurnNotices(_ shepherd: UUID) async {
        while await hub.currentBadges[shepherd] == .working { try? await Task.sleep(for: .milliseconds(500)) }
        guard let lines = turnNotices.removeValue(forKey: shepherd), !lines.isEmpty else { return }
        try? await asks.inject(to: shepherd, prompt: lines.joined(separator: "\n"), hold: .seconds(1800), afterQuiet: true)
    }

    /// `all`: also the caller's paddock's other (sandboxed) terminals, unreachable, with what to do about them.
    func list(from id: UUID, all: Bool = false) async -> JSONValue {
        let reach = ConnectionGraph.reachable(from: id, in: ws)
        let paddock = ws.terminals.first { $0.id == id }?.paddockId
        let others = !all ? [] : ws.terminals.filter { t in
            t.id != id && t.sandbox == .sandboxed && t.paddockId == paddock && !reach.contains { $0.id == t.id }
        }
        var out: [JSONValue] = []
        for t in reach + others {
            let running = await registry.process(t.id)?.isRunning ?? false
            var o: [String: JSONValue] = ["name": .string(t.name), "preset": .string(t.preset.rawValue),
                                          "running": .bool(running), "isShepherd": .bool(t.isShepherd)]
            if let m = t.model { o["model"] = .string(m) }
            if let a = t.bayId.flatMap({ id in ws.bays.first { $0.id == id } }) { o["bay"] = .string(a.name) }
            if all {
                let reachable = reach.contains { $0.id == t.id }
                o["reachable"] = .bool(reachable)
                if !reachable { o["hint"] = .string(ConnectionGraph.leashHint(t.name, for: id, in: ws)) }
            }
            out.append(.object(o))
        }
        return .array(out)
    }

    func str(_ r: Request, _ k: String) -> String? {
        if case .string(let s)? = r.args[k] { return s } else { return nil }
    }
    func need(_ r: Request, _ k: String) throws(ProtocolError) -> String {
        guard let v = str(r, k), !v.isEmpty else { throw ProtocolError(code: .invalidArgs, message: "Missing argument '\(k)'") }
        return v
    }
    /// Number or numeric string in 1...max; nil when absent. The bound keeps Duration/Int conversions from trapping.
    func num(_ r: Request, _ k: String, min: Double = 1, max: Double) throws(ProtocolError) -> Double? {
        let v: Double?
        switch r.args[k] {
        case nil, .null?: return nil
        case .number(let n)?: v = n
        case .string(let s)?: v = Double(s)
        default: v = nil
        }
        guard let v, v >= min, v <= max else {
            let low = min == min.rounded() ? String(Int(min)) : String(min)
            throw ProtocolError(code: .invalidArgs, message: "'\(k)' must be a number between \(low) and \(Int(max))")
        }
        return v
    }
    func flag(_ r: Request, _ k: String) -> Bool {
        switch r.args[k] { case .bool(let b)?: return b; case .string(let s)?: return s == "true"; default: return false }
    }
    func lookup(_ name: String) throws(ProtocolError) -> TerminalRecord? {
        let hits = ws.terminals.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard hits.count <= 1 else { throw ProtocolError(code: .ambiguous, message: "Multiple terminals named '\(name)'") }
        return hits.first
    }
    func find(_ name: String) throws(ProtocolError) -> TerminalRecord {
        guard let t = try lookup(name) else { throw ProtocolError(code: .notFound, message: "Terminal '\(name)' not found") }
        return t
    }
    /// Forgets a launch: fails its asks, terminates it, drops its credentials, spill and hook file.
    private func discard(_ id: UUID) async {
        await asks.detach(id)
        await hub.untrack(id)
        await registry.remove(id)
        await auth.revoke(id)
        AgentLaunch.removeHooks(for: id, in: hooksDir)
        pluginTurn.drop(id); harnessEvidence.drop(id); harnessTurnStart[id] = nil; counters.reset(terminal: id)
        await memory.endSession(id)
        await design.callerGone(id.uuidString)
        await jobsGone(terminal: id)
    }
    func persist() async throws { bayHomes.set(ws); try await store.save(ws) }
    /// Claims `name` for the duration of a launch; the caller releases it (`launching.remove`) with `defer`.
    /// Terminals and panels share one namespace: a panel's name is refused too.
    func reserve(_ name: String) throws(ProtocolError) {
        if let p = ws.panels.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            throw ProtocolError(code: .invalidArgs, message: "'\(name)' \(ErrorTag.isNameOfPanel) '\(p.name)'")
        }
        guard launching.insert(name.lowercased()).inserted else {
            throw ProtocolError(code: .invalidArgs, message: "terminal '\(name)' is \(ErrorTag.alreadyLaunching)")
        }
    }

    private func admin(_ r: Request) async throws -> JSONValue {
        func need(_ k: String) throws(ProtocolError) -> String { try self.need(r, k) }
        switch r.command {
        case "admin.spawn":
            let name = try need("name")
            try reserve(name); defer { launching.remove(name.lowercased()) }
            let preset = try Preset.parse(try need("preset"))
            // w2-1: `--bay`: the bay's worktree, its paddock, the strict profile (`lanePaddock`); marked summoning
            let bayPick = try adminBayWanted(r)
            defer { if let a = bayPick?.bay { Self.unmark(&baySummoning, a.id) } }
            var fl: Paddock? = bayPick?.paddock
            if bayPick == nil, let f = str(r, "paddock") { fl = try findPaddock(f) }   // w2-7: with --bay, only a disambiguator
            let sandbox: TerminalSandbox   // the only path to a free terminal: the user, in the app
            switch r.args["sandbox"] {
            case nil, .string("sandboxed")?: sandbox = .sandboxed
            case .string("free")?: sandbox = .free
            default: throw ProtocolError(code: .invalidArgs, message: "sandbox must be sandboxed or free")
            }
            // same name: a dead record is relaunched in place (keeps id + connections); a live one is refused
            let old = try lookup(name)
            if let old {
                if await registry.process(old.id)?.isRunning == true {
                    throw ProtocolError(code: .invalidArgs, message: "terminal '\(old.name)' is already running")
                }
                await discard(old.id)
            }
            var cwd = str(r, "cwd") ?? fl?.path ?? r.cwd ?? NSHomeDirectory()
            var root = ProjectRoot.resolve(cwd: cwd, paddock: fl, home: sandboxHomeDir).path
            if let pick = bayPick {   // vetted as a lane, as `summon --bay`: its own project root
                cwd = try Self.vetLane(URL(fileURLWithPath: pick.bay.path), paddock: pick.paddock).path
                guard ProjectRoot.resolve(cwd: cwd, paddock: nil, home: sandboxHomeDir).path == cwd else {
                    throw ProtocolError(code: .unavailable, message: "bay \(cwd) is not its own project root")
                }
                root = cwd
            }
            var rec = TerminalRecord(id: old?.id ?? UUID(), name: name, preset: preset, command: str(r, "command"),
                                     cwd: cwd, isShepherd: flag(r, "shepherd"), paddockId: fl?.id,
                                     sandbox: sandbox, projectRoot: root)
            rec.bayId = bayPick?.bay.id
            if let b = rulesInherit(r) { rec.rulesInheritProject = b ? nil : false }
            let rulesText = str(r, "rules") ?? ""
            guard rulesText.utf8.count <= Self.rulesInputLimit else {
                throw ProtocolError(code: .invalidArgs, message: "rules over \(Self.rulesInputLimit / 1024) KiB")
            }
            try? rulesStore.write(rulesText, to: rulesStore.terminalFile(rec.id))   // "" removes a dead record's old file
            try? rulesStore.write("", to: rulesStore.contextFile(rec.id))
            // M2: relaunched free in place: the old record's leashes and lot go before the free process exists (nothing
            // reaches a free terminal, not even during the launch's awaits); a launch that fails puts them back
            var dropped: [Connection] = [], lot: UUID?
            if sandbox == .free, let old {
                dropped = ws.connections.filter { $0.a == old.id || $0.b == old.id }
                for c in dropped { try await unlink(c.a, c.b) }
                lot = ws.lot(of: old.id)?.id
                if lot != nil { try await place([old.id], in: nil) }
            }
            var result: [String: JSONValue]
            do { result = try await launch(rec) } catch {
                for c in dropped { try? await link(c.a, c.b) }
                if let lot, let old { try? await place([old.id], in: lot) }
                throw error
            }
            try await ensurePaddock(of: rec)
            // ask-5: the first task, as `summon` types it; the terminal exists either way, so report, don't fail
            if let p = str(r, "prompt"), !p.isEmpty {
                do { try await asks.inject(to: rec.id, prompt: p) } catch {
                    result["promptError"] = .string("\(error.code.rawValue): \(error.message)")
                }
            }
            return .object(result)
        case "admin.restart":
            let t = try find(try need("name"))
            try reserve(t.name); defer { launching.remove(t.name.lowercased()) }
            if await registry.process(t.id)?.isRunning == true {
                throw ProtocolError(code: .invalidArgs, message: "terminal '\(t.name)' is already running")
            }
            return .object(try await restartKeeping(t))
        case "admin.update":
            var t = try find(try need("name"))
            let id = t.id, old = t
            let newName = str(r, "newName")?.trimmingCharacters(in: .whitespacesAndNewlines)   // the app trims too
            if let n = newName, n.isEmpty {
                throw ProtocolError(code: .invalidArgs, message: "newName must not be empty")
            }
            try reserve(t.name); defer { launching.remove(old.name.lowercased()) }
            if let n = newName, n.lowercased() != old.name.lowercased() { try reserve(n) }
            defer { if let n = newName { launching.remove(n.lowercased()) } }
            if let n = newName {
                if ws.terminals.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
                    throw ProtocolError(code: .invalidArgs, message: "a terminal named '\(n)' already exists")
                }
                t.name = n
            }
            switch r.args["shepherd"] {
            case nil: break
            case .bool(let b)?: t.isShepherd = b
            case .string("true")?: t.isShepherd = true
            case .string("false")?: t.isShepherd = false
            default: throw ProtocolError(code: .invalidArgs, message: "shepherd must be true or false")
            }
            // the user marking a summoned worker as Shepherd makes it a root one (no sub-Shepherd rules, nobody's cascade)
            if t.isShepherd && !old.isShepherd { t.summonedBy = nil }
            if let ps = str(r, "preset") { t.preset = try Preset.parse(ps) }
            if let c = str(r, "command") { t.command = c.isEmpty ? nil : c }   // ponytail: empty clears
            if let c = str(r, "cwd") {
                guard t.paddockId == nil else {
                    throw ProtocolError(code: .invalidArgs, message: "cwd of a paddock terminal follows its paddock")
                }
                if c != t.cwd { t.cwd = c; t.projectRoot = nil }   // computed again at its next launch
            }
            if t.preset == .custom && (t.command ?? "").isEmpty {
                throw ProtocolError(code: .invalidArgs, message: "preset custom needs a command")
            }
            // Rules.md: applies at the next launch (restartNeeded), like the preset
            var rulesChanged = false
            if let b = rulesInherit(r), t.rulesInheritProject != (b ? nil : false) {
                t.rulesInheritProject = b ? nil : false; rulesChanged = true
            }
            if let text = str(r, "rules") {
                guard text.utf8.count <= Self.rulesInputLimit else {
                    throw ProtocolError(code: .invalidArgs, message: "rules over \(Self.rulesInputLimit / 1024) KiB")
                }
                let file = rulesStore.terminalFile(id)
                if rulesStore.read(file) != text {
                    do { try rulesStore.write(text, to: file) } catch { throw ProtocolError(code: .internal, message: "cannot write the rules: \(error)") }
                    rulesChanged = true
                }
            }
            let running = await registry.process(id)?.isRunning == true
            guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else {   // removed during the await
                throw ProtocolError(code: .notFound, message: "Terminal '\(old.name)' not found")
            }
            ws.terminals[i] = t
            // the name reservation serializes update/restart/spawn of this terminal, but not kill: roll back only our own write
            do { try await persist() } catch {   // memory must match disk: put the old record back
                if let j = ws.terminals.firstIndex(where: { $0.id == id }), ws.terminals[j] == t { ws.terminals[j] = old }
                throw error
            }
            await hub.emit(.terminal(t))
            let needed = running && (rulesChanged || t.isShepherd != old.isShepherd || t.preset != old.preset || t.command != old.command || t.cwd != old.cwd)
            let again = flag(r, "restart")
            // restart fails pending asks (relaunch discards the old process); if relaunch throws, the saved edit stays applied
            if again { _ = try await restartKeeping(t) }
            return .object(["id": .string(id.uuidString), "name": .string(t.name),
                            "restartNeeded": .bool(needed && !again), "restarted": .bool(again)])
        case "admin.unleash":
            if let (t, p) = try panelPair(r, terminal: find, panel: findPanel) { try await unleash(t, p); return .object([:]) }
            try await unleash(try find(try need("a")), try find(try need("b")))
            return .object([:])
        case "admin.leash":
            if let (t, p) = try panelPair(r, terminal: find, panel: findPanel) { try await leash(t, p); return .object([:]) }
            try await leash(try find(try need("a")), try find(try need("b")))
            return .object([:])
        case "admin.leash.requests", "admin.leash.answer": return try await adminLeashRequest(r)
        case "admin.app.cards", "admin.app.answer", "admin.app.context", "admin.app.restart", "admin.app.spec": return try await adminAppCard(r)
        case "admin.kill":
            let name = try need("target")
            if try lookup(name) == nil, let p = ws.panels.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                try await remove(p)
            } else {
                let t = try find(name)
                if flag(r, "branch") { for d in summonedTree(of: t.id) { try await remove(d) } }   // leaves first, as `dismiss`
                try await remove(t)
            }
            return .object([:])
        case "admin.sandbox": return try await setSandboxMode(str(r, "mode"))
        case "admin.fonts": return try setGoogleFonts(str(r, "download"))
        case "admin.comments": return try setCommentsNotify(str(r, "notify"))
        case "admin.paddock.trust-loops": return try await trustLoops(r)
        case "admin.paddock.auto-pin": return try await autoPinCommand(r)
        case "admin.ask.plan": return try await askPlan(r)
        case "admin.ask.cancel": await curator.cancelAsk(); return .object([:])
        case "admin.bay.cards": return await bayCards()
        case "admin.bay.list", "admin.bay.new", "admin.bay.drop", "admin.bay.ready", "admin.bay.land", "admin.bay.cancel", "admin.bay.answer", "admin.bay.pr",
             "admin.bay.pr-check", "admin.bay.merged":
            return try await adminBayCommand(r)
        case "admin.network.attach-host": return try await network.attachHost(only: NetworkService.listArg(r.args["only"]))
        case "admin.network.detach-host": return try await network.detachHost(removeCA: !flag(r, "keep-ca"))   // n10: removed by default
        case "admin.language": return try setLanguage(str(r, "language"))
        case "admin.loop-model": return try setLoopModel(str(r, "model"))
        case let c where c == "admin.remote" || c.hasPrefix("admin.remote."): return try await remoteCommand(r)
        case "admin.data.export", "admin.data.import":
            let key = r.command == "admin.data.export" ? "out" : "from"
            let path = try need(key)
            guard path.hasPrefix("/") else { throw ProtocolError(code: .invalidArgs, message: "'\(key)' must be an absolute path") }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if r.command == "admin.data.export" {
                guard !exportBusy else { throw ProtocolError(code: .unavailable, message: "export in progress") }
                exportBusy = true; defer { exportBusy = false }   // two would stop and restart the server under each other
                return .object(try await DataBackup.export(root: config.paths.root, to: url, server: figcraft, work: work, chat: chat,
                                                           version: config.build ?? "dev", maintenance: maintenance).json)
            }
            let dry = flag(r, "dryRun")
            var o = try await DataBackup.stage(root: config.paths.root, from: url, dryRun: dry, maintenance: maintenance).json
            if !dry { o["restartNeeded"] = .bool(true) }   // applied by collied at its next start (DataBackup.applyPending)
            return .object(o)
        default:
            throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'")
        }
    }

    /// The owner's restart: the same conversation. A Claude with no recorded id (started before ids were kept) takes the
    /// folder's last one with `--continue`, only when no other Claude shares the folder.
    func restartKeeping(_ t: TerminalRecord) async throws -> [String: JSONValue] {
        let alone = Self.agentName(t) == "claude"
            && !ws.terminals.contains { $0.id != t.id && $0.cwd == t.cwd && Self.agentName($0) == "claude" }
        return try await relaunch(t, resume: true, exact: !alone)
    }

    /// Relaunches `t` in place (same id, so leashes and asks keep pointing at it). The caller holds the name reservation.
    /// `resume`: the agent picks its conversation up again (Claude `--continue`), after a sandbox grant or revoke.
    func relaunch(_ t: TerminalRecord, resume: Bool = false, exact: Bool = false) async throws -> [String: JSONValue] {
        if let fid = t.paddockId {
            if paddockDeleting.contains(fid) { throw ProtocolError(code: .invalidArgs, message: "paddock of '\(t.name)' is being deleted") }
            // R8: never widened to the pasture; the saved project stays
            guard let fl = ws.paddocks.first(where: { $0.id == fid }), FileManager.default.fileExists(atPath: fl.path) else {
                throw ProtocolError(code: .invalidArgs, message: tr("o cercado de \(t.name) não existe mais; crie o terminal de novo", "the paddock of \(t.name) no longer exists; create the terminal again"))
            }
        }
        await discard(t.id)
        let result = try await launch(t, resume: resume, exact: exact)
        try await ensurePaddock(of: t)
        return result
    }

    /// Leashes `a`–`b` (idempotent), persists, emits `.connected`.
    func leash(_ a: TerminalRecord, _ b: TerminalRecord) async throws {
        guard a.id != b.id else { throw ProtocolError(code: .invalidArgs, message: "cannot connect '\(a.name)' to itself") }
        for t in [a, b] where !ws.terminals.contains(where: { $0.id == t.id }) {   // removed during a caller's awaits
            throw ProtocolError(code: .notFound, message: "Terminal '\(t.name)' not found")
        }
        try await link(a.id, b.id)
    }

    /// Idempotent leash between two ids; persists, emits `.connected`. Never to a free terminal, nor to a node gone
    /// during a caller's awaits.
    func link(_ a: UUID, _ b: UUID) async throws {
        try refuseFreeLeash(a, b)
        for id in [a, b] where !ws.terminals.contains(where: { $0.id == id }) && !ws.panels.contains(where: { $0.id == id }) {
            throw ProtocolError(code: .notFound, message: "a terminal or panel was removed meanwhile")
        }
        guard !ws.connections.contains(where: { Set([$0.a, $0.b]) == Set([a, b]) }) else { return }
        let c = Connection(a: a, b: b)
        ws.connections.append(c)
        try await persist()
        await hub.emit(.connected(c))
    }

    /// Removes the `a`–`b` leash if any, persists, emits `.disconnected`.
    func unleash(_ a: TerminalRecord, _ b: TerminalRecord) async throws { try await unlink(a.id, b.id) }

    func unlink(_ a: UUID, _ b: UUID) async throws {
        let gone = ws.connections.filter { Set([$0.a, $0.b]) == Set([a, b]) }
        guard !gone.isEmpty else { return }
        ws.connections.removeAll { Set([$0.a, $0.b]) == Set([a, b]) }
        try await persist()
        for c in gone { await hub.emit(.disconnected(c)) }
    }

    /// Kills `t` and forgets its record and leashes; emits `.disconnected` per leash, then `.removed`.
    func remove(_ t: TerminalRecord) async throws {
        // F4 (answer 8): a field's agent leaves its field: the uncommitted as a patch, the worktree after any land, the
        // branch kept. Read from the record on file (a failed summon clears it first: `unfield`)
        let field = ws.terminals.first { $0.id == t.id }?.field
        await cursorTerminalEnded(t.id)   // before the record goes: the capture needs it
        await network.terminalGone(t.id)   // n3
        await discard(t.id)
        await inbox.drop(terminal: t.id)
        SandboxLaunch.remove(t.id, root: config.paths.root)
        rulesStore.removeTerminal(t.id)
        await sandboxGone(t.id)
        for c in agentCards.closeAll(terminal: t.id) { await hub.emit(.agentCardRemoved(c.id)) }   // cd2-2: its cards end with it
        await dropLeashRequests(t.id)
        ws.terminals.removeAll { $0.id == t.id }
        let gone = ws.connections.filter { $0.a == t.id || $0.b == t.id }
        ws.connections.removeAll { $0.a == t.id || $0.b == t.id }
        let left = dropFromLot(t.id)   // the lot itself stays, even empty
        try await persist()
        for c in gone { await hub.emit(.disconnected(c)) }
        if let left { await hub.emit(.lot(left)) }
        await hub.emit(.removed(t.id))
        await closeRemoved(terminal: t.id, cwd: t.cwd)
        await closeHeadless(of: t.id)
        if let field, let p = ws.paddocks.first(where: { $0.id == t.paddockId }) {
            let out = await retireField(field, paddock: p)
            if field.state != .landed || out.kept { Task { await self.fieldTell(t.summonedBy, out.line) } }
        }
    }

    /// Launches `rec` (new or relaunched in place): credentials, process, record, persist, `.spawned`.
    func launch(_ rec: TerminalRecord, resume: Bool = false, exact: Bool = false) async throws -> [String: JSONValue] {
        var rec = rec
        if rec.projectRoot == nil { rec.projectRoot = ProjectRoot.resolve(cwd: rec.cwd, paddock: ws.paddocks.first { $0.id == rec.paddockId }, home: sandboxHomeDir).path }
        // L2: on the record (survives a daemon restart). M3.3: a lane's agent is strict whatever the workspace's mode. F2 A5: so is a
        // reviewer (`loopReviewers`, marked before the launch): never weaker than the agent it judges
        rec.startMode = rec.sandbox == .sandboxed ? (lanePaddock(of: rec) != nil || loopReviewers.contains(rec.id) ? .strict : sandboxMode) : nil
        // the capture can take seconds: a relaunched record killed meanwhile stays gone
        let existed = ws.terminals.contains { $0.id == rec.id }
        let user = await agentEnv(rec)
        if existed, !ws.terminals.contains(where: { $0.id == rec.id }) {
            throw ProtocolError(code: .notFound, message: "Terminal '\(rec.name)' not found")
        }
        // its paddock deleted meanwhile: ensurePaddock would remove the record and its leashes, so keep it
        if existed, let fid = rec.paddockId, paddockDeleting.contains(fid) || !ws.paddocks.contains(where: { $0.id == fid }) {
            throw ProtocolError(code: .invalidArgs, message: "paddock of '\(rec.name)' is being deleted")
        }
        if !sandboxed(rec) { sandboxKnown.remove(rec.id); accessCards.forget(terminal: rec.id) }   // R29: relaunched free
        // the recorded conversation, only for the agent that wrote it; `exact` (the reopen) never guesses another one.
        // A sandbox grant resumes Claude only, as its card says
        let agent = Self.agentName(rec)
        var session = resume && (exact || agent == "claude") ? rec.session.flatMap { $0.agent == agent ? $0.id : nil } : nil
        if agent == "claude", let id = session, !AgentLaunch.hasClaudeConversation(cwd: rec.cwd, home: sandboxHomeDir, env: user, session: id) { session = nil }
        rec.session = session.map { AgentSession(agent: agent, id: $0) }   // a new conversation: its hook names it
        rec.running = true
        // R25: Claude resumes only a conversation it had (else `--continue` exits at once)
        let resume = resume && !exact && session == nil && AgentLaunch.hasClaudeConversation(cwd: rec.cwd, home: sandboxHomeDir, env: user)
        await memory.endSession(rec.id)   // a new process is a new session: memories may be injected again
        // after endSession: what it delivers counts for the new session
        let pluginDirs = [await skillsDir(rec, user: user), await loopCommandDir(rec, user: user)].compactMap { $0 }
        // n3: its capture session first (a new `--net` terminal that cannot have one is not launched without it)
        var net: [String: String] = [:]
        if rec.net == true {
            let ca = sandboxed(rec) ? SandboxLaunch.filesDir(rec.id, root: config.paths.root).appendingPathComponent("collie-network-ca.pem") : nil
            if existed { net = (try? await network.terminalEnv(rec.id, ca: ca)) ?? [:] } else { net = try await network.terminalEnv(rec.id, ca: ca) }
        }
        let token = await auth.issue(for: rec.id)
        let p: PTYProcess, sb: ScrollbackBuffer?
        do {
            let spec = try launchSpec(rec, token: token, user: user, resume: resume, pluginDirs: pluginDirs, pretool: await harnessPretoolPolicy(rec), net: net,
                                  rules: await composedRules(rec), session: session, orientation: await launchOrientation(rec))
            p = try await registry.spawn(rec, launch: spec, sandbox: sandboxed(rec) ? try prepareSandbox(rec) : nil)
            sb = await registry.scrollback(rec.id)
            if let sb { await asks.attach(rec, process: p, scrollback: sb) }
            // natural exit ends the memory session too, unless a newer launch already replaced this process
            let id = rec.id, me = ObjectIdentifier(p), prevExit = p.onExit
            if session != nil { unprovenResumes.insert(id) } else { unprovenResumes.remove(id) }
            p.onExit = { [weak self] code in prevExit?(code); Task { await self?.processExited(id, me, failed: code != 0) } }
        } catch {
            await auth.revoke(rec.id)
            AgentLaunch.removeHooks(for: rec.id, in: hooksDir)
            if !existed, rec.net == true { await network.terminalGone(rec.id) }
            if let e = error as? ProtocolError { throw e }
            throw ProtocolError(code: .invalidArgs, message: "Failed to spawn '\(rec.name)': \(error)")
        }
        // x4: a bay's new agent: its bay still on record and not being dropped, checked again after every await of
        // the launch, right before the record; else the spawn is undone (never an agent in a deleted worktree)
        if !existed, let aid = rec.bayId, bayDropping.contains(aid) || !ws.bays.contains(where: { $0.id == aid }) {
            await registry.remove(rec.id)
            await auth.revoke(rec.id)
            AgentLaunch.removeHooks(for: rec.id, in: hooksDir)
            throw ProtocolError(code: .invalidArgs, message: "a baia de '\(rec.name)' foi descartada durante o summon: o terminal não foi criado")
        }
        if let i = ws.terminals.firstIndex(where: { $0.id == rec.id }) { ws.terminals[i] = rec } else { ws.terminals.append(rec) }
        try await persist()
        if let sb {   // emits .spawned
            let tracker = await asks.approvalTracker(rec.id)
            await hub.track(rec, process: p, scrollback: sb) { tracker?.input() }
        }
        return ["id": .string(rec.id.uuidString), "name": .string(rec.name)]
    }

    private func processExited(_ id: UUID, _ process: ObjectIdentifier, failed: Bool) async {
        if await registry.process(id).map(ObjectIdentifier.init) == process {
            // it ended by itself (not because the daemon is going down): the next daemon leaves it stopped
            if !stopping, let i = ws.terminals.firstIndex(where: { $0.id == id }) {
                ws.terminals[i].running = false
                // a resume its agent refused: forgotten, so the next restart starts fresh instead of failing again
                if failed, unprovenResumes.remove(id) != nil { ws.terminals[i].session = nil }
                try? await persist()
            }
            pluginTurn.drop(id); harnessEvidence.drop(id); harnessTurnStart[id] = nil; counters.reset(terminal: id)
            await memory.endSession(id); await jobsGone(terminal: id); await closeHeadless(of: id)
            await network.terminalGone(id)   // n3: its capture session and its rules close with it
            await cursorTerminalEnded(id)   // Cursor has no session-end hook: the rest of its conversation now
            // the session's end for agents without a SessionEnd hook (Codex): its learnings become proposals
            if let w = try? await work.active(terminal: id) { Task { await captureProposals(w.id) } }
        }
    }

    func willStop() { stopping = true }

    /// An agent's hook told which conversation terminal `id` is in. UUIDs only: it ends up in a launch command.
    func noteAgentSession(_ id: UUID, id session: String) async {
        guard UUID(uuidString: session) != nil, let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        unprovenResumes.remove(id)   // the agent is up and telling: its resume took
        let new = AgentSession(agent: Self.agentName(ws.terminals[i]), id: session)
        guard ws.terminals[i].session != new else { return }
        ws.terminals[i].session = new
        try? await persist()
    }

    /// At the daemon's start: the terminals that were running when the last one went down, each with its own agent and
    /// conversation (none recorded: the agent starts fresh). A loop's agents are already gone (`stopLoopsLeftRunning`).
    func reopenTerminals() async {
        for t in ws.terminals where t.running == true && !reviewerHooksBare(t) {
            guard (try? reserve(t.name)) != nil else { continue }
            defer { launching.remove(t.name.lowercased()) }
            if await registry.process(t.id)?.isRunning == true { continue }
            do { _ = try await relaunch(t, resume: true, exact: true) }
            catch { fputs("collied: could not reopen '\(t.name)': \(error)\n", stderr) }
        }
    }

    /// The project of `t`; a record from before the sandbox gets it computed now, and saved.
    func projectRoot(of t: TerminalRecord) async throws -> URL {
        if let r = t.projectRoot { return URL(fileURLWithPath: r) }
        let root = ProjectRoot.resolve(cwd: t.cwd, paddock: ws.paddocks.first { $0.id == t.paddockId }, home: sandboxHomeDir)
        if let i = ws.terminals.firstIndex(where: { $0.id == t.id }) { ws.terminals[i].projectRoot = root.path; try await persist() }
        return root
    }

    /// The project of a terminal an agent creates at `cwd`: `cwd` must lie within `allowed` (the creator's project, or a
    /// paddock it owns), and outside the paddock worktrees nested there unless it goes into that paddock. Never wider than `allowed`.
    /// `open` (the creator started open, L1): any existing directory (no project bound; its sandbox doesn't confine writes either).
    func childProject(cwd: String, paddock: Paddock?, allowed: URL, open: Bool) throws(ProtocolError) -> URL {
        if open {
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: cwd, isDirectory: &dir), dir.boolValue else {
                throw ProtocolError(code: .invalidArgs, message: "--cwd \(cwd) is not an existing directory")
            }
            return ProjectRoot.resolve(cwd: cwd, paddock: paddock, home: sandboxHomeDir)
        }
        guard ProjectRoot.contains(cwd, root: allowed) else {
            throw ProtocolError(code: .invalidArgs, message: "--cwd \(cwd) is outside your project \(allowed.path)")
        }
        if paddock == nil, let p = ws.paddocks.first(where: { p in
            guard !p.isFolder else { return false }   // a folder paddock's folder is the pasture's too
            let w = URL(fileURLWithPath: p.path)
            return ProjectRoot.contains(cwd, root: w) && !ProjectRoot.contains(allowed.path, root: w)
        }) {
            throw ProtocolError(code: .invalidArgs, message: "--cwd \(cwd) is inside paddock '\(p.name)'; use --paddock")
        }
        let root = ProjectRoot.resolve(cwd: cwd, paddock: paddock, home: sandboxHomeDir)
        return ProjectRoot.contains(root.path, root: allowed) ? root : allowed
    }

    /// Every leash (terminal or panel, `link` and the panel paths' own) refuses a free end.
    func refuseFreeLeash(_ ids: UUID...) throws(ProtocolError) {
        if let f = ws.terminals.first(where: { ids.contains($0.id) && $0.sandbox == .free }) {
            throw ProtocolError(code: .notConnected, message: tr("'\(f.name)' é um terminal livre (sem sandbox): nenhuma coleira chega nele", "'\(f.name)' is a free terminal (no sandbox): no leash reaches it"))
        }
    }

    /// A free terminal summons nothing (R7): refused before anything launches.
    func refuseFreeSummoner(_ me: TerminalRecord) throws(ProtocolError) {
        guard me.sandbox == .sandboxed else {
            throw ProtocolError(code: .notConnected, message: tr("'\(me.name)' é um terminal livre (sem sandbox): não pode convocar", "'\(me.name)' is a free terminal (no sandbox): it can't summon"))
        }
    }

    /// Only the app's `admin.spawn` makes a free terminal: any other creation path asking for one is refused.
    func refuseFree(_ r: Request) throws(ProtocolError) {
        if flag(r, "free") || (r.args["sandbox"] != nil && str(r, "sandbox") != TerminalSandbox.sandboxed.rawValue) {
            throw ProtocolError(code: .unauthorized, message: tr("um terminal livre (sem sandbox) só é criado pelo usuário, no app", "a free terminal (no sandbox) is created only by the user in the app"))
        }
    }

    var hooksDir: URL { config.paths.root.appendingPathComponent("hooks") }

    /// The user's interactive environment for agents; none for the `shell` preset (it reads its rc files itself).
    func agentEnv(_ rec: TerminalRecord) async -> [String: String] { rec.preset == .shell ? [:] : await userEnv.current() }

    /// `user` (from `agentEnv`) under Collie's keys.
    func launchSpec(_ rec: TerminalRecord, token: String, user: [String: String], resume: Bool = false, pluginDirs: [URL] = [],
                    pretool: HarnessHook.PretoolPolicy = HarnessHook.PretoolPolicy(), net: [String: String] = [:],
                    rules: String? = nil, session: String? = nil, orientation: String? = nil) throws -> LaunchSpec {
        let env = ProcessInfo.processInfo.environment
        var e: [String: String] = [
            "COLLIE_SOCKET": config.paths.socket.path, "COLLIE_TERMINAL_ID": rec.id.uuidString, "COLLIE_TOKEN": token,
            "COLLIE_USAGE_DIR": config.paths.root.appendingPathComponent("usage").path,   // = UsageService's parent of providers/
            "COLLIE_TERMINAL_NAME": rec.name, "COLLIE_WORKSPACE_ID": ws.id.uuidString,
            "COLLIE_LANG": language.rawValue,   // fixed at launch: a terminal open before a language change keeps its own
            "TERM": "xterm-256color", "TERM_PROGRAM": "Collie",
            "PATH": env["PATH"] ?? "/usr/bin:/bin",
        ]
        for k in ["HOME", "USER", "LANG"] + UserEnvironment.inherited { if let v = env[k] { e[k] = v } }
        e["SHELL"] = config.shell
        if rec.isShepherd { e["COLLIE_SHEPHERD"] = "1" }   // only unlocks the MCP tool list; the daemon checks isShepherd
        if let f = ws.paddocks.first(where: { $0.id == rec.paddockId }) {
            e["COLLIE_PADDOCK_NAME"] = f.name; e["COLLIE_PADDOCK_PATH"] = f.path; e["COLLIE_BRANCH_NAME"] = f.gitBranch
        }
        e = UserEnvironment.merge(user: user, collie: e, collieBin: config.collieExecutable.deletingLastPathComponent().path)
        // F2 Z3b: a loop reviewer loads no auto-memory (Claude Code's own switch, read in its 2.1.x build): a process the
        // judged agent left alive could have planted a `MEMORY.md` under `~/.claude/projects/`, writable in strict
        if loopReviewers.contains(rec.id) { e["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1" }
        // F2 V2: nor connects to an IDE (`autoConnectIde` of `~/.claude.json`, writable in strict): Claude Code checks
        // `CLAUDE_CODE_AUTO_CONNECT_IDE === false` first (read in the installed 2.1.x build)
        if loopReviewers.contains(rec.id) { e["CLAUDE_CODE_AUTO_CONNECT_IDE"] = "false" }
        if sandboxed(rec), let home = config.sandboxHome {
            e = SandboxLaunch.environment(e, id: rec.id, root: config.paths.root, shell: config.shell, home: home)
        }
        // h5: the harness's git hooks by env, never .git/config; a failure leaves git with the repository's own hooks.
        // w3-1: only with a `collie` to exec: a hook of a missing binary fails every commit and decides nothing (the test
        // daemons' `/tmp/collie`)
        if FileManager.default.isExecutableFile(atPath: config.collieExecutable.path),
           let d = try? HarnessGitHooks.materialize(HarnessGitHooks.dir(rec.id, root: config.paths.root), collie: config.collieExecutable) {
            e = HarnessGitHooks.environment(e, hooks: d)
        }
        // n3: `summon --net`: the capture proxy and its CA, in this terminal's environment only (empty: unchanged)
        e.merge(net) { _, new in new }
        return try AgentLaunch.launchSpec(for: rec, env: e, hooksDir: hooksDir, collie: config.collieExecutable,
                                          shell: config.shell, codexMCP: env["COLLIE_CODEX_MCP"] == "1", innerSandboxOff: sandboxed(rec),
                                          resume: resume, filesDir: sandboxed(rec) ? SandboxLaunch.filesDir(rec.id, root: config.paths.root) : nil,
                                          pluginDirs: pluginDirs, reviewerNoMcp: reviewerHooksBare(rec), pretool: pretool, rules: rules, session: session, orientation: orientation)
    }

    /// A file the daemon made for a sandboxed caller (an `outputFile` command's `path`, built-in or external) cloned into the terminal's readable
    /// `files/`, the reply pointing at the clone. Anything else (admin, free terminal, other command, a source that is
    /// not a regular file under the root): `result` unchanged. `r` already passed its command's principal check.
    func handedOver(_ result: JSONValue, for r: Request) async -> JSONValue {
        guard Commands.spec(r.command)?.outputFile == true, case .object(var o) = result, case .string(let p)? = o["path"],
              let id = r.terminalId.flatMap(UUID.init(uuidString:)), let rec = ws.terminals.first(where: { $0.id == id }),
              sandboxed(rec) else { return result }
        let root = config.paths.root
        guard let out = try? await UnixSocketClient.offPool({ try SandboxLaunch.handOver(URL(fileURLWithPath: p), terminal: id, root: root) })
        else { return result }
        o["path"] = .string(out.path)
        return .object(o)
    }

    /// Every terminal but a free one runs in its sandbox (a record from before the sandbox too, on its next start).
    func sandboxed(_ rec: TerminalRecord) -> Bool { rec.sandbox == .sandboxed && config.sandboxHome != nil }

    func sandboxProject(_ rec: TerminalRecord) -> URL {
        URL(fileURLWithPath: rec.projectRoot ?? ProjectRoot.resolve(cwd: rec.cwd, paddock: nil, home: sandboxHomeDir).path)
    }

    /// M3.3: `lane` (resolved) has a lane's shape and neither lies inside `paddock`'s worktree nor holds it (the profile
    /// closes one and opens the other). By path only, no file read: the same answer after the lane is removed.
    static func laneShaped(_ lane: String, paddock: Paddock) -> Bool {
        let wt = URL(fileURLWithPath: SignedAppCheck.realPath(URL(fileURLWithPath: paddock.path)))
        let l = URL(fileURLWithPath: lane).pathComponents, w = wt.pathComponents
        return !paddock.isFolder && LaneWorktree.isLane(URL(fileURLWithPath: lane)) && !l.starts(with: w) && !w.starts(with: l)
    }

    /// M3.3: `lane` as a lane of `paddock`, resolved: lane-shaped, a git worktree of its own, of the paddock's
    /// repository. Anything else is refused, never guessed: nothing of a lane runs under a profile that is not its own.
    static func vetLane(_ lane: URL, paddock: Paddock) throws(ProtocolError) -> URL {
        let real = URL(fileURLWithPath: SignedAppCheck.realPath(lane))
        let git = SandboxInput.gitDirs(of: real)
        // x4: and its `.git` points at its own git dir (named as its folder), never another field's or lane's
        guard laneShaped(real.path, paddock: paddock), git.worktree != nil, let common = git.common,
              common == SandboxInput.gitDirs(of: URL(fileURLWithPath: paddock.path)).common,
              LaneWorktree.gitIdentity(real, branch: nil, recorded: nil) else {
            throw ProtocolError(code: .unavailable, message: "'\(lane.path)' is not a lane of paddock '\(paddock.name)': nothing of a lane runs outside its own sandbox")
        }
        return real
    }

    /// M3.3: the worktree a lane's agent is closed to: `rec` stands in a paddock with a lane as its project (only
    /// `loopSummon` makes one). nil: no lane agent. From the record alone, so a relaunch renders the same profile.
    func lanePaddock(of rec: TerminalRecord) -> URL? {
        guard let root = rec.projectRoot, let p = ws.paddocks.first(where: { $0.id == rec.paddockId }),
              Self.laneShaped(root, paddock: p) else { return nil }
        return URL(fileURLWithPath: p.path)
    }

    /// A pasture never writes its paddocks: the ones there are, and the folder new ones go into. A folder paddock is no
    /// copy of the pasture: its folder stays the pasture's.
    func closedPaddocks(_ project: URL) -> [URL] {
        ws.paddocks.filter { !$0.isFolder }.map { URL(fileURLWithPath: $0.path) }
            .filter { ProjectRoot.contains($0.path, root: project) && !ProjectRoot.contains(project.path, root: $0) }
            + [project.appendingPathComponent(LegacyOrq.repoDirName(repoRoot: project)).appendingPathComponent("paddocks")]
    }

    /// Renders `rec`'s profile and files (`launch` filled its project first); returns the profile.
    func prepareSandbox(_ rec: TerminalRecord) throws -> URL {
        let project = sandboxProject(rec)
        let git = SandboxInput.gitDirs(of: project)
        var input = SandboxInput(terminal: rec.id, project: project, mainGitDir: git.common, worktreeGitDir: git.worktree,
                                 paddockWorktrees: closedPaddocks(project), home: config.sandboxHome ?? URL(fileURLWithPath: NSHomeDirectory()),
                                 collieRoot: config.paths.root,
                                 ownFiles: AgentLaunch.ownFiles(rec.id, in: hooksDir),
                                 terminalDir: SandboxLaunch.dir(rec.id, root: config.paths.root), socket: config.paths.socket,
                                 agent: rec.preset, command: rec.command,
                                 grants: SandboxGrantStore.applicable(sandboxGrants, terminal: rec.id, project: project.path, lot: ws.lot(of: rec.id)?.id),
                                 appBundle: SandboxInput.appBundle(of: config.collieExecutable), mode: rec.startMode ?? .strict)
        input.lanePaddock = lanePaddock(of: rec)   // M3.3: a lane's agent never reads nor writes its paddock's worktree or another lane
        // R29: an id reused on another project (same-name respawn elsewhere) loses its terminal grants
        let stale = sandboxGrants.filter { $0.scope == .terminal && $0.owner == rec.id && $0.project != nil && $0.project != project.path }
        if !stale.isEmpty { sandboxGrants.removeAll { g in stale.contains { $0.id == g.id } }; try? saveGrants() }
        sandboxKnown.insert(rec.id)   // before its process exists: its first denial is its own (startup race)
        return try SandboxLaunch.prepare(input, root: config.paths.root, collie: config.collieExecutable)
    }
}

/// True if `pid` can't be identified (0, already gone), belongs to the session led by one of `sessions`, or
/// descends (up to 64 levels) from one of `ancestors`.
func insideManaged(_ pid: pid_t, sessions: Set<pid_t>, ancestors: Set<pid_t>) -> Bool {
    guard pid > 0 else { return true }
    let sid = getsid(pid)
    guard sid > 0, parentPid(pid) != nil else { return true }
    return sessions.contains(sid) || descends(pid, fromAny: ancestors)
}

/// True if `pid` or one of its ancestors (up to 64 levels) is in `pids`.
func descends(_ pid: pid_t, fromAny pids: Set<pid_t>) -> Bool {
    var p = pid
    for _ in 0..<64 {
        if pids.contains(p) { return true }
        guard p > 1, let pp = parentPid(p), pp != p else { return false }
        p = pp
    }
    return false
}

func parentPid(_ pid: pid_t) -> pid_t? {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    return info.kp_eproc.e_ppid
}
