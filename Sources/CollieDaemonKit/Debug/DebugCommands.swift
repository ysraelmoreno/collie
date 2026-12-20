#if COLLIE_INTERNAL
import Foundation
import CollieCore
import CollieProtocol

/// Debug Mode (issue #27): `debug.*`, the user's and every terminal's (agents measure Collie themselves: `principal`,
/// so the admin token still never comes from inside a terminal). Absent unless the daemon runs with `DaemonConfig.debug`
/// (`DebugGate`: `COLLIE_DEBUG=1` at start; this file exists only in a `COLLIE_INTERNAL` build): unknown commands then.
/// A terminal's `out` is a file name in `debugDir`, never a path; the user's may be an absolute path.
extension CommandRouter {
    func debugCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        guard config.debug else { throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'") }
        let caller = try await principal(r, peer: peer)   // nil = the user
        let by = caller.map { "terminal:" + DebugRedact.value($0.name) } ?? "admin"
        let out = caller == nil ? str(r, "out") : nil, name = caller == nil ? nil : str(r, "out")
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
            let keys: [String: (DebugProc) -> Double] = ["cpu": \.cpuPercent, "rss": { Double($0.residentBytes) },
                                                         "fds": { Double($0.fds) }, "threads": { Double($0.threads) }]
            guard let key = keys[str(r, "by") ?? "cpu"] else { throw ProtocolError(code: .invalidArgs, message: "'by' must be cpu, rss, fds or threads") }
            let sample = await debugSampler.sample()
            let minute = DebugQuery.filter(rec.snapshot().spans, now: now, since: 60_000_000_000)
            let me = DebugProc(pid: Int(getpid()), name: "collied", terminal: nil, cpuPercent: sample.cpuPercent,
                               residentBytes: sample.residentBytes, threads: sample.threads, fds: sample.fds)
            var procs: [JSONValue] = []
            for p in ([me] + sample.procs).sorted(by: { key($0) > key($1) }) {
                guard case .object(var o) = try Self.json(p) else { continue }
                if p.pid == me.pid { o["self"] = .bool(true) }
                procs.append(.object(o))
            }
            var rows: [(name: String, count: Int, total: UInt64, max: UInt64)] = []
            for (name, ss) in Dictionary(grouping: minute, by: \.name) {
                rows.append((name, ss.count, ss.reduce(UInt64(0)) { $0 + $1.duration }, ss.map(\.duration).max() ?? 0))
            }
            rows.sort { $0.total > $1.total }
            let slowest: [JSONValue] = rows.prefix(20).map { r in
                .object(["name": .string(r.name), "count": .number(Double(r.count)), "totalMs": Self.ms(r.total), "maxMs": Self.ms(r.max)])
            }
            return .object(["sample": try Self.json(sample), "slowest": .array(slowest), "processes": .array(procs),
                            "subsystems": .array(Self.subsystems(minute))])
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
        case "debug.why":   // agents: "what is slow right now", the panel's bottleneck rule (DebugBottleneck), a summary first
            let since = try Self.duration(r, "since", unit: 1_000_000_000) ?? 300_000_000_000
            let snap = rec.snapshot()
            let spans = DebugQuery.filter(snap.spans, now: now, since: since).map { DebugBottleneck.Span($0, now: now) }
            var report = DebugWhy.report(spans: spans, samples: snap.samples.filter { $0.at >= now &- since }, gauges: snap.gauges,
                                         windowS: Double(since / 1_000_000_000))
            if flag(r, "json") { report.output = nil }
            return try Self.json(report)
        case "debug.baseline":   // agents: "did my change make Collie slower": save a summary now, diff it later
            let action = try need(r, "action"), base = try need(r, "name")
            guard DebugFileSink.validName(base) else {
                throw ProtocolError(code: .invalidArgs, message: "'name' is a plain name: letters, digits, . _ - (no path, no leading dot), at most 80")
            }
            let since = try Self.duration(r, "since", unit: 1_000_000_000) ?? 600_000_000_000
            let snap = rec.snapshot()
            let current = DebugBaseline.summary(spans: DebugQuery.filter(snap.spans, now: now, since: since).map { DebugBottleneck.Span($0, now: now) },
                                            samples: snap.samples.filter { $0.at >= now &- since }, windowS: Double(since / 1_000_000_000), at: Date())
            let file = debugDir.appendingPathComponent("baseline-\(base).json")
            switch action {
            case "save":
                try DebugFileSink.privateDir(debugDir)
                do {   // atomic: a rename replaces a link at the name, never writes through it
                    try JSONEncoder().encode(current).write(to: file, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                } catch { throw ProtocolError(code: .internal, message: "debug: cannot write the baseline: \(error.localizedDescription)") }
                return .object(["file": .string(file.path), "commands": .number(Double(current.commands.count)), "savedBy": .string(by)])
            case "diff":
                var st = stat()
                guard lstat(file.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, let data = FileManager.default.contents(atPath: file.path) else {
                    throw ProtocolError(code: .notFound, message: "No baseline '\(base)' (debug baseline save \(base))")
                }
                guard let old = try? JSONDecoder().decode(DebugBaseline.Summary.self, from: data), old.version == DebugBaseline.version else {
                    throw ProtocolError(code: .invalidArgs, message: "Baseline '\(base)' is not a version \(DebugBaseline.version) baseline: save it again")
                }
                let d = DebugBaseline.diff(old, current, name: base)
                var o: [String: JSONValue] = ["schema": .string(DebugBaseline.diffSchema), "version": .number(Double(DebugBaseline.version)),
                                              "name": .string(base), "slower": .bool(d.slower), "changes": try Self.json(d.changes),
                                              "then": try Self.json(old), "now": try Self.json(current)]
                if !flag(r, "json") { o["output"] = .string(d.text) }
                return .object(o)
            default: throw ProtocolError(code: .invalidArgs, message: "'action' must be save or diff")
            }
        case "debug.samples":
            let since = try Self.duration(r, "since", unit: 1_000_000_000)
            let samples = rec.snapshot().samples.filter { s in since.map { s.at >= now &- $0 } ?? true }
            return .object(["samples": .array(try samples.map(Self.json))])
        case "debug.record":
            switch str(r, "state") {
            case nil, "status": break
            case "on": rec.setOn(true)
            case "off": rec.setOn(false)
            case "start":
                if let s = rec.recording, s.status().stopped == nil {
                    throw ProtocolError(code: .conflict, message: "Already recording to \(s.status().files.last ?? "?") (debug record stop)")
                }
                let mb = try num(r, "max-mb", max: 1_024) ?? 64
                let ttl = try Self.duration(r, "ttl", unit: 1_000_000_000) ?? 3_600_000_000_000
                guard ttl > 0, ttl <= 86_400_000_000_000 else { throw ProtocolError(code: .invalidArgs, message: "'ttl' must be at most 24h") }
                var header = Self.buildInfo(); header["startedBy"] = by
                let sink = try DebugFileSink(dir: debugDir, out: out, name: name, maxBytes: Int(mb * 1_048_576), ttl: ttl,
                                             now: rec.now, header: header)
                _ = rec.record(to: sink)
                DebugRecorder.log.notice("debug record started: \(sink.status().files.first ?? "", privacy: .private)")
                Task { while sink.tick() { await WorkLoop.nap(.seconds(1)) } }
            case "stop": rec.recording?.stop(); DebugRecorder.log.notice("debug record stopped")
            default: throw ProtocolError(code: .invalidArgs, message: "'state' must be start, stop, status, on or off")
            }
            var o: [String: JSONValue] = ["on": .bool(rec.isOn), "recording": .bool(false), "file": .null]
            if let st = rec.recording?.status() {
                o["recording"] = .bool(st.stopped == nil)
                o["file"] = st.files.last.map(JSONValue.string) ?? .null
                o["files"] = .array(st.files.map(JSONValue.string))
                o["bytes"] = .number(Double(st.bytes)); o["maxBytes"] = .number(Double(st.maxBytes))
                o["ttlLeftS"] = .number(Double(st.ttlLeftNs / 1_000_000_000))
                o["stopped"] = st.stopped.map(JSONValue.string) ?? .null
            }
            return .object(o)
        case "debug.export":
            // ponytail: the record file's format written at once (same redaction, 0600, O_EXCL); a .zip when someone needs one
            let snap = rec.snapshot()
            var header = Self.buildInfo(); header["exportedBy"] = by
            for k in ProcessInfo.processInfo.environment.keys where k.hasPrefix("COLLIE_") { header["env.\(DebugRedact.value(k))"] = "set" }   // names only, never a value
            let sink = try DebugFileSink(dir: debugDir, out: out, name: name, maxBytes: 256 * 1_048_576, ttl: .max / 2,
                                         now: rec.now, header: header, prefix: "export")
            snap.spans.forEach(sink.write(span:))
            snap.samples.forEach(sink.write(sample:))
            sink.write(counters: snap.counters, gauges: snap.gauges)
            sink.stop("export")
            let st = sink.status()
            return .object(["file": st.files.first.map(JSONValue.string) ?? .null, "files": .array(st.files.map(JSONValue.string)),
                            "bytes": .number(Double(st.bytes)), "spans": .number(Double(snap.spans.count)),
                            "samples": .number(Double(snap.samples.count)), "complete": .bool(st.stopped == "export")])
        default: throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'")
        }
    }

    /// Where record files and exports go: `debug/` in the support root, the user's alone (0700).
    var debugDir: URL { config.paths.root.appendingPathComponent("debug") }

    /// The header of a record file or an export: what build wrote it. No path, no user, no environment value.
    static func buildInfo() -> [String: String] {
        let info = Bundle.main.infoDictionary ?? [:], os = ProcessInfo.processInfo.operatingSystemVersion
        #if DEBUG
        let config = "debug"
        #else
        let config = "release"
        #endif
        return ["process": DebugRedact.value(ProcessInfo.processInfo.processName), "internal": "true", "config": config,
                "version": DebugRedact.value(info["CFBundleShortVersionString"] as? String ?? "dev"),
                "build": DebugRedact.value(info["CFBundleVersion"] as? String ?? "dev"),
                "macOS": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", "protocol": String(Protocol.version)]
    }

    /// One sampler beat now (what `run` does each second): a sample into the recorder and its record file.
    func debugTick() async { Debug.shared.add(await debugSampler.sample()) }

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

    /// Wall time per subsystem (the span name before its first dot: cmd, loop, session, ctx), largest first. A span
    /// nested in one of its own subsystem is inside its parent's time already and is not added again. Wall time, not CPU:
    /// the daemon's threads are shared, so CPU per subsystem has no reading of its own.
    static func subsystems(_ spans: [DebugSpan]) -> [JSONValue] {
        func sub(_ name: String) -> String { String(name.prefix { $0 != "." }) }
        let names = Dictionary(spans.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var rows: [String: (count: Int, total: UInt64)] = [:]
        for s in spans where s.parent.flatMap({ names[$0] }).map({ sub($0) != sub(s.name) }) ?? true {
            rows[sub(s.name), default: (0, 0)].count += 1
            rows[sub(s.name), default: (0, 0)].total += s.duration
        }
        return rows.sorted { $0.value.total > $1.value.total }.map { k, v in
            .object(["name": .string(k), "count": .number(Double(v.count)), "totalMs": ms(v.total)])
        }
    }

    private static func json<T: Encodable>(_ s: T) throws(ProtocolError) -> JSONValue {
        do { return try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(s)) }
        catch { throw ProtocolError(code: .internal, message: "sample: \(error)") }
    }
}
#endif
