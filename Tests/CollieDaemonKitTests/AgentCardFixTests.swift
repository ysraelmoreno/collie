import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A clock the test moves by hand.
private final class FixClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t += s; lock.unlock() }
}

/// The schedule the registry sleeps on: every wait parks until the test opens the gate (then, and after, none waits).
private actor Gate {
    private var open = false
    private var parked: [CheckedContinuation<Void, Never>] = []
    private(set) var asked: [TimeInterval] = []
    func wait(_ s: TimeInterval) async {
        asked.append(s)
        if open { return }
        await withCheckedContinuation { parked.append($0) }
    }
    func release() {
        open = true
        let p = parked; parked = []
        p.forEach { $0.resume() }
    }
}

private func textCard(_ text: String = "v0") -> String {
    #"{"v":1,"kind":"card","title":"T","nodes":[{"id":"t","type":"text","text":"\#(text)"}]}"#
}
private func textUpdate(_ text: String) -> String { #"{"v":1,"nodes":{"t":{"text":"\#(text)"}}}"# }
private func text(_ spec: AgentCardSpec?) -> String? {
    if case .text(let s, _)? = spec?.nodes.first?.body { s } else { nil }
}
private func text(_ f: AgentCardFrame) -> String? { text(try? AgentCardSpec.parse(Data(f.spec.utf8)).get()) }

private struct Term { var id: String; var token: String }
private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
}
private func call(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "t", terminalId: t.id, token: t.token, command: cmd, args: args), timeoutSeconds: 30)
}

/// A daemon whose card registry runs on `clock` and `gate`, a paddock and one shell terminal in it, and the app's
/// event stream (opened before anything, so it sees every frame).
private func withCards(_ clock: FixClock, _ gate: Gate,
                       _ body: (Daemon, Paths, Term, StreamClient) async throws -> Void) async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cardfix-\(UUID().uuidString)").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await withDaemon { d, p in
        await d.router.useAgentCards(AgentCards(now: { clock.now }, wait: { await gate.wait($0) }))
        let ev = try await StreamClient.open(Request(id: "e", token: d.adminToken, command: "ui.events"), path: p.socket)
        defer { ev.close() }
        #expect(try await admin(d, p, "paddock.create", ["name": .string("k"), "folder": .string(dir.path)]).ok)
        let s = try await admin(d, p, "admin.spawn", ["name": .string("A"), "preset": .string("shell"), "paddock": .string("k")])
        guard case .object(let so)? = s.result, case .string(let id)? = so["id"] else { Issue.record("\(s)"); return }
        try await body(d, p, Term(id: id, token: try await tokenOf(d, id)), ev)
    }
}

private func shownCard(_ p: Paths, _ t: Term) async throws -> String? {
    let r = try await call(p, t, "card.show", ["spec": .string(textCard())])
    guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { Issue.record("\(r)"); return nil }
    return id
}

/// The card frames (`agentCard`/`agentCardRemoved`) of `card` up to a sentinel emitted now: what the commands before
/// it emitted, nothing waited for.
private func cardFrames(_ d: Daemon, _ ev: StreamClient, _ card: String) async throws -> [WorkspaceEvent] {
    let mark = UUID()
    await d.router.hub.emit(.agentCardRemoved(mark))
    var out: [WorkspaceEvent] = []
    while case .event(let e)? = try await ev.next(timeoutSeconds: 30) {
        switch e {
        case .agentCardRemoved(mark): return out
        case .agentCard(let f) where f.id.uuidString.lowercased() == card.lowercased(): out.append(e)
        case .agentCardRemoved(let id) where id.uuidString.lowercased() == card.lowercased(): out.append(e)
        default: break
        }
    }
    Issue.record("events stream ended"); return out
}

/// The texts of the `agentCard` frames among `events`.
private func texts(_ events: [WorkspaceEvent]) -> [String?] {
    events.compactMap { if case .agentCard(let f) = $0 { text(f) } else { nil } }
}

