import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Memory active recall, Task 6 (spec 2026-12-20 §4.2, §4.3, §10): `memory.save` takes optional `links` and `quando`,
/// written as additive front matter keys; `memory.engine sync` derives the edges from them and from the ids in the text.
private func key(_ r: MemoryRecord) -> String { r.id.uuidString.lowercased() }
private func send(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
    try await UnixSocketClient.send(Request(id: "l", token: d.adminToken, command: cmd, args: args), to: p.socket, timeoutSeconds: 60)
}
private func ok(_ r: Response) throws -> [String: JSONValue] {
    guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(r)") }
    return o
}
private func link(_ id: String, _ type: String, _ reason: String = "porque sim") -> JSONValue {
    .object(["id": .string(id), "type": .string(type), "reason": .string(reason)])
}
private func links(_ d: Daemon, _ p: Paths, _ repo: URL, _ id: String) async throws -> [String] {
    let o = try ok(try await send(d, p, "memory.engine", ["action": .string("links"), "cwd": .string(repo.path), "id": .string(id)]))
    guard case .array(let a)? = o["links"] else { return [] }
    return a.compactMap {
        guard case .object(let o) = $0, case .string(let t)? = o["type"], case .string(let to)? = o["to"] else { return nil }
        return "\(t) \(to)"
    }
}
private func sync(_ d: Daemon, _ p: Paths, _ repo: URL) async throws {
    _ = try ok(try await send(d, p, "memory.engine", ["action": .string("sync"), "cwd": .string(repo.path)]))
}
private func withRepo(_ body: (Daemon, Paths, URL, MemoryStore) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try await withDaemon { d, p in try await body(d, p, repo, MemoryStore(dir: repo.appendingPathComponent(".collie/memory"))) }
}
private func save(_ repo: URL, _ title: String, _ more: [String: JSONValue] = [:]) -> [String: JSONValue] {
    ["kind": .string("decision"), "subject": .string(title), "title": .string(title), "repo": .string(repo.path)].merging(more) { $1 }
}

@Suite(.memoryPT) struct MemoryLinksFileTests {
    /// A file from before this change: no new keys, read and rendered back byte for byte.
    @Test func oldFileParsesAndRendersUnchanged() throws {
        let old = MemoryRecord(kind: .decision, subject: "fila", title: "Fila", body: "corpo")
        let text = MemoryFile.render(old)
        #expect(!text.contains("links:") && !text.contains("quando:"))
        let back = try MemoryFile.parse(text)
        #expect(back.links.isEmpty && back.quando == nil && MemoryFile.render(back) == text)
    }

    @Test func linksAndQuandoRoundTrip() throws {
        var r = MemoryRecord(kind: .decision, subject: "fila", title: "Fila")
        r.links = [MemoryLink(id: UUID(), type: .contradiz, reason: "outra fila: \"x\"")]
        r.quando = "ao mexer em Queue.swift: erro de timeout"
        let back = try MemoryFile.parse(MemoryFile.render(r))
        #expect(back.links == r.links && back.quando == r.quando)
    }

    /// A hand edit that breaks the links line or names an unknown type: the file stays readable, the bad entries are dropped.
    @Test func handEditedLinksNeverBreakTheFile() throws {
        let good = UUID()
        let text = MemoryFile.render(MemoryRecord(kind: .decision, subject: "fila", title: "Fila"))
            .replacingOccurrences(of: "status: active", with: """
                links: [{"id":"\(good.uuidString.lowercased())","type":"cita","reason":"r"},{"id":"x","type":"cita"},{"id":"\(UUID().uuidString)","type":"inventada"}]
                status: active
                """)
        #expect(try MemoryFile.parse(text).links.map(\.id) == [good])
        let broken = text.replacingOccurrences(of: "links: [", with: "links: [[")
        #expect(try MemoryFile.parse(broken).links.isEmpty)
    }
}

