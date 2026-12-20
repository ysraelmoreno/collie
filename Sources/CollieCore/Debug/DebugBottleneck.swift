#if COLLIE_INTERNAL
import Foundation

/// Debug Mode (#27), internal only: what holds up the daemon, computed once for both readers, the app's panel
/// (`DebugPanel.map`) and `debug.why` (agents). Pure: spans in, stalls out. The agent's turn is a wait, never the
/// daemon's bottleneck.
public enum DebugBottleneck {
    /// The map's nodes: the client (app and CLI) and the six engines.
    public enum Engine: String, CaseIterable, Sendable, Hashable, Codable {
        case app, router, loop, sessions, memory, context, dreaming
        public var title: String { self == .app ? "app · CLI" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    /// Who calls whom.
    public struct Wire: Hashable, Sendable, Identifiable {
        public let from: Engine, to: Engine
        public init(_ from: Engine, _ to: Engine) { self.from = from; self.to = to }
        public var id: String { "\(from.rawValue)>\(to.rawValue)" }
        /// The wires the map always draws (the approved prototype's), idle while nothing travels them.
        public static let known: [Wire] = [Wire(.app, .router), Wire(.router, .loop), Wire(.router, .sessions), Wire(.router, .memory),
                                           Wire(.router, .context), Wire(.loop, .sessions), Wire(.loop, .context), Wire(.context, .memory),
                                           Wire(.memory, .dreaming), Wire(.router, .dreaming)]
    }

    /// One span as `debug.spans` gives it: ids as strings, times in ms, `agoMs`: how long before the answer it began.
    public struct Span: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var parent: String?
        public var name: String
        public var ms: Double
        public var agoMs: Double
        public var fields: [String: String]
        public init(id: String, parent: String?, name: String, ms: Double, agoMs: Double, fields: [String: String]) {
            self.id = id; self.parent = parent; self.name = name; self.ms = ms; self.agoMs = agoMs; self.fields = fields
        }
        /// A recorder span seen at `now` (monotonic ns), as `debug.spans` shows it.
        public init(_ s: DebugSpan, now: UInt64) {
            func ms(_ ns: UInt64) -> Double { (Double(ns) / 1_000).rounded() / 1_000 }
            self.init(id: String(s.id), parent: s.parent.map { String($0) }, name: s.name, ms: ms(s.duration), agoMs: ms(now &- s.start), fields: s.fields)
        }
        public var isCommand: Bool { name.hasPrefix("cmd.") }
        /// `cmd.memory.stats` → `memory.stats`.
        public var command: String { isCommand ? String(name.dropFirst(4)) : name }
    }

