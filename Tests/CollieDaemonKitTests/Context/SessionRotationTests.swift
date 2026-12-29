import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// D8: rotation acts on a loop's agent and on a summon, never on an interactive session; state first, then the restart.
private typealias Term = (id: UUID, token: String)

private func spawn(_ d: Daemon, _ p: Paths, _ name: String, cwd: URL, shepherd: Bool) async throws -> Term {
    let a: [String: JSONValue] = ["name": .string(name), "preset": .string("shell"), "cwd": .string(cwd.path), "shepherd": .bool(shepherd)]
    let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: a), timeoutSeconds: 60)
    guard case .object(let o)? = r.result, case .string(let s)? = o["id"], let id = UUID(uuidString: s) else {
        throw ProtocolError(code: .internal, message: "\(r)")
    }
    return (id, try await tokenOf(d, s))
}

private func summon(_ p: Paths, by t: Term, _ name: String) async throws -> UUID {
    let r = try await send(p, Request(id: "w", terminalId: t.id.uuidString, token: t.token, command: "summon",
                                      args: ["name": .string(name), "preset": .string("shell")]), timeoutSeconds: 60)
    guard case .object(let o)? = r.result, case .string(let s)? = o["id"], let id = UUID(uuidString: s) else {
        throw ProtocolError(code: .internal, message: "\(r)")
    }
    return id
}

private let due = RotationDecision(rotate: true, reason: .toolCallCount)
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite(.serialized, .daemonPt) struct SessionRotationTests {
    @Test func loopAgentWritesTheStateThenRotatesOncePerFreshSession() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let a = try await spawn(d, p, "L", cwd: repo, shepherd: false)
            await d.router.noteLoopTerminal(a.id)
            let work = UUID(), store = StateStore(root: p.root)
            #expect(await d.router.loopRotation(agent: a.id, work: work, task: "a", now: t0, decide: due) == .rotated(.toolCallCount))
            #expect(store.load(work: work) != nil)   // written before the attempt restarts
            // the guard: the same task, a session with no turn yet
            #expect(await d.router.loopRotation(agent: a.id, work: work, task: "a", now: t0, decide: due) == .skipped(.toolCallCount, .tooSoon))
            #expect(await d.router.loopRotation(agent: a.id, work: work, task: "a", now: t0, decide: .init(rotate: false)) == .none)
        }
    }

    @Test func aTerminalNotOfTheLoopNeverRotates() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let s = try await spawn(d, p, "S", cwd: repo, shepherd: true)
            let work = UUID()
            #expect(await d.router.loopRotation(agent: s.id, work: work, task: "a", now: t0, decide: due) == .skipped(.toolCallCount, .interactive))
            #expect(StateStore(root: p.root).load(work: work) == nil)
            #expect(await d.router.summonRotation(s.id, now: t0, decide: due) == .none)   // a Shepherd is no summon
        }
    }

    @Test func summonWritesTheStateThenRestartsWithThePacket() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let s = try await spawn(d, p, "S", cwd: repo, shepherd: true)
            let w = try await summon(p, by: s, "W")
            let seen = Box()
            let o = await d.router.summonRotation(w, now: t0, decide: due) { t, packet in
                // the state is on disk before the restart is even asked for
                seen.set(packet, wrote: StateStore(root: p.root).load(work: t.id) != nil)
                return true
            }
            #expect(o == .rotated(.toolCallCount))
            #expect(seen.wrote && seen.packet.contains("collie work handoff"))
            // the same terminal: its rotations survive, a second one waits for a fresh session's turns
            #expect(await d.router.summonRotation(w, now: t0, decide: due) { _, _ in true } == .skipped(.toolCallCount, .tooSoon))
        }
    }

    @Test func theSummonerIsToldItsHelperWasRestartedAndOnlyThen() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let s = try await spawn(d, p, "S", cwd: repo, shepherd: true)
            let w = try await summon(p, by: s, "W")
            let told = Box()
            let o = await d.router.summonRotation(w, now: t0, decide: due, restart: { _, _ in true }, notify: { to, line in
                told.set(line, wrote: to == s.id)
            })
            #expect(o == .rotated(.toolCallCount))
            #expect(told.wrote && told.packet.hasPrefix("[collie] W "), "\(told.packet)")
            // a restart that fails tells nobody
            let w2 = try await summon(p, by: s, "W2")
            let quiet = Box()
            _ = await d.router.summonRotation(w2, now: t0, decide: due, restart: { _, _ in false }, notify: { _, line in quiet.set(line, wrote: true) })
            #expect(!quiet.wrote)
        }
    }

    @Test func aFailedStateWriteNeverRestarts() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let s = try await spawn(d, p, "S", cwd: repo, shepherd: true)
            let w = try await summon(p, by: s, "W")
            // the state file's place is taken by a directory that cannot be moved aside: the write fails
            let file = StateStore(root: p.root).file(work: w)
            try FileManager.default.createDirectory(at: file.appendingPathComponent("x"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: file.appendingPathExtension("bad").appendingPathComponent("x"), withIntermediateDirectories: true)
            let restarted = Box()
            let o = await d.router.summonRotation(w, now: t0, decide: due) { _, _ in restarted.set("", wrote: true); return true }
            #expect(o == .skipped(.toolCallCount, .stateNotWritten))
            #expect(!restarted.wrote)
        }
    }

    @Test func interactiveTurnEndNeverRestarts() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let s = try await spawn(d, p, "S", cwd: repo, shepherd: true)
            #expect(await d.router.rotationAdvice(s.id, now: t0, deliver: false) == nil)   // a shell Shepherd under its limits
            #expect(await d.router.ws.terminals.contains { $0.id == s.id })
        }
    }
}

private final class Box: @unchecked Sendable {
    private let l = NSLock(); private var p = "", w = false
    func set(_ packet: String, wrote: Bool) { l.withLock { p = packet; w = wrote } }
    var packet: String { l.withLock { p } }
    var wrote: Bool { l.withLock { w } }
}