/// cd2-3: the review follow-ups of slice 2. The dropped update reaches the app with no other `card.*` (a schedule, at
/// most one per card), no applied state goes without its frame, and the end-to-end checks the review asked for
/// (`dropped: true`, `card.list` decoded as the app does, `-` from a pipe, a missing path).
@Suite struct AgentCardFixTests {
    // MARK: 1. the dropped update is scheduled (pure)

    @Test func claimFlushSchedulesOncePerCardForWhenTheWindowOpens() throws {
        let clock = FixClock()
        var r = AgentCards(now: { clock.now })
        let t = UUID()
        let c = try r.show(spec: Data(textCard().utf8), creator: t, paddock: UUID(), creatorName: "a").get()
        #expect(r.claimFlush(c.id) == nil)   // nothing kept
        for i in 1...10 { _ = r.update(id: c.id, data: Data(textUpdate("v\(i)").utf8), by: t) }
        clock.advance(0.25)
        guard case .success(.dropped) = r.update(id: c.id, data: Data(textUpdate("d11").utf8), by: t) else { Issue.record("not dropped"); return }
        #expect(r.claimFlush(c.id) == 0.75)   // the oldest of the ten leaves the window then
        guard case .success(.dropped) = r.update(id: c.id, data: Data(textUpdate("d12").utf8), by: t) else { Issue.record("not dropped"); return }
        #expect(r.claimFlush(c.id) == nil && r.scheduled == [c.id])   // at most one per card
        #expect(r.flush(c.id) == nil)   // the window is still full
        clock.advance(0.75)
        r.unclaim(c.id)
        #expect(text(r.flush(c.id)?.spec) == "d12")   // the last kept one
        #expect(r.claimFlush(c.id) == nil && r.flush(c.id) == nil)
    }

    @Test func aClosedCardOrRemovedTerminalMakesTheScheduledFlushANoOp() throws {
        let clock = FixClock()
        var r = AgentCards(now: { clock.now })
        let t = UUID()
        let a = try r.show(spec: Data(textCard().utf8), creator: t, paddock: UUID(), creatorName: "a").get()
        let b = try r.show(spec: Data(textCard().utf8), creator: t, paddock: UUID(), creatorName: "a").get()
        for c in [a, b] {
            for i in 1...11 { _ = r.update(id: c.id, data: Data(textUpdate("v\(i)").utf8), by: t) }
            #expect(r.claimFlush(c.id) == 1)
        }
        _ = r.close(id: a.id, by: t)
        clock.advance(1)
        r.unclaim(a.id)
        #expect(r.flush(a.id) == nil && r.claimFlush(a.id) == nil)
        _ = r.closeAll(terminal: t)
        r.unclaim(b.id)
        #expect(r.flush(b.id) == nil && r.claimFlush(b.id) == nil && r.scheduled.isEmpty)
    }

    // MARK: 1. end to end: the 11th reaches the hub with no other card.*

    @Test func theEleventhUpdateReachesTheAppWithNoOtherCardCommand() async throws {
        let clock = FixClock(), gate = Gate()
        try await withCards(clock, gate) { d, p, a, ev in
            guard let card = try await shownCard(p, a) else { return }
            var last: Response?
            for i in 1...11 {   // progress 10% … 100%: the last one is over the rate
                last = try await call(p, a, "card.update", ["id": .string(card), "data": .string(textUpdate("\(i * 10)%"))])
            }
            // item 3: dropped: true end to end, on the 11th answer only
            guard case .object(let o)? = last?.result else { Issue.record("\(String(describing: last))"); return }
            #expect(o["dropped"] == .bool(true) && o["id"] == .string(card.lowercased()), "\(o)")
            #expect(texts(try await cardFrames(d, ev, card)) == ["v0"] + (1...10).map { "\($0 * 10)%" })
            clock.advance(1)
            await gate.release()
            var got: String?
            while got == nil, case .event(let e)? = try await ev.next(timeoutSeconds: 30) {
                if case .agentCard(let f) = e, f.id.uuidString.lowercased() == card.lowercased() { got = text(f) }
            }
            #expect(got == "110%")
            #expect(await gate.asked == [1])   // one schedule, for when the window opened; nothing left after it
            guard case .array(let rows)? = try await call(p, a, "card.list").result, case .object(let row)? = rows.first,
                  case .string(let spec)? = row["spec"] else { Issue.record("list"); return }
            #expect(text(try AgentCardSpec.parse(Data(spec.utf8)).get()) == "110%")
        }
    }

