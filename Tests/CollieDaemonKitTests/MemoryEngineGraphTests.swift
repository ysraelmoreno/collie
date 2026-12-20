import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@discardableResult private func git(_ args: [String], _ dir: URL) async throws -> String {
    let r = try await GitRunner.run(args, in: dir)
    #expect(r.status == 0, "git \(args) failed: \(r.stderr)")
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}
private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: String]) async throws -> [String: JSONValue] {
    let r = try await send(p, Request(id: "g", token: d.adminToken, command: cmd, args: args.mapValues { .string($0) }), timeoutSeconds: 60)
    guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(cmd): \(r)") }
    return o
}
private func record(_ title: String, body: String = "", kind: MemoryKind = .decision, scope: MemoryScope = .project) -> MemoryRecord {
    MemoryRecord(kind: kind, scope: scope, subject: title, title: title, body: body)
}
private func key(_ r: MemoryRecord) -> String { r.id.uuidString.lowercased() }
private func links(_ d: Daemon, _ p: Paths, _ repo: URL, _ r: MemoryRecord) async throws -> [String] {
    guard case .array(let a)? = try await admin(d, p, "memory.engine", ["action": "links", "cwd": repo.path, "id": key(r)])["links"] else { return [] }
    return a.compactMap {
        guard case .object(let o) = $0, case .string(let t)? = o["type"], case .string(let to)? = o["to"] else { return nil }
        return "\(t) \(to)"
    }
}
private func write(_ repo: URL, _ file: String) throws {
    let u = repo.appendingPathComponent(file)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "x\n".write(to: u, atomically: true, encoding: .utf8)
}
private func withRepo(_ body: (Daemon, Paths, URL, MemoryStore) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try await withDaemon { d, p in
        try await body(d, p, repo, MemoryStore(dir: repo.appendingPathComponent(".collie/memory")))
    }
}

