import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A clock the test moves by hand (the card registry's).
private final class FixClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSinceReferenceDate: 810_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t += s; lock.unlock() }
}

private let processSpec = #"{"v":1,"kind":"process","title":"Servidor","app":"web","logLines":5,"actions":["process.start","process.stop","open-url"]}"#

/// A registry on `clock` with one process card of App "web" in `paddock`.
private func registry(_ clock: FixClock, paddock: UUID) throws -> (AgentCards, UUID) {
    var r = AgentCards(now: { clock.now })
    guard case .success(let c) = r.show(spec: Data(processSpec.utf8), creator: UUID(), paddock: paddock, creatorName: "A") else {
        Issue.record("show failed"); throw CancellationError()
    }
    return (r, c.id)
}

private func approved(_ phase: AgentCardProcessStatus.Phase) -> AgentCardProcessStatus {
    AgentCardProcessStatus(approval: .approved, phase: phase, port: 4100, restartable: true)
}

// MARK: - the daemon end of `card.url_not_loopback`

private struct Term { var id: String; var token: String }
private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
}
private func call(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "t", terminalId: t.id, token: t.token, command: cmd, args: args), timeoutSeconds: 30)
}

/// App "web" in `paddock` whose `service.base` is `base` (no process is ever started here).
private func writeApp(_ paddock: URL, base: String) throws {
    let folder = paddock.appendingPathComponent(".collie/apps/web")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let m: [String: Any] = ["apiVersion": 2, "id": "web", "name": "Web", "version": "0.1.0", "placements": ["canvas"],
                            "ui": base + "/", "service": ["base": base, "health": "/healthz", "start": "exec sleep 600"],
                            "commands": [] as [Any]]
    try JSONSerialization.data(withJSONObject: m).write(to: folder.appendingPathComponent("collie-plugin.json"))
}

/// cd4-3: the slice-4 review fixes on the daemon: an older read never overwrites a newer frame, the
/// `card.url_not_loopback` branch reached for real, and a process card holding its service only after a click.
@Suite(.serialized) struct AgentCardProcessFixTests {
    // MARK: 1. an old frame never overwrites a new one

    @Test func theReadStartedFirstButFinishedLastIsDroppedAndRunningStays() throws {
        let clock = FixClock(), pid = UUID()
        var (r, id) = try registry(clock, paddock: pid)
        let first = r.processTicket(id)    // the click's read: sees `starting`, then suspends
        let second = r.processTicket(id)   // the phase change's read: sees `running`, returns first
        #expect(r.setProcess(id, approved(.running), ticket: second)?.process?.phase == .running)
        #expect(r.setProcess(id, approved(.starting), ticket: first) == nil)   // nothing emitted for it
        #expect(r.cards(of: nil).first?.process?.phase == .running)
    }

    @Test func readsInOrderAllGoOutAndAClosedCardTakesNone() throws {
        let clock = FixClock(), pid = UUID()
        var (r, id) = try registry(clock, paddock: pid)
        let a = r.processTicket(id)
        #expect(r.setProcess(id, approved(.starting), ticket: a)?.process?.phase == .starting)
        let b = r.processTicket(id)
        #expect(r.setProcess(id, approved(.running), ticket: b)?.process?.phase == .running)
        let c = r.processTicket(id)
        _ = r.close(id: id, by: nil)
        #expect(r.setProcess(id, approved(.stopped), ticket: c) == nil)
    }

    // MARK: 2. `card.url_not_loopback`

    @Test func portZeroPassesTheManifestButNotLoopbackURL() {
        // the one form only one of the two accepts: `loopbackOrigin` keeps port 0, `loopbackURL` wants 1-65535
        #expect(PluginManifest.loopbackOrigin("http://127.0.0.1:0") == "http://127.0.0.1:0")
        #expect(CommandRouter.processURL("http://127.0.0.1:0") == nil)
        #expect(CommandRouter.processURL("http://127.0.0.1:4100")?.absoluteString == "http://127.0.0.1:4100")
        #expect(CommandRouter.processURL(nil) == nil)
    }

    @Test func anApprovedAppOnPortZeroAnswersURLNotLoopback() async throws {
        try await PluginRegistry.exclusively {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cardfix-\(UUID().uuidString)").resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try writeApp(dir, base: "http://127.0.0.1:0")
            try await withDaemon { d, p in
                #expect(try await admin(d, p, "paddock.create", ["name": .string("k"), "folder": .string(dir.path)]).ok)
                let s = try await admin(d, p, "admin.spawn", ["name": .string("A"), "preset": .string("shell"), "paddock": .string("k")])
                guard case .object(let so)? = s.result, case .string(let tid)? = so["id"] else { Issue.record("\(s)"); return }
                let t = Term(id: tid, token: try await tokenOf(d, tid))
                let approve = try await admin(d, p, "app.approve", ["id": .string("web"), "paddock": .string("k")])
                #expect(approve.ok, "\(approve)")
                let shown = try await call(p, t, "card.show", ["spec": .string(processSpec)])
                guard case .object(let o)? = shown.result, case .string(let card)? = o["id"] else { Issue.record("\(shown)"); return }
                let r = try await admin(d, p, "card.act", ["id": .string(card), "action": .string("open-url")])
                #expect(!r.ok, "\(r)")
                #expect(r.error?.message.hasPrefix("card.url_not_loopback") == true, "\(r)")
                await d.router.stopAppServices()
            }
        }
    }

    // MARK: 5. idleness: the click holds the service, not the open card

    @Test func anOpenCardWithNoRecentClickDoesNotHoldTheService() throws {
        let clock = FixClock(), pid = UUID()
        let (r, _) = try registry(clock, paddock: pid)
        let within = AppServices.idleSeconds
        #expect(!r.processClickedRecently(paddock: pid, app: "web", within: within))
        #expect(!AppServices.held(panel: false, clicked: false, idle: true))   // the open card alone: stopped when idle
        #expect(AppServices.held(panel: true, clicked: false, idle: true))     // an open panel still counts
        #expect(AppServices.held(panel: false, clicked: false, idle: false))   // a recent call still counts
    }

    @Test func aRecentClickHoldsTheServiceUntilIdlePassesAfterIt() throws {
        let clock = FixClock(), pid = UUID()
        var (r, id) = try registry(clock, paddock: pid)
        let within = AppServices.idleSeconds
        guard case .success(.process) = r.act(id: id, node: "actions", action: "process.start", values: nil) else {
            Issue.record("the click did not reach the router"); return
        }
        #expect(r.processClickedRecently(paddock: pid, app: "web", within: within))
        #expect(AppServices.held(panel: false, clicked: true, idle: true))
        #expect(!r.processClickedRecently(paddock: UUID(), app: "web", within: within))   // another paddock's App
        #expect(!r.processClickedRecently(paddock: pid, app: "api", within: within))      // another App
        clock.advance(within + 1)
        #expect(!r.processClickedRecently(paddock: pid, app: "web", within: within))
    }
}
