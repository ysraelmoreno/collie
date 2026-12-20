#if COLLIE_INTERNAL
import Foundation

/// `debug.why` (#27, agent access): "what is slow right now" in one call, a summary first so it never blows an
/// agent's context. Pure: the recorder's spans, samples and gauges in, a `Report` out.
///
/// The `--json` schema, `schema: "collie.debug.why"`, `version: 1` (a field is only ever added; a removal or a change
/// of meaning bumps `version`). Times in ms, sizes in bytes, ids as strings (`debug trace <id>` opens one):
///
///     schema, version   "collie.debug.why", 1
///     windowS           seconds looked back (default 300)
///     spans             spans seen in the window
///     bottleneck        null, or {span, id, command, commandId, ms, totalMs, workMs, engine, unbroken}: the daemon's
///                       own stall (`DebugBottleneck`, the panel's rule), at least `DebugBottleneck.floorMs`
///     slowestCommand    null, or {name, id, ms}: when there is no bottleneck, the slowest command anyway
///     wait              null, or {span, id, ms, workMs}: the agent's longest turn wait; the agent's time, not the daemon's
///     slowest           up to 3 {name, id, ms, agoS}: the slowest spans, agent waits by design left out
///     waits             up to 10 {kind, name, id, ms}: abnormal waits: kind turn (a turn wait over `turnWaitMs`),
///                       gitWait (`session.turnGitWait` over `gitWaitMs`), shell (a `loop.shellWaited` mark)
///     queues            {name, value}: gauges named like a queue (queue, depth, pending) at `queueDepth` or more
///     resources         null (under two samples), or {rssFrom, rssTo, fdsFrom, fdsTo, growing: ["rss"|"fds"]}
///     output            the text summary (at most `maxLines` lines); left out when asked for json
public enum DebugWhy {
    public static let schema = "collie.debug.why", version = 1
    public static let maxLines = 12
    public static let turnWaitMs: Double = 60_000, gitWaitMs: Double = 2_000, queueDepth = 10

    public struct Ref: Codable, Equatable, Sendable { public var name: String; public var id: String; public var ms: Double }
    public struct Slow: Codable, Equatable, Sendable { public var name: String; public var id: String; public var ms: Double; public var agoS: Double }
    public struct Wait: Codable, Equatable, Sendable { public var kind: String; public var name: String; public var id: String; public var ms: Double }
    public struct Queue: Codable, Equatable, Sendable { public var name: String; public var value: Int }
    public struct Bottleneck: Codable, Equatable, Sendable {
        public var span: String, id: String?, command: String?, commandId: String?
        public var ms: Double, totalMs: Double, workMs: Double, engine: String, unbroken: Bool
    }
    public struct AgentWait: Codable, Equatable, Sendable { public var span: String; public var id: String?; public var ms: Double; public var workMs: Double }
    public struct Resources: Codable, Equatable, Sendable {
        public var rssFrom: Int, rssTo: Int, fdsFrom: Int, fdsTo: Int
        public var growing: [String]
    }

    public struct Report: Codable, Equatable, Sendable {
        public var schema = DebugWhy.schema, version = DebugWhy.version
        public var windowS: Double
        public var spans: Int
        public var bottleneck: Bottleneck?
        public var slowestCommand: Ref?
        public var wait: AgentWait?
        public var slowest: [Slow]
        public var waits: [Wait]
        public var queues: [Queue]
        public var resources: Resources?
        public var output: String?

        /// Every key, nulls included: the schema is stable, a reader never meets a missing key.
        public func encode(to e: Encoder) throws {
            var c = e.container(keyedBy: CodingKeys.self)
            try c.encode(schema, forKey: .schema); try c.encode(version, forKey: .version)
            try c.encode(windowS, forKey: .windowS); try c.encode(spans, forKey: .spans)
            try c.encode(bottleneck, forKey: .bottleneck); try c.encode(slowestCommand, forKey: .slowestCommand)
            try c.encode(wait, forKey: .wait); try c.encode(slowest, forKey: .slowest); try c.encode(waits, forKey: .waits)
            try c.encode(queues, forKey: .queues); try c.encode(resources, forKey: .resources)
            try c.encodeIfPresent(output, forKey: .output)
        }
    }

