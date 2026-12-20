import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// The engine's lifecycle end to end (spec memory-engine e3): drift, failed claims, usage, the user's own memories,
/// the undo trail and the daily pass.
private func git(_ args: [String], _ dir: URL) async throws {
    let r = try await GitRunner.run(args, in: dir)
    #expect(r.status == 0, "git \(args) failed: \(r.stderr)")
}
private func lines(_ tag: String, _ n: Int) -> String { (1...n).map { "let \(tag)\($0) = \($0)" }.joined(separator: "\n") + "\n" }
private func put(_ repo: URL, _ file: String, _ text: String) throws {
    let u = repo.appendingPathComponent(file)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: u, atomically: true, encoding: .utf8)
}
private func commit(_ repo: URL, _ files: [String: String]) async throws {
    for (f, t) in files { try put(repo, f, t) }
    try await git(["add", "--"] + files.keys.sorted(), repo)
    try await git(["commit", "-q", "-m", "change"], repo)
}
private func record(_ kind: MemoryKind, _ title: String, body: String = "") -> MemoryRecord {
    MemoryRecord(kind: kind, scope: .project, subject: title, title: title, body: body)
}

private struct Bench {
    var d: Daemon, p: Paths, repo: URL, store: MemoryStore

    func engine(_ action: String, _ id: MemoryRecord? = nil) async throws -> [String: JSONValue] {
        var a: [String: JSONValue] = ["action": .string(action), "cwd": .string(repo.path)]
        if let id { a["id"] = .string(id.id.uuidString.lowercased()) }
        let r = try await send(p, Request(id: "l", token: d.adminToken, command: "memory.engine", args: a), timeoutSeconds: 60)
        guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(action): \(r)") }
        return o
    }

    func state(_ r: MemoryRecord) async throws -> String {
        let o = try await engine("state", r)
        guard case .string(let s)? = o["state"], case .bool(let proposal)? = o["proposal"] else { throw ProtocolError(code: .internal, message: "\(o)") }
        return "\(s) \(proposal)"
    }
}

/// A repo with `Sources/Queue.swift` (60 lines) and `Sources/Small.swift` committed; no real curator.
private func withBench(_ body: (Bench) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try await commit(repo, ["Sources/Queue.swift": lines("q", 60), "Sources/Small.swift": lines("s", 60)])
    try await withDaemon(configure: { $0.curatorRunner = FakeCurator() }) { d, p in
        try await body(Bench(d: d, p: p, repo: repo, store: MemoryStore(dir: repo.appendingPathComponent(".collie/memory"))))
    }
}

extension MemoryEngineLifecycleTests {
    /// MapDrift: a big rewrite of the linked file since the anchor is doubt (the code fact's own, the decision's a proposal);
    /// a small change is not.
    @Test func bigRewriteIsDoubtSmallChangeIsNot() async throws {
        try await withBench { b in
            let fact = record(.pitfall, "Fila trava", body: "em Sources/Queue.swift")
            let choice = record(.decision, "Fila mora aqui", body: "em Sources/Queue.swift")
            let calm = record(.pitfall, "Pequeno trava", body: "em Sources/Small.swift")
            for r in [fact, choice, calm] { try b.store.write(r) }
            _ = try await b.engine("sync")
            _ = try await b.engine("tick")   // first look: anchored at HEAD
            #expect(try await b.state(fact) == "new false")
            var small = lines("s", 60)
            small = small.replacingOccurrences(of: "let s1 = 1\n", with: "let s1 = 2\n")
            try await commit(b.repo, ["Sources/Queue.swift": lines("z", 60), "Sources/Small.swift": small])
            _ = try await b.engine("tick")
            #expect(try await b.state(fact) == "suspect false")
            #expect(try await b.state(choice) == "suspect true")
            #expect(try await b.state(calm) == "new false")
        }
    }

