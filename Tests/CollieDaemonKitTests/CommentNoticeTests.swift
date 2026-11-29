import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// cm-1: a user comment (or follow-up) on a Prévia page is typed into the agent that made the page through the app
/// events' notice channel (`terminalNotice`), not only on the user's next prompt. Fakes for the wait and the typing:
/// no real clock, no sleep.
private struct Term { var id: String; var token: String; var uuid: UUID { UUID(uuidString: id)! } }

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await UnixSocketClient.send(Request(id: "x", token: d.adminToken, command: cmd, args: args), to: p.socket, timeoutSeconds: 60)
}
private func call(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await UnixSocketClient.send(Request(id: "m", terminalId: t.id, token: t.token, command: cmd, args: args), to: p.socket, timeoutSeconds: 60)
}
private func s(_ v: JSONValue?) -> String? { if case .string(let x)? = v { return x }; return nil }
private func short(_ r: Response) -> String { if case .object(let o)? = r.result { return s(o["short"]) ?? "" }; return "" }

/// What the fake terminal got typed, and a way to wait for the n-th notice without a clock.
private actor Sink {
    private(set) var sent: [(UUID, String)] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var failing = false
    func fail(_ f: Bool) { failing = f }
    func put(_ t: UUID, _ text: String) throws {
        sent.append((t, text))
        let w = waiters; waiters = []
        w.forEach { $0.resume() }
        if failing { throw ProtocolError(code: .notRunning, message: "not running") }
    }
    func next(_ n: Int) async { while sent.count < n { await withCheckedContinuation { waiters.append($0) } } }
}

/// The agent's turn: the notice waits here until `release` (the agent leaves `working`).
private actor Gate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(open: Bool) { self.open = open }
    func wait() async { if !open { await withCheckedContinuation { waiters.append($0) } } }
    func release() { open = true; let w = waiters; waiters = []; w.forEach { $0.resume() } }
}

extension CommandRouter {
    fileprivate func fakeNotices(_ gate: Gate, _ sink: Sink) {
        noticeWait = { _ in await gate.wait() }
        noticeSend = { t, text in try await sink.put(t, text) }
    }
    func makeAgent(_ id: UUID) { if let i = ws.terminals.firstIndex(where: { $0.id == id }) { ws.terminals[i].preset = .claude } }
    func queuedNotices(_ t: UUID) -> [String] { appNotices[t]?.map(\.line) ?? [] }
    /// cm-2: a flush is running (or scheduled) for `t`.
    func noticeFlushing(_ t: UUID) -> Bool { appNotices[t] != nil }
}

private struct Env { var d: Daemon; var p: Paths; var repo: URL; var a: Term; var gate: Gate; var sink: Sink }

/// Agent "A" (a shell made `.claude`, unless `agent: false`) made a Prévia; the notice fakes are in place.
private func withAgent(agent: Bool = true, open: Bool = true, _ body: (Env) async throws -> Void) async throws {
    let repo = try await makeRepo()
    try Data("<h1>Oi</h1>".utf8).write(to: repo.appendingPathComponent("index.html"))
    try await withDaemon { d, p in
        let r = try await admin(d, p, "admin.spawn", ["name": .string("A"), "preset": .string("shell"), "cwd": .string(repo.path)])
        guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
        let a = Term(id: id, token: try await tokenOf(d, id))
        if agent { await d.router.makeAgent(a.uuid) }
        _ = await d.router.addPreviewPanel(createdBy: a.uuid)
        let gate = Gate(open: open), sink = Sink()
        await d.router.fakeNotices(gate, sink)
        try await body(Env(d: d, p: p, repo: repo, a: a, gate: gate, sink: sink))
    }
}

private func add(_ e: Env, body: String = "deixe o botão maior") async throws -> Response {
    let r = try await admin(e.d, e.p, "comment.add", ["root": .string(e.repo.path), "path": .string("index.html"), "title": .string("Ingresso Jazz na Praça"),
                                                    "body": .string(body), "x": .number(0.5), "y": .number(0.2), "panel": .string("Prévia"),
                                                    "selector": .string("div.SELETOR-DA-PAGINA"), "text": .string("TEXTO-DA-PAGINA")])
    #expect(r.ok, "\(r)")
    return r
}
private func inject(_ e: Env) async -> String { await e.d.router.commentsInject(to: e.a.uuid, limit: 2048) }

