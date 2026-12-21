import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func lines(_ s: String) -> [String] { s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

/// The independent review of phase 2 (db904059, a64e400d, eb962957, 643cc27b): one test per finding.
@Suite(.serialized, .memoryPT) struct MemoryReviewFixTests {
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

    // MARK: 3 and 4: memory get by prefix

    @Test func aPrefixOfAnUnverifiedMemoryLooksLikePlainNotFound() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let a = try await spawn(d, p, "A", ["cwd": .string(repo.path)])
            let store = await d.router.memory.repo(for: repo.path)
            let planted = dec("Planted unverified", body: "planted body")
            let file = try await store.run { $0.store.dir }.appendingPathComponent(MemoryFile.fileName(planted))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try MemoryFile.render(planted).write(to: file, atomically: true, encoding: .utf8)
            try await store.run { m in _ = m.index() }
            let hex = planted.id.uuidString.lowercased()
            let hit = try await call(p, a, "memory.get", ["id": .string(String(hex.prefix(8)))])
            let miss = try await call(p, a, "memory.get", ["id": .string("00000000")])
            #expect(!hit.ok && hit.error?.code == .notFound && miss.error?.code == .notFound)
            // same words, only the prefix differs: nothing says "not in the ledger"
            #expect(hit.error?.message.replacingOccurrences(of: String(hex.prefix(8)), with: "X") == miss.error?.message.replacingOccurrences(of: "00000000", with: "X"), "\(String(describing: hit.error?.message)) / \(String(describing: miss.error?.message))")
        }
    }

    @Test func aLongerPrefixWithoutAHyphenResolves() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let a = try await spawn(d, p, "A", ["cwd": .string(repo.path)])
            let store = await d.router.memory.repo(for: repo.path)
            let r = dec("Quokka prefix")
            try await store.run { m in try m.store.write(r) }
            let bare = r.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            for prefix in [String(bare.prefix(8)), String(bare.prefix(10)), String(bare.prefix(12)), String(r.id.uuidString.lowercased().prefix(9))] {
                let got = try await call(p, a, "memory.get", ["id": .string(prefix)])
                #expect(got.ok, "\(prefix): \(got)")
            }
            #expect(!(try await call(p, a, "memory.get", ["id": .string(String(bare.prefix(7)))])).ok, "under 8 hex characters is no id")
        }
    }

    // MARK: 7: the brake is the daemon's, set once

    @Test(arguments: [true, false]) func theDaemonsBrakeDecidesDisclosureWithoutAnyHook(_ on: Bool) async throws {
        let repo = try await makeRepo()
        try await withDaemon(configure: { $0.contextEngine = on }) { d, _ in
            let store = await d.router.memory.repo(for: repo.path)
            let long = dec("Quokka longer", body: "Another first line.\n" + String(repeating: "w", count: 700))
            try await store.run { m in try m.store.write(long) }
            await d.router.memory.lifecycle.update(long.id, now: Date()) { $0.tier = .longTerm; $0.textHash = LifecycleRules.textHash(long) }
            let text = await d.router.memory.contextText(cwd: repo.path, paddock: nil).text   // no hook ran
            #expect(text.contains("collie memory get") == on, "\(text)")
        }
    }
}
