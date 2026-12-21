import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Context hardening, phase 2, task 1: a handoff per work (`handoff/<paddock>/<work>.md`); the paddock file stays the latest copy.
@Suite(.serialized, .memoryPT) struct HandoffPerWorkTests {
    private struct T { var id: String; var token: String; var uuid: UUID { UUID(uuidString: id)! } }
    private func spawn(_ d: Daemon, _ p: Paths, _ extra: [String: JSONValue] = [:]) async throws -> T {
        var a: [String: JSONValue] = ["name": .string("A"), "preset": .string("shell")]
        a.merge(extra) { $1 }
        let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: a), timeoutSeconds: 60)
        guard case .object(let o)? = r.result, case .string(let s)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
        return T(id: s, token: try await tokenOf(d, s))
    }
    private func call(_ p: Paths, _ t: T, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "c", terminalId: t.id, token: t.token, command: cmd, args: args), timeoutSeconds: 60)
    }
    /// A work started by `t` and ended as a loop in `paddock`, then closed.
    private func endedLoop(_ d: Daemon, _ p: Paths, _ t: T, title: String, paddock: UUID) async throws -> Work {
        #expect(try await call(p, t, "work.start", ["title": .string(title)]).ok)
        let w = try #require(try await d.router.work.active(terminal: t.uuid))
        try await d.router.work.update(w.id) { $0.loop = WorkLoopState(state: .finished, startedAt: Date()) }
        await d.router.loopEnded(w.id, starter: t.uuid, paddock: paddock)
        #expect(try await call(p, t, "work.done").ok)
        return w
    }
    private func text(_ v: JSONValue) -> String { if case .object(let o) = v, case .string(let s)? = o["output"] { s } else { "" } }

    @Test func twoWorksInOnePaddockKeepTwoHandoffs() async throws {
        try await withDaemon { d, p in
            let t = try await spawn(d, p), pid = UUID()
            let w1 = try await endedLoop(d, p, t, title: "Primeiro", paddock: pid)
            let w2 = try await endedLoop(d, p, t, title: "Segundo", paddock: pid)
            let f1 = Handoff.file(root: p.root, paddock: pid, work: w1.id), f2 = Handoff.file(root: p.root, paddock: pid, work: w2.id)
            #expect(try String(contentsOf: f1, encoding: .utf8).contains("Primeiro"))
            #expect(try String(contentsOf: f2, encoding: .utf8).contains("Segundo"))
            let latest = try String(contentsOf: Handoff.file(root: p.root, paddock: pid), encoding: .utf8)
            #expect(latest.contains("Segundo") && !latest.contains("Primeiro"))
            #expect(f1.deletingLastPathComponent().path.hasSuffix("handoff/\(pid.uuidString.lowercased())"))
            let mode = try #require(try FileManager.default.attributesOfItem(atPath: f1.path)[.posixPermissions] as? NSNumber)
            #expect(mode.intValue & 0o777 == 0o600)
        }
    }

    @Test func workHandoffNamesAWork() async throws {
        try await withDaemon { d, p in
            let t = try await spawn(d, p), pid = UUID()
            let w1 = try await endedLoop(d, p, t, title: "Primeiro", paddock: pid)
            let w2 = try await endedLoop(d, p, t, title: "Segundo", paddock: pid)
            let id8 = String(w1.id.uuidString.prefix(8)).lowercased()
            let one = text(try await d.router.handoffReply(paddock: pid, id: w1.id.uuidString.lowercased()))
            #expect(one.contains("Primeiro") && !one.contains("Segundo"))
            #expect(text(try await d.router.handoffReply(paddock: pid, id: id8)) == one)
            let latest = text(try await d.router.handoffReply(paddock: pid, id: nil))
            #expect(latest.contains("Segundo"))
            #expect(latest.contains(id8 + " ·") && latest.contains("Primeiro"), "the other work is listed by id8 and title: \(latest)")
            #expect(!latest.contains(String(w2.id.uuidString.prefix(8)).lowercased() + " ·"), "the latest is not listed as another")
            let miss = try await d.router.handoffReply(paddock: pid, id: "deadbeef")
            if case .object(let o) = miss { #expect(o["exists"] == .bool(false)) } else { Issue.record("\(miss)") }
        }
    }

    @Test func titleWithPathCharactersNeverEscapesThePaddockDir() async throws {
        try await withDaemon { d, p in
            let t = try await spawn(d, p), pid = UUID()
            let w = try await endedLoop(d, p, t, title: "../../x/../evil", paddock: pid)
            let dir = Handoff.file(root: p.root, paddock: pid, work: w.id).deletingLastPathComponent()
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 1)
            #expect(!FileManager.default.fileExists(atPath: p.root.appendingPathComponent("x").path))
        }
    }

    @Test func retentionKeepsTheNewestTwenty() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ho-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let pid = UUID(), ids = (0..<23).map { _ in UUID() }
        for (i, id) in ids.enumerated() {
            #expect(Handoff.write("w\(i)", work: id, root: root, paddock: pid, at: Date(timeIntervalSince1970: 1_800_000_000 + Double(i))))
        }
        let dir = Handoff.file(root: root, paddock: pid, work: ids[0]).deletingLastPathComponent()
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(left.count == 20 && Handoff.keepPerPaddock == 20)
        #expect(!left.contains(ids[0].uuidString.lowercased() + ".md") && left.contains(ids[22].uuidString.lowercased() + ".md"))
        #expect(try String(contentsOf: Handoff.file(root: root, paddock: pid), encoding: .utf8) == "w22")
    }

    @Test func shepherdDrivenWorkWritesAHandoffOnDone() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("ho-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? fm.removeItem(at: folder) }
        try await withDaemon { d, p in
            let mk = Request(id: "k", token: d.adminToken, command: "paddock.create", args: ["name": .string("k"), "folder": .string(folder.path)])
            #expect(try await send(p, mk, timeoutSeconds: 60).ok)
            let t = try await spawn(d, p, ["paddock": .string("k")])
            #expect(try await call(p, t, "work.start", ["title": .string("Sem laço")]).ok)
            let w = try #require(try await d.router.work.active(terminal: t.uuid))
            #expect(try await call(p, t, "work.done").ok)
            let pad = try #require(await d.router.ws.paddocks.first { $0.name == "k" })
            let body = try String(contentsOf: Handoff.file(root: p.root, paddock: pad.id, work: w.id), encoding: .utf8)
            #expect(body.contains("Sem laço") && body.utf8.count <= Handoff.maxBytes)
            #expect(!body.contains("## Estado do trabalho") && !body.contains("## Work state"), "no state tail")
            #expect(try String(contentsOf: Handoff.file(root: p.root, paddock: pad.id), encoding: .utf8) == body)
        }
    }

    @Test func engineOffWritesNoStateAndTheSameTextInBothFiles() async throws {
        try await withDaemon(configure: { $0.contextEngine = false }) { d, p in
            let t = try await spawn(d, p), pid = UUID()
            let w = try await endedLoop(d, p, t, title: "Primeiro", paddock: pid)
            let latest = try String(contentsOf: Handoff.file(root: p.root, paddock: pid), encoding: .utf8)
            #expect(latest.contains("Primeiro") && !latest.contains("Estado do trabalho") && !latest.contains("Work state"))
            #expect(try String(contentsOf: Handoff.file(root: p.root, paddock: pid, work: w.id), encoding: .utf8) == latest)
        }
    }
}