    /// ClaimChecks: a commit or a branch the repo does not have makes the memory doubtful.
    @Test func failedClaimIsDoubt() async throws {
        try await withBench { b in
            let sha = record(.pitfall, "Corrigido antes", body: "corrigido no commit abc1234def")
            let branch = record(.decision, "Fila nova", body: "ainda não mergeado: feat/fila-que-nao-existe")
            let fine = record(.pitfall, "Sem afirmação", body: "nada a checar")
            for r in [sha, branch, fine] { try b.store.write(r) }
            _ = try await b.engine("tick")
            #expect(try await b.state(sha) == "suspect false")
            #expect(try await b.state(branch) == "suspect true")
            #expect(try await b.state(fine) == "new false")
        }
    }

    /// Usage evidence (a lifecycle tier above provisional) proves a code fact; a decision is never settled by the engine.
    @Test func usageProvesACodeFactOnly() async throws {
        try await withBench { b in
            let fact = record(.pitfall, "Usado trava", body: "nada a checar")
            let choice = record(.decision, "Usada escolha", body: "nada a checar")
            for r in [fact, choice] {
                try b.store.write(r)
                await b.d.router.memory.lifecycle.update(r.id, now: Date()) { $0.tier = .earned }
            }
            _ = try await b.engine("tick")
            #expect(try await b.state(fact) == "proven false")
            #expect(try await b.state(choice) == "new false")
        }
    }

    /// A pitfall the user pinned or a map the user reviewed is theirs: its file gone is only a proposal.
    @Test func pinnedOrReviewedIsOnlyProposed() async throws {
        try await withBench { b in
            var pinned = record(.pitfall, "Fila fixada", body: "em Sources/Queue.swift")
            pinned.pinned = true
            var reviewed = record(.map, "Mapa da fila", body: "em Sources/Queue.swift")
            reviewed.reviewed = true
            reviewed.path = "Sources/Queue.swift"
            for r in [pinned, reviewed] { try b.store.write(r) }
            _ = try await b.engine("sync")
            try FileManager.default.removeItem(at: b.repo.appendingPathComponent("Sources/Queue.swift"))
            _ = try await b.engine("tick")
            #expect(try await b.state(pinned) == "suspect true")
            #expect(try await b.state(reviewed) == "suspect true")
        }
    }

    /// The daily consolidation pass runs the tick itself: no `tick` call.
    @Test func dailyPassRunsTheTick() async throws {
        try await withBench { b in
            let fact = record(.pitfall, "Fila trava", body: "em Sources/Queue.swift")
            try b.store.write(fact)
            _ = try await b.engine("sync")
            try FileManager.default.removeItem(at: b.repo.appendingPathComponent("Sources/Queue.swift"))
            let repoStore = await b.d.router.memory.repo(for: b.repo.path)
            await b.d.router.consolidate(repoStore)
            #expect(try await b.state(fact) == "retired false")
        }
    }

    /// A decision can be undone: the previous state and the reason are kept; the same verdict again changes nothing.
    @Test func setStateKeepsPreviousStateAndReason() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-graph-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let graph = try MemoryGraph(file: dir.appendingPathComponent(MemoryGraph.fileName))
        func row() throws -> [[String]] { try graph.rows("SELECT state, proposal, prev, reason FROM states WHERE id = 'm' AND repo = 'r'") }
        #expect(try graph.setState("m", EngineVerdict(state: .suspect, reason: "drift"), repo: "r"))
        #expect(try row() == [["suspect", "0", "new", "drift"]])
        #expect(try graph.setState("m", EngineVerdict(state: .retired, reason: "pathMissing a"), repo: "r"))
        #expect(try row() == [["retired", "0", "suspect", "pathMissing a"]])
        #expect(try !graph.setState("m", EngineVerdict(state: .retired, reason: "other"), repo: "r"))
        #expect(try row() == [["retired", "0", "suspect", "pathMissing a"]])
        #expect(try graph.state("m", repo: "r") == EngineVerdict(state: .retired, reason: "pathMissing a"))
    }
}
