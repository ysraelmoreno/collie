#if COLLIE_INTERNAL
import Foundation

/// Debug Mode (issue #27, approach A), internal only: this file, like every Debug Mode file, is compiled only with
/// `COLLIE_INTERNAL` (Package.swift, `COLLIE_INTERNAL=1` while the manifest is read); a distributed build has none of it.
/// On such a build the surface still needs `collied` started with `COLLIE_DEBUG=1` (read once, like `ContextEngine`).
public enum DebugGate {
    /// Read once at start; a process restart picks up a change.
    public static let enabled: Bool = isEnabled(environment: ProcessInfo.processInfo.environment)

    /// The pure rule, for tests: exactly `1`.
    public static func isEnabled(environment: [String: String]) -> Bool { environment["COLLIE_DEBUG"] == "1" }
}

/// One timed piece of work. Ids, names and sizes only, never prompt, memory or file text. `start` is monotonic
/// nanoseconds; a mark (an instant) has `duration` 0.
public struct DebugSpan: Codable, Sendable, Equatable {
    public var id: UInt64
    public var parent: UInt64?
    public var name: String
    public var start: UInt64
    public var duration: UInt64
    public var fields: [String: String]
    public init(id: UInt64, parent: UInt64?, name: String, start: UInt64, duration: UInt64, fields: [String: String]) {
        self.id = id; self.parent = parent; self.name = name; self.start = start; self.duration = duration; self.fields = fields
    }
    /// What it weighs in the ring (an estimate: the strings plus a fixed overhead).
    public var cost: Int { 64 + name.utf8.count + fields.reduce(0) { $0 + 16 + $1.key.utf8.count + $1.value.utf8.count } }
}

/// One sampler reading of `collied`. `children`: descendant processes per terminal id; `dirBytes`: sizes of the
/// support root's growing folders (`results`, `state`, `attempts`, `metrics`, `memory`).
public struct DebugSample: Codable, Sendable, Equatable {
    public var at: UInt64
    public var cpuPercent: Double
    public var residentBytes: Int
    public var threads: Int
    public var fds: Int
    public var children: [String: Int]
    public var dirBytes: [String: Int]
    /// `collied`'s child processes (terminals' PTY trees, helpers), at most `DebugSampler.maxProcs`.
    public var procs: [DebugProc]
    public init(at: UInt64, cpuPercent: Double, residentBytes: Int, threads: Int, fds: Int, children: [String: Int], dirBytes: [String: Int],
                procs: [DebugProc] = []) {
        self.at = at; self.cpuPercent = cpuPercent; self.residentBytes = residentBytes; self.threads = threads; self.fds = fds
        self.children = children; self.dirBytes = dirBytes; self.procs = procs
    }
    public var cost: Int { 96 + children.count * 48 + dirBytes.count * 24 + procs.reduce(0) { $0 + 72 + $1.name.utf8.count } }

    /// CPU time spent over wall time passed, in percent of one core (over 100 with several cores busy).
    public static func cpuPercent(cpu: UInt64, wall: UInt64) -> Double {
        wall == 0 ? 0 : (Double(cpu) / Double(wall) * 1000).rounded() / 10
    }
}

/// One child process of `collied` in a sample: its executable's name (never its arguments), the terminal whose PTY tree
/// holds it (nil: a helper), CPU % since the last sample, resident bytes, threads, open fds.
public struct DebugProc: Codable, Sendable, Equatable {
    public var pid: Int
    public var name: String
    public var terminal: String?
    public var cpuPercent: Double
    public var residentBytes: Int
    public var threads: Int
    public var fds: Int
    public init(pid: Int, name: String, terminal: String?, cpuPercent: Double, residentBytes: Int, threads: Int, fds: Int) {
        self.pid = pid; self.name = name; self.terminal = terminal; self.cpuPercent = cpuPercent
        self.residentBytes = residentBytes; self.threads = threads; self.fds = fds
    }
}

/// A FIFO bounded by count and by bytes: a full ring drops its oldest entries and counts them; an entry bigger than
/// the whole ring is dropped and counted.
public struct DebugRing<Element> {
    public let maxCount: Int
    public let maxBytes: Int
    public private(set) var bytes = 0
    public private(set) var dropped = 0
    private var items: [Element] = []
    private var costs: [Int] = []
    private var head = 0

    public init(maxCount: Int, maxBytes: Int) { self.maxCount = maxCount; self.maxBytes = maxBytes }

    public var count: Int { items.count - head }
    public var elements: ArraySlice<Element> { items[head...] }

    public mutating func append(_ e: Element, cost: Int) {
        guard cost <= maxBytes else { dropped += 1; return }
        items.append(e); costs.append(cost); bytes += cost
        while count > maxCount || bytes > maxBytes { bytes -= costs[head]; head += 1; dropped += 1 }
        // ponytail: amortized compaction (a slice copy when half the storage is dead); a true circular buffer if it shows up
        if head > 256 && head * 2 > items.count { items.removeFirst(head); costs.removeFirst(head); head = 0 }
    }
}

extension DebugRing: Sendable where Element: Sendable {}

/// A span and its children, children in start order.
public struct DebugTree: Codable, Sendable, Equatable {
    public var span: DebugSpan
    public var children: [DebugTree]
}

/// The `debug.spans` / `debug.trace` queries, pure.
public enum DebugQuery {
    /// `500ms`, `5s`, `5m`, `2h`, or a bare number in `unit` nanoseconds (default: seconds). nil: not a duration.
    public static func duration(_ s: String, unit: UInt64 = 1_000_000_000) -> UInt64? {
        let units: [(String, UInt64)] = [("ms", 1_000_000), ("s", 1_000_000_000), ("m", 60_000_000_000), ("h", 3_600_000_000_000)]
        for (suffix, ns) in units where s.hasSuffix(suffix) {
            guard let n = UInt64(s.dropLast(suffix.count)) else { continue }   // "5ms" is not "5m" + "s"
            return n * ns
        }
        return UInt64(s).map { $0 * unit }
    }

    /// `pattern` is a shell glob (`loop.*`, `cmd.work.*`).
    public static func matches(_ name: String, _ pattern: String) -> Bool { fnmatch(pattern, name, 0) == 0 }

    /// Spans that started within `since` of `now`, whose name matches `name`, and that took longer than `slowerThan`.
    public static func filter(_ spans: some Sequence<DebugSpan>, now: UInt64, since: UInt64? = nil, name: String? = nil,
                              slowerThan: UInt64? = nil) -> [DebugSpan] {
        spans.filter { s in
            (since.map { s.start >= now &- $0 } ?? true) && (name.map { matches(s.name, $0) } ?? true)
                && (slowerThan.map { s.duration > $0 } ?? true)
        }
    }

    /// The tree under span `id`; nil when the ring no longer holds it.
    public static func tree(_ id: UInt64, in spans: [DebugSpan]) -> DebugTree? {
        let byParent = Dictionary(grouping: spans, by: { $0.parent ?? 0 })   // ids start at 1: 0 holds the roots
        func build(_ s: DebugSpan) -> DebugTree {
            DebugTree(span: s, children: (byParent[s.id] ?? []).sorted { $0.start < $1.start }.map(build))
        }
        return spans.first { $0.id == id }.map(build)
    }
}
#endif
