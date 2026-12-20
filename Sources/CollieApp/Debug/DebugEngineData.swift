#if COLLIE_INTERNAL
import Foundation
import CollieCore

/// Slice 2 of the panel (#27, step 4): what the Loop, Sessions, Memory and context and Timeline tabs read out of the
/// span ring and the samples. Pure functions over the last poll, built in the views (a few hundred spans at most).
extension DebugPanel {
    // MARK: Loop

    /// One attempt of the loop: its `loop.attempt` span when it has ended (it is recorded only then), else gathered
    /// from its children (`loop.effect`, `loop.event`, `loop.packet`), which name the attempt by their parent id.
    struct Attempt: Identifiable, Equatable, Sendable {
        var id: String
        var span: Span?
        var work: String, task: String, attempt: String
        var effects: [Span], events: [Span]
        var packet: Span?
        var running: Bool { span == nil }
        /// Its time: the span's, or (still running) from the first child to now.
        var ms: Double { span?.ms ?? (effects + events).map(\.agoMs).max() ?? 0 }
        var agoMs: Double { span?.agoMs ?? (effects + events).map(\.agoMs).max() ?? 0 }
        /// The phase it is in: the last `loop.event`'s `to`.
        var phase: String? { events.min { $0.agoMs < $1.agoMs }?.fields["to"] }
    }

