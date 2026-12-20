#if COLLIE_INTERNAL
import Combine
import Foundation
import Observation
import CollieCore
import CollieProtocol

/// The Debug Mode panel (#27, rollout step 4), internal only: every file of it is compiled only with `COLLIE_INTERNAL`
/// (Package.swift), so a distributed app has no panel, no shortcut and none of its strings. It reads the daemon through
/// the admin-only `debug.*` commands alone, which exist only on an internal `collied` started with `COLLIE_DEBUG=1`.
/// Its strings are internal English on purpose: never through `tr()`, never in a localization table.
enum DebugPanel {
    enum Tab: Int, CaseIterable, Identifiable, Sendable {
        case overview, commands, loop, sessions, memory, resources, trace, timeline
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .overview: "Overview"
            case .commands: "Commands"
            case .loop: "Loop"
            case .sessions: "Sessions"
            case .memory: "Memory and context"
            case .resources: "Resources"
            case .trace: "Trace"
            case .timeline: "Timeline"
            }
        }
        /// ⌘1…⌘8, in tab order.
        static func forKey(_ key: String) -> Tab? { Int(key).flatMap { Tab(rawValue: $0 - 1) } }
    }

    /// The map's nodes: the client (app and CLI) and the six engines.
    enum Engine: String, CaseIterable, Sendable, Hashable {
        case app, router, loop, sessions, memory, context, dreaming
        var title: String { self == .app ? "app · CLI" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    /// Who calls whom.
    struct Wire: Hashable, Sendable, Identifiable {
        let from: Engine, to: Engine
        init(_ from: Engine, _ to: Engine) { self.from = from; self.to = to }
        var id: String { "\(from.rawValue)>\(to.rawValue)" }
        /// The wires the map always draws (the approved prototype's), idle while nothing travels them.
        static let known: [Wire] = [Wire(.app, .router), Wire(.router, .loop), Wire(.router, .sessions), Wire(.router, .memory),
                                    Wire(.router, .context), Wire(.loop, .sessions), Wire(.loop, .context), Wire(.context, .memory),
                                    Wire(.memory, .dreaming), Wire(.router, .dreaming)]
    }

    /// p95 health: green under 500 ms, amber under 5 s, red from 5 s; the agent's time is never red (a wait, not a fault).
    enum Health: Int, Comparable, Sendable {
        case idle, ok, slow, over
        static func < (a: Health, b: Health) -> Bool { a.rawValue < b.rawValue }
        static func of(p95: Double, agent: Bool = false) -> Health {
            p95 >= 5_000 ? (agent ? .slow : .over) : p95 >= 500 ? .slow : .ok
        }
    }

    // MARK: decoded answers (`DebugCommands.swift`'s shapes)

    /// One span of `debug.spans` (ids as strings, times in ms, `agoMs`: how long before the answer it began).
    struct Span: Decodable, Equatable, Identifiable, Sendable {
        var id: String
        var parent: String?
        var name: String
        var ms: Double
        var agoMs: Double
        var fields: [String: String]
        var isCommand: Bool { name.hasPrefix("cmd.") }
        /// `cmd.memory.stats` → `memory.stats`.
        var command: String { isCommand ? String(name.dropFirst(4)) : name }
    }

    /// `debug.trace`'s tree.
    struct TraceNode: Decodable, Equatable, Identifiable, Sendable {
        var id: String
        var parent: String?
        var name: String
        var ms: Double
        var agoMs: Double
        var fields: [String: String]
        var children: [TraceNode]
        /// Depth-first, with each node's depth.
        func flattened(_ depth: Int = 0) -> [(node: TraceNode, depth: Int)] {
            [(self, depth)] + children.flatMap { $0.flattened(depth + 1) }
        }
    }

    struct Ring: Decodable, Equatable, Sendable { var count, bytes, dropped, maxCount, maxBytes: Double }

    struct Status: Decodable, Equatable, Sendable {
        var on: Bool
        var spans: Ring
        var samples: Ring
        var counters: [String: Double]
        var gauges: [String: Double]
    }

    struct Top: Decodable, Equatable, Sendable {
        struct Proc: Decodable, Equatable, Sendable, Identifiable {
            var pid: Int, name: String, terminal: String?, cpuPercent: Double, residentBytes: Int, threads: Int, fds: Int
            /// `collied` itself (the answer's `self`).
            var isDaemon: Bool?
            var id: Int { pid }
            enum CodingKeys: String, CodingKey { case pid, name, terminal, cpuPercent, residentBytes, threads, fds, isDaemon = "self" }
        }
        struct Row: Decodable, Equatable, Sendable { var name: String, count: Int, totalMs: Double, maxMs: Double? }
        var processes: [Proc]
        var slowest: [Row]
        var subsystems: [Row]
    }

    struct Spans: Decodable { var spans: [Span] }
    struct Samples: Decodable { var samples: [DebugSample] }
    struct Trace: Decodable { var tree: TraceNode }

    /// A `JSONValue` answer into `T`.
    static func decode<T: Decodable>(_ v: JSONValue, as: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(v))
    }

    /// The daemon has no `debug.*`: a build without Debug Mode, or `collied` started without `COLLIE_DEBUG=1`.
    static func isDebugOff(_ e: ProtocolError) -> Bool {
        e.code == .invalidArgs && (RestartHint.isHint(e.message) || e.message.localizedCaseInsensitiveContains("unknown command"))
    }

    // MARK: engines, wires, bottleneck

    /// The engine a span runs in, by its probe's name (`cmd.`, `loop.`, `session.`, `ctx.`, as the probes record them).
    /// ponytail: memory and dreaming have no probes yet; `memory.`/`dream.` are claimed here for when they get some.
    static func engine(span name: String) -> Engine {
        switch name.prefix(while: { $0 != "." }) {
        case "loop": .loop
        case "session": .sessions
        case "ctx": .context
        case "memory", "mem": .memory
        case "dream": .dreaming
        default: .router
        }
    }

    /// The engine the router hands a command to (the prototype's wire table); `.router`: answered by the router itself.
    static func engine(command c: String) -> Engine {
        if c == "memory.dream" || c == "memory.consolidate" { return .dreaming }
        if c.hasPrefix("memory.") { return .memory }
        if c.hasPrefix("work.") { return .loop }
        if c.hasPrefix("result.") || c.hasPrefix("state.") || c == "check" { return .context }
        if ["ask", "summon", "wait", "list", "events", "reply", "turn.completed"].contains(c) { return .sessions }
        return .router
    }

    /// Loop effects that hand work to a session (`AttemptMachine.Effect`, `loop.effect`'s `effect` field).
    static let sessionEffects: Set = ["summon", "ask", "nudge", "precheckNudge", "waitForCommit", "awaitOthers", "dismiss"]
    /// Of those, the ones that wait for the agent's turn: the agent's time, never the daemon's.
    static let agentWaitEffects: Set = ["ask", "nudge", "precheckNudge", "waitForCommit", "awaitOthers"]
    /// Effects that run a check, gate, accept or review: an outside process's time, not the daemon's own work.
    static let externalEffects: Set = ["runCheck", "runGate", "runAccept", "runPrecheck", "runReview"]
    /// Commands that wait for an agent by design: long, but never the daemon's bottleneck.
    static let agentWaitCommands: Set = ["wait", "work.wait"]

    static func isAgentWait(_ s: Span) -> Bool { s.name == "loop.effect" && agentWaitEffects.contains(s.fields["effect"] ?? "") }

    /// The wire a span arrived by: a command comes from the app or the CLI; a span under a parent of another engine
    /// came from that engine; a loop effect that hands work to a session goes loop → sessions. nil: no wire (a root
    /// that is not a command, or a child in its parent's engine).
    static func incoming(_ s: Span, byId: [String: Span]) -> Wire? {
        if s.isCommand { return Wire(.app, .router) }
        if s.name == "loop.effect", sessionEffects.contains(s.fields["effect"] ?? "") { return Wire(.loop, .sessions) }
        guard let p = s.parent.flatMap({ byId[$0] }) else { return nil }
        let pe = engine(span: p.name), e = engine(span: s.name)
        return pe == e ? nil : Wire(pe, e)
    }

    /// The wire a leaf span is reached by: its own, or (nested in its own engine) the router's into that engine.
    static func reach(_ s: Span, byId: [String: Span]) -> Wire? {
        let e = engine(span: s.name)
        return incoming(s, byId: byId) ?? (e == .router ? nil : Wire(.router, e))
    }

    /// Each wire's spans. A command counts on app → router and, when the router hands it on, on router → its engine;
    /// a child span counts on the wire it arrived by, unless that is the wire its command already counts on.
    static func attribute(_ spans: [Span]) -> [Wire: [Span]] {
        let byId = Dictionary(spans.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Wire: [Span]] = [:]
        for s in spans {
            if s.isCommand {
                out[Wire(.app, .router), default: []].append(s)
                let t = engine(command: s.command)
                if t != .router { out[Wire(.router, t), default: []].append(s) }
                continue
            }
            guard let w = incoming(s, byId: byId) else { continue }
            if w.from == .router, let p = s.parent.flatMap({ byId[$0] }), p.isCommand, engine(command: p.command) == w.to { continue }
            out[w, default: []].append(s)
        }
        return out
    }

    struct Stat: Equatable, Sendable {
        var rate: Double = 0   // calls in the last minute
        var p50: Double = 0, p95: Double = 0
        var errors = 0
        var health: Health = .idle
        var agent = false
    }

    /// `p`-quantile, the prototype's (sorted, index ⌊p·n⌋).
    static func quantile(_ v: [Double], _ p: Double) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s[min(s.count - 1, Int(p * Double(s.count)))]
    }

    static func stat(_ spans: [Span], agent: Bool = false) -> Stat {
        guard !spans.isEmpty else { return Stat(agent: agent) }
        let d = spans.map(\.ms), p95 = quantile(d, 0.95)
        return Stat(rate: Double(spans.filter { $0.agoMs <= 60_000 }.count), p50: quantile(d, 0.5), p95: p95,
                    errors: spans.filter { $0.fields["result"] == "error" }.count, health: .of(p95: p95, agent: agent), agent: agent)
    }

    /// One span that holds up a piece of work (`stall`) against the daemon's own work around it.
    struct Stall: Equatable, Sendable {
        var engine: Engine
        var wire: Wire?
        var span: String
        var stall: Double, total: Double, work: Double
        /// The agent's turn: shown as a wait, never the bottleneck.
        var agent: Bool
        /// The command it held (nil for the loop's wait), its id for Trace.
        var command: Span?
        /// The command has no probe inside: its whole time is the stall, not broken down.
        var unbroken = false
        var ratio: Double { stall / max(1, work) }
    }

    /// A bottleneck must hold its command at least this long (the amber line): below it nothing is slow.
    static let bottleneckFloorMs: Double = 500

    /// The prototype's rule. Daemon: the slowest command (not one that waits for an agent by design); its longest leaf
    /// span is the stall, the rest of the command is the daemon's work. Agent: the loop's longest turn wait, against the
    /// attempt's other effects (checks and gates excluded: an outside process's time). Ranked by stall ÷ work.
    static func stalls(_ spans: [Span]) -> [Stall] {
        let byId = Dictionary(spans.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let kids = Dictionary(grouping: spans.filter { $0.parent != nil }, by: { $0.parent ?? "" })
        var out: [Stall] = []
        if let c = spans.filter({ $0.isCommand && !agentWaitCommands.contains($0.command) }).max(by: { $0.ms < $1.ms }) {
            let leaves = descendants(c, kids).filter { (kids[$0.id] ?? []).isEmpty }
            if let dom = leaves.max(by: { $0.ms < $1.ms }), dom.ms > 0 {
                let e = engine(span: dom.name)
                out.append(Stall(engine: e, wire: reach(dom, byId: byId),
                                 span: dom.name, stall: dom.ms, total: c.ms, work: max(0, c.ms - dom.ms), agent: false, command: c))
            } else {
                let e = engine(command: c.command)
                out.append(Stall(engine: e, wire: e == .router ? nil : Wire(.router, e), span: c.name, stall: c.ms, total: c.ms, work: 0,
                                 agent: false, command: c, unbroken: true))
            }
        }
        let effects = Dictionary(grouping: spans.filter { $0.name == "loop.effect" && $0.parent != nil }, by: { $0.parent ?? "" })
        let waits = effects.compactMap { attempt, es in es.filter(isAgentWait).max(by: { $0.ms < $1.ms }).map { (attempt, es, $0) } }
        if let (attempt, es, w) = waits.max(by: { $0.2.ms < $1.2.ms }) {
            let work = es.filter { !isAgentWait($0) && !externalEffects.contains($0.fields["effect"] ?? "") }.reduce(0) { $0 + $1.ms }
            out.append(Stall(engine: .loop, wire: Wire(.loop, .sessions), span: "loop.effect " + (w.fields["effect"] ?? ""), stall: w.ms,
                             total: byId[attempt]?.ms ?? es.reduce(0) { $0 + $1.ms }, work: work, agent: true))
        }
        return out.sorted { $0.ratio > $1.ratio }
    }

    static func bottleneck(_ ss: [Stall]) -> Stall? { ss.first { !$0.agent && $0.stall >= bottleneckFloorMs } }

    static func descendants(_ s: Span, _ kids: [String: [Span]]) -> [Span] {
        (kids[s.id] ?? []).flatMap { [$0] + descendants($0, kids) }
    }

    /// The engines one command's leaf spans ran in, in start order, consecutive ones merged.
    struct Hop: Equatable, Sendable { var engine: Engine; var ms: Double; var top: String }
    struct Path: Equatable, Sendable {
        var command: Span
        var hops: [Hop]
        var nodes: Set<Engine>
        var wires: Set<Wire>
    }

    static func criticalPath(_ c: Span, in spans: [Span]) -> Path {
        let byId = Dictionary(spans.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let kids = Dictionary(grouping: spans.filter { $0.parent != nil }, by: { $0.parent ?? "" })
        let leaves = descendants(c, kids).filter { (kids[$0.id] ?? []).isEmpty }.sorted { $0.agoMs > $1.agoMs }
        var hops: [(hop: Hop, topMs: Double)] = []
        var wires: Set<Wire> = [Wire(.app, .router)]
        for l in leaves {
            let e = engine(span: l.name)
            if let w = reach(l, byId: byId) { wires.insert(w) }
            if let last = hops.last, last.hop.engine == e {
                hops[hops.count - 1].hop.ms += l.ms
                if l.ms > last.topMs { hops[hops.count - 1].hop.top = l.name; hops[hops.count - 1].topMs = l.ms }
            } else { hops.append((Hop(engine: e, ms: l.ms, top: l.name), l.ms)) }
        }
        if hops.isEmpty {
            let e = engine(command: c.command)
            hops = [(Hop(engine: e, ms: c.ms, top: c.name), c.ms)]
            if e != .router { wires.insert(Wire(.router, e)) }
        }
        wires = wires.filter { $0.from != $0.to }
        return Path(command: c, hops: hops.map(\.hop), nodes: Set([.app, .router] + hops.map(\.hop.engine)), wires: wires)
    }

    /// Everything the map and the Overview draw, built once per poll (never in a view's body: the pulses redraw it).
    struct Map: Equatable, Sendable {
        var wires: [Wire: Stat] = [:]
        var calls: [Wire: [Span]] = [:]
        var nodes: [Engine: Stat] = [:]
        /// A short real reading per engine: its busiest probes, or that it has none.
        var notes: [Engine: String] = [:]
        var stalls: [Stall] = []
        var bottleneck: Stall?
        var wait: Stall?
        var path: Path?

        /// Every wire to draw: the known ones and any other the spans showed.
        var drawn: [Wire] { Wire.known + wires.keys.filter { !Wire.known.contains($0) }.sorted { $0.id < $1.id } }
    }

    static func map(_ spans: [Span]) -> Map {
        var m = Map()
        m.calls = attribute(spans)
        for (w, ss) in m.calls { m.wires[w] = stat(ss, agent: w == Wire(.loop, .sessions)) }
        for e in Engine.allCases where e != .app {
            let own = spans.filter { engine(span: $0.name) == e && !$0.isCommand && $0.name != "loop.attempt" && !isAgentWait($0)
                && !externalEffects.contains($0.fields["effect"] ?? "") }
            let handed = spans.filter { $0.isCommand && (e == .router || engine(command: $0.command) == e) }
            m.nodes[e] = stat(e == .router ? handed : own + handed)
            let top = Dictionary(grouping: own, by: \.name).map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }.prefix(2)
            m.notes[e] = e == .router ? "\(handed.filter { $0.agoMs <= 60_000 }.count) commands this minute"
                : top.isEmpty ? (handed.isEmpty ? "no probes" : "no probes inside · \(handed.count) commands")
                : top.map { "\($0.1) \($0.0)" }.joined(separator: " · ")
        }
        m.stalls = stalls(spans)
        m.bottleneck = bottleneck(m.stalls)
        m.wait = m.stalls.first { $0.agent }
        if let c = m.bottleneck?.command ?? spans.filter({ $0.isCommand }).max(by: { $0.ms < $1.ms }) { m.path = criticalPath(c, in: spans) }
        return m
    }

    // MARK: Commands tab

    /// The name filter: `|` separates alternatives; one with `*` or `?` is a glob on the whole name, else a substring.
    static func matches(_ command: String, filter: String) -> Bool {
        let alts = filter.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !alts.isEmpty else { return true }
        return alts.contains { a in
            a.contains("*") || a.contains("?") ? DebugQuery.matches(command, a) : command.localizedCaseInsensitiveContains(a)
        }
    }

    /// The command spans, newest first, through the name filter and the ≥ 500 ms toggle.
    static func commands(_ spans: [Span], filter: String, slowOnly: Bool) -> [Span] {
        spans.filter { $0.isCommand && matches($0.command, filter: filter) && (!slowOnly || $0.ms >= 500) }.sorted { $0.agoMs < $1.agoMs }
    }

    /// What the Commands tab filters by when a wire's "Commands" is clicked: the commands that travelled it (a child span
    /// stands for the command it ran under).
    static func filter(for w: Wire, calls: [Span], all: [Span]) -> String {
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func root(_ s: Span) -> Span? {
            var cur: Span? = s
            while let c = cur, !c.isCommand { cur = c.parent.flatMap { byId[$0] } }
            return cur
        }
        return Set(calls.compactMap { root($0)?.command }).sorted().joined(separator: "|")
    }

    // MARK: drawer geometry

    static let defaultWidth: CGFloat = 468
    static let minWidth: CGFloat = 380
    /// Wide as the content beside the sidebar allows, less 32 pt of canvas left showing.
    static func maxWidth(content: CGFloat) -> CGFloat { max(minWidth, content - 32) }
    static func clamp(_ w: CGFloat, content: CGFloat) -> CGFloat { min(max(minWidth, w), maxWidth(content: content)) }

    /// One per second, from the main run loop: the panel's poll (tests feed their own stream instead).
    static func seconds() -> AsyncStream<Void> {
        AsyncStream { c in
            let t = Task { @MainActor in
                for await _ in Timer.publish(every: 1, on: .main, in: .common).autoconnect().values { c.yield() }
                c.finish()
            }
            c.onTermination = { _ in t.cancel() }
        }
    }
}