    @Test func aCardClosedBeforeTheWindowOpensGetsNoLateFrame() async throws {
        let clock = FixClock(), gate = Gate()
        try await withCards(clock, gate) { d, p, a, ev in
            guard let card = try await shownCard(p, a) else { return }
            for i in 1...11 { _ = try await call(p, a, "card.update", ["id": .string(card), "data": .string(textUpdate("u\(i)"))]) }
            #expect(try await call(p, a, "card.close", ["id": .string(card)]).ok)
            clock.advance(1)
            await gate.release()
            await d.router.cardFlushesSettled()   // cd2-4: the woken flush ran; a late frame would be before the mark
            let frames = try await cardFrames(d, ev, card)
            #expect(texts(frames) == ["v0"] + (1...10).map { "u\($0)" })   // never u11
            #expect(frames.last.map { if case .agentCardRemoved = $0 { true } else { false } } == true)
            // the woken flush found nothing: no frame after the close
            #expect(try await cardFrames(d, ev, card).isEmpty)
        }
    }

    // MARK: 2. no applied state without its frame

    @Test func aKeptUpdateIsNotAppliedInsideUpdate() throws {
        let clock = FixClock()
        var r = AgentCards(now: { clock.now })
        let t = UUID()
        let c = try r.show(spec: Data(textCard().utf8), creator: t, paddock: UUID(), creatorName: "a").get()
        for i in 1...11 { _ = r.update(id: c.id, data: Data(textUpdate("v\(i)").utf8), by: t) }
        clock.advance(1)
        // the window opened with v11 kept: a new update is applied by itself, and it supersedes the kept one
        guard case .success(.applied(let applied)) = r.update(id: c.id, data: Data(textUpdate("v12").utf8), by: t) else {
            Issue.record("not applied"); return
        }
        #expect(text(applied.spec) == "v12" && text(r.cards(of: t).first?.spec) == "v12")
        #expect(r.flush(c.id) == nil && r.flush().isEmpty)   // never v11 later, on top of v12
        #expect(text(r.cards(of: t).first?.spec) == "v12")
    }

    @Test func aKeptUpdateFlushedByTheNextUpdateHasItsOwnFrame() async throws {
        let clock = FixClock(), gate = Gate()
        try await withCards(clock, gate) { d, p, a, ev in
            guard let card = try await shownCard(p, a) else { return }
            for i in 1...11 { _ = try await call(p, a, "card.update", ["id": .string(card), "data": .string(textUpdate("w\(i)"))]) }
            clock.advance(1)   // the window opens; the scheduled flush is still parked
            let r = try await call(p, a, "card.update", ["id": .string(card), "data": .string(textUpdate("w12"))])
            guard case .object(let o)? = r.result else { Issue.record("\(r)"); return }
            #expect(o["dropped"] == nil, "\(o)")
            #expect(texts(try await cardFrames(d, ev, card)) == ["v0"] + (1...12).map { "w\($0)" })   // w11 and w12, each framed
            await gate.release()   // the parked flush wakes to nothing
            await d.router.cardFlushesSettled()   // cd2-4: it ran before the check, so a late frame would show
            #expect(await gate.asked.count == 1)
            #expect(try await cardFrames(d, ev, card).isEmpty)
        }
    }