    static func attempts(_ spans: [Span]) -> [Attempt] {
        let byId = Dictionary(spans.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var kids: [String: [Span]] = [:]
        for s in spans where s.name.hasPrefix("loop.") && s.name != "loop.attempt" {
            // a packet mark nests under the effect that built the prompt: it belongs to that effect's attempt
            guard var p = s.parent else { continue }
            if let up = byId[p], up.name == "loop.effect", let pp = up.parent { p = pp }
            kids[p, default: []].append(s)
        }
        var ids = Set(kids.keys)
        for s in spans where s.name == "loop.attempt" { ids.insert(s.id) }
        return ids.map { id in
            let k = kids[id] ?? [], span = byId[id].flatMap { $0.name == "loop.attempt" ? $0 : nil }
            let packet = k.first { $0.name == "loop.packet" }
            func f(_ key: String) -> String { span?.fields[key] ?? packet?.fields[key] ?? "?" }
            return Attempt(id: id, span: span, work: f("work"), task: f("task"), attempt: f("attempt"),
                           effects: k.filter { $0.name == "loop.effect" }.sorted { $0.agoMs > $1.agoMs },
                           events: k.filter { $0.name == "loop.event" }.sorted { $0.agoMs > $1.agoMs }, packet: packet)
        }
        .sorted { $0.agoMs < $1.agoMs }
    }

    // MARK: Sessions

    /// One terminal as the probes and the sampler saw it in the window.
    struct Session: Identifiable, Equatable, Sendable {
        var id: String
        var turns = 0, continued = 0
        var lastTurnAgoMs: Double?
        var gitWaitMs: [Double] = []
        var stopAskMs: [Double] = []
        var rotations: [Span] = []
        var injections: [Span] = []
        var procs: [DebugProc] = []
        var cpu: Double { procs.reduce(0) { $0 + $1.cpuPercent } }
        var rss: Int { procs.reduce(0) { $0 + $1.residentBytes } }
        var lastRotation: String? { rotations.min { $0.agoMs < $1.agoMs }?.fields["outcome"] }
        var injectedTokens: Int { injections.reduce(0) { $0 + (Int($1.fields["tokens"] ?? "") ?? 0) } }
    }

    static func sessions(_ spans: [Span], latest: DebugSample?) -> [Session] {
        var out: [String: Session] = [:]
        for s in spans {
            guard let t = s.fields["terminal"] else { continue }
            var x = out[t] ?? Session(id: t)
            switch s.name {
            case "session.turnEnd": x.turns += 1; x.lastTurnAgoMs = min(x.lastTurnAgoMs ?? .infinity, s.agoMs)
            case "session.turnContinued": x.continued += 1
            case "session.turnGitWait": x.gitWaitMs.append(s.ms)
            case "session.stopAsk": x.stopAskMs.append(s.ms)
            case "ctx.rotation": x.rotations.append(s)
            case "memory.inject": x.injections.append(s)
            default: continue
            }
            out[t] = x
        }
        for p in latest?.procs ?? [] {
            guard let t = p.terminal else { continue }
            out[t, default: Session(id: t)].procs.append(p)
        }
        return out.values.sorted { ($0.lastTurnAgoMs ?? .infinity, $0.id) < ($1.lastTurnAgoMs ?? .infinity, $1.id) }
    }

    // MARK: Memory and context

    struct Context: Sendable {
        var wraps = 0, wrapMs: [Double] = []
        var stateWrites = 0, stateBytes = 0
        var resultPuts = 0, resultBytes = 0, evictions = 0
        var rotations: [String: Int] = [:]
        /// channel → (count, tokens).
        var injections: [String: (count: Int, tokens: Int)] = [:]
        var dreamGates: [String: Int] = [:]
        var lastDream: Span?
    }

    static func context(_ spans: [Span]) -> Context {
        var c = Context()
        func n(_ s: Span, _ k: String) -> Int { Int(s.fields[k] ?? "") ?? 0 }
        for s in spans {
            switch s.name {
            case "ctx.wrap": c.wraps += 1; c.wrapMs.append(s.ms)
            case "ctx.state.write": c.stateWrites += 1; c.stateBytes += n(s, "bytes")
            case "ctx.result.put": c.resultPuts += 1; c.resultBytes += n(s, "bytes")
            case "ctx.result.evict": c.evictions += 1
            case "ctx.rotation": c.rotations[s.fields["outcome"] ?? "?", default: 0] += 1
            case "memory.inject":
                let ch = s.fields["channel"] ?? "?", old = c.injections[ch] ?? (0, 0)
                c.injections[ch] = (old.count + 1, old.tokens + n(s, "tokens"))
            case "dream.gate":
                c.dreamGates[s.fields["outcome"] ?? "?", default: 0] += 1
                if c.lastDream.map({ s.agoMs < $0.agoMs }) ?? true { c.lastDream = s }
            default: continue
            }
        }
        return c
    }

    /// The all-time counters of one family (`debug.status`: every span name is counted when recorded).
    static func counters(_ status: Status?, prefix: String) -> [(name: String, count: Int)] {
        (status?.counters ?? [:]).filter { $0.key.hasPrefix(prefix) }.map { ($0.key, Int($0.value)) }.sorted { $0.name < $1.name }
    }

    // MARK: Timeline

    /// One bar (or a tick, for a mark) on an engine's lane: `start`/`end` in ms before the answer (start ≥ end).
    struct Bar: Identifiable, Equatable, Sendable {
        var span: Span
        var id: String { span.id }
        var start: Double { span.agoMs }
        var end: Double { max(0, span.agoMs - span.ms) }
        var isMark: Bool { span.ms == 0 }
    }

    /// The window's spans by engine, the command spans on the router's lane; `loop.attempt` (one long bar that hides its
    /// effects) left out.
    static func lanes(_ spans: [Span], window: Double) -> [(engine: Engine, bars: [Bar])] {
        let inWindow = spans.filter { $0.agoMs <= window && $0.name != "loop.attempt" }
        let g = Dictionary(grouping: inWindow, by: { engine(span: $0.name) })
        return Engine.allCases.filter { $0 != .app }.map { e in (e, (g[e] ?? []).map(Bar.init).sorted { $0.start > $1.start }) }
    }

    // MARK: cross-links

    /// The tab that shows an engine in depth.
    static func tab(for e: Engine) -> Tab {
        switch e {
        case .app, .router: .commands
        case .loop: .loop
        case .sessions: .sessions
        case .memory, .context, .dreaming: .memory
        }
    }
}
#endif