/// The panel's state: open or not, the tab, the inner layer, and what the last poll read. Polls once a second while
/// open and not at all while closed (the poller is a task that exists only while `isOpen`).
@MainActor @Observable final class DebugPanelModel {
    typealias Call = @MainActor (String, [String: JSONValue]) async throws(ProtocolError) -> JSONValue

    enum Phase: Equatable { case connecting, live, off, failed(String) }
    /// The layer over the tabs (a node's or a wire's detail); Esc closes it before the drawer.
    enum Detail: Equatable { case engine(DebugPanel.Engine), wire(DebugPanel.Wire) }

    var isOpen = false {
        didSet { guard isOpen != oldValue else { return }; if isOpen { start() } else { stop() } }
    }
    var tab: DebugPanel.Tab = .overview {
        didSet { if tab == .resources, tab != oldValue, isOpen { Task { await refreshTop() } } }
    }
    var expanded = false
    var detail: Detail?
    var showPath = false
    var commandFilter = ""
    /// A cross-link's focus: Loop shows only this work, Sessions only this terminal (nil: all).
    var focusWork: String?
    var focusTerminal: String?
    var slowOnly = false
    var topSort = "cpu" {
        didSet { if topSort != oldValue { Task { await refreshTop() } } }
    }

    private(set) var phase: Phase = .connecting
    private(set) var spans: [DebugPanel.Span] = []
    private(set) var samples: [DebugSample] = []
    private(set) var status: DebugPanel.Status?
    private(set) var top: DebugPanel.Top?
    private(set) var map = DebugPanel.Map()
    private(set) var traceId: String?
    private(set) var trace: DebugPanel.TraceNode?
    private(set) var traceError: String?

