import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A clock the test moves by hand (the card registry's).
private final class ProcClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t += s; lock.unlock() }
}

/// The registry's schedule: every wait parks for good (a coalesced frame never goes unless the test says so).
private actor Parked {
    private(set) var asked: [TimeInterval] = []
    private var parked: [CheckedContinuation<Void, Never>] = []
    func wait(_ s: TimeInterval) async {
        asked.append(s)
        await withCheckedContinuation { parked.append($0) }
    }
    func release() { let p = parked; parked = []; p.forEach { $0.resume() } }
}

private struct Term { var id: String; var token: String }
private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
}
private func call(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "t", terminalId: t.id, token: t.token, command: cmd, args: args), timeoutSeconds: 30)
}

private func freePort() -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0); defer { close(fd) }
    var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = 0
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(fd, $0, len); _ = getsockname(fd, $0, &len) } }
    return UInt16(bigEndian: a.sin_port)
}

/// An App `id` in `paddock` with a loopback base (a free port) and, when given, `service.start`.
@discardableResult
private func writeApp(_ paddock: URL, id: String = "web", name: String = "Web", base: String? = nil, start: String? = "exec sleep 600") throws -> String {
    let folder = paddock.appendingPathComponent(".collie/apps/\(id)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let b = base ?? "http://127.0.0.1:\(freePort())"
    var svc: [String: Any] = ["base": b, "health": "/healthz"]
    if let start { svc["start"] = start }
    let m: [String: Any] = ["apiVersion": 2, "id": id, "name": name, "version": "0.1.0", "placements": ["canvas"],
                            "ui": b + "/", "service": svc, "commands": [] as [Any]]
    try JSONSerialization.data(withJSONObject: m).write(to: folder.appendingPathComponent("collie-plugin.json"))
    return b
}

private func spec(_ app: String = "web", actions: [String] = ["process.start", "process.stop", "process.restart", "open-url"], logLines: Int = 20) -> String {
    let a = actions.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"v":1,"kind":"process","title":"Servidor","app":"\#(app)","logLines":\#(logLines),"actions":[\#(a)]}"#
}

private struct Env {
    let d: Daemon, p: Paths, a: Term, dir: URL, ev: StreamClient, clock: ProcClock, parked: Parked
    var pid: UUID { get async { await d.router.ws.paddocks.first { $0.name == "k" }!.id } }
}

/// A daemon whose card registry runs on a hand clock, a paddock "k" (with `apps` written first) and one shell terminal
/// in it, and the app's event stream (opened before anything).
private func withProcess(_ apps: (URL) throws -> Void = { _ in }, _ body: (Env) async throws -> Void) async throws {
    try await PluginRegistry.exclusively {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cardproc-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try apps(dir)
        let clock = ProcClock(), parked = Parked()
        try await withDaemon { d, p in
            await d.router.useAgentCards(AgentCards(now: { clock.now }, wait: { await parked.wait($0) }))
            let ev = try await StreamClient.open(Request(id: "e", token: d.adminToken, command: "ui.events"), path: p.socket)
            defer { ev.close() }
            #expect(try await admin(d, p, "paddock.create", ["name": .string("k"), "folder": .string(dir.path)]).ok)
            let s = try await admin(d, p, "admin.spawn", ["name": .string("A"), "preset": .string("shell"), "paddock": .string("k")])
            guard case .object(let so)? = s.result, case .string(let id)? = so["id"] else { Issue.record("\(s)"); return }
            try await body(Env(d: d, p: p, a: Term(id: id, token: try await tokenOf(d, id)), dir: dir, ev: ev, clock: clock, parked: parked))
            await d.router.stopAppServices()
        }
    }
}

private func show(_ e: Env, _ s: String = spec(), by t: Term? = nil, sourceLocation: SourceLocation = #_sourceLocation) async throws -> String? {
    e.clock.advance(1)
    let r = try await call(e.p, t ?? e.a, "card.show", ["spec": .string(s)])
    guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { Issue.record("\(r)", sourceLocation: sourceLocation); return nil }
    return id
}

private func act(_ e: Env, _ card: String, _ action: String) async throws -> Response {
    e.clock.advance(1)
    return try await admin(e.d, e.p, "card.act", ["id": .string(card), "action": .string(action)])
}

/// The process states of `card`'s frames up to a sentinel emitted now (what came before it, nothing waited for).
private func states(_ e: Env, _ card: String) async throws -> [AgentCardProcessStatus] {
    let mark = UUID()
    await e.d.router.hub.emit(.agentCardRemoved(mark))
    var out: [AgentCardProcessStatus] = []
    while case .event(let ev)? = try await e.ev.next(timeoutSeconds: 30) {
        switch ev {
        case .agentCardRemoved(mark): return out
        case .agentCard(let f) where f.id.uuidString.lowercased() == card.lowercased():
            if let s = f.process { out.append(s) } else { Issue.record("a process frame without its state") }
        default: break
        }
    }
    Issue.record("events stream ended"); return out
}

private func approvalCards(_ e: Env) async throws -> [AppCard] {
    let r = try await admin(e.d, e.p, "admin.app.cards")
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    return try dec.decode([AppCard].self, from: JSONEncoder().encode(r.result)).filter { $0.kind == .approve }
}

private func cardCode(_ r: Response) -> String? { r.error?.message.split(separator: ":").first.map(String.init) }

private func service(_ e: Env, _ app: String = "web") async -> AppService? {
    let pid = await e.pid
    return await e.d.router.appServices[e.d.router.serviceKey(pid, app)]
}

/// cd4-1: the `process` card on an approved App: resolved in the creator's paddock (missing / pending with one approval
/// card / approved / noService), its state in the frame (cleaned), re-sent on show, click, phase change and approval
/// (at most 2 per second), `process.*` and `open-url` by the user's click only, checked again at each click.
@Suite(.serialized) struct AgentCardProcessTests {
    // MARK: pure

    @Test func statusCleansItsTextOnTheWayOutAndIn() throws {
        let long = String(repeating: "x", count: 500)
        let s = AgentCardProcessStatus(approval: .approved, phase: .failed, reason: "caiu\u{202E}\n" + long, port: 4100,
                                       log: (1...80).map { "l\($0)\u{1B}[31m\u{202E}" + long }, restartable: true)
        #expect(s.reason.map { $0.count <= 200 && !$0.contains("\n") && !$0.unicodeScalars.contains { $0.value == 0x202E } } == true)
        #expect(s.log.count == 50 && s.log.first?.hasPrefix("l31") == true)
        #expect(s.log.allSatisfy { $0.count <= 300 && !$0.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x202E } })
        // a frame is input to the app too: cleaned again on the way in
        let raw = #"{"approval":"approved","phase":"running","reason":"a‮b","log":["x\u001bq"],"restartable":true}"#
        let back = try JSONDecoder().decode(AgentCardProcessStatus.self, from: Data(raw.utf8))
        #expect(back.reason?.unicodeScalars.contains { $0.value == 0x202E } == false && back.log.first?.contains("\u{1B}") == false)
        let f = AgentCardFrame(id: UUID(), createdBy: UUID(), creatorName: "a", paddock: UUID(), createdAt: Date(timeIntervalSince1970: 0),
                               spec: spec(), process: s)
        let dec = try JSONDecoder().decode(AgentCardFrame.self, from: JSONEncoder().encode(f))
        #expect(dec == f)
        let plain = AgentCardFrame(id: UUID(), createdBy: UUID(), creatorName: "a", paddock: UUID(), createdAt: Date(timeIntervalSince1970: 0), spec: "{}")
        #expect(try JSONDecoder().decode(AgentCardFrame.self, from: JSONEncoder().encode(plain)).process == nil)
    }

    @Test func atMostTwoFramesPerSecondTheRestCoalesced() throws {
        let clock = ProcClock()
        var r = AgentCards(now: { clock.now })
        let c = try r.show(spec: Data(spec().utf8), creator: UUID(), paddock: UUID(), creatorName: "a").get()
        #expect(r.processSlot(c.id) == .now)
        clock.advance(0.25)
        #expect(r.processSlot(c.id) == .now)
        #expect(r.processSlot(c.id) == .later(0.75))   // the first leaves the window then
        #expect(r.processSlot(c.id) == .coalesced && r.processSlot(c.id) == .coalesced)   // no queue: the due one carries the newest
        clock.advance(0.75)
        #expect(r.processWoke(c.id) && !r.processWoke(c.id))
        #expect(r.processSlot(c.id) == .later(0.25))
        _ = r.close(id: c.id, by: nil)
        #expect(!r.processWoke(c.id) && r.processDue.isEmpty)   // a closed card: nothing late
    }

    @Test func openURLOnlyThroughLoopback() {
        #expect(CommandRouter.processURL("http://127.0.0.1:4100")?.absoluteString == "http://127.0.0.1:4100")
        #expect(CommandRouter.processURL("http://localhost:3000")?.absoluteString == "http://localhost:3000")
        #expect(CommandRouter.processURL("http://example.com:80") == nil)
        #expect(CommandRouter.processURL("http://127.0.0.1@evil.com") == nil)
        #expect(CommandRouter.processURL("http://127.0.0.1:0") == nil)
        #expect(CommandRouter.processURL(nil) == nil)
    }

    // MARK: approval

    @Test func aMissingAppIsShownAsMissing() async throws {
        try await withProcess { e in
            let r = try await call(e.p, e.a, "card.show", ["spec": .string(spec("nope"))])
            guard case .object(let o)? = r.result, case .string(let card)? = o["id"] else { Issue.record("\(r)"); return }
            #expect(o["approval"] == .string("missing"))
            #expect(try await states(e, card).map(\.approval) == [.missing])
            #expect(try await approvalCards(e).isEmpty)
            let click = try await act(e, card, "process.start")
            #expect(cardCode(click) == "card.app_not_approved", "\(click)")
        }
    }

    @Test func threeCardsOfAPendingAppRaiseOneApprovalCardAndTheAgentCannotApprove() async throws {
        try await withProcess({ try writeApp($0) }) { e in
            var cards: [String] = []
            for _ in 0..<3 { if let c = try await show(e) { cards.append(c) } }
            for c in cards { #expect(try await states(e, c).map(\.approval) == [.pending]) }
            let a = try await approvalCards(e)
            #expect(a.count == 1 && a.first?.app == "web" && a.first?.by?.uuidString == e.a.id, "\(a)")
            let r = try await call(e.p, e.a, "app.approve", ["id": .string("web"), "paddock": .string("k")])
            #expect(r.error?.code == .unauthorized, "\(r)")
            #expect(try await call(e.p, e.a, "admin.app.answer", ["id": .string(a[0].id.uuidString), "allow": .bool(true)]).ok == false)
            #expect((await e.d.router.ws.paddocks.first { $0.name == "k" }?.apps?["web"]) == nil)
        }
    }

    @Test func approvingTurnsThePendingCardsApprovedWithNoNewShow() async throws {
        try await withProcess({ try writeApp($0) }) { e in
            guard let card = try await show(e) else { return }
            #expect(try await states(e, card).map(\.approval) == [.pending])
            e.clock.advance(1)
            #expect(try await admin(e.d, e.p, "app.approve", ["id": .string("web"), "paddock": .string("k")]).ok)
            let after = try await states(e, card)
            #expect(after.map(\.approval) == [.approved] && after.first?.phase == .stopped && after.first?.restartable == true, "\(after)")
            #expect(try await approvalCards(e).isEmpty)
        }
    }

    // MARK: clicks

    @Test func startAndStopByTheUserReachTheHubAndNeverByATerminal() async throws {
        try await withProcess({ try writeApp($0) }) { e in
            #expect(try await admin(e.d, e.p, "app.approve", ["id": .string("web"), "paddock": .string("k")]).ok)
            guard let card = try await show(e) else { return }
            #expect(try await states(e, card).map(\.approval) == [.approved])
            for who in [e.a, Term(id: e.a.id, token: "nope")] {   // the creator itself, and a forged token
                let r = try await call(e.p, who, "card.act", ["id": .string(card), "action": .string("process.start")])
                #expect(r.error?.code == .unauthorized, "\(r)")
            }
            #expect(await service(e) == nil)
            let start = try await act(e, card, "process.start")
            guard case .object(let o)? = start.result else { Issue.record("\(start)"); return }
            #expect(o["phase"] == .string("starting"), "\(o)")
            #expect(try await states(e, card).last?.phase == .starting)
            #expect(await service(e)?.phase == .starting)
            let stop = try await act(e, card, "process.stop")
            #expect(stop.ok, "\(stop)")
            #expect(try await states(e, card).last?.phase == .stopped)
            #expect(await service(e)?.phase == .stopped)
        }
    }

    @Test func restartStopsAndStartsAgain() async throws {
        try await withProcess({ try writeApp($0) }) { e in
            #expect(try await admin(e.d, e.p, "app.approve", ["id": .string("web"), "paddock": .string("k")]).ok)
            guard let card = try await show(e) else { return }
            #expect(try await act(e, card, "process.start").ok)
            let first = await service(e)?.pid
            let r = try await act(e, card, "process.restart")
            guard case .object(let o)? = r.result else { Issue.record("\(r)"); return }
            #expect(o["phase"] == .string("starting"))
            let second = await service(e)?.pid
            #expect(first != nil && second != nil && first != second)
        }
    }

    @Test func aPinMovedBetweenShowAndClickRunsNothing() async throws {
        try await withProcess({ try writeApp($0) }) { e in
            #expect(try await admin(e.d, e.p, "app.approve", ["id": .string("web"), "paddock": .string("k")]).ok)
            guard let card = try await show(e) else { return }
            #expect(try await states(e, card).map(\.approval) == [.approved])
            let f = e.dir.appendingPathComponent(".collie/apps/web/collie-plugin.json")
            var m = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as! [String: Any]
            m["name"] = "Web 2"
            try JSONSerialization.data(withJSONObject: m).write(to: f)
            let r = try await act(e, card, "process.start")
            #expect(cardCode(r) == "card.app_not_approved", "\(r)")
            #expect(await service(e) == nil)   // nothing started
            #expect(try await states(e, card).last?.approval == .pending)
            #expect(try await approvalCards(e).count == 1)   // the user is asked about the new files
        }
    }

    @Test func anAppWithoutServiceStartHasNoProcessActions() async throws {
        try await withProcess({ try writeApp($0, start: nil) }) { e in
            #expect(try await admin(e.d, e.p, "app.approve", ["id": .string("web"), "paddock": .string("k")]).ok)
            guard let card = try await show(e) else { return }
            let s = try await states(e, card)
            #expect(s.map(\.approval) == [.noService] && s.first?.restartable == false, "\(s)")
            for a in ["process.restart", "process.start"] {
                let r = try await act(e, card, a)
                #expect(cardCode(r) == "card.action_not_allowed", "\(r)")
            }
            #expect(await service(e) == nil)
        }
    }

    @Test func openURLGivesTheAppsLoopbackOrigin() async throws {
        let base = "http://127.0.0.1:\(freePort())"
        try await withProcess({ try writeApp($0, base: base) }) { e in
            #expect(try await admin(e.d, e.p, "app.approve", ["id": .string("web"), "paddock": .string("k")]).ok)
            guard let card = try await show(e) else { return }
            let r = try await act(e, card, "open-url")
            guard case .object(let o)? = r.result else { Issue.record("\(r)"); return }
            #expect(o["url"] == .string(base), "\(o)")
            #expect(try await states(e, card).first?.port.map { "http://127.0.0.1:\($0)" } == base)
        }
    }

    @Test func aManifestWithABaseOffLoopbackIsRefused() async throws {
        try await withProcess({ try writeApp($0, base: "http://example.com:80") }) { e in
            guard let card = try await show(e) else { return }
            #expect(try await states(e, card).map(\.approval) == [.missing])   // the manifest does not load
            let r = try await act(e, card, "open-url")
            #expect(!r.ok && r.result.flatMap { if case .object(let o) = $0 { o["url"] } else { nil } } == nil, "\(r)")
            #expect(cardCode(r) == "card.app_not_approved")
        }
    }

    // MARK: lifetime and paddocks

    @Test func closingTheCardKeepsTheService() async throws {
        try await withProcess({ try writeApp($0) }) { e in
            #expect(try await admin(e.d, e.p, "app.approve", ["id": .string("web"), "paddock": .string("k")]).ok)
            guard let card = try await show(e) else { return }
            #expect(try await act(e, card, "process.start").ok)
            let pid = try #require(await service(e)?.pid)
            #expect(try await call(e.p, e.a, "card.close", ["id": .string(card)]).ok)
            #expect(await service(e)?.phase == .starting && kill(pid, 0) == 0)   // the process is the App's
        }
    }

    @Test func aCardOfAnotherPaddockNeverFindsTheApp() async throws {
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("cardproc-o-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        try await withProcess({ try writeApp($0) }) { e in
            #expect(try await admin(e.d, e.p, "app.approve", ["id": .string("web"), "paddock": .string("k")]).ok)
            #expect(try await admin(e.d, e.p, "paddock.create", ["name": .string("o"), "folder": .string(other.path)]).ok)
            let s = try await admin(e.d, e.p, "admin.spawn", ["name": .string("B"), "preset": .string("shell"), "paddock": .string("o")])
            guard case .object(let so)? = s.result, case .string(let id)? = so["id"] else { Issue.record("\(s)"); return }
            let b = Term(id: id, token: try await tokenOf(e.d, id))
            guard let card = try await show(e, by: b) else { return }
            #expect(try await states(e, card).map(\.approval) == [.missing])
            let r = try await act(e, card, "process.start")
            #expect(cardCode(r) == "card.app_not_approved", "\(r)")
            #expect(await service(e) == nil)   // k's App untouched
        }
    }

    @Test func logLinesArriveCleanAndAtMostLogLines() async throws {
        try await withProcess({ try writeApp($0) }) { e in
            #expect(try await admin(e.d, e.p, "app.approve", ["id": .string("web"), "paddock": .string("k")]).ok)
            let pid = await e.pid
            let log = AppLog(file: AppLog.file(root: await e.d.router.config.paths.root, paddock: pid, app: "web"))
            for i in 1...6 { log.append("linha \(i) \u{202E}evil\u{1B}[31m\u{7}") }
            log.close()
            guard let card = try await show(e, spec(logLines: 3)) else { return }
            let s = try #require(try await states(e, card).first)
            #expect(s.log.count == 3 && s.log.first?.hasPrefix("linha 4") == true, "\(s.log)")
            #expect(s.log.allSatisfy { !$0.unicodeScalars.contains { [0x202E, 0x1B, 0x7].contains($0.value) } }, "\(s.log)")
        }
    }

    @Test func aPhaseChangeResendsTheCardWithNoClick() async throws {
        try await withProcess({ try writeApp($0) }) { e in
            #expect(try await admin(e.d, e.p, "app.approve", ["id": .string("web"), "paddock": .string("k")]).ok)
            guard let card = try await show(e) else { return }
            _ = try await states(e, card)
            e.clock.advance(1)
            let pid = await e.pid
            await e.d.router.appService(paddock: pid, app: "web")?.start()   // as an attach or a panel would
            #expect(try await states(e, card).map(\.phase) == [.starting])
            await e.d.router.appService(paddock: pid, app: "web")?.stop()
            #expect(try await states(e, card).map(\.phase) == [.stopped])
            // over the rate (2 in this second): two more changes are one coalesced frame, parked for the window
            await e.d.router.appService(paddock: pid, app: "web")?.start()
            await e.d.router.appService(paddock: pid, app: "web")?.stop()
            #expect(try await states(e, card).isEmpty)
            #expect(await e.parked.asked.count == 1)
        }
    }
}
