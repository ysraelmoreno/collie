import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// e2: recall's filters, caps and paths, beside the acceptance tests (`MemoryEngineAcceptanceTests.swift`).
private func engine(_ d: Daemon, _ p: Paths, _ args: [String: String]) async throws -> [String: JSONValue] {
    let r = try await send(p, Request(id: "r", token: d.adminToken, command: "memory.engine", args: args.mapValues { .string($0) }),
                           timeoutSeconds: 60)
    guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(args): \(r)") }
    return o
}

private struct Env {
    var d: Daemon, p: Paths, repo: URL

    /// Written through the daemon's store: its provenance knows the text (as `memory.save` does).
    @discardableResult
    func put(_ r: MemoryRecord) async throws -> MemoryRecord {
        let s = await d.router.memory.repo(for: repo.path)
        try await s.run { try $0.store.write(r) }
        return r
    }

    func recall(_ moment: String, _ text: String, path: String? = nil, cwd: URL? = nil, paddock: String? = nil) async throws -> [String] {
        var a = ["moment": moment, "text": text, "cwd": (cwd ?? repo).path, "action": "recall"]
        if let path { a["path"] = path }
        if let paddock { a["paddock"] = paddock }
        _ = try await engine(d, p, ["action": "sync", "cwd": repo.path])
        guard case .array(let ids)? = try await engine(d, p, a)["ids"] else { throw ProtocolError(code: .internal, message: "no ids") }
        return ids.compactMap { if case .string(let s) = $0 { s } else { nil } }
    }
}

private func withEnv(_ body: (Env) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try FileManager.default.createDirectory(at: repo.appendingPathComponent("Sources"), withIntermediateDirectories: true)
    try "let queue = 1\n".write(to: repo.appendingPathComponent("Sources/Queue.swift"), atomically: true, encoding: .utf8)
    try await withDaemon { d, p in try await body(Env(d: d, p: p, repo: repo)) }
}

private func key(_ r: MemoryRecord) -> String { r.id.uuidString.lowercased() }

/// Fruits: distinct words that stem apart (`MemoryRecall.stem` keeps 6 letters).
private let fruits = ["abacaxi", "bergamota", "caju", "damasco", "embauba", "figo", "goiaba", "jabuticaba"]

/// Memory `k` of a ranked set: a title no other shares (near copies would be joined), and the first `2 + k` fruits.
private func ranked(_ k: Int, long: Bool = false) -> MemoryRecord {
    let title = long ? String(repeating: "t\(k)zz ", count: 50) : "Item t\(k)zz"
    let body = fruits.prefix(2 + k).joined(separator: " ") + (long ? " " + String(repeating: "q", count: 400) : "")
    return MemoryRecord(kind: .decision, subject: "item \(k)", title: title, body: body)
}

extension MemoryEngineRecallTests {
    @Test func atMostFiveInScoreOrder() async throws {
        try await withEnv { env in
            var recs: [MemoryRecord] = []
            for k in 0..<7 { recs.append(try await env.put(ranked(k))) }
            let ids = try await env.recall("query", fruits.joined(separator: " "))
            #expect(ids == [6, 5, 4, 3, 2].map { key(recs[$0]) }, "\(ids)")
        }
    }

    @Test func linesStayWithin2048Bytes() async throws {
        try await withEnv { env in
            var recs: [MemoryRecord] = []
            for k in 0..<5 { recs.append(try await env.put(ranked(k, long: true))) }
            let ids = try await env.recall("start", fruits.joined(separator: " "))
            // each line is ~530 bytes: three fit under the header, a fourth would pass 2 048
            #expect(ids == [4, 3, 2].map { key(recs[$0]) }, "\(ids)")
            let lines = recs.filter { ids.contains(key($0)) }.map { MemoryService.relevantLine($0, [:]).utf8.count + 1 }
            #expect(MemoryService.relevantHeader.utf8.count + lines.reduce(0, +) <= 2048)
        }
    }