    private let call: Call
    private let ticks: () -> AsyncStream<Void>
    private var poller: Task<Void, Never>?
    var polling: Bool { poller != nil }

    init(call: @escaping Call, ticks: @escaping () -> AsyncStream<Void> = DebugPanel.seconds) {
        self.call = call; self.ticks = ticks
    }

    private func start() {
        guard poller == nil else { return }
        let stream = ticks()
        poller = Task { [weak self] in
            await self?.tick()
            for await _ in stream {
                guard let self, !Task.isCancelled else { return }
                await self.tick()
            }
        }
    }

    private func stop() { poller?.cancel(); poller = nil; detail = nil }

    /// Esc: the innermost layer first (a detail, then the drawer). false: nothing was open.
    @discardableResult func escape() -> Bool {
        if detail != nil { detail = nil; return true }
        if isOpen { isOpen = false; return true }
        return false
    }

    /// One poll: status, the last 90 s of spans, the last 2 min of samples (and the process table on Resources).
    func tick() async {
        do {
            let st: DebugPanel.Status = try DebugPanel.decode(try await call("debug.status", [:]))
            let sp: DebugPanel.Spans = try DebugPanel.decode(try await call("debug.spans", ["since": .string("90s"), "limit": .number(1500)]))
            let sa: DebugPanel.Samples = try DebugPanel.decode(try await call("debug.samples", ["since": .string("2m")]))
            status = st; spans = sp.spans; samples = sa.samples; map = DebugPanel.map(sp.spans); phase = .live
            if tab == .resources { await refreshTop() }
        } catch { fail(error) }
    }

