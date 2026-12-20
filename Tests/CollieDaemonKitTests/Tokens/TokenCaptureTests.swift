import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A temp Collie root and `<home>/.claude/projects/p`; `cleanup` removes both.
private struct Env {
    let base = URL(fileURLWithPath: SignedAppCheck.realPath(URL(fileURLWithPath: "/tmp/collie-tokcap-\(UUID().uuidString.prefix(8))")))
    var root: URL { base.appendingPathComponent("collie") }
    var home: URL { base.appendingPathComponent("home") }
    var projects: URL { home.appendingPathComponent(".claude/projects") }
    init() throws { try FileManager.default.createDirectory(at: projects.appendingPathComponent("p"), withIntermediateDirectories: true) }
    @discardableResult func transcript(_ lines: [String], name: String = "s.jsonl") throws -> String {
        let f = projects.appendingPathComponent("p/\(name)")
        try (lines.map { $0 + "\n" }.joined()).write(to: f, atomically: true, encoding: .utf8)
        return f.path
    }
    func cleanup() { try? FileManager.default.removeItem(at: base) }
}

/// A door a test opens by hand; `entered` yields each time the capture reaches it.
private actor Gate {
    private var open = false, waiters: [CheckedContinuation<Void, Never>] = []
    let entered: AsyncStream<Void>, enteredC: AsyncStream<Void>.Continuation
    init() { (entered, enteredC) = AsyncStream<Void>.makeStream() }
    func pass() async {
        enteredC.yield()
        if open { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func unlock() { open = true; waiters.forEach { $0.resume() }; waiters = [] }
}

private func assistant(_ id: String) -> String {
    #"{"type":"assistant","isSidechain":false,"timestamp":"2026-12-20T10:00:00.000Z","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":2,"cache_read_input_tokens":3,"cache_creation_input_tokens":4}}}"#
}
private let prompt = #"{"type":"user","isSidechain":false,"message":{"role":"user","content":"x"}}"#

private extension CommandRouter {
    func tcSet(_ c: TokenCapture) { tokenCapture = c }
    func tcInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
}

/// Token cost visualizer, Task 3: the Stop hook enqueues, a worker reads the transcript's new part into the ledger.
@Suite struct TokenCaptureTests {
    private func capture(_ e: Env, gate: Gate? = nil, auto: Bool = false) -> (TokenCapture, TokenLedger) {
        let l = TokenLedger(root: e.root)
        let hold: (@Sendable () async -> Void)? = gate.map { g in { @Sendable in await g.pass() } }
        return (TokenCapture(ledger: l, autoDrain: auto, gate: hold), l)
    }

    @Test func enqueueReturnsAtOnce() async throws {
        let e = try Env(); defer { e.cleanup() }
        let path = try e.transcript([prompt, assistant("m1")])
        let (c, l) = capture(e)
        await c.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", projectsDir: e.projects)
        #expect(await l.entries(since: nil).isEmpty)   // nothing read yet
        await c.drain()
        #expect(await l.entries(since: nil).count == 1)
    }

    @Test func coalescesPerSession() async throws {
        let e = try Env(); defer { e.cleanup() }
        let gate = Gate()
        let a = try e.transcript([assistant("a1")], name: "a.jsonl"), b = try e.transcript([assistant("b1")], name: "b.jsonl")
        let (c, l) = capture(e, gate: gate)
        for _ in 0..<5 { await c.enqueue(session: "s1", transcript: a, agent: "claude", paddock: "p", projectsDir: e.projects) }
        await c.enqueue(session: "s2", transcript: b, agent: "claude", paddock: "p", projectsDir: e.projects)
        await gate.unlock()
        await c.drain()
        // one read per session, however many Stops came
        gate.enteredC.finish()
        var reads = 0
        for await _ in gate.entered { reads += 1 }
        #expect(reads == 2)
        #expect(await c.pendingCount == 0)
        #expect(await l.entries(since: nil).count == 2)
    }

    @Test func readsOnlyTheNewPart() async throws {
        let e = try Env(); defer { e.cleanup() }
        let path = try e.transcript([prompt, assistant("m1"), assistant("m1")])
        let (c, l) = capture(e)
        await c.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", projectsDir: e.projects)
        await c.drain()
        try e.transcript([prompt, assistant("m1"), assistant("m1"), prompt, assistant("m2")])
        await c.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", projectsDir: e.projects)
        await c.drain()
        let all = await l.entries(since: nil)
        #expect(all.map(\.turn) == [1, 2])
        #expect(all.allSatisfy { $0.src == "transcript" && $0.window == 1 + 3 + 4 && $0.agent == "claude" })
        let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int
        #expect(await l.offset(session: "s1")?.offset == UInt64(size ?? -1))
    }

    @Test func rejectedPathReadsNothing() async throws {
        let e = try Env(); defer { e.cleanup() }
        let good = try e.transcript([assistant("m1")])
        let outside = e.base.appendingPathComponent("out.jsonl")
        try (assistant("m1") + "\n").write(to: outside, atomically: true, encoding: .utf8)
        let link = e.projects.appendingPathComponent("p/link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: good))
        let gate = Gate()
        let (c, l) = capture(e, gate: gate)
        await gate.unlock()
        for p in [outside.path, link.path, "relative.jsonl"] {
            await c.enqueue(session: "s-\(p)", transcript: p, agent: "claude", paddock: "p", projectsDir: e.projects)
        }
        await c.drain()
        #expect(await l.entries(since: nil).isEmpty)
        #expect(await l.offset(session: "s-\(outside.path)") == nil)
    }

    @Test func readErrorIsSilent() async throws {
        let e = try Env(); defer { e.cleanup() }
        let path = try e.transcript([assistant("m1")])
        chmod(path, 0)   // unreadable: no line, no mark, no error
        defer { chmod(path, 0o600) }
        let (c, l) = capture(e)
        await c.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", projectsDir: e.projects)
        await c.drain()
        #expect(await l.entries(since: nil).isEmpty)
        #expect(await l.offset(session: "s1") == nil)
        // a garbage file is no error either: nothing counted, the mark moves on
        let junk = try e.transcript(["not json", "{\"type\":\"assistant\"}"], name: "junk.jsonl")
        await c.enqueue(session: "s2", transcript: junk, agent: "claude", paddock: "p", projectsDir: e.projects)
        await c.drain()
        #expect(await l.entries(since: nil).isEmpty)
    }

    @Test func firstSightReadsTheWholeFile() async throws {
        let e = try Env(); defer { e.cleanup() }
        let path = try e.transcript([prompt, assistant("m1"), prompt, assistant("m2"), prompt, assistant("m3")])
        let (c, l) = capture(e)
        await c.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", projectsDir: e.projects)
        await c.drain()
        #expect(await l.entries(since: nil).map(\.turn) == [1, 2, 3])
    }

    @Test func pausedLedgerWritesNothing() async throws {
        let e = try Env(); defer { e.cleanup() }
        let path = try e.transcript([prompt, assistant("m1")])
        let (c, l) = capture(e)
        await l.setPaused(true)
        await c.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", projectsDir: e.projects)
        await c.drain()
        #expect(await l.entries(since: nil).isEmpty)
        // resumed: what was said while paused is not filled in afterwards (m1 stays out, only m2 comes in)
        await l.setPaused(false)
        try e.transcript([prompt, assistant("m1"), prompt, assistant("m2")])
        await c.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", projectsDir: e.projects)
        await c.drain()
        #expect(await l.entries(since: nil).count == 1)
    }

    @Test func rewriteAfterRestartDoesNotDuplicate() async throws {
        let e = try Env(); defer { e.cleanup() }
        let path = try e.transcript([prompt, assistant("m1"), prompt, assistant("m2")])
        let (c, l) = capture(e)
        await c.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", projectsDir: e.projects)
        await c.drain()
        #expect(await l.entries(since: nil).count == 2)
        // same process: the file rewritten shorter, the known ids are not counted again
        try e.transcript([prompt, assistant("m1"), assistant("m3")])
        await c.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", projectsDir: e.projects)
        await c.drain()
        #expect(await l.entries(since: nil).count == 3)
        // a new daemon (no ids in memory) meets a rewritten file: nothing it cannot tell apart is counted twice
        try e.transcript([prompt, assistant("m1")])
        let (c2, l2) = (TokenCapture(ledger: l, autoDrain: false), l)
        await c2.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", projectsDir: e.projects)
        await c2.drain()
        #expect(await l2.entries(since: nil).count == 3)
    }

    /// Router level: `turn.completed` answers while the capture is held at its gate.
    @Test func stopHookDoesNotWait() async throws {
        let e = try Env(); defer { e.cleanup() }
        try await withDaemon(configure: { $0.sandboxHome = e.home }) { d, p in
            let path = try e.transcript([prompt, assistant("m1")])
            let gate = Gate(), ledger = TokenLedger(root: p.root)
            await d.router.tcSet(TokenCapture(ledger: ledger, gate: { await gate.pass() }))
            let rec = TerminalRecord(id: UUID(), name: "dev", preset: .shell, command: nil, cwd: "/tmp", isShepherd: false)
            await d.router.tcInsert(rec)
            let token = await d.router.auth.issue(for: rec.id)
            let r = try await send(p, Request(id: "t", terminalId: rec.id.uuidString, token: token, command: "turn.completed",
                                              args: ["transcript": .string(path), "message": .string("ok")]))
            #expect(r.ok, "\(r)")
            var it = gate.entered.makeAsyncIterator()
            _ = await it.next()   // the read was reached and is still held
            #expect(await ledger.entries(since: nil).isEmpty)
            await gate.unlock()
            await d.router.tokenCapture.drain()
            let all = await ledger.entries(since: nil)
            #expect(all.count == 1 && all.first?.session == ContextMetrics.hash("s"))   // the transcript's stem when no session id
        }
    }

    @Test func entriesCarryTheTerminalsHash() async throws {
        let e = try Env(); defer { e.cleanup() }
        let path = try e.transcript([prompt, assistant("m1")])
        let (c, l) = capture(e), tid = UUID()
        await c.enqueue(session: "s1", transcript: path, agent: "claude", paddock: "p", terminal: tid, projectsDir: e.projects)
        await c.drain()
        #expect(await l.entries(since: nil).map(\.terminal) == [TokenLedger.terminalKey(tid)])
    }
}