    @Test func theFlushThatFillsTheWindowKeepsTheNewOneAndFramesTheOld() async throws {
        let clock = FixClock(), gate = Gate()
        try await withCards(clock, gate) { d, p, a, ev in
            guard let card = try await shownCard(p, a) else { return }
            for i in 1...11 { _ = try await call(p, a, "card.update", ["id": .string(card), "data": .string(textUpdate("x\(i)"))]) }
            clock.advance(1)
            for i in 12...21 { _ = try await call(p, a, "card.update", ["id": .string(card), "data": .string(textUpdate("x\(i)"))]) }
            // x11 (flushed by x12's call) + x12…x20 fill the new window; x21 is kept and framed once it opens
            #expect(texts(try await cardFrames(d, ev, card)) == ["v0"] + (1...20).map { "x\($0)" })
            clock.advance(1)
            await gate.release()
            var got: String?
            while got == nil, case .event(let e)? = try await ev.next(timeoutSeconds: 30) {
                if case .agentCard(let f) = e, f.id.uuidString.lowercased() == card.lowercased() { got = text(f) }
            }
            #expect(got == "x21")
        }
    }

    // MARK: 3. card.list as the app decodes it

    @Test func cardListRowsDecodeAsFramesWithTheAppsDecoder() async throws {
        let clock = FixClock(), gate = Gate()
        try await withCards(clock, gate) { d, p, a, _ in
            guard let card = try await shownCard(p, a) else { return }
            let list = try await admin(d, p, "card.list")
            guard case .array(let rows)? = list.result, rows.count == 1 else { Issue.record("\(list)"); return }
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601   // DaemonClient's
            let frames = try dec.decode([AgentCardFrame].self, from: JSONEncoder().encode(list.result))
            let f = try #require(frames.first)
            #expect(f.id.uuidString.lowercased() == card.lowercased() && f.createdBy.uuidString.lowercased() == a.id.lowercased())
            #expect(f.createdAt == clock.now && f.creatorName == "A")
            #expect(text(f) == "v0" && (try? AgentCardSpec.parse(Data(f.spec.utf8)).get().title) == "T")
        }
    }

    // MARK: 3. the CLI file reader

    @Test func dashReadsAPipeCutAtTheLimitAndTheCardRefusesIt() throws {
        var fds: [Int32] = [0, 0]
        #expect(pipe(&fds) == 0)
        _ = fcntl(fds[1], F_SETNOSIGPIPE, 1)
        let size = AgentCardSpec.maxBytes + 4096
        let done = DispatchSemaphore(value: 0)
        let writer = fds[1]
        Thread.detachNewThread {   // more than the pipe holds: written while the reader reads
            let bytes = [UInt8](repeating: 0x61, count: size)
            var off = 0
            while off < size {
                let n = bytes.withUnsafeBufferPointer { write(writer, $0.baseAddress! + off, size - off) }
                if n <= 0 { break }
                off += n
            }
            close(writer)
            done.signal()
        }
        let data = try AgentCardFile.read("-", max: AgentCardSpec.maxBytes, cwd: "/", stdin: fds[0])
        #expect(data.count == AgentCardSpec.maxBytes + 1)
        // drain the rest so the writer ends, then close the read end
        var buf = [UInt8](repeating: 0, count: 8192)
        while read(fds[0], &buf, buf.count) > 0 {}
        done.wait()
        close(fds[0])
        guard case .failure(let e) = AgentCardSpec.parse(data) else { Issue.record("a spec over 64 KiB was taken"); return }
        #expect(e.code == "card.too_large", "\(e.code)")
    }

    @Test func aMissingPathIsAClearError() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cardfix-\(UUID().uuidString)")
        do {
            _ = try AgentCardFile.read("nope/card.json", max: AgentCardSpec.maxBytes, cwd: dir.path)
            Issue.record("a missing file was read")
        } catch {
            #expect(error.code == .invalidArgs)
            #expect(error.message.contains("nope/card.json") && error.message.contains(String(cString: strerror(ENOENT))), "\(error.message)")
        }
    }
}