@Suite(.serialized, .timeLimit(.minutes(2))) struct CommentNoticeTests {
    @Test func newCommentReachesIdleAgent() async throws {
        try await withAgent { e in
            let sh = short(try await add(e))
            await e.sink.next(1)
            let sent = await e.sink.sent
            #expect(sent.count == 1 && sent[0].0 == e.a.uuid)
            let line = sent[0].1
            #expect(line.contains("#\(sh)") && line.contains("(título, dado da página: \"Ingresso Jazz na Praça\")") && line.contains("deixe o botão maior"), "\(line)")
            #expect(line.contains("collie comment reply \(sh)") && line.contains("collie comment list --open"), "\(line)")
            #expect(!line.contains("SELETOR-DA-PAGINA") && !line.contains("TEXTO-DA-PAGINA"), "\(line)")   // the page's DOM stays behind list
            #expect(await inject(e) == "")   // carried whole: the next prompt doesn't repeat it
        }
    }

    @Test func userFollowUpNotifiesAgentReplyAndResolveDont() async throws {
        try await withAgent { e in
            let sh = short(try await add(e))
            await e.sink.next(1)
            #expect(try await admin(e.d, e.p, "comment.message", ["id": .string(sh), "body": .string("e mude a cor")]).ok)
            await e.sink.next(2)
            #expect(await e.sink.sent[1].1.contains("e mude a cor"))
            #expect(try await call(e.p, e.a, "comment.reply", ["id": .string(sh), "text": .string("feito")]).ok)
            #expect(try await admin(e.d, e.p, "comment.resolve", ["id": .string(sh)]).ok)
            #expect(try await admin(e.d, e.p, "comment.unresolve", ["id": .string(sh)]).ok)
            #expect(await e.d.router.queuedNotices(e.a.uuid).isEmpty)
            #expect(await e.sink.sent.count == 2)
        }
    }

    @Test func workingAgentGetsOneBatch() async throws {
        try await withAgent(open: false) { e in
            let one = short(try await add(e, body: "primeiro")), two = short(try await add(e, body: "segundo"))
            #expect(await e.d.router.queuedNotices(e.a.uuid).count == 2)
            #expect(await e.sink.sent.isEmpty)   // in its turn: waits
            await e.gate.release()
            await e.sink.next(1)
            let sent = await e.sink.sent
            #expect(sent.count == 1 && sent[0].1.contains("#\(one)") && sent[0].1.contains("#\(two)"), "\(sent)")
            #expect(sent[0].1.split(separator: "\n").count == 2)
        }
    }

    @Test func overflowKeepsLastLinesAndLeavesTheRestForInject() async throws {
        try await withAgent(open: false) { e in
            var shorts: [String] = []
            for i in 0..<(PaddockApps.noticeLines + 2) { shorts.append(short(try await add(e, body: "pedido \(i)"))) }
            await e.gate.release()
            await e.sink.next(1)
            let text = await e.sink.sent[0].1
            #expect(text.contains("+2 comentários anteriores: collie comment list --open"), "\(text)")
            #expect(!text.contains("#\(shorts[0])") && text.contains("#\(shorts.last!)"))
            let next = await inject(e)
            #expect(next.contains(shorts[0]) && next.contains(shorts[1]) && !next.contains(shorts.last!), "\(next)")
        }
    }

    @Test func bodyIsCleanedToOneLine() async throws {
        try await withAgent { e in
            _ = try await add(e, body: "linha um\nlinha\u{0007} dois \u{202E}invertido\u{2066}")
            await e.sink.next(1)
            let line = await e.sink.sent[0].1
            #expect(!line.contains("\n") && !line.contains("\u{0007}") && !line.contains("\u{202E}") && !line.contains("\u{2066}"), "\(line)")
            #expect(line.contains("linha um linha dois invertido"), "\(line)")
        }
    }

    @Test func longBodyIsCutAndLeftForInject() async throws {
        try await withAgent { e in
            let sh = short(try await add(e, body: String(repeating: "a", count: 2_000)))
            await e.sink.next(1)
            let line = await e.sink.sent[0].1
            #expect(line.contains(String(repeating: "a", count: CommandRouter.noticeBodyMax) + "…") && !line.contains(String(repeating: "a", count: 401)), "\(line.count)")
            #expect(await inject(e).contains("[\(sh)]"))   // cut: not marked, the next prompt brings the whole text
        }
    }

    @Test func nonAgentOrClosedTerminalGetsNothing() async throws {
        try await withAgent(agent: false, open: false) { e in
            _ = try await add(e)
            #expect(await e.d.router.queuedNotices(e.a.uuid).isEmpty)
            let pending = await inject(e)
            #expect(!pending.isEmpty)   // still pending for its prompt
        }
        try await withAgent(open: false) { e in
            let sh = short(try await add(e))
            #expect(try await admin(e.d, e.p, "admin.kill", ["target": .string("A")]).ok)
            await e.gate.release()   // cm-2: the terminal is gone before the typing: nothing typed, the flush ends
            for _ in 0..<10_000 where await e.d.router.noticeFlushing(e.a.uuid) { await Task.yield() }
            #expect(await !e.d.router.noticeFlushing(e.a.uuid))
            let r = try await admin(e.d, e.p, "comment.message", ["id": .string(sh), "body": .string("ainda aí?")])
            #expect(r.ok, "\(r)")
            let queued = await e.d.router.queuedNotices(e.a.uuid), count = await e.sink.sent.count
            #expect(queued.isEmpty && count == 0)
        }
    }

    @Test func preferenceOffKeepsNextPromptOnly() async throws {
        try await withAgent(open: false) { e in
            #expect(try await admin(e.d, e.p, "admin.comments").result == .object(["notify": .bool(true)]))   // on by default
            #expect(try await call(e.p, e.a, "admin.comments", ["notify": "off"]).error?.code == .unauthorized)
            #expect(try await admin(e.d, e.p, "admin.comments", ["notify": "off"]).result == .object(["notify": .bool(false)]))
            #expect(CollieSettings.load(e.p.root).commentsNotifyAgent == false)
            _ = try await add(e)
            #expect(await e.d.router.queuedNotices(e.a.uuid).isEmpty)
            #expect(await inject(e).contains("deixe o botão maior"))
        }
    }

    @Test func failedTypingLeavesCommentPending() async throws {
        try await withAgent { e in
            await e.sink.fail(true)
            let sh = short(try await add(e))
            await e.sink.next(1)
            var got = ""
            for _ in 0..<10_000 where got.isEmpty { got = await inject(e); await Task.yield() }   // the unclaim runs after the throw
            #expect(got.contains("[\(sh)]"), "\(got)")
        }
    }
}
