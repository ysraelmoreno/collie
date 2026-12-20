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

    /// A forged token with a real terminal's id: the command is refused and its span names no terminal (the name
    /// comes only after the token check).
    @Test func forgedTokenSpanNamesNoTerminal() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            let a = try await spawn(d, p, "victim", preset: "custom", command: "exec sleep 300")
            let tid = try #require(UUID(uuidString: a.id))
            #expect(try await call(d, p, "debug.status", terminal: (tid, "forged")).error?.code == .unauthorized)
            let spans = array(obj(try await call(d, p, "debug.spans", ["name": .string("cmd.debug.status")]))["spans"])
            guard case .object(let s)? = spans.last, case .object(let f)? = s["fields"] else { Issue.record("no span: \(spans)"); return }
            #expect(f["caller"] == .string("terminal") && f["terminal"] == nil, "\(f)")
        }
    }

    /// #27 agent access: any terminal reads, records, pauses and exports (agents measure Collie themselves); its `out`
    /// is only a file name in the daemon's debug folder, and a record or export says who made it. Every other admin
    /// command still refuses a terminal.
    @Test func terminalsReadRecordAndExportInsideTheDebugDir() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            let a = try await spawn(d, p, "watcher", preset: "custom", command: "exec sleep 300")
            let tid = try #require(UUID(uuidString: a.id)), me = (tid, await d.router.auth.issue(for: tid))
            #expect(obj(try await call(d, p, "debug.status"))["on"] == .bool(true))   // the user too, as before
            for c in ["debug.status", "debug.top", "debug.spans", "debug.samples"] {
                let r = try await call(d, p, c, terminal: me)
                #expect(r.ok, "\(c): \(r)")
            }
            let spans = array(obj(try await call(d, p, "debug.spans", ["name": .string("cmd.debug.status")], terminal: me))["spans"])
            guard case .object(let s)? = spans.last, case .object(let f)? = s["fields"], case .string(let id)? = s["id"] else {
                Issue.record("no span: \(spans)"); return
            }
            #expect(f["caller"] == .string("terminal") && f["terminal"] == .string("watcher"), "\(f)")
            #expect(try await call(d, p, "debug.trace", ["id": .string(id)], terminal: me).ok)

            let dir = p.root.appendingPathComponent("debug")
            func mode(_ path: String) throws -> Int? { (try FileManager.default.attributesOfItem(atPath: path))[.posixPermissions] as? Int }
            func text(_ path: String) throws -> String { try String(contentsOfFile: path, encoding: .utf8) }
            let start = try await call(d, p, "debug.record", ["state": .string("start"), "out": .string("agent-run.jsonl")], terminal: me)
            #expect(obj(start)["file"] == .string(dir.appendingPathComponent("agent-run.jsonl").path) && obj(start)["recording"] == .bool(true), "\(start)")
            #expect(try await call(d, p, "debug.record", ["state": .string("start")], terminal: me).error?.code == .conflict)   // one at a time
            #expect(obj(try await call(d, p, "debug.record", ["state": .string("off")], terminal: me))["on"] == .bool(false))   // pause
            #expect(obj(try await call(d, p, "debug.record", ["state": .string("on")], terminal: me))["on"] == .bool(true))
            #expect(obj(try await call(d, p, "debug.record", ["state": .string("stop")], terminal: me))["recording"] == .bool(false))
            let rec = dir.appendingPathComponent("agent-run.jsonl").path
            let recText = try text(rec)
            #expect(try mode(rec) == 0o600 && recText.contains(#""startedBy":"terminal:watcher""#), "\(recText.prefix(300))")

            let bug = dir.appendingPathComponent("bug-1.jsonl").path
            let ex = try await call(d, p, "debug.export", ["out": .string("bug-1.jsonl")], terminal: me)
            #expect(obj(ex)["file"] == .string(bug) && obj(ex)["complete"] == .bool(true), "\(ex)")
            #expect(try mode(bug) == 0o600 && text(bug).contains(#""exportedBy":"terminal:watcher""#))
            #expect(obj(try await call(d, p, "debug.export", terminal: me))["complete"] == .bool(true))   // no out: the daemon names it

            // outside the debug folder, a path, a dot name, a link, a file that exists: refused, and nothing written
            let outside = "/tmp/collie-dbg-\(UUID().uuidString.prefix(8)).jsonl", target = "/tmp/collie-dbg-\(UUID().uuidString.prefix(8)).jsonl"
            defer { try? FileManager.default.removeItem(atPath: outside); try? FileManager.default.removeItem(atPath: target) }
            try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("link.jsonl").path, withDestinationPath: target)
            for bad in [outside, "../escape.jsonl", "sub/x.jsonl", "..", ".hidden", "", "link.jsonl", "bug-1.jsonl"] {
                let r1 = try await call(d, p, "debug.export", ["out": .string(bad)], terminal: me)
                let r2 = try await call(d, p, "debug.record", ["state": .string("start"), "out": .string(bad)], terminal: me)
                #expect(r1.error?.code == .invalidArgs && r2.error?.code == .invalidArgs, "\(bad): \(r1) \(r2)")
            }
            #expect(!FileManager.default.fileExists(atPath: outside) && !FileManager.default.fileExists(atPath: target))
            #expect(!FileManager.default.fileExists(atPath: p.root.appendingPathComponent("escape.jsonl").path))

            // the user keeps an absolute path
            let mine = try await call(d, p, "debug.export", ["out": .string(outside)])
            let outText = try text(outside)
            #expect(obj(mine)["file"] == .string(outside) && outText.contains(#""exportedBy":"admin""#), "\(mine)")

            // no other admin gate moved
            for c in ["admin.language", "rules.get", "work.approvals"] {
                let r = try await call(d, p, c, terminal: me)
                #expect(!r.ok && r.error?.code == .unauthorized, "\(c): \(r)")
            }
        }
    }

    /// `debug.why`: one call, a summary of at most 12 lines with span ids (through the normal output budget for a
    /// terminal), or the versioned schema with `json`.
    @Test func whyAnswersInAFewLinesOrTheSchema() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            let a = try await spawn(d, p, "watcher", preset: "custom", command: "exec sleep 300")
            let tid = try #require(UUID(uuidString: a.id)), me = (tid, await d.router.auth.issue(for: tid))
            #expect(try await call(d, p, "paddock.list").ok)
            await d.router.debugTick(); await d.router.debugTick()
            let r = try await call(d, p, "debug.why", terminal: me)
            guard case .string(let text)? = obj(r)["output"] else { Issue.record("\(r)"); return }
            #expect(text.split(separator: "\n").count <= 12 && text.hasPrefix("why: last 300s") && text.contains("resources: rss"), "\(text)")
            #expect(obj(r)["schema"] == .string("collie.debug.why") && obj(r)["version"] == .number(1))
            let j = try await call(d, p, "debug.why", ["json": .bool(true), "since": .string("1m")], terminal: me)
            #expect(obj(j)["output"] == nil && obj(j)["windowS"] == .number(60) && obj(j).keys.contains("bottleneck"), "\(j)")
            #expect(OutputLayers.wrappableCommands.isSuperset(of: ["debug.why", "debug.spans", "debug.top", "debug.samples", "debug.trace"]))
            #expect(try await call(d, p, "debug.why", ["since": .string("soon")], terminal: me).error?.code == .invalidArgs)
        }
    }

    /// MCP: the debug tools, internal builds only (DebugAbsentTests: none in a normal build), each description saying
    /// when to use it, debug_why first. The real `collie mcp` lists them too.
    @Test func mcpListsTheDebugToolsStartingWithWhy() throws {
        let names = ["debug_why", "debug_status", "debug_top", "debug_spans", "debug_trace", "debug_samples", "debug_record", "debug_export", "debug_baseline"]
        var desc: [String: String] = [:]
        for t in MCPSchema.tools() {
            if case .object(let o) = t, case .string(let n)? = o["name"], case .string(let d)? = o["description"] { desc[n] = d }
        }
        for n in names { #expect(desc[n]?.hasPrefix("Debug Mode") == true && (desc[n]?.count ?? 999) <= 200, "\(n): \(desc[n] ?? "missing")") }
        #expect(desc["debug_why"]?.contains("start here") == true)
        for n in names where n != "debug_why" { #expect(desc[n]?.contains("debug_") == true || desc[n]?.contains("a bug") == true, "\(n)") }   // points to another tool, or says what it is for

        let bin = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build-internal/debug/collie").path
        let pr = Process(), out = Pipe(), inp = Pipe()
        pr.executableURL = URL(fileURLWithPath: bin); pr.arguments = ["mcp"]
        pr.environment = ["COLLIE_SOCKET": "/nonexistent/x.sock"]
        pr.standardInput = inp; pr.standardOutput = out; pr.standardError = Pipe()
        try pr.run()
        inp.fileHandleForWriting.write(Data((#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"# + "\n" + #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"# + "\n").utf8))
        try inp.fileHandleForWriting.close()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        pr.waitUntilExit()
        for n in names { #expect(text.contains("\"\(n)\""), "\(n) not listed by collie mcp") }
    }

    /// `debug.baseline save|diff <name>`: a redacted summary in the debug folder, later compared ("did my change make
    /// Collie slower"); a terminal may use it, with a plain name only.
    @Test func baselineSavesAndDiffs() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            let a = try await spawn(d, p, "watcher", preset: "custom", command: "exec sleep 300")
            let tid = try #require(UUID(uuidString: a.id)), me = (tid, await d.router.auth.issue(for: tid))
            #expect(try await call(d, p, "paddock.list").ok)
            await d.router.debugTick()
            let save = try await call(d, p, "debug.baseline", ["action": .string("save"), "name": .string("before-fix")], terminal: me)
            let file = p.root.appendingPathComponent("debug/baseline-before-fix.json").path
            #expect(save.ok && obj(save)["file"] == .string(file), "\(save)")
            #expect((try FileManager.default.attributesOfItem(atPath: file))[.posixPermissions] as? Int == 0o600)
            #expect(try String(contentsOfFile: file, encoding: .utf8).contains("cmd.paddock.list"))
            #expect(try await call(d, p, "debug.baseline", ["action": .string("save"), "name": .string("before-fix")], terminal: me).ok)   // a new save replaces it
            let diff = try await call(d, p, "debug.baseline", ["action": .string("diff"), "name": .string("before-fix")], terminal: me)
            guard case .string(let text)? = obj(diff)["output"] else { Issue.record("\(diff)"); return }
            #expect(text.hasPrefix("baseline before-fix") && text.split(separator: "\n").count <= 12 && obj(diff)["slower"] != nil, "\(text)")
            let j = try await call(d, p, "debug.baseline", ["action": .string("diff"), "name": .string("before-fix"), "json": .bool(true)], terminal: me)
            #expect(obj(j)["output"] == nil && obj(j)["schema"] == .string("collie.debug.baseline.diff"), "\(j)")
            #expect(try await call(d, p, "debug.baseline", ["action": .string("diff"), "name": .string("never")], terminal: me).error?.code == .notFound)
            for bad in ["../x", "a/b", ".h", ""] {
                #expect(try await call(d, p, "debug.baseline", ["action": .string("save"), "name": .string(bad)], terminal: me).error?.code == .invalidArgs, "\(bad)")
            }
            #expect(try await call(d, p, "debug.baseline", ["action": .string("drop"), "name": .string("x")], terminal: me).error?.code == .invalidArgs)
        }
    }

    /// The CLI inside a Collie terminal sends its own token for `debug ...`: never the admin file, never the refusal.
    /// An admin command there still meets the refusal.
    @Test func cliInsideTerminalSendsItsTokenForDebug() throws {
        let bin = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build-internal/debug/collie").path
        func run(_ argv: [String]) throws -> String {
            let pr = Process(), err = Pipe()
            pr.executableURL = URL(fileURLWithPath: bin); pr.arguments = argv
            pr.environment = ["COLLIE_TERMINAL_ID": UUID().uuidString, "COLLIE_TOKEN": "t", "COLLIE_SOCKET": "/nonexistent/collie.sock",
                              "COLLIE_ADMIN_TOKEN_FILE": "/nonexistent/admin.token"]
            pr.standardError = err; pr.standardOutput = Pipe()
            try pr.run(); pr.waitUntilExit()
            return String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        let refusal = "the admin token can't be used from inside a Collie terminal"
        for argv in [["debug", "status"], ["debug", "record", "start"], ["debug", "export"]] {
            let text = try run(argv)
            #expect(!text.isEmpty && !text.contains("admin token"), "\(argv): \(text)")
        }
        #expect(try run(["admin", "leash", "A", "B"]).contains(refusal))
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

    /// The session-start hook's probes: where `cmd.memory.hookContext` spends its time. The steps nest under the command,
    /// the router's mailbox wait is its own span, and the fields are counts and flags: no text, no terminal name.
    @Test func hookContextLeavesItsProbes() async throws {
        try await withDaemon(configure: { $0.debug = true }) { d, p in
            let a = try await spawn(d, p, "probed", preset: "custom", command: "exec sleep 300")
            let tid = try #require(UUID(uuidString: a.id))
            let token = await d.router.auth.issue(for: tid)
            #expect(try await call(d, p, "memory.hookContext", terminal: (tid, token)).ok)
            let root = array(obj(try await call(d, p, "debug.spans", ["name": .string("cmd.memory.hookContext")]))["spans"])
            guard case .object(let s)? = root.last, case .string(let id)? = s["id"] else { Issue.record("no cmd span: \(root)"); return }
            func names(_ v: JSONValue?) -> [String] {
                guard case .object(let o)? = v, case .string(let n)? = o["name"] else { return [] }
                return [n] + array(o["children"]).flatMap { names($0) }
            }
            let tree = Set(names(obj(try await call(d, p, "debug.trace", ["id": .string(id)]))["tree"]))
            for n in ["hook.transcript", "hook.asks", "hook.orientation", "hook.skills", "hook.docs", "memory.context", "memory.seen",
                      "memory.focus", "memory.parts", "memory.render", "memory.wait", "memory.load"] {
                #expect(tree.contains(n), "\(n) not under cmd.memory.hookContext: \(tree.sorted())")
            }
            let wait = array(obj(try await call(d, p, "debug.spans", ["name": .string("router.wait")]))["spans"])
            #expect(!wait.isEmpty)
            let allowed: Set<String> = ["scope", "n", "step", "bytes", "bounded", "vector", "pinned", "pool", "rest", "failed", "cmd"]
            for name in ["memory.wait", "memory.load", "memory.render", "memory.rank", "memory.search", "memory.embed", "router.wait"] {
                for case .object(let sp) in array(obj(try await call(d, p, "debug.spans", ["name": .string(name)]))["spans"]) {
                    guard case .object(let f)? = sp["fields"] else { continue }
                    #expect(Set(f.keys).isSubset(of: allowed), "\(name): \(f)")
                }
            }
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
