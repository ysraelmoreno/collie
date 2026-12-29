import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Slice 1 of `check` from the transcript: the daemon knows a Claude terminal's transcript from its first hook
/// (SessionStart), vetted under its Claude projects dir, refreshed by every hook, rebuilt after a restart, and a file two
/// terminals share after `--resume` goes to the terminal whose hook named it last.
private struct Env {
    var d: Daemon, p: Paths, home: URL, repo: URL
    var projects: URL { home.appendingPathComponent(".claude/projects") }
    /// A transcript file under the projects dir (made, empty).
    func file(_ name: String, dir: String = "-tmp-repo") throws -> URL {
        let u = projects.appendingPathComponent(dir).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: u)
        return real(u)
    }
    func real(_ u: URL) -> URL {
        guard let r = realpath(u.path, nil) else { return u }
        defer { free(r) }
        return URL(fileURLWithPath: String(cString: r))
    }
    func spawn(_ name: String) async throws -> (UUID, String) {
        var args: [String: JSONValue] = ["name": .string(name), "preset": .string("shell"), "cwd": .string(repo.path)]
        if !canSandbox { args["sandbox"] = .string("free") }
        let r = try await send(p, Request(id: "x", token: d.adminToken, command: "admin.spawn", args: args), timeoutSeconds: 60)
        guard case .object(let o)? = r.result, case .string(let id)? = o["id"], let tid = UUID(uuidString: id) else {
            throw ProtocolError(code: .internal, message: "\(r)")
        }
        return (tid, try await tokenOf(d, id))
    }
    @discardableResult
    func hook(_ t: (UUID, String), _ cmd: String, _ args: [String: String]) async throws -> Response {
        let r = try await send(p, Request(id: "h", terminalId: t.0.uuidString, token: t.1, command: cmd, args: args.mapValues { .string($0) }),
                               timeoutSeconds: 60)
        #expect(r.ok, "\(cmd): \(r)")
        return r
    }
    func start(_ t: (UUID, String), _ path: String, source: String = "startup") async throws {
        try await hook(t, "memory.hookContext", ["transcript": path, "source": source])
    }
    func known(_ t: (UUID, String)) async -> URL? { await d.router.claudeTranscript(t.0).url }
}

private func withEnv(_ body: (Env) async throws -> Void) async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("ctp-home-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude/projects"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let repo = try await makeRepo()
    try await withDaemon(configure: { $0.sandboxHome = home }) { d, p in
        try await body(Env(d: d, p: p, home: home, repo: repo))
    }
}

@Suite(.serialized, .memoryPT) struct ClaudeTranscriptPathTests {
    @Test func pathKnownBeforeFirstStop() async throws {
        try await withEnv { e in
            let t = try await e.spawn("dev"), f = try e.file("s1.jsonl")
            #expect(await e.known(t) == nil)
            try await e.start(t, f.path)
            #expect(await e.known(t) == f)
        }
    }

    @Test func everyHookRefreshesAndClearReplacesPath() async throws {
        try await withEnv { e in
            let t = try await e.spawn("dev")
            let a = try e.file("a.jsonl"), b = try e.file("b.jsonl"), c = try e.file("c.jsonl"), s = try e.file("s.jsonl")
            try await e.start(t, a.path)
            try await e.start(t, b.path, source: "clear")   // /clear: a new file, the new path
            #expect(await e.known(t) == b)
            try await e.hook(t, "memory.hookRelevant", ["prompt": "x", "transcript": c.path])
            #expect(await e.known(t) == c)
            try await e.hook(t, "turn.completed", ["transcript": s.path, "message": "ok"])
            #expect(await e.known(t) == s)
        }
    }

    @Test func outsideProjectsRefused() async throws {
        try await withEnv { e in
            let t = try await e.spawn("dev"), good = try e.file("good.jsonl")
            let outside = FileManager.default.temporaryDirectory.appendingPathComponent("ctp-out-\(UUID().uuidString.prefix(8)).jsonl")
            try Data("{}\n".utf8).write(to: outside)
            defer { try? FileManager.default.removeItem(at: outside) }
            let link = e.projects.appendingPathComponent("-tmp-repo/evil.jsonl")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            for bad in [outside.path, link.path, "/etc/passwd", "relative.jsonl"] {
                try await e.start(t, good.path)
                #expect(await e.known(t) == good)
                try await e.start(t, bad)
                #expect(await e.known(t) == nil, "\(bad)")   // a refused path is not kept, nor the previous one
            }
        }
    }

