#if COLLIE_INTERNAL
import Foundation
import CollieCore
import CollieProtocol

/// Debug Mode (issue #27): `debug.*`, the user's alone (`adminOnly`: never a terminal), read only. Absent unless the
/// daemon runs with `DaemonConfig.debug` (`DebugGate`: `COLLIE_DEBUG=1` at start; this file exists only in a `COLLIE_INTERNAL` build): unknown commands then.
extension CommandRouter {
    func debugCommand(_ r: Request, peer: pid_t) async throws(ProtocolError) -> JSONValue {
        guard config.debug else { throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'") }
        try await adminOnly(r, peer: peer)
        let rec = Debug.shared, now = rec.now()
        switch r.command {
        case "debug.status":
            let s = rec.snapshot(), l = rec.limits
            return .object(["on": .bool(s.on), "samplerHz": .number(1),
                            "spans": Self.ring(s.spans.count, s.spanBytes, s.spanDrops, l.spanCount, l.spanBytes),
                            "samples": Self.ring(s.samples.count, s.sampleBytes, s.sampleDrops, l.sampleCount, l.sampleBytes),
                            "counters": .object(s.counters.mapValues { .number(Double($0)) }),
                            "gauges": .object(s.gauges.mapValues { .number(Double($0)) })])
        case "debug.top":
            let sample = await debugSampler.sample()
            let minute = DebugQuery.filter(rec.snapshot().spans, now: now, since: 60_000_000_000)
            var rows: [(name: String, count: Int, total: UInt64, max: UInt64)] = []
            for (name, ss) in Dictionary(grouping: minute, by: \.name) {
                rows.append((name, ss.count, ss.reduce(UInt64(0)) { $0 + $1.duration }, ss.map(\.duration).max() ?? 0))
            }
            rows.sort { $0.total > $1.total }
            let slowest: [JSONValue] = rows.prefix(20).map { r in
                .object(["name": .string(r.name), "count": .number(Double(r.count)), "totalMs": Self.ms(r.total), "maxMs": Self.ms(r.max)])
            }
            return .object(["sample": try Self.json(sample), "slowest": .array(slowest)])
        case "debug.spans":
            let since = try Self.duration(r, "since", unit: 1_000_000_000), slow = try Self.duration(r, "slow", unit: 1_000_000)
            let limit = Int(try num(r, "limit", max: 20_000) ?? 200)
            let spans = DebugQuery.filter(rec.snapshot().spans, now: now, since: since, name: str(r, "name"), slowerThan: slow).suffix(limit)
            return .object(["spans": .array(spans.map { Self.view($0, now: now) })])
        case "debug.trace":
            guard let id = UInt64(try need(r, "id")) else { throw ProtocolError(code: .invalidArgs, message: "'id' must be a span id") }
            guard let tree = DebugQuery.tree(id, in: rec.snapshot().spans) else {
                throw ProtocolError(code: .notFound, message: "No span \(id) (the ring may have dropped it)")
            }
            return .object(["tree": Self.view(tree, now: now)])
        case "debug.samples":
            let since = try Self.duration(r, "since", unit: 1_000_000_000)
            let samples = rec.snapshot().samples.filter { s in since.map { s.at >= now &- $0 } ?? true }
            return .object(["samples": .array(try samples.map(Self.json))])
        case "debug.record":
            switch str(r, "state") {
            case nil: break
            case "on": rec.setOn(true)
            case "off": rec.setOn(false)
            default: throw ProtocolError(code: .invalidArgs, message: "'state' must be on or off")
            }
            return .object(["on": .bool(rec.isOn), "file": .null])   // ponytail: no recording to a file yet (rollout step 5)
        default: throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'")
        }
    }

    /// The 1 Hz sampler, for as long as this router lives.
    func debugStartSampler() {
        let s = debugSampler
        Task { await s.run(into: Debug.shared) { [weak self] in self != nil } }
    }

    /// Each running terminal's PTY pid, for the sampler.
    func debugTerminalPids() async -> [String: pid_t] {
        var out: [String: pid_t] = [:]
        for t in ws.terminals { if let p = await registry.process(t.id), p.isRunning { out[t.id.uuidString] = p.pid } }
        return out
    }

    /// The command span's closing fields: caller kind (at begin), bytes in and out, result kind. Sizes only, never text.
    static func debugFields(_ req: Request, _ resp: Response) -> [String: String] {
        var f = ["bytesIn": String(encodedSize(req.args)), "bytesOut": String(resp.result.map(encodedSize) ?? 0)]
        if let e = resp.error { f["result"] = "error"; f["code"] = String(describing: e.code) }
        else if case .object(let o)? = resp.result, o["ref"] != nil, o["truncated"] == .bool(true) { f["result"] = "wrapped" }
        else { f["result"] = "ok" }
        if req.command == "work.hook", case .string(let h)? = req.args["hook"] { f["hook"] = String(h.prefix(40)) }
        if req.command == "plugin.hook", case .string(let h)? = req.args["event"] { f["hook"] = String(h.prefix(40)) }
        return f
    }

    private static func encodedSize<T: Encodable>(_ v: T) -> Int { (try? JSONEncoder().encode(v).count) ?? 0 }

    private static func duration(_ r: Request, _ k: String, unit: UInt64) throws(ProtocolError) -> UInt64? {
        guard case .string(let s)? = r.args[k] else {
            if case .number(let n)? = r.args[k], n >= 0 { return UInt64(n) * unit }
            return nil
        }
        guard let d = DebugQuery.duration(s, unit: unit) else {
            throw ProtocolError(code: .invalidArgs, message: "'\(k)' must be a duration: 500ms, 30s, 5m, 1h")
        }
        return d
    }

    private static func ms(_ ns: UInt64) -> JSONValue { .number((Double(ns) / 1_000).rounded() / 1_000) }

    private static func ring(_ count: Int, _ bytes: Int, _ drops: Int, _ maxCount: Int, _ maxBytes: Int) -> JSONValue {
        .object(["count": .number(Double(count)), "bytes": .number(Double(bytes)), "dropped": .number(Double(drops)),
                 "maxCount": .number(Double(maxCount)), "maxBytes": .number(Double(maxBytes))])
    }

    /// Ids as strings (a span id is a UInt64, past a double's exact range in principle); times as ms.
    private static func view(_ s: DebugSpan, now: UInt64) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(String(s.id)), "name": .string(s.name), "ms": ms(s.duration),
                                      "agoMs": ms(now &- s.start), "fields": .object(s.fields.mapValues(JSONValue.string))]
        if let p = s.parent { o["parent"] = .string(String(p)) }
        return .object(o)
    }

    private static func view(_ t: DebugTree, now: UInt64) -> JSONValue {
        guard case .object(var o) = view(t.span, now: now) else { return .null }
        o["children"] = .array(t.children.map { view($0, now: now) })
        return .object(o)
    }

    private static func json(_ s: DebugSample) throws(ProtocolError) -> JSONValue {
        do { return try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(s)) }
        catch { throw ProtocolError(code: .internal, message: "sample: \(error)") }
    }
}
#endif