extension MemoryEngineStoreTests {
    @Test func citedPathsKeepLeadingDots() async throws {
        try await withRepo { d, p, repo, store in
            for f in ["Sources/Queue.swift", ".github/workflows/ci.yml", ".gitignore", "docs/a.md"] { try write(repo, f) }
            let r = record("Fila", body: "ver ./Sources/Queue.swift, `.github/workflows/ci.yml:12` e .gitignore. Também docs e nada/aqui.md")
            try store.write(r)
            _ = try await admin(d, p, "memory.engine", ["action": "sync", "cwd": repo.path])
            #expect(try await links(d, p, repo, r) == ["about-file .github/workflows/ci.yml", "about-file .gitignore",
                                                      "about-file Sources/Queue.swift"])
        }
    }

    @Test func graphFileStaysOutOfGitAndPrivate() async throws {
        try await withRepo { d, p, repo, store in
            try store.write(record("Fila"))
            _ = try await git(["add", "."], repo)
            _ = try await git(["commit", "-m", "memory"], repo)
            _ = try await admin(d, p, "memory.engine", ["action": "sync", "cwd": repo.path])
            let file = repo.appendingPathComponent(".collie/cache/memory-graph.sqlite").path
            #expect(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int == 0o600)
            #expect(try await git(["status", "--porcelain", "--untracked-files=all"], repo).trimmingCharacters(in: .whitespacesAndNewlines) == "")
        }
    }

    @Test func syncReadsProjectGlobalAndTheLotsThere() async throws {
        try await withRepo { d, p, repo, _ in
            let away = try await makeRepo()
            defer { try? FileManager.default.removeItem(at: away) }
            for (name, cwd, lot) in [("A", repo, "Here"), ("B", away, "There")] {
                _ = try await admin(d, p, "admin.spawn", ["name": name, "preset": "shell", "cwd": cwd.path])
                _ = try await admin(d, p, "lot.create", ["name": lot, "members": name])
            }
            func save(_ title: String, _ more: [String: String]) async throws {
                let a = ["kind": "decision", "subject": title, "title": title, "repo": repo.path]
                _ = try await admin(d, p, "memory.save", a.merging(more) { $1 })
            }
            try await save("projeto", ["scope": "project"])
            try await save("global", ["scope": "global"])
            try await save("segredolote", ["scope": "lot", "lot": "Here"])
            try await save("outrolote", ["scope": "lot", "lot": "There"])
            #expect(try await admin(d, p, "memory.engine", ["action": "sync", "cwd": repo.path])["memories"] == .number(3))

            // the lot's text is in the lot's private folder, never in a file of the repo
            let id = try #require(await d.router.ws.lots.first { $0.name == "Here" }).id
            let lotGraph = p.root.appendingPathComponent("lots/\(id.uuidString.lowercased())/cache/memory-graph.sqlite")
            #expect(try MemoryGraph(file: lotGraph).rows("SELECT title FROM fts") == [["segredolote"]])
            #expect(try FileManager.default.attributesOfItem(atPath: lotGraph.path)[.posixPermissions] as? Int == 0o600)
            let mine = try MemoryGraph(file: repo.appendingPathComponent(".collie/cache/memory-graph.sqlite"))
            #expect(try mine.rows("SELECT title FROM fts") == [["projeto"]])
        }
    }

    @Test func anotherReposSyncKeepsThisOnesCitations() async throws {
        try await withRepo { d, p, repo, store in
            let other = try await makeRepo()
            defer { try? FileManager.default.removeItem(at: other) }
            let mine = record("projeto")
            try store.write(mine)
            let saved = try await admin(d, p, "memory.save", ["kind": "decision", "scope": "global", "subject": "global",
                                                            "title": "global", "body": "ver \(key(mine).prefix(8))", "repo": repo.path])
            guard case .string(let global)? = saved["id"] else {
                Issue.record("memory.save without id: \(saved)")
                return
            }
            for r in [repo, other] { _ = try await admin(d, p, "memory.engine", ["action": "sync", "cwd": r.path]) }
            func cites(_ r: URL) async throws -> JSONValue? {
                try await admin(d, p, "memory.engine", ["action": "links", "cwd": r.path, "id": global])["links"]
            }
            #expect(try await cites(repo) == .array([.object(["type": .string("cites"), "to": .string(key(mine))])]))
            #expect(try await cites(other) == .array([]))
        }
    }

    @Test func thePathFieldIsAboutThatFile() async throws {
        try await withRepo { d, p, repo, store in
            try write(repo, "Sources/Queue.swift")
            var r = record("Fila", kind: .map)
            r.path = "./Sources/Queue.swift"
            try store.write(r)
            _ = try await admin(d, p, "memory.engine", ["action": "sync", "cwd": repo.path])
            #expect(try await links(d, p, repo, r) == ["about-file Sources/Queue.swift"])
        }
    }

    @Test func supersedingLinksTheOldMemory() async throws {
        try await withRepo { d, p, repo, store in
            let old = try store.save(record("fila")).saved
            let new = try store.save(record("fila", body: "outra")).saved
            _ = try await admin(d, p, "memory.engine", ["action": "sync", "cwd": repo.path])
            #expect(try await links(d, p, repo, new) == ["supersedes \(key(old))"])
        }
    }

    @Test func updateAndDeleteReachTextAndEdges() async throws {
        try await withRepo { d, p, repo, store in
            try write(repo, "Sources/Queue.swift")
            let gone = record("Banco")
            var kept = record("Fila", body: "antigo \(key(gone).prefix(8)) Sources/Queue.swift")
            try store.write(gone)
            try store.write(kept)
            _ = try await admin(d, p, "memory.engine", ["action": "sync", "cwd": repo.path])
            #expect(try await links(d, p, repo, kept) == ["about-file Sources/Queue.swift", "cites \(key(gone))"])
            kept.body = "novo"
            try store.write(kept)
            try store.delete(gone.id)
            _ = try await admin(d, p, "memory.engine", ["action": "sync", "cwd": repo.path])
            #expect(try await links(d, p, repo, kept) == [])
            let graph = try MemoryGraph(file: repo.appendingPathComponent(".collie/cache/memory-graph.sqlite"))
            #expect(try graph.rows("SELECT id, body FROM fts") == [[key(kept), "novo"]])
        }
    }

    /// Task 7: sync links only what is provable, immediately, and never by similar words.
    @Test func syncLinksOnlyWhatIsProvableAndIsIdempotent() async throws {
        try await withRepo { d, p, repo, store in
            try write(repo, "Sources/Queue.swift")
            let target = record("Entrega", body: "fila de entrega assincrona com retentativa")
            let citing = record("Pedido", body: "veja \(key(target).prefix(8)) antes de mexer")
            let sharedA = record("Fila A", body: "ajuste em Sources/Queue.swift")
            let sharedB = record("Fila B", body: "outro ajuste em `Sources/Queue.swift:40`")
            let old = try store.save(record("Retentativa", body: "fila de entrega assincrona com retentativa")).saved
            let new = try store.save(record("Retentativa", body: "agora com backoff")).saved
            for r in [target, citing, sharedA, sharedB] { try store.write(r) }
            func status() async throws -> (edges: JSONValue?, memoryEdges: JSONValue?) {
                let o = try await admin(d, p, "memory.engine", ["action": "status", "cwd": repo.path])
                return (o["edges"], o["memoryEdges"])
            }
            func snapshot() throws -> [String: Data] {
                let dir = repo.appendingPathComponent(".collie/memory")
                let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "md" } ?? []
                return try Dictionary(uniqueKeysWithValues: files.map { ($0.path, try Data(contentsOf: $0)) })
            }
            let before = try snapshot()
            #expect(before.count == 6)

            #expect(try await status().edges == .number(0))
            for _ in 0..<2 {   // twice: same edges, no duplicates
                _ = try await admin(d, p, "memory.engine", ["action": "sync", "cwd": repo.path])
                #expect(try await links(d, p, repo, citing) == ["cites \(key(target))"])
                #expect(try await links(d, p, repo, sharedA) == ["about-file Sources/Queue.swift"])
                #expect(try await links(d, p, repo, sharedB) == ["about-file Sources/Queue.swift"])
                #expect(try await links(d, p, repo, new) == ["supersedes \(key(old))"])
                // same words as `old`, but no proof: no edge
                #expect(try await links(d, p, repo, target) == [])
                #expect(try await links(d, p, repo, old) == [])
                let s = try await status()
                #expect(s.edges == .number(4))        // cites, supersedes, and one about-file per memory that cites the file
                #expect(s.memoryEdges == .number(2))  // cites + supersedes
            }
            #expect(try snapshot() == before)
        }
    }

    @Test func aRecordedSupersessionOnlyOnTheOldSideStillLinks() async throws {
        try await withRepo { d, p, repo, store in
            let new = record("Nova")
            var old = record("Antiga")
            old.supersededBy = new.id
            try store.write(new)
            try store.write(old)
            _ = try await admin(d, p, "memory.engine", ["action": "sync", "cwd": repo.path])
            #expect(try await links(d, p, repo, new) == ["supersedes \(key(old))"])
        }
    }
}
