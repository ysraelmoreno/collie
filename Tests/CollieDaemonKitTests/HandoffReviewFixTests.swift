import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func lines(_ s: String) -> [String] { s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

/// The independent review of phase 2 (db904059, a64e400d, eb962957, 643cc27b): one test per finding.
@Suite(.serialized, .memoryPT) struct HandoffReviewFixTests {
    private struct T { var id: String; var token: String; var uuid: UUID { UUID(uuidString: id)! } }
    private func spawn(_ d: Daemon, _ p: Paths, _ name: String = "A", _ extra: [String: JSONValue] = [:]) async throws -> T {
        var a: [String: JSONValue] = ["name": .string(name), "preset": .string("shell")]
        a.merge(extra) { $1 }
        let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: a), timeoutSeconds: 60)
        guard case .object(let o)? = r.result, case .string(let s)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
        return T(id: s, token: try await tokenOf(d, s))
    }
    private func call(_ p: Paths, _ t: T, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "c", terminalId: t.id, token: t.token, command: cmd, args: args), timeoutSeconds: 60)
    }
    private func req(_ args: [String: JSONValue]) -> Request { Request(id: "a", command: "ask", args: args) }
    private func dec(_ title: String, body: String = "body") -> MemoryRecord {
        MemoryRecord(kind: .decision, subject: title, title: title, body: body, origin: "T (claude)")
    }
    /// A terminal of a paddock (the wrap is for those only) and its record.
    private func paddockTerminal(_ d: Daemon, _ p: Paths, folder: URL) async throws -> (T, TerminalRecord) {
        let mk = Request(id: "k", token: d.adminToken, command: "paddock.create", args: ["name": .string("k"), "folder": .string(folder.path)])
        #expect(try await send(p, mk, timeoutSeconds: 60).ok)
        let t = try await spawn(d, p, "A", ["paddock": .string("k"), "cwd": .string(folder.path)])
        let rec = try #require(await d.router.ws.terminals.first { $0.id.uuidString.lowercased() == t.id.lowercased() })
        return (t, rec)
    }
    private func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("rf-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    // MARK: 5: a work with no loop

    @Test func aLooplessDoneDoesNotOverwriteTheLatestOfALoop() async throws {
        try await withDaemon { d, p in
            let a = try await spawn(d, p), pid = UUID()
            #expect(try await call(p, a, "work.start", ["title": .string("Com laço")]).ok)
            let loopWork = try #require(try await d.router.work.active(terminal: a.uuid))
            try await d.router.work.update(loopWork.id) { $0.loop = WorkLoopState(state: .finished, startedAt: Date()) }
            await d.router.loopEnded(loopWork.id, starter: a.uuid, paddock: pid)
            #expect(try await call(p, a, "work.done").ok)
            let latest = Handoff.file(root: p.root, paddock: pid)
            let before = try String(contentsOf: latest, encoding: .utf8)
            #expect(before.contains("Com laço"))

            #expect(try await call(p, a, "work.start", ["title": .string("Sem laço um")]).ok)
            let one = try #require(try await d.router.work.active(terminal: a.uuid))
            await d.router.writeHandoff(one, paddock: pid, withState: false)
            #expect(try String(contentsOf: Handoff.file(root: p.root, paddock: pid, work: one.id), encoding: .utf8).contains("Sem laço um"))
            #expect(try String(contentsOf: latest, encoding: .utf8) == before, "the loop's handoff stays the latest")
            #expect(try await call(p, a, "work.done").ok)

            // the loop's stays the latest however many loop-less works end after it
            #expect(try await call(p, a, "work.start", ["title": .string("Sem laço dois")]).ok)
            let two = try #require(try await d.router.work.active(terminal: a.uuid))
            await d.router.writeHandoff(two, paddock: pid, withState: false)
            #expect(try String(contentsOf: latest, encoding: .utf8) == before)
            #expect(try String(contentsOf: Handoff.file(root: p.root, paddock: pid, work: two.id), encoding: .utf8).contains("Sem laço dois"))
            #expect(try await call(p, a, "work.done").ok)

            // with no loop's handoff there, a loop-less one is the latest
            let other = UUID()
            #expect(try await call(p, a, "work.start", ["title": .string("Sem laço três")]).ok)
            let three = try #require(try await d.router.work.active(terminal: a.uuid))
            await d.router.writeHandoff(three, paddock: other, withState: false)
            #expect(try String(contentsOf: Handoff.file(root: p.root, paddock: other), encoding: .utf8).contains("Sem laço três"))
            await d.router.writeHandoff(two, paddock: other, withState: false)
            #expect(try String(contentsOf: Handoff.file(root: p.root, paddock: other), encoding: .utf8).contains("Sem laço dois"))
        }
    }

    @Test func aWorkWithNoLoopSaysSoAndListsItsOpenTasks() {
        var w = Work(title: "Sem laço", terminalId: UUID(), paddockId: UUID())
        var done = WorkTask(id: "d", title: "feita"); done.state = .done
        var deferred = WorkTask(id: "f", title: "adiada"); deferred.state = .deferred; deferred.reason = "sem tempo"
        let open = WorkTask(id: "o", title: "aberta")
        w.tasks = [done, deferred, open]
        let text = Handoff.text(w, memories: [], nextWave: nil, now: t0)
        let head = lines(text).prefix(3).joined(separator: " ")
        #expect(!head.localizedCaseInsensitiveContains("laço terminou") && !head.localizedCaseInsensitiveContains("the loop"), "\(head)")
        #expect(text.contains("aberta") && text.contains("feita") && text.contains("adiada"))
        // a work with a loop keeps today's header
        w.loop = WorkLoopState(state: .finished, tasks: ["d", "f"], startedAt: t0)
        let withLoop = Handoff.text(w, memories: [], nextWave: nil, now: t0)
        #expect(withLoop.contains("o laço") || withLoop.contains("the loop"))
        #expect(!withLoop.contains("aberta"), "a loop's handoff lists only the tasks it ran")
    }

    @Test func workHandoffTakesALongerPrefixWithoutAHyphen() async throws {
        try await withDaemon { d, p in
            let a = try await spawn(d, p), pid = UUID()
            #expect(try await call(p, a, "work.start", ["title": .string("Primeiro")]).ok)
            let w = try #require(try await d.router.work.active(terminal: a.uuid))
            try await d.router.work.update(w.id) { $0.loop = WorkLoopState(state: .finished, startedAt: Date()) }
            await d.router.loopEnded(w.id, starter: a.uuid, paddock: pid)
            let bare = w.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            for prefix in [String(bare.prefix(10)), String(bare.prefix(12)), String(w.id.uuidString.lowercased().prefix(9))] {
                guard case .object(let o) = await d.router.handoffReply(paddock: pid, id: prefix) else { Issue.record("shape"); return }
                #expect(o["exists"] == .bool(true), "\(prefix)")
            }
        }
    }
}