    func refreshTop() async {
        guard phase == .live || phase == .connecting else { return }
        do { top = try DebugPanel.decode(try await call("debug.top", ["by": .string(topSort)])) } catch { fail(error) }
    }

    private func fail(_ error: any Error) {
        if let e = error as? ProtocolError { phase = DebugPanel.isDebugOff(e) ? .off : .failed(e.message) }
        else { phase = .failed("could not read the answer: \(error)") }
    }

    /// The Trace tab on span `id` (a command row, the bottleneck's Trace →).
    func openTrace(_ id: String) {
        tab = .trace; detail = nil; traceId = id; trace = nil; traceError = nil
        Task { await loadTrace() }
    }

    func loadTrace() async {
        guard let id = traceId else { return }
        do {
            let t: DebugPanel.Trace = try DebugPanel.decode(try await call("debug.trace", ["id": .string(id)]))
            if traceId == id { trace = t.tree }
        } catch let e as ProtocolError { traceError = e.message } catch { traceError = "\(error)" }
    }

    /// A work id anywhere: the Loop tab on that work.
    func openLoop(work: String) { focusWork = work; detail = nil; tab = .loop }

    /// A terminal id anywhere: the Sessions tab on that terminal.
    func openSessions(terminal: String) { focusTerminal = terminal; detail = nil; tab = .sessions }

    /// A map node's tab.
    func open(_ e: DebugPanel.Engine) { detail = nil; tab = DebugPanel.tab(for: e) }

    /// A wire's "Commands": the Commands tab filtered by what travelled it.
    func jump(to w: DebugPanel.Wire) {
        commandFilter = DebugPanel.filter(for: w, calls: map.calls[w] ?? [], all: spans)
        slowOnly = false; detail = nil; tab = .commands
    }
}
#endif