    /// `spans`: the window's spans (`DebugBottleneck.Span`, ms); `samples`: the window's samples, oldest first.
    public static func report(spans: [DebugBottleneck.Span], samples: [DebugSample], gauges: [String: Int], windowS: Double) -> Report {
        let stalls = DebugBottleneck.stalls(spans)
        let b = DebugBottleneck.bottleneck(stalls).map {
            Bottleneck(span: $0.span, id: $0.spanId, command: $0.command?.name, commandId: $0.command?.id, ms: $0.stall, totalMs: $0.total,
                       workMs: $0.work, engine: $0.engine.rawValue, unbroken: $0.unbroken)
        }
        let byDesign = spans.filter { !(($0.isCommand && DebugBottleneck.agentWaitCommands.contains($0.command)) || DebugBottleneck.isAgentWait($0)
                                       || $0.name == "loop.attempt") }
        let slowCmd = b == nil ? byDesign.filter(\.isCommand).max { $0.ms < $1.ms }.map { Ref(name: $0.name, id: $0.id, ms: $0.ms) } : nil
        let wait = stalls.first { $0.agent }.map { AgentWait(span: $0.span, id: $0.spanId, ms: $0.stall, workMs: $0.work) }
        let slowest = byDesign.filter { $0.ms > 0 }.sorted { $0.ms > $1.ms }.prefix(3)
            .map { Slow(name: $0.name, id: $0.id, ms: $0.ms, agoS: ($0.agoMs / 100).rounded() / 10) }
        var waits: [Wait] = []
        for s in spans.sorted(by: { $0.agoMs > $1.agoMs }) {
            if DebugBottleneck.isAgentWait(s), s.ms >= turnWaitMs { waits.append(Wait(kind: "turn", name: s.name + " " + (s.fields["effect"] ?? ""), id: s.id, ms: s.ms)) }
            else if s.name == "session.turnGitWait", s.ms >= gitWaitMs { waits.append(Wait(kind: "gitWait", name: s.name, id: s.id, ms: s.ms)) }
            else if s.name == "loop.shellWaited" { waits.append(Wait(kind: "shell", name: s.name, id: s.id, ms: s.ms)) }
        }
        let queues = gauges.filter { g in ["queue", "depth", "pending"].contains { g.key.lowercased().contains($0) } && g.value >= queueDepth }
            .sorted { $0.value > $1.value }.map { Queue(name: $0.key, value: $0.value) }
        var res: Resources?
        if let a = samples.first, let z = samples.last, samples.count >= 2 {
            var g: [String] = []
            if z.residentBytes - a.residentBytes >= 16 << 20, Double(z.residentBytes) >= Double(a.residentBytes) * 1.1 { g.append("rss") }
            if z.fds - a.fds >= 16, Double(z.fds) >= Double(a.fds) * 1.2 { g.append("fds") }
            res = Resources(rssFrom: a.residentBytes, rssTo: z.residentBytes, fdsFrom: a.fds, fdsTo: z.fds, growing: g)
        }
        var r = Report(windowS: windowS, spans: spans.count, bottleneck: b, slowestCommand: slowCmd, wait: wait, slowest: Array(slowest),
                       waits: Array(waits.suffix(10)), queues: queues, resources: res)
        r.output = text(r)
        return r
    }

    /// The summary an agent reads: at most `maxLines` lines, each item with its span id.
    public static func text(_ r: Report) -> String {
        func ms(_ v: Double) -> String { v >= 60_000 ? "\(Int(v / 60_000))m\(Int(v / 1_000) % 60)s" : v >= 1_000 ? "\((v / 100).rounded() / 10)s" : "\(Int(v.rounded()))ms" }
        func mb(_ b: Int) -> String { "\(b >> 20)MB" }
        var l = ["why: last \(Int(r.windowS))s, \(r.spans) spans"]
        if let b = r.bottleneck {
            l.append(b.unbroken ? "bottleneck: \(b.span) \(ms(b.ms)), no probe inside [\(b.id ?? "?")]"
                     : "bottleneck: \(b.span) \(ms(b.ms)) of \(b.command ?? "?") \(ms(b.totalMs)) (daemon work \(ms(b.workMs))) [\(b.id ?? "?")]")
        } else if let c = r.slowestCommand {
            l.append("bottleneck: none (slowest command \(c.name) \(ms(c.ms)) [\(c.id)])")
        } else { l.append("bottleneck: none (no commands)") }
        if let w = r.wait { l.append("wait: agent \(w.span) \(ms(w.ms)) (daemon work \(ms(w.workMs))): the agent's time, not the daemon's [\(w.id ?? "?")]") }
        for s in r.slowest { l.append("slow: \(s.name) \(ms(s.ms)), \(s.agoS)s ago [\(s.id)]") }
        if !r.waits.isEmpty {
            l.append("waits: " + r.waits.suffix(3).map { "\($0.kind) \(ms($0.ms)) [\($0.id)]" }.joined(separator: "; ") + (r.waits.count > 3 ? "; +\(r.waits.count - 3)" : ""))
        }
        if !r.queues.isEmpty { l.append("queues: " + r.queues.prefix(4).map { "\($0.name)=\($0.value)" }.joined(separator: " ")) }
        if let x = r.resources {
            l.append("resources: rss \(mb(x.rssFrom))→\(mb(x.rssTo)), fds \(x.fdsFrom)→\(x.fdsTo)" + (x.growing.isEmpty ? "" : ", growing: " + x.growing.joined(separator: " ")))
        }
        l.append("open one: collie debug trace <id>")
        return l.prefix(maxLines).joined(separator: "\n")
    }
}
#endif