    @Test func enforcedOtherPaddockInactiveAndHandEditedStayOut() async throws {
        try await withEnv { env in
            func rec(_ n: String, scope: MemoryScope = .project, paddock: String? = nil) -> MemoryRecord {
                MemoryRecord(kind: .decision, scope: scope, paddock: paddock, subject: "assunto \(n)", title: "Regra \(n)",
                             body: "abacaxi bergamota caju")
            }
            let wanted = try await env.put(rec("alfa"))
            var enforced = rec("bravo"); enforced.enforcedBy = "scripts/check.sh"
            try await env.put(enforced)
            let other = try await env.put(rec("charlie", scope: .paddock, paddock: "outro"))
            try await env.put(MemoryRecord(kind: .decision, subject: "assunto delta", title: "Regra delta",
                                           body: "abacaxi bergamota caju", status: .archived))
            var edited = try await env.put(rec("echo"))
            _ = try await engine(env.d, env.p, ["action": "sync", "cwd": env.repo.path])
            // edited outside Collie: the file no longer holds the text the daemon wrote
            edited.body += " editado à mão"
            try MemoryStore(dir: env.repo.appendingPathComponent(".collie/memory")).write(edited)

            let q = "abacaxi bergamota caju"
            #expect(try await env.recall("start", q) == [key(wanted)])
            #expect(Set(try await env.recall("start", q, paddock: "outro")) == [key(wanted), key(other)])
        }
    }

    @Test func failureFollowsTheFileTheErrorCites() async throws {
        try await withEnv { env in
            let wanted = try await env.put(MemoryRecord(kind: .pitfall, subject: "envio", title: "Nunca bloquear o envio",
                                                        path: "Sources/Queue.swift"))
            #expect(try await env.recall("failure", "fatal: Sources/Queue.swift:1: travou") == [key(wanted)])
            #expect(try await env.recall("failure", "fatal: travou") == [])
        }
    }

    @Test func editTakesAbsoluteCwdRelativeAndDeletedPaths() async throws {
        try await withEnv { env in
            let queue = try await env.put(MemoryRecord(kind: .pitfall, subject: "envio", title: "Nunca bloquear o envio",
                                                       path: "Sources/Queue.swift"))
            let gone = try await env.put(MemoryRecord(kind: .pitfall, subject: "antigo", title: "Cuidado ao mexer",
                                                      body: "vale em Sources/Gone.swift"))
            let real = URL(fileURLWithPath: MemoryRecall.resolved(env.repo.path))
            #expect(try await env.recall("edit", "", path: env.repo.path + "/Sources/Queue.swift") == [key(queue)])
            #expect(try await env.recall("edit", "", path: real.path + "/Sources/Queue.swift") == [key(queue)])
            #expect(try await env.recall("edit", "", path: "Queue.swift", cwd: env.repo.appendingPathComponent("Sources")) == [key(queue)])
            #expect(try await env.recall("edit", "", path: env.repo.path + "/Sources/Gone.swift") == [key(gone)])
        }
    }