@Suite(.serialized, .memoryPT) struct MemoryLinksSaveTests {
    @Test func saveWritesTheKeysAndSyncMakesTheEdges() async throws {
        try await withRepo { d, p, repo, store in
            let a = try store.save(MemoryRecord(kind: .decision, subject: "a", title: "A")).saved
            let b = try store.save(MemoryRecord(kind: .decision, subject: "b", title: "B")).saved
            let c = try store.save(MemoryRecord(kind: .decision, subject: "c", title: "C")).saved
            let e = try store.save(MemoryRecord(kind: .decision, subject: "e", title: "E")).saved
            let f = try store.save(MemoryRecord(kind: .decision, subject: "f", title: "F")).saved
            let o = try ok(try await send(d, p, "memory.save", save(repo, "Nova", [
                "body": .string("ver também \(key(f).prefix(8))"),
                // the hook shows 8-character ids: a unique prefix resolves to the full id
                "links": .array([link(String(key(a).prefix(8)), "relacionada"), link(key(b), "substitui"),
                                 link(key(c), "contradiz"), link(key(e), "cita")]),
                "quando": .string("ao editar Queue.swift"),
            ])))
            guard case .string(let raw)? = o["id"], case .string(let file)? = o["file"] else { Issue.record("\(o)"); return }
            let id = raw.lowercased()
            let text = try String(contentsOfFile: file, encoding: .utf8)
            #expect(text.contains("links: [{\"id\":\"\(key(a))\",\"reason\":\"porque sim\",\"type\":\"relacionada\"},") && text.contains("quando: ao editar Queue.swift"), "\(text)")

            try await sync(d, p, repo)
            let first = try await links(d, p, repo, id)
            #expect(first == (["cites \(key(e))", "cites \(key(f))"].sorted() + ["contradicts \(key(c))", "relacionada \(key(a))", "supersedes \(key(b))"]))
            try await sync(d, p, repo)
            #expect(try await links(d, p, repo, id) == first)   // idempotent: no duplicate

            let graph = try MemoryGraph(file: repo.appendingPathComponent(".collie/cache/memory-graph.sqlite"))
            #expect(try graph.rows("SELECT quando FROM nodes WHERE kind = 'memory' AND id = ?", [id]) == [["ao editar Queue.swift"]])
            #expect(try graph.rows("SELECT DISTINCT kind FROM nodes") == [["memory"]])   // quando is a property, not a node
            #expect(b.status == .active && (try store.all().records.first { $0.id == b.id })?.status == .active)   // never rewritten
        }
    }

    @Test func unknownLinkIdOrTypeWritesNothing() async throws {
        try await withRepo { d, p, repo, store in
            let a = try store.save(MemoryRecord(kind: .decision, subject: "a", title: "A")).saved
            let before = store.all().records.count
            let ghost = UUID().uuidString.lowercased()
            let bad = try await send(d, p, "memory.save", save(repo, "Nova", ["links": .array([link(key(a), "relacionada"), link(ghost, "cita")])]))
            #expect(bad.error?.code == .invalidArgs && bad.error?.message.contains(ghost) == true, "\(bad)")
            let type = try await send(d, p, "memory.save", save(repo, "Nova", ["links": .array([link(key(a), "parecida")])]))
            #expect(type.error?.code == .invalidArgs && type.error?.message.contains("relacionada|substitui|contradiz|cita") == true, "\(type)")
            let long = try await send(d, p, "memory.save", save(repo, "Nova", ["links": .array([link(key(a), "cita", String(repeating: "x", count: 161))])]))
            #expect(long.error?.code == .invalidArgs && long.error?.message.contains("160") == true, "\(long)")
            #expect(store.all().records.count == before)
        }
    }

    /// The CLI passes `--links` as JSON text: the same shape.
    @Test func linksAsJSONText() async throws {
        try await withRepo { d, p, repo, store in
            let a = try store.save(MemoryRecord(kind: .decision, subject: "a", title: "A")).saved
            let o = try ok(try await send(d, p, "memory.save", save(repo, "Nova", [
                "links": .string("[{\"id\":\"\(key(a))\",\"type\":\"relacionada\",\"reason\":\"r\"}]")])))
            guard case .string(let raw)? = o["id"] else { Issue.record("\(o)"); return }
            let id = raw.lowercased()
            #expect(try store.all().records.first { $0.id.uuidString.lowercased() == id }?.links.map(\.id) == [a.id])
        }
    }

    @Test func longQuandoIsCutWithANotice() async throws {
        try await withRepo { d, p, repo, store in
            let o = try ok(try await send(d, p, "memory.save", save(repo, "Nova", ["quando": .string(String(repeating: "q", count: 450))])))
            guard case .string(let raw)? = o["id"], case .string(let line)? = o["line"] else { Issue.record("\(o)"); return }
            let id = raw.lowercased()
            #expect(line.contains("400"), "\(line)")
            #expect(try store.all().records.first { $0.id.uuidString.lowercased() == id }?.quando?.count == 400)
        }
    }

    /// An old file (no keys) still syncs; a hand edit that drops a link drops its edge on the next sync.
    @Test func oldAndHandEditedFilesSync() async throws {
        try await withRepo { d, p, repo, store in
            let old = MemoryRecord(kind: .decision, subject: "velha", title: "Velha")
            try store.write(old)
            var r = MemoryRecord(kind: .decision, subject: "nova", title: "Nova")
            r.links = [MemoryLink(id: old.id, type: .relacionada, reason: "r")]
            try store.write(r)
            try await sync(d, p, repo)
            #expect(try await links(d, p, repo, key(r)) == ["relacionada \(key(old))"])
            #expect(try await links(d, p, repo, key(old)) == [])
            r.links = []
            try store.write(r)
            try await sync(d, p, repo)
            #expect(try await links(d, p, repo, key(r)) == [])
        }
    }
}
