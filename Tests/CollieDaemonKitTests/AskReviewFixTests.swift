import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func lines(_ s: String) -> [String] { s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

/// The independent review of phase 2 (db904059, a64e400d, eb962957, 643cc27b): one test per finding.
@Suite(.serialized, .memoryPT) struct AskReviewFixTests {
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

    // MARK: 1 and 6: the envelope

    @Test func aFreePromptLongerThanTheDetailsBoundIsRefusedWithAnEnvelope() async throws {
        try await withDaemon { d, p in
            let a = try await spawn(d, p)
            let long = String(repeating: "word ", count: 400)   // 2000 B
            do {
                _ = try await d.router.askEnvelopePrompt(req(["objective": .string("x"), "prompt": .string(long)]), from: a.uuid)
                Issue.record("a long prompt beside an envelope was accepted")
            } catch let e as ProtocolError {
                #expect(e.code == .invalidArgs)
                #expect(e.message.contains("\(AskEnvelope.detailsMax)"), "\(e.message)")
            }
            let ok = try await d.router.askEnvelopePrompt(req(["objective": .string("x"), "prompt": .string(String(repeating: "w", count: AskEnvelope.detailsMax))]), from: a.uuid)
            #expect(ok != nil, "exactly the bound is fine")
            // no envelope: a long prompt is a plain ask, untouched
            #expect(try await d.router.askEnvelopePrompt(req(["prompt": .string(long)]), from: a.uuid) == nil)
        }
    }

    @Test func anEightHexFileNameIsAPathWhenNoMemoryHasThatId() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let a = try await spawn(d, p, "A", ["cwd": .string(repo.path)])
            let none = try #require(try await d.router.askEnvelopePrompt(req(["objective": .string("x"), "ref": .string("deadbeef")]), from: a.uuid))
            #expect(lines(none).contains("- deadbeef"), "shown as a path: \(none)")
            #expect(!none.contains("(not found)") && !none.contains("(não encontrada)"))
            // a real memory with that id8 keeps its memory line
            let store = await d.router.memory.repo(for: repo.path)
            let r = dec("Quokka real")
            try await store.run { m in try m.store.write(r) }
            let id8 = MemoryService.shortId(r.id)
            let some = try #require(try await d.router.askEnvelopePrompt(req(["objective": .string("x"), "ref": .string(id8)]), from: a.uuid))
            #expect(some.contains("[\(id8.lowercased())] Quokka real"), "\(some)")
        }
    }

    // MARK: 2: only an envelope ask's reply is bounded

    @Test(arguments: [true, false]) func aPlainAsksReplyIsNeverBounded(_ on: Bool) async throws {
        let f = try folder(); defer { try? FileManager.default.removeItem(at: f) }
        try await withDaemon(configure: { $0.contextEngine = on }) { d, p in
            let (t, rec) = try await paddockTerminal(d, p, folder: f)
            let big = String(repeating: "reply words here\n", count: 3_000)
            for cmd in ["ask", "ask.result"] {
                let resp = Response(id: "a", ok: true, result: .object(["output": .string(big), "source": .string("idle")]))
                let r = await d.router.wrapOutput(Request(id: "a", terminalId: t.id, token: t.token, command: cmd), resp, caller: rec)
                #expect(r.result == resp.result, "\(cmd): a plain ask is unbounded, brake \(on)")
            }
        }
    }

    @Test(arguments: [true, false]) func anEnvelopeAsksReplyIsBoundedOnlyWithTheBrakeOn(_ on: Bool) async throws {
        let f = try folder(); defer { try? FileManager.default.removeItem(at: f) }
        try await withDaemon(configure: { $0.contextEngine = on }) { d, p in
            let (t, rec) = try await paddockTerminal(d, p, folder: f)
            let big = String(repeating: "reply words here\n", count: 3_000)
            for cmd in ["ask", "ask.result"] {
                let resp = Response(id: "a", ok: true, result: .object(["output": .string(big), "envelope": .bool(true)]))
                let r = await d.router.wrapOutput(Request(id: "a", terminalId: t.id, token: t.token, command: cmd), resp, caller: rec)
                #expect((r.result == resp.result) == !on, "\(cmd), brake \(on)")
            }
        }
    }

    @Test func theInboxCarriesTheEnvelopeMarkerIntoAskResult() async throws {
        let inbox = AskInbox()
        let me = UUID()
        let plain = await inbox.open(from: me, target: "B")
        let env = await inbox.open(from: me, target: "B", envelope: true)
        for id in [plain, env] { await inbox.close(id: id, .success(AskResult(output: "x", source: .idle, truncated: false))) }
        func marked(_ id: String) async throws -> Bool {
            let e = try #require(await inbox.markRead(id: id, from: me))
            if case .object(let o) = AskInbox.json(e) { return o["envelope"] == .bool(true) }
            return false
        }
        #expect(try await marked(plain) == false)
        #expect(try await marked(env) == true)
    }

}
