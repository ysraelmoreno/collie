#if COLLIE_INTERNAL
import Foundation
import Synchronization
import os
import CollieCore

/// Debug Mode (issue #27, approach A): the probes' one place. Spans, counters and gauges go into bounded rings in
/// memory, nothing on disk. Off, every probe costs one relaxed atomic load: fields are autoclosures and never built.
/// Spans carry ids, names and sizes only, never prompt, memory or file text.
final class DebugRecorder: Sendable {
    /// A span begun and not yet ended (nil from `begin` when the recorder is off).
    struct Handle: Sendable, Equatable {
        let id: UInt64
        let parent: UInt64?, name: String, start: UInt64, fields: [String: String]
    }

    struct Snapshot: Sendable {
        var on: Bool
        var spans: [DebugSpan]
        var spanBytes: Int, spanDrops: Int
        var samples: [DebugSample]
        var sampleBytes: Int, sampleDrops: Int
        var counters: [String: Int]
        var gauges: [String: Int]
    }

    private struct State {
        var spans: DebugRing<DebugSpan>
        var samples: DebugRing<DebugSample>
        var counters: [String: Int] = [:]
        var gauges: [String: Int] = [:]
        var nextId: UInt64 = 1
        /// The record file (`debug.record start`); kept once stopped, for `status`.
        var sink: DebugFileSink?
    }

    /// The span a probe nests under when it names no parent: set for the length of `span`/`measure`.
    @TaskLocal static var current: UInt64?

    let now: @Sendable () -> UInt64
    let limits: (spanCount: Int, spanBytes: Int, sampleCount: Int, sampleBytes: Int)
    private let on = Atomic<Bool>(false)
    private let state: Mutex<State>

    /// Defaults: 2 MB in all (1.5 MB of spans, 0.5 MB of samples: an hour at 1 Hz).
    init(now: @escaping @Sendable () -> UInt64 = { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }, spanCount: Int = 20_000,
         spanBytes: Int = 1_536 * 1024, sampleCount: Int = 3_600, sampleBytes: Int = 512 * 1024) {
        self.now = now
        self.limits = (spanCount, spanBytes, sampleCount, sampleBytes)
        self.state = Mutex(State(spans: DebugRing(maxCount: spanCount, maxBytes: spanBytes),
                                 samples: DebugRing(maxCount: sampleCount, maxBytes: sampleBytes)))
    }

    var isOn: Bool { on.load(ordering: .relaxed) }
    func setOn(_ value: Bool) { on.store(value, ordering: .relaxed) }

    func begin(_ name: String, parent: UInt64? = nil, fields: @autoclosure () -> [String: String] = [:]) -> Handle? {
        guard isOn else { return nil }
        let id = state.withLock { s in defer { s.nextId += 1 }; return s.nextId }
        return Handle(id: id, parent: parent ?? Self.current, name: name, start: now(), fields: fields())
    }

    func end(_ h: Handle?, _ more: @autoclosure () -> [String: String] = [:]) {
        guard let h else { return }
        let t = now()
        var f = h.fields
        for (k, v) in more() { f[k] = v }
        let s = DebugSpan(id: h.id, parent: h.parent, name: h.name, start: h.start, duration: t >= h.start ? t - h.start : 0, fields: f)
        let sink = state.withLock { st in st.spans.append(s, cost: s.cost); st.counters[s.name, default: 0] += 1; return st.sink }
        sink?.write(span: s)
        // ponytail: an event at the end carrying the length, not a begin/end interval; carry the interval state in Handle
        // if Instruments' timeline needs bars
        if Self.signposter.isEnabled {
            Self.signposter.emitEvent("span", "\(DebugRedact.value(s.name), privacy: .public) \(s.duration / 1_000, privacy: .public) us")
        }
    }

    /// The OSLog sink (Console, and Instruments' os_signpost track): subsystem `collie.debug`. Span names only, redacted.
    static let log = Logger(subsystem: "collie.debug", category: "spans")
    static let signposter = OSSignposter(logger: log)

    /// An instant: a span of no length.
    func mark(_ name: String, parent: UInt64? = nil, fields: @autoclosure () -> [String: String] = [:]) {
        guard isOn else { return }
        end(begin(name, parent: parent, fields: fields()))
    }

    /// `body` timed as one span; spans begun inside nest under it.
    func span<T, E: Error>(_ name: String, parent: UInt64? = nil, fields: @autoclosure () -> [String: String] = [:],
                                  isolation: isolated (any Actor)? = #isolation, _ body: () async throws(E) -> T) async throws(E) -> T {
        guard let h = begin(name, parent: parent, fields: fields()) else { return try await body() }
        defer { end(h) }
        let r: Result<T, E> = await Self.$current.withValue(h.id) {
            do throws(E) { return .success(try await body()) } catch { return .failure(error) }
        }
        return try r.get()
    }

    /// The synchronous `span`.
    func measure<T, E: Error>(_ name: String, parent: UInt64? = nil, fields: @autoclosure () -> [String: String] = [:],
                                     _ body: () throws(E) -> T) throws(E) -> T {
        guard let h = begin(name, parent: parent, fields: fields()) else { return try body() }
        defer { end(h) }
        let r: Result<T, E> = Self.$current.withValue(h.id) {
            do throws(E) { return .success(try body()) } catch { return .failure(error) }
        }
        return try r.get()
    }

    func count(_ name: String, by n: Int = 1) {
        guard isOn else { return }
        state.withLock { $0.counters[name, default: 0] += n }
    }

    func gauge(_ name: String, _ value: Int) {
        guard isOn else { return }
        state.withLock { $0.gauges[name] = value }
    }

    func add(_ sample: DebugSample) {
        guard isOn else { return }
        let (sink, counters, gauges) = state.withLock { s in
            s.samples.append(sample, cost: sample.cost)
            return (s.sink, s.sink == nil ? [:] : s.counters, s.sink == nil ? [:] : s.gauges)
        }
        sink?.write(sample: sample); sink?.write(counters: counters, gauges: gauges)
    }

    /// Sets the record file; returns the one it replaces.
    func record(to sink: DebugFileSink?) -> DebugFileSink? {
        state.withLock { s in defer { s.sink = sink }; return s.sink }
    }
    var recording: DebugFileSink? { state.withLock { $0.sink } }

    func snapshot() -> Snapshot {
        let on = isOn
        return state.withLock { s in
            Snapshot(on: on, spans: Array(s.spans.elements), spanBytes: s.spans.bytes, spanDrops: s.spans.dropped,
                     samples: Array(s.samples.elements), sampleBytes: s.samples.bytes, sampleDrops: s.samples.dropped,
                     counters: s.counters, gauges: s.gauges)
        }
    }
}

extension Debug {
    /// The daemon's recorder. Turned on by a `collied` with `DaemonConfig.debug`; `debug.record off|on` pauses it.
    static let shared = DebugRecorder()
}
#endif