    @Test func relativeResolvesEachForm() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = MemoryRecall.resolved(dir.path), plain = dir.path   // /var/... and /private/var/...
        for base in [plain, real] {
            #expect(MemoryRecall.relative(plain + "/Sources/A.swift:12", cwd: plain, bases: [base]) == ["Sources/A.swift"])
            #expect(MemoryRecall.relative(real + "/Sources/A.swift", cwd: plain, bases: [base]) == ["Sources/A.swift"])
            #expect(MemoryRecall.relative("A.swift", cwd: plain + "/Sources", bases: [base]) == ["A.swift", "Sources/A.swift"])
            #expect(MemoryRecall.relative("./Sources/Gone/B.swift", cwd: plain, bases: [base]) == ["Sources/Gone/B.swift"])
        }
        #expect(MemoryRecall.relative("/elsewhere/A.swift", cwd: plain, bases: [plain]) == [])
    }

    /// One word in common is enough only when it is rare: in ≤ 5% of at least 20 memories.
    @Test func oneRareWordIsEnoughOneCommonIsNot() async throws {
        try await withEnv { env in
            for k in 0..<20 {
                try await env.put(MemoryRecord(kind: .decision, subject: "rotina \(k)", title: "Rotina t\(k)zz", body: "deploy noturno"))
            }
            let rare = try await env.put(MemoryRecord(kind: .pitfall, subject: "pipe", title: "Sigpipe mata o sort", body: "deploy noturno"))
            #expect(try await env.recall("start", "apareceu sigpipe hoje") == [key(rare)])
            #expect(try await env.recall("start", "o deploy de hoje") == [])
        }
    }

    /// From 200 memories on, two common words are not enough (the words must weigh), and what scores under half of the
    /// best one is dropped.
    @Test func aLargeStoreWantsWeightNotJustTwoWords() {
        var docs = (0..<200).map { Set(["alpha", "bravo", "u\($0)"]) }   // alpha and bravo are in every memory
        docs[7].formUnion(["delta", "echo"])                              // two words only this one has
        let q = "alpha bravo delta echo"
        #expect(MemoryRecall.textHits(q, docs: docs.map { Set($0.map(MemoryRecall.stem)) }).map(\.i) == [7])
        #expect(MemoryRecall.textHits("alpha bravo", docs: docs.map { Set($0.map(MemoryRecall.stem)) }).isEmpty)
    }

    /// A `dense` vector decides: close enough in meaning passes with no word in common, far in meaning does not pass on
    /// words alone, and the words only lift a memory a little.
    @Test func denseHitsJudgeByMeaningWithWordsAsASmallLift() {
        let q: [Float] = [1, 0, 0]
        let vectors: [Int: [Float]] = [0: [0.9, 0.1, 0], 1: [0.1, 1, 0], 2: [0.70, 0.7, 0], 3: [0.72, 0.69, 0]]
        let docs = [Set(["alpha"]), Set(["fila", "ordem"]), Set(["xx"]), Set(["fila", "ordem", "pagamen"])]
        // 0: cosine 0.99; 1: 0.10 even with its words; 2: 0.71 (under 0.713); 3: 0.72 plus words
        #expect(MemoryRecall.denseHits("a fila perde ordem no pagamento", query: q, vectors: vectors, docs: docs) == [0, 3])
        #expect(MemoryRecall.denseHits("qualquer", query: q, vectors: [:], docs: docs).isEmpty)
        #expect(MemoryRecall.denseHits("qualquer", query: [0, 0, 0], vectors: vectors, docs: docs).isEmpty)
    }

    @Test func wordsMeetAcrossPortugueseInflections() {
        let docs = [MemoryRecall.words("Pagamentos bloqueados nas reuniões"), MemoryRecall.words("O check de CI roda antes da reunião")]
        #expect(MemoryRecall.textHits("o pagamento bloqueado na reunião", docs: docs).map(\.i) == [0])
    }
}

private func git(_ args: [String], _ dir: URL) async throws {
    let r = try await GitRunner.run(args, in: dir)
    #expect(r.status == 0, "git \(args): \(r.stderr)")
}

extension MemoryEngineRecallTests {
    /// In a bay the store is the paddock's (`bayHome`), but the path is the bay's: a file only the bay has still links.
    @Test func editInABayFindsTheFileOnlyTheBayHas() async throws {
        let root = try await makeRepo(), dir = root.appendingPathComponent(".collie/paddocks")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func wt(_ name: String, _ branch: String) async throws -> URL {
            let u = dir.appendingPathComponent(name)
            try await git(["worktree", "add", "-q", "-b", branch, u.path], root)
            return URL(fileURLWithPath: SignedAppCheck.realPath(u))
        }
        let p = try await wt("p", "collie/p")
        let x = try await wt(LaneWorktree.bayDirPrefix + "x", LaneWorktree.bayBranchPrefix + "x")
        let pad = Paddock(id: UUID(), name: "p", repoRoot: root.path, path: p.path, branch: "collie/p", baseBranch: "main")
        var ws = Workspace(id: UUID(), name: "w", paddocks: [pad])
        ws.bays.append(Bay(name: "x", paddockId: pad.id, branch: LaneWorktree.bayBranchPrefix + "x", base: "main", path: x.path, createdAt: Date()))
        let homes = BayHomes(ws)
        let globalDir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-\(UUID().uuidString)/memory")
        defer { try? FileManager.default.removeItem(at: globalDir.deletingLastPathComponent()) }
        let mem = MemoryService(globalDir: globalDir, bayHome: { homes.home(of: $0) })

        try FileManager.default.createDirectory(at: x.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try "novo\n".write(to: x.appendingPathComponent("Sources/Novo.swift"), atomically: true, encoding: .utf8)
        let r = MemoryRecord(kind: .pitfall, subject: "novo", title: "Nunca bloquear o envio", body: "vale em Sources/Novo.swift")
        let s = await mem.repo(for: x.path)
        #expect(s.root?.path == p.path)
        try await s.run { try $0.store.write(r) }
        let stores = await mem.readable(x.path)
        let ids = await mem.recall(.edit, text: "", path: x.path + "/Sources/Novo.swift", cwd: x.path, paddock: nil, stores: stores)
        #expect(ids == [key(r)], "\(ids)")
    }
}
