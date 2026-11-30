import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// cm-2: one flush per terminal at a time, the gap marked before the claims' awaits, and the page title labeled as data.
/// The race is driven by a claim that really suspends (a continuation the test releases): no real clock, no sleep.
private struct Term { var id: String; var token: String; var uuid: UUID { UUID(uuidString: id)! } }

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await UnixSocketClient.send(Request(id: "x", token: d.adminToken, command: cmd, args: args), to: p.socket, timeoutSeconds: 60)
}
private func s(_ v: JSONValue?) -> String? { if case .string(let x)? = v { return x }; return nil }
private func short(_ r: Response) -> String { if case .object(let o)? = r.result { return s(o["short"]) ?? "" }; return "" }

/// What was typed, how many typings overlapped (must stay 1), and a way to wait for the n-th one.
private actor Sink {
    private(set) var sent: [String] = []
    private(set) var maxInFlight = 0
    private var inFlight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var failing = false
    func fail(_ f: Bool) { failing = f }
    func put(_ text: String) async throws {
        inFlight += 1; maxInFlight = max(maxInFlight, inFlight)
        await Task.yield()   // a second flush typing meanwhile would show here
        inFlight -= 1
        sent.append(text)
        let w = waiters; waiters = []
        w.forEach { $0.resume() }
        if failing { throw ProtocolError(code: .notRunning, message: "not running") }
    }
    func next(_ n: Int) async { while sent.count < n { await withCheckedContinuation { waiters.append($0) } } }
}

/// The agent's turn (closed: waits) and what `appNoticeAt` each flush cycle saw when it started waiting.
private actor Gate {
    private var open: Bool
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var marks: [ContinuousClock.Instant?] = []
    init(open: Bool) { self.open = open }
    func wait(_ mark: ContinuousClock.Instant?) async {
        marks.append(mark)
        if !open { await withCheckedContinuation { waiters.append($0) } }
    }
    func release() { open = true; let w = waiters; waiters = []; w.forEach { $0.resume() } }
}

/// A claim that suspends until the test releases it; counts its unclaims.
private actor Latch {
    private var held: CheckedContinuation<Void, Never>?
    private var entered: [CheckedContinuation<Void, Never>] = []
    private var isIn = false
    private(set) var unclaims = 0
    func claim() async -> Bool {
        isIn = true; let e = entered; entered = []; e.forEach { $0.resume() }
        await withCheckedContinuation { held = $0 }
        return true
    }
    func waitIn() async { if !isIn { await withCheckedContinuation { entered.append($0) } } }
    func release() { held?.resume(); held = nil }
    func unclaim() { unclaims += 1 }
}

extension CommandRouter {
    fileprivate func raceFakes(_ gate: Gate, _ sink: Sink) {
        noticeWait = { [weak self] t in await gate.wait(await self?.noticeMark(t)) }
        noticeSend = { _, text in try await sink.put(text) }
    }
    func noticeMark(_ t: UUID) -> ContinuousClock.Instant? { appNoticeAt[t] }
}

private struct Env { var d: Daemon; var p: Paths; var repo: URL; var a: Term; var gate: Gate; var sink: Sink }

private func withAgent(open: Bool = true, _ body: (Env) async throws -> Void) async throws {
    let repo = try await makeRepo()
    try Data("<h1>Oi</h1>".utf8).write(to: repo.appendingPathComponent("index.html"))
    try await withDaemon { d, p in
        let r = try await admin(d, p, "admin.spawn", ["name": .string("A"), "preset": .string("shell"), "cwd": .string(repo.path)])
        guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
        let a = Term(id: id, token: try await tokenOf(d, id))
        await d.router.makeAgent(a.uuid)
        _ = await d.router.addPreviewPanel(createdBy: a.uuid)
        let gate = Gate(open: open), sink = Sink()
        await d.router.raceFakes(gate, sink)
        try await body(Env(d: d, p: p, repo: repo, a: a, gate: gate, sink: sink))
    }
}

private func app(_ line: String) -> PaddockApps.TerminalNotice { .init(kind: .app, line: line) }
private func held(_ line: String, _ l: Latch) -> PaddockApps.TerminalNotice {
    .init(kind: .comment, line: line, claim: { await l.claim() }, unclaim: { await l.unclaim() })
}
private func settle(_ e: Env) async {
    for _ in 0..<10_000 where await e.d.router.noticeFlushing(e.a.uuid) { await Task.yield() }
}
private func add(_ e: Env, title: String = "Ingresso Jazz na Praça", body: String = "deixe o botão maior") async throws -> Response {
    let r = try await admin(e.d, e.p, "comment.add", ["root": .string(e.repo.path), "path": .string("index.html"), "title": .string(title),
                                                    "body": .string(body), "x": .number(0.5), "y": .number(0.2), "panel": .string("Prévia"),
                                                    "selector": .string("div.SELETOR-DA-PAGINA"), "text": .string("TEXTO-DA-PAGINA")])
    #expect(r.ok, "\(r)")
    return r
}