    /// The engine a span runs in, by its probe's name (`cmd.`, `loop.`, `session.`, `ctx.`, as the probes record them).
    /// ponytail: memory and dreaming have few probes yet; `memory.`/`dream.` are claimed here for when they get more.
    public static func engine(span name: String) -> Engine {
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
    public static func engine(command c: String) -> Engine {
        if c == "memory.dream" || c == "memory.consolidate" { return .dreaming }
        if c.hasPrefix("memory.") { return .memory }
        if c.hasPrefix("work.") { return .loop }
        if c.hasPrefix("result.") || c.hasPrefix("state.") || c == "check" { return .context }
        if ["ask", "summon", "wait", "list", "events", "reply", "turn.completed"].contains(c) { return .sessions }
        return .router
    }

    /// Loop effects that hand work to a session (`AttemptMachine.Effect`, `loop.effect`'s `effect` field).
    public static let sessionEffects: Set = ["summon", "ask", "nudge", "precheckNudge", "waitForCommit", "awaitOthers", "dismiss"]
    /// Of those, the ones that wait for the agent's turn: the agent's time, never the daemon's.
    public static let agentWaitEffects: Set = ["ask", "nudge", "precheckNudge", "waitForCommit", "awaitOthers"]
    /// Effects that run a check, gate, accept or review: an outside process's time, not the daemon's own work.
    public static let externalEffects: Set = ["runCheck", "runGate", "runAccept", "runPrecheck", "runReview"]
    /// Commands that wait for an agent by design: long, but never the daemon's bottleneck.
    public static let agentWaitCommands: Set = ["wait", "work.wait"]

    public static func isAgentWait(_ s: Span) -> Bool { s.name == "loop.effect" && agentWaitEffects.contains(s.fields["effect"] ?? "") }

    /// The wire a span arrived by: a command comes from the app or the CLI; a span under a parent of another engine
    /// came from that engine; a loop effect that hands work to a session goes loop → sessions. nil: no wire (a root
    /// that is not a command, or a child in its parent's engine).
    public static func incoming(_ s: Span, byId: [String: Span]) -> Wire? {
        if s.isCommand { return Wire(.app, .router) }
        if s.name == "loop.effect", sessionEffects.contains(s.fields["effect"] ?? "") { return Wire(.loop, .sessions) }
        guard let p = s.parent.flatMap({ byId[$0] }) else { return nil }
        let pe = engine(span: p.name), e = engine(span: s.name)
        return pe == e ? nil : Wire(pe, e)
    }

    /// The wire a leaf span is reached by: its own, or (nested in its own engine) the router's into that engine.
    public static func reach(_ s: Span, byId: [String: Span]) -> Wire? {
        let e = engine(span: s.name)
        return incoming(s, byId: byId) ?? (e == .router ? nil : Wire(.router, e))
    }

    /// One span that holds up a piece of work (`stall`) against the daemon's own work around it.
    public struct Stall: Equatable, Sendable {
        public var engine: Engine
        public var wire: Wire?
        public var span: String
        public var stall: Double, total: Double, work: Double
        /// The agent's turn: shown as a wait, never the bottleneck.
        public var agent: Bool
        /// The command it held (nil for the loop's wait), its id for Trace.
        public var command: Span?
        /// The command has no probe inside: its whole time is the stall, not broken down.
        public var unbroken = false
        /// The stalling span's own id (the leaf, the command itself when unbroken, the loop's wait effect).
        public var spanId: String?
        public var ratio: Double { stall / max(1, work) }
        public init(engine: Engine, wire: Wire?, span: String, stall: Double, total: Double, work: Double, agent: Bool, command: Span? = nil,
                    unbroken: Bool = false, spanId: String? = nil) {
            self.engine = engine; self.wire = wire; self.span = span; self.stall = stall; self.total = total; self.work = work
            self.agent = agent; self.command = command; self.unbroken = unbroken; self.spanId = spanId
        }
    }

    /// A bottleneck must hold its command at least this long (the amber line): below it nothing is slow.
    public static let floorMs: Double = 500

    /// The prototype's rule. Daemon: the slowest command (not one that waits for an agent by design); its longest leaf
    /// span is the stall, the rest of the command is the daemon's work. Agent: the loop's longest turn wait, against the
    /// attempt's other effects (checks and gates excluded: an outside process's time). Ranked by stall ÷ work.
    public static func stalls(_ spans: [Span]) -> [Stall] {
        let byId = Dictionary(spans.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let kids = Dictionary(grouping: spans.filter { $0.parent != nil }, by: { $0.parent ?? "" })
        var out: [Stall] = []
        if let c = spans.filter({ $0.isCommand && !agentWaitCommands.contains($0.command) }).max(by: { $0.ms < $1.ms }) {
            let leaves = descendants(c, kids).filter { (kids[$0.id] ?? []).isEmpty }
            if let dom = leaves.max(by: { $0.ms < $1.ms }), dom.ms > 0 {
                let e = engine(span: dom.name)
                out.append(Stall(engine: e, wire: reach(dom, byId: byId),
                                 span: dom.name, stall: dom.ms, total: c.ms, work: max(0, c.ms - dom.ms), agent: false, command: c, spanId: dom.id))
            } else {
                let e = engine(command: c.command)
                out.append(Stall(engine: e, wire: e == .router ? nil : Wire(.router, e), span: c.name, stall: c.ms, total: c.ms, work: 0,
                                 agent: false, command: c, unbroken: true, spanId: c.id))
            }
        }
        let effects = Dictionary(grouping: spans.filter { $0.name == "loop.effect" && $0.parent != nil }, by: { $0.parent ?? "" })
        let waits = effects.compactMap { attempt, es in es.filter(isAgentWait).max(by: { $0.ms < $1.ms }).map { (attempt, es, $0) } }
        if let (attempt, es, w) = waits.max(by: { $0.2.ms < $1.2.ms }) {
            let work = es.filter { !isAgentWait($0) && !externalEffects.contains($0.fields["effect"] ?? "") }.reduce(0) { $0 + $1.ms }
            out.append(Stall(engine: .loop, wire: Wire(.loop, .sessions), span: "loop.effect " + (w.fields["effect"] ?? ""), stall: w.ms,
                             total: byId[attempt]?.ms ?? es.reduce(0) { $0 + $1.ms }, work: work, agent: true, spanId: w.id))
        }
        return out.sorted { $0.ratio > $1.ratio }
    }

    public static func bottleneck(_ ss: [Stall]) -> Stall? { ss.first { !$0.agent && $0.stall >= floorMs } }

    public static func descendants(_ s: Span, _ kids: [String: [Span]]) -> [Span] {
        (kids[s.id] ?? []).flatMap { [$0] + descendants($0, kids) }
    }
}
#endif
