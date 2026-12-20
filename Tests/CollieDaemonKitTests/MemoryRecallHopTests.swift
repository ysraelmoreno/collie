import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Memory active recall §4.3 (Task 8): one hop that must still be relevant, `quando` as an own signal, and what Collie
/// pushes (high weight only). The hook side is in `MemoryEngineHookDeliveryTests`.
private struct Env {
    var d: Daemon, p: Paths, repo: URL

    /// Written through the daemon's store: its provenance knows the text (as `memory.save` does).
    @discardableResult
    func put(_ r: MemoryRecord) async throws -> MemoryRecord {
        let s = await d.router.memory.repo(for: repo.path)
        try await s.run { try $0.store.write(r) }
        return r
    }

    func recall(_ moment: String, _ text: String) async throws -> [String] {
        func engine(_ args: [String: String]) async throws -> [String: JSONValue] {
            let r = try await send(p, Request(id: "r", token: d.adminToken, command: "memory.engine",
                                              args: args.merging(["cwd": repo.path]) { a, _ in a }.mapValues { .string($0) }), timeoutSeconds: 60)
            guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(args): \(r)") }
            return o
        }
        _ = try await engine(["action": "sync"])
        guard case .array(let ids)? = try await engine(["action": "recall", "moment": moment, "text": text])["ids"] else {
            throw ProtocolError(code: .internal, message: "no ids")
        }
        return ids.compactMap { if case .string(let s) = $0 { s } else { nil } }
    }
}

private func withEnv(_ body: (Env) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try await withDaemon { d, p in try await body(Env(d: d, p: p, repo: repo)) }
}

private func key(_ r: MemoryRecord) -> String { r.id.uuidString.lowercased() }

private func linked(_ r: MemoryRecord, to other: MemoryRecord) -> MemoryRecord {
    var r = r
    r.links = [MemoryLink(id: other.id, type: .relacionada, reason: "mesma fila")]
    return r
}

@Suite(.serialized, .memoryPT) struct MemoryRecallHopTests {
    /// A neighbour comes through the hop only with a word of the request of its own (the edge stands for the other one);
    /// one linked but about something else stays out.
    @Test func hopNeighbourPassesOnlyWhenRelevant() async throws {
        try await withEnv { env in
            let found = try await env.put(MemoryRecord(kind: .decision, subject: "fila", title: "Pagamentos entram por fila no Postgres"))
            let near = try await env.put(linked(MemoryRecord(kind: .pitfall, subject: "retentativa",
                                                             title: "Retentativa de pagamento duplica o débito"), to: found))
            let unrelated = try await env.put(linked(MemoryRecord(kind: .decision, subject: "logo",
                                                                  title: "Logo do site em SVG"), to: found))
            let ids = try await env.recall("query", "fila de pagamentos no Postgres")
            #expect(ids.first == key(found) && ids.contains(key(near)), "\(ids)")
            #expect(!ids.contains(key(unrelated)), "\(ids)")
            // without the edge, the one word alone brings nothing
            #expect(try await env.recall("query", "o pagamento atrasou") == [])
        }
    }

    /// `quando`'s words match like the memory's own; the same memory without `quando` is what it was.
    @Test func quandoWordsAreAnOwnSignal() async throws {
        try await withEnv { env in
            var r = MemoryRecord(kind: .pitfall, subject: "ordem", title: "Cuidado com a ordem")
            let plain = try await env.put(r)
            #expect(try await env.recall("start", "o lote de faturas atrasou de novo") == [])
            r.quando = "quando o lote de faturas atrasar"
            try await env.put(r)
            #expect(try await env.recall("start", "o lote de faturas atrasou de novo") == [key(plain)])
        }
    }

    /// A code `quando` matches the error text (no word of the title in common).
    @Test func codeQuandoMatchesAFailure() async throws {
        try await withEnv { env in
            var r = MemoryRecord(kind: .pitfall, subject: "main", title: "Nunca travar a thread principal")
            r.quando = "EXC_BAD_ACCESS em DispatchQueue.main.sync"
            let wanted = try await env.put(r)
            try await env.put(MemoryRecord(kind: .pitfall, subject: "outra", title: "Outra coisa qualquer"))
            #expect(try await env.recall("failure", "crash: EXC_BAD_ACCESS at DispatchQueue.main.sync (line 4)") == [key(wanted)])
            #expect(try await env.recall("failure", "crash: segmentation fault") == [])
        }
    }

    @Test func codePatternTakesOnlyCodeLookingTokens() {
        #expect(MemoryRecall.codeTokens("EXC_BAD_ACCESS em DispatchQueue.main.sync") == ["EXC_BAD_ACCESS", "DispatchQueue.main.sync"])
        #expect(MemoryRecall.codeTokens("chamar fatalError() no hook") == ["fatalError()"])
        #expect(MemoryRecall.codeTokens("quando o teste falha no fim.") == [])
        #expect(MemoryRecall.codeTokens("ao usar try! ou x->y") == ["x->y"])
        #expect(MemoryRecall.codeMatch("EXC_BAD_ACCESS em DispatchQueue.main.sync", in: "DispatchQueue.main.sync { } // EXC_BAD_ACCESS"))
        #expect(!MemoryRecall.codeMatch("EXC_BAD_ACCESS em DispatchQueue.main.sync", in: "DispatchQueue.main.async"))
        #expect(!MemoryRecall.codeMatch("quando o teste falha", in: "quando o teste falha"))
        #expect(!MemoryRecall.codeMatch(nil, in: "x"))
    }

    /// A provisional decision/feedback an agent saved is pushed; a provisional pitfall is not; a superseded decision is not.
    @Test func provisionalAgentDecisionIsPushed() {
        for kind in [MemoryKind.decision, .feedback] {
            let r = MemoryRecord(kind: kind, subject: "d", title: "D")
            #expect(MemoryRecall.pushes(r, tier: .provisional, ownerDeclared: false))
            #expect(MemoryRecall.pushes(r, tier: nil, ownerDeclared: false))
            var gone = r; gone.status = .superseded
            #expect(!MemoryRecall.pushes(gone, tier: .earned, ownerDeclared: true))
            gone.status = .archived
            #expect(!MemoryRecall.pushes(gone, tier: .longTerm, ownerDeclared: false))
        }
        #expect(!MemoryRecall.pushes(MemoryRecord(kind: .pitfall, subject: "p", title: "P"), tier: .provisional, ownerDeclared: false))
    }

    /// Design §10: active decision/feedback, or a pitfall that is earned/long-term or written by the owner.
    @Test func onlyHighWeightIsPushed() {
        let pitfall = MemoryRecord(kind: .pitfall, subject: "a", title: "A")
        #expect(!MemoryRecall.pushes(pitfall, tier: nil, ownerDeclared: false))
        #expect(!MemoryRecall.pushes(pitfall, tier: .provisional, ownerDeclared: false))
        #expect(MemoryRecall.pushes(pitfall, tier: .earned, ownerDeclared: false))
        #expect(MemoryRecall.pushes(pitfall, tier: .longTerm, ownerDeclared: false))
        #expect(MemoryRecall.pushes(pitfall, tier: .provisional, ownerDeclared: true))
        for kind in [MemoryKind.decision, .feedback] {
            #expect(MemoryRecall.pushes(MemoryRecord(kind: kind, subject: "b", title: "B"), tier: .earned, ownerDeclared: false))
        }
        for kind in [MemoryKind.map, .procedure] {
            let r = MemoryRecord(kind: kind, subject: "c", title: "C")
            #expect(!MemoryRecall.pushes(r, tier: .longTerm, ownerDeclared: true))
        }
    }
}
