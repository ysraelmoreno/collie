#if COLLIE_INTERNAL
import Foundation

/// `debug.baseline save|diff <name>` (#27, agent access): "did my change make Collie slower". `save` keeps a redacted
/// summary (p95 per command, RSS, fds, the slowest spans) in the daemon's debug folder; `diff` compares it with now.
/// Pure. Schema `collie.debug.baseline` version 1 (the saved file), `collie.debug.baseline.diff` version 1 (the diff).
public enum DebugBaseline {
    public static let schema = "collie.debug.baseline", diffSchema = "collie.debug.baseline.diff", version = 1

    public struct Command: Codable, Equatable, Sendable { public var count: Int; public var p95Ms: Double }
    public struct Slow: Codable, Equatable, Sendable { public var name: String; public var ms: Double }

    public struct Summary: Codable, Equatable, Sendable {
        public var schema = DebugBaseline.schema, version = DebugBaseline.version
        public var savedAt: Date
        public var windowS: Double
        public var commands: [String: Command]
        public var rssBytes: Int?, fds: Int?
        public var slowest: [Slow]
        public func encode(to e: Encoder) throws {   // every key, nulls included
            var c = e.container(keyedBy: CodingKeys.self)
            try c.encode(schema, forKey: .schema); try c.encode(version, forKey: .version); try c.encode(savedAt, forKey: .savedAt)
            try c.encode(windowS, forKey: .windowS); try c.encode(commands, forKey: .commands); try c.encode(rssBytes, forKey: .rssBytes)
            try c.encode(fds, forKey: .fds); try c.encode(slowest, forKey: .slowest)
        }
    }

    /// One command's p95 then and now.
    public struct Change: Codable, Equatable, Sendable { public var name: String; public var fromMs: Double; public var toMs: Double }

    public struct Diff: Codable, Equatable, Sendable {
        public var slower: Bool
        public var changes: [Change]
        public var text: String
    }

    /// The window's spans and samples (oldest first), names redacted (`DebugRedact`): what the file may hold.
    public static func summary(spans: [DebugBottleneck.Span], samples: [DebugSample], windowS: Double, at: Date,
                               user: [String] = DebugRedact.currentUser) -> Summary {
        var commands: [String: Command] = [:]
        for (name, ss) in Dictionary(grouping: spans.filter(\.isCommand), by: { DebugRedact.value($0.name, user: user) }) {
            let d = ss.map(\.ms).sorted()
            commands[name] = Command(count: d.count, p95Ms: d[min(d.count - 1, Int(0.95 * Double(d.count)))])   // the panel's quantile
        }
        let slow = spans.filter { !(($0.isCommand && DebugBottleneck.agentWaitCommands.contains($0.command)) || DebugBottleneck.isAgentWait($0)
                                    || $0.name == "loop.attempt") }
            .sorted { $0.ms > $1.ms }.prefix(5).map { Slow(name: DebugRedact.value($0.name, user: user), ms: $0.ms) }
        return Summary(savedAt: at, windowS: windowS, commands: commands, rssBytes: samples.last?.residentBytes, fds: samples.last?.fds,
                       slowest: Array(slow))
    }

    /// Slower: a command's p95 up by 25 % and 50 ms, RSS up by 20 % and 32 MB, or fds up by 25 % and 20.
    public static func diff(_ a: Summary, _ b: Summary, name: String) -> Diff {
        func ms(_ v: Double) -> String { v >= 1_000 ? "\((v / 100).rounded() / 10)s" : "\(Int(v.rounded()))ms" }
        func up(_ x: Double, _ y: Double, pct: Double, abs: Double) -> Bool { y - x >= abs && y >= x * (1 + pct) }
        let changes = a.commands.compactMap { k, v in b.commands[k].map { Change(name: k, fromMs: v.p95Ms, toMs: $0.p95Ms) } }
            .sorted { abs($0.toMs - $0.fromMs) > abs($1.toMs - $1.fromMs) }
        var slower = changes.contains { up($0.fromMs, $0.toMs, pct: 0.25, abs: 50) }
        if let x = a.rssBytes, let y = b.rssBytes, up(Double(x), Double(y), pct: 0.2, abs: 32 * 1_048_576) { slower = true }
        if let x = a.fds, let y = b.fds, up(Double(x), Double(y), pct: 0.25, abs: 20) { slower = true }
        let f = ISO8601DateFormatter()
        var l = ["baseline \(name) (saved \(f.string(from: a.savedAt))) vs now", "verdict: " + (slower ? "slower" : "not slower")]
        for c in changes.prefix(6) {
            let pct = c.fromMs > 0 ? " (\(c.toMs >= c.fromMs ? "+" : "")\(Int(((c.toMs - c.fromMs) / c.fromMs * 100).rounded()))%)" : ""
            l.append("p95: \(c.name) \(ms(c.fromMs)) → \(ms(c.toMs))\(pct)")
        }
        if changes.count > 6 { l.append("p95: +\(changes.count - 6) more (--json)") }
        if let x = a.rssBytes, let y = b.rssBytes { l.append("rss \(x >> 20)MB → \(y >> 20)MB, fds \(a.fds ?? 0) → \(b.fds ?? 0)") }
        if let s = b.slowest.first { l.append("slowest now: \(s.name) \(ms(s.ms))" + (a.slowest.first.map { ", was \($0.name) \(ms($0.ms))" } ?? "")) }
        return Diff(slower: slower, changes: changes, text: l.prefix(12).joined(separator: "\n"))
    }
}
#endif
