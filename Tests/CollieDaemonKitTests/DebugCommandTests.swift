#if COLLIE_INTERNAL   // Debug Mode is internal: COLLIE_INTERNAL=1 scripts/dev/test-filter.sh DebugCommandTests
import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Debug Mode (#27), end to end through the socket. Serialized: a daemon with `debug` on turns the process-wide
/// recorder (`Debug.shared`) on, and `debug.record off` pauses it for everyone.
private func call(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:], terminal: (UUID, String)? = nil) async throws -> Response {
    try await send(p, Request(id: "c", terminalId: terminal?.0.uuidString, token: terminal?.1 ?? d.adminToken, command: cmd, args: args))
}
private func bytes(_ r: Response) throws -> Data {
    let e = JSONEncoder(); e.outputFormatting = .sortedKeys
    return try e.encode(r)
}
private func obj(_ r: Response) -> [String: JSONValue] { if case .object(let o)? = r.result { o } else { [:] } }
private func array(_ v: JSONValue?) -> [JSONValue] { if case .array(let a)? = v { a } else { [] } }

@Suite(.serialized) struct DebugCommandTests {
    /// An internal build without `COLLIE_DEBUG=1` at start (`DebugGate`): the surface is absent: every `debug.*` is unknown.
    @Test func disabledDaemonAnswersUnknownCommand() async throws {
        try await withDaemon(configure: { $0.debug = false }) { d, p in
            for c in ["debug.status", "debug.top", "debug.spans", "debug.samples", "debug.record", "debug.export"] {
                let r = try await call(d, p, c)
                #expect(!r.ok && r.error?.code == .invalidArgs && r.error?.message == "Unknown command '\(c)'", "\(c): \(r)")
            }
            let t = try await call(d, p, "debug.trace", ["id": .string("1")])
            #expect(t.error?.message == "Unknown command 'debug.trace'")
        }
    }