    /// After a restart the in-memory paths are gone; the conversation id the terminal record keeps names the file.
    @Test func rebuiltAfterRestart() async throws {
        try await withEnv { e in
            let t = try await e.spawn("dev"), session = UUID().uuidString.lowercased()
            let dir = String(e.real(e.repo).path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
            let f = try e.file(session + ".jsonl", dir: dir)
            await e.d.router.noteAgentSession(t.0, id: session)   // as reopened from the workspace, no hook yet
            #expect(await e.known(t) == f)
            #expect(await e.d.router.claudeTranscript(t.0).heldBy == nil)
        }
    }

    /// Two terminals on one file (`--resume` of the same conversation): it is the one whose hook named it last.
    @Test func sharedTranscriptGoesToLastHook() async throws {
        try await withEnv { e in
            let a = try await e.spawn("A"), b = try await e.spawn("B"), f = try e.file("shared.jsonl")
            try await e.start(a, f.path)
            try await e.start(b, f.path, source: "resume")
            var ta = await e.d.router.claudeTranscript(a.0), tb = await e.d.router.claudeTranscript(b.0)
            #expect(tb.url == f && tb.heldBy == nil)
            #expect(ta.url == nil && ta.heldBy == b.0)
            try await e.hook(a, "memory.hookRelevant", ["prompt": "x", "transcript": f.path])
            ta = await e.d.router.claudeTranscript(a.0); tb = await e.d.router.claudeTranscript(b.0)
            #expect(ta.url == f && tb.heldBy == a.0)
        }
    }

    /// The hook signals `now:` reads: SessionStart, the last prompt and the last Stop (a continued Stop is no Stop).
    @Test func hookSignalsRecorded() async throws {
        try await withEnv { e in
            let t = try await e.spawn("dev"), f = try e.file("s.jsonl")
            #expect(await e.d.router.claudeSignals(t.0) == ClaudeHooks())
            try await e.start(t, f.path)
            var h = await e.d.router.claudeSignals(t.0)
            #expect(h.start != nil && h.prompt == nil && h.stop == nil)
            try await e.hook(t, "memory.hookRelevant", ["prompt": "x", "transcript": f.path])
            try await e.hook(t, "turn.completed", ["transcript": f.path, "continued": "true"])
            h = await e.d.router.claudeSignals(t.0)
            #expect(h.prompt != nil && h.stop == nil)
            try await e.hook(t, "turn.completed", ["transcript": f.path, "message": "ok"])
            h = await e.d.router.claudeSignals(t.0)
            #expect(h.stop.map { $0 >= h.prompt! } == true)
        }
    }
}

/// Slice 3: `check` of a Claude terminal reads its transcript (`now:`, the conversation, `next:`), never the screen.
/// Called on the router (a free terminal, unsandboxed here, cannot be leashed for the `check` command itself).
@Suite(.serialized, .memoryPT) struct ClaudeCheckRouteTests {
    private func check(_ e: Env, _ t: (UUID, String), since: String? = nil) async throws -> String? {
        let rec = try #require(await e.d.router.ws.terminals.first { $0.id == t.0 })
        return try await e.d.router.claudeCheck(rec, lines: 200, since: since)
    }
    private func append(_ u: URL, _ text: String) throws {
        let h = try FileHandle(forWritingTo: u)
        try h.seekToEnd()
        try h.write(contentsOf: Data((#"{"type":"user","message":{"role":"user","content":"\#(text)"}}"# + "\n").utf8))
        try h.close()
    }

    @Test func checkReadsTranscriptAndSince() async throws {
        try await withEnv { e in
            let dev = try await e.spawn("dev"), f = try e.file("s.jsonl")
            try append(f, "Lorem prompt?")
            try await e.start(dev, f.path)
            var l = try #require(try await check(e, dev)).split(separator: "\n").map(String.init)
            #expect(l.first == "now: starting")
            #expect(l.contains("› Lorem prompt?"))
            let next = try #require(l.last.flatMap { $0.hasPrefix("next: ") ? String($0.dropFirst(6)) : nil })
            try append(f, "Second one")
            try await e.hook(dev, "memory.hookRelevant", ["prompt": "Second one", "transcript": f.path])
            l = try #require(try await check(e, dev, since: next)).split(separator: "\n").map(String.init)
            #expect(l.first?.hasPrefix("now: thinking ") == true)
            #expect(Array(l.dropFirst().dropLast()) == ["› Second one"])
            try await e.hook(dev, "turn.completed", ["transcript": f.path, "message": "ok"])
            #expect(try await check(e, dev)?.hasPrefix("now: idle\n") == true)
            await #expect(throws: ProtocolError.self) { _ = try await check(e, dev, since: "nope") }
        }
    }

    @Test func otherTerminalsUnchanged() async throws {
        try await withEnv { e in
            let plain = try await e.spawn("plain")
            #expect(try await check(e, plain) == nil)   // not Claude: the screen text, as before
            await #expect(throws: ProtocolError.self) { _ = try await check(e, plain, since: "1.2.3") }
        }
    }

    @Test func sharedTranscriptSaysWhere() async throws {
        try await withEnv { e in
            let a = try await e.spawn("a"), b = try await e.spawn("b"), f = try e.file("s.jsonl")
            try await e.start(a, f.path)
            try await e.start(b, f.path)
            #expect(try await check(e, a)?.hasPrefix("now: unknown\n(b resumed the same conversation") == true)
        }
    }
}

/// Slice 1 of the terminal chat panel: `terminal.chat` is the app's read of a Claude terminal's conversation.
@Suite(.serialized, .memoryPT) struct TerminalChatRouteTests {
    private func chat(_ e: Env, _ key: String, since: String? = nil, as t: (UUID, String)? = nil) async throws -> Response {
        var args: [String: JSONValue] = ["terminal": .string(key)]
        if let since { args["since"] = .string(since) }
        let req = t.map { Request(id: "c", terminalId: $0.0.uuidString, token: $0.1, command: "terminal.chat", args: args) }
            ?? Request(id: "c", token: e.d.adminToken, command: "terminal.chat", args: args)
        return try await send(e.p, req, timeoutSeconds: 60)
    }
    private func append(_ u: URL, _ text: String) throws {
        let h = try FileHandle(forWritingTo: u)
        try h.seekToEnd()
        try h.write(contentsOf: Data((#"{"type":"user","message":{"role":"user","content":"\#(text)"}}"# + "\n").utf8))
        try h.close()
    }
    private func obj(_ r: Response) throws -> [String: JSONValue] {
        guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(r)") }
        return o
    }
    private func texts(_ o: [String: JSONValue]) -> [String] {
        guard case .array(let a)? = o["entries"] else { return [] }
        return a.compactMap { if case .object(let e) = $0, case .string(let t)? = e["text"] { return t } else { return nil } }
    }

    @Test func theAppReadsTheConversationAndResumesBySince() async throws {
        try await withEnv { e in
            let dev = try await e.spawn("dev"), f = try e.file("s.jsonl")
            try append(f, "Lorem prompt?")
            try await e.start(dev, f.path)
            let one = try obj(try await chat(e, "dev"))
            #expect(texts(one) == ["Lorem prompt?"])
            guard case .string(let next)? = one["next"] else { throw ProtocolError(code: .internal, message: "no next") }
            try append(f, "Second one")
            let two = try obj(try await chat(e, dev.0.uuidString, since: next))   // by id too
            #expect(texts(two) == ["Second one"])
        }
    }

    @Test func aTerminalNeverReadsAConversation() async throws {
        try await withEnv { e in
            let dev = try await e.spawn("dev"), f = try e.file("s.jsonl")
            try await e.start(dev, f.path)
            let r = try await chat(e, "dev", as: dev)
            #expect(!r.ok && r.error?.code == .unauthorized)
        }
    }

    @Test func unknownTerminalAndNonClaudeAndBadSinceAreRefused() async throws {
        try await withEnv { e in
            let dev = try await e.spawn("dev"), f = try e.file("s.jsonl")
            #expect(try await chat(e, "ghost").error?.code == .notFound)
            #expect(try await chat(e, "dev").error?.code == .invalidArgs)   // a shell with no transcript named yet
            try await e.start(dev, f.path)
            #expect(try await chat(e, "dev", since: "nope").error?.code == .invalidArgs)
        }
    }

    @Test func aHookTellsTheOpenChatPanelAndTheListNamesTheClaudeTerminals() async throws {
        try await withEnv { e in
            let dev = try await e.spawn("dev"), f = try e.file("s.jsonl")
            let open = try await send(e.p, Request(id: "o", token: e.d.adminToken, command: "panel.open",
                                                   args: ["plugin": .string("chat"), "name": .string("chat")]), timeoutSeconds: 30)
            #expect(open.ok, "\(open)")
            let ev = try await StreamClient.open(Request(id: "e", token: e.d.adminToken, command: "ui.events"), path: e.p.socket)
            defer { ev.close() }
            try await e.start(dev, f.path)   // SessionStart names the transcript: the panel hears of it
            var told: JSONValue?
            for _ in 0..<20 {
                guard let fr = try await ev.next(timeoutSeconds: 30) else { break }
                if case .event(.pluginEvent(_, "chat.changed", let payload)) = fr { told = payload; break }
            }
            #expect(told == .object(["terminal": .string(dev.0.uuidString.lowercased())]))
            let list = try await send(e.p, Request(id: "l", token: e.d.adminToken, command: "terminal.chat.list"), timeoutSeconds: 30)
            guard case .array(let rows)? = list.result else { Issue.record("\(list)"); return }
            #expect(rows == [.object(["id": .string(dev.0.uuidString.lowercased()), "name": .string("dev")])])
            let mine = try await send(e.p, Request(id: "l", terminalId: dev.0.uuidString, token: dev.1, command: "terminal.chat.list"), timeoutSeconds: 30)
            #expect(mine.error?.code == .unauthorized)
        }
    }
}