@Suite(.serialized, .timeLimit(.minutes(2))) struct CommentNoticeRaceTests {
    @Test func noticeDuringSuspendedClaimIsNotTypedAlongside() async throws {
        try await withAgent { e in
            let l = Latch()
            await e.d.router.terminalNotice(e.a.uuid, held("C1", l))
            await l.waitIn()   // the flush is inside the comment's claim (suspended)
            await e.d.router.terminalNotice(e.a.uuid, app("E1"))
            for _ in 0..<1_000 { await Task.yield() }
            #expect(await e.sink.sent.isEmpty)   // no second flush typed E1 meanwhile
            await l.release()
            await e.sink.next(2)
            await settle(e)
            #expect(await e.sink.sent == ["C1", "E1"])   // one typing per cycle, in order
            #expect(await e.sink.maxInFlight == 1)
            let marks = await e.gate.marks
            #expect(marks.count == 2 && marks[0] == nil && marks[1] != nil, "\(marks)")   // the 2nd cycle waits the gap from the 1st
        }
    }

    @Test func gapIsMarkedBeforeTheClaim() async throws {
        try await withAgent { e in
            let l = Latch()
            #expect(await e.d.router.noticeMark(e.a.uuid) == nil)
            await e.d.router.terminalNotice(e.a.uuid, held("C1", l))
            await l.waitIn()
            #expect(await e.d.router.noticeMark(e.a.uuid) != nil)   // marked before the await, not after
            #expect(await e.d.router.noticeFlushing(e.a.uuid))
            await l.release()
            await e.sink.next(1)
            await settle(e)
            #expect(await !e.d.router.noticeFlushing(e.a.uuid))
        }
    }

    @Test func burstOfAppEventsAndACommentIsOneBatch() async throws {
        try await withAgent(open: false) { e in
            let r = e.d.router, t = e.a.uuid
            for i in 0..<4 { await r.terminalNotice(t, app("E\(i)")) }
            await r.terminalNotice(t, .init(kind: .comment, line: "C", claim: { true }))
            for i in 4..<7 { await r.terminalNotice(t, app("E\(i)")) }
            await e.gate.release()
            await e.sink.next(1)
            await settle(e)
            let sent = await e.sink.sent
            #expect(sent == ["E0\nE1\nE2\nE3\nC\nE4\nE5\nE6"], "\(sent)")   // one prompt, stable order
            #expect(await e.sink.maxInFlight == 1)
        }
    }

    @Test func failedTypingUnclaimsAndLeavesNoStuckFlag() async throws {
        try await withAgent { e in
            await e.sink.fail(true)
            let sh = short(try await add(e))
            await e.sink.next(1)
            await settle(e)
            #expect(await !e.d.router.noticeFlushing(e.a.uuid))
            var got = ""
            for _ in 0..<10_000 where got.isEmpty { got = await e.d.router.commentsInject(to: e.a.uuid, limit: 2048); await Task.yield() }
            #expect(got.contains("[\(sh)]"), "\(got)")   // back to pending: the next prompt's inject delivers it
            await e.sink.fail(false)
            await e.d.router.terminalNotice(e.a.uuid, app("E1"))
            await e.sink.next(2)   // a following flush works
            #expect(await e.sink.sent.last == "E1")
        }
    }

    @Test func terminalClosedDuringClaimTypesNothing() async throws {
        try await withAgent { e in
            let l = Latch()
            await e.d.router.terminalNotice(e.a.uuid, held("C1", l))
            await l.waitIn()
            let killed = try await admin(e.d, e.p, "admin.kill", ["target": .string("A")])
            #expect(killed.ok, "\(killed)")
            await l.release()
            await settle(e)
            #expect(await !e.d.router.noticeFlushing(e.a.uuid))
            #expect(await e.sink.sent.isEmpty)
            #expect(await l.unclaims == 1)   // not typed: left for its next prompt
        }
    }

    @Test func allClaimsDroppedReleasesTheFlag() async throws {
        try await withAgent { e in
            await e.d.router.terminalNotice(e.a.uuid, .init(kind: .comment, line: "gone", claim: { false }))
            await settle(e)
            #expect(await !e.d.router.noticeFlushing(e.a.uuid))
            await e.d.router.terminalNotice(e.a.uuid, app("E1"))
            await e.sink.next(1)
            #expect(await e.sink.sent == ["E1"])
        }
    }

    @Test func titleIsQuotedLabeledAsDataAndCleaned() async throws {
        try await withAgent { e in
            let sh = short(try await add(e, title: "Jazz\n\u{202E}na\u{0007} Praça\u{2066}"))
            await e.sink.next(1)
            let line = await e.sink.sent[0]
            #expect(line.hasPrefix("[collie] Comentário #\(sh) do dono na página (título, dado da página: \"Jazz na Praça\"): deixe o botão maior."), "\(line)")
            #expect(!line.contains("\n") && !line.contains("\u{202E}") && !line.contains("\u{0007}") && !line.contains("\u{2066}"))
            #expect(!line.contains("SELETOR-DA-PAGINA") && !line.contains("TEXTO-DA-PAGINA"))
        }
    }
}