    /// The user's alone: a terminal's token is refused, the admin token from the app answers.
    @Test func adminOnlyAndTerminalsRefused() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            let tid = UUID(), token = await d.router.auth.issue(for: tid)
            let refused = try await call(d, p, "debug.status", terminal: (tid, token))
            #expect(!refused.ok && refused.error?.code == .unauthorized, "\(refused)")
            let ok = try await call(d, p, "debug.status")
            #expect(ok.ok && obj(ok)["on"] == .bool(true), "\(ok)")
            #expect(Commands.spec("debug.status")?.exposedToMCP == false && Commands.spec("debug.record")?.exposedToMCP == false
                    && Commands.spec("debug.export")?.exposedToMCP == false)
        }
    }

    /// Probes on or paused, every command answers the same bytes.
    @Test func answersAreByteIdenticalWithDebugOnAndOff() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            let tid = UUID(), token = await d.router.auth.issue(for: tid)
            func round() async throws -> [Data] {
                [try bytes(try await call(d, p, "paddock.list")), try bytes(try await call(d, p, "admin.language")),
                 try bytes(try await call(d, p, "admin.sandbox")), try bytes(try await call(d, p, "state.show")),
                 try bytes(try await call(d, p, "list", terminal: (tid, token))), try bytes(try await call(d, p, "nope.nothing"))]
            }
            let on = try await round()
            #expect(obj(try await call(d, p, "debug.record", ["state": .string("off")]))["on"] == .bool(false))
            let off = try await round()
            _ = try await call(d, p, "debug.top", ["by": .string("rss")])   // reading the process table changes no answer either
            #expect(obj(try await call(d, p, "debug.record", ["state": .string("on")]))["on"] == .bool(true))
            let onAgain = try await round()
            #expect(try await call(d, p, "debug.record", ["state": .string("start")]).ok)
            let recording = try await round()   // every span also goes to the record file
            #expect(try await call(d, p, "debug.record", ["state": .string("stop")]).ok)
            #expect(on == off && off == onAgain && onAgain == recording)
        }
    }

    /// `debug.top --by`: the daemon and its child processes sorted by the column asked for, and wall time per subsystem.
    @Test func topSortsProcessesByTheColumnAsked() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            #expect(try await call(d, p, "paddock.list").ok)
            for by in ["cpu", "rss", "fds", "threads"] {
                let r = try await call(d, p, "debug.top", ["by": .string(by)])
                let rows = array(obj(r)["processes"])
                let key = ["cpu": "cpuPercent", "rss": "residentBytes", "fds": "fds", "threads": "threads"][by]!
                let values: [Double] = rows.compactMap { if case .object(let o) = $0, case .number(let n)? = o[key] { n } else { nil } }
                #expect(!rows.isEmpty && values.count == rows.count && values == values.sorted(by: >), "\(by): \(r)")
                #expect(rows.contains { if case .object(let o) = $0 { o["self"] == .bool(true) } else { false } })
            }
            let subs = array(obj(try await call(d, p, "debug.top"))["subsystems"])
            #expect(subs.contains { if case .object(let o) = $0 { o["name"] == .string("cmd") } else { false } }, "\(subs)")
            #expect(try await call(d, p, "debug.top", ["by": .string("mood")]).error?.code == .invalidArgs)
        }
    }

    /// `debug.record start|status|stop`: a private file under the support root's debug/ folder that never holds what
    /// a hostile caller put in a command (an api key, an email, a home path with the user's name, prompt text).
    @Test func recordToFileRedactsHostileInput() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            let start = try await call(d, p, "debug.record", ["state": .string("start"), "max-mb": .number(2)])
            guard case .string(let file)? = obj(start)["file"] else { Issue.record("\(start)"); return }
            #expect(file.hasPrefix(p.root.appendingPathComponent("debug").path) && obj(start)["recording"] == .bool(true), "\(start)")
            #expect(try await call(d, p, "debug.record", ["state": .string("start")]).error?.code == .conflict)
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            _ = try await call(d, p, "work.hook", ["hook": .string("sk-ant-api03-HOSTILEKEY0123456789"), "prompt": .string("SECRET PROMPT TEXT")])
            _ = try await call(d, p, "plugin.hook", ["event": .string("someone@example.com")])
            _ = try await call(d, p, "nope.\(home)/notes", ["key": .string("sk-ant-api03-HOSTILEKEY0123456789")])
            #expect(try await call(d, p, "paddock.list").ok)
            await d.router.debugTick()   // one sampler tick into the file, without waiting for the 1 Hz beat
            let stop = try await call(d, p, "debug.record", ["state": .string("stop")])
            #expect(obj(stop)["recording"] == .bool(false) && obj(stop)["stopped"] == .string("stopped"), "\(stop)")
            #expect(obj(try await call(d, p, "debug.record", ["state": .string("status")]))["recording"] == .bool(false))
            let text = try array(obj(stop)["files"]).map { f -> String in
                guard case .string(let path) = f else { return "" }
                return try String(contentsOfFile: path, encoding: .utf8)
            }.joined()
            #expect(text.contains("cmd.paddock.list") && text.contains("\"sample\""), "\(text.prefix(400))")
            for bad in ["sk-ant", "HOSTILE", "example.com", "SECRET", home, NSUserName(), "/Users/"] {
                #expect(!text.contains(bad), "the record holds \(bad)")
            }
            #expect(try await call(d, p, "debug.record", ["state": .string("start"), "out": .string("relative.jsonl")]).error?.code == .invalidArgs)
        }
    }

    /// `debug.export`: what the rings hold now, in one private file with the build and the COLLIE_* switch names, and
    /// none of what a hostile caller sent (an api key, an email, a home path with the user's name, prompt text).
    @Test func exportIsOnePrivateRedactedFile() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            _ = try await call(d, p, "work.hook", ["hook": .string("sk-ant-api03-HOSTILEKEY0123456789"), "prompt": .string("SECRET PROMPT TEXT")])
            _ = try await call(d, p, "plugin.hook", ["event": .string("someone@example.com")])
            _ = try await call(d, p, "nope.\(home)/notes")
            #expect(try await call(d, p, "paddock.list").ok)
            await d.router.debugTick()
            let tid = UUID(), token = await d.router.auth.issue(for: tid)
            #expect(try await call(d, p, "debug.export", terminal: (tid, token)).error?.code == .unauthorized)
            let r = try await call(d, p, "debug.export")
            guard case .string(let file)? = obj(r)["file"] else { Issue.record("\(r)"); return }
            #expect(file.hasPrefix(p.root.appendingPathComponent("debug").path) && obj(r)["complete"] == .bool(true), "\(r)")
            let mode = (try FileManager.default.attributesOfItem(atPath: file))[.posixPermissions] as? Int
            #expect(mode == 0o600)
            let text = try String(contentsOfFile: file, encoding: .utf8)
            #expect(text.contains("\"header\"") && text.contains("cmd.paddock.list") && text.contains("\"sample\"")
                    && text.contains("\"counters\"") && text.contains("\"stop\""), "\(text.prefix(400))")
            for bad in ["sk-ant", "HOSTILE", "example.com", "SECRET", home, NSUserName(), "/Users/"] {
                #expect(!text.contains(bad), "the export holds \(bad)")
            }
            #expect(try await call(d, p, "debug.export", ["out": .string(file)]).error?.code == .invalidArgs)   // never over a file
            #expect(try await call(d, p, "debug.export", ["out": .string("rel.jsonl")]).error?.code == .invalidArgs)
        }
    }

    /// One span per command, with caller kind, sizes and result kind; a trace opens its tree.
    @Test func commandsLeaveSpansAndTraces() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            #expect(try await call(d, p, "paddock.list").ok)
            let r = try await call(d, p, "debug.spans", ["name": .string("cmd.paddock.list")])
            let spans = array(obj(r)["spans"])
            guard case .object(let s)? = spans.last, case .object(let f)? = s["fields"], case .string(let id)? = s["id"] else {
                Issue.record("no span: \(r)"); return
            }
            #expect(f["caller"] == .string("admin") && f["result"] == .string("ok") && f["bytesOut"] != nil && f["bytesIn"] != nil, "\(f)")
            let t = try await call(d, p, "debug.trace", ["id": .string(id)])
            guard case .object(let root)? = obj(t)["tree"], root["children"] != nil else { Issue.record("\(t)"); return }
            #expect(root["name"] == .string("cmd.paddock.list"))
            #expect(try await call(d, p, "debug.trace", ["id": .string("999999999")]).error?.code == .notFound)
            let slow = try await call(d, p, "debug.spans", ["name": .string("cmd.paddock.list"), "slow": .string("1h")])
            #expect(array(obj(slow)["spans"]).isEmpty)
            #expect(try await call(d, p, "debug.spans", ["since": .string("soon")]).error?.code == .invalidArgs)
            let top = try await call(d, p, "debug.top")
            guard case .object(let sample)? = obj(top)["sample"] else { Issue.record("\(top)"); return }
            if case .number(let rss)? = sample["residentBytes"] { #expect(rss > 0) } else { Issue.record("\(sample)") }
            #expect(!array(obj(top)["slowest"]).isEmpty)
            #expect(try await call(d, p, "debug.samples", ["since": .string("10m")]).ok)
        }
    }
}
#endif
