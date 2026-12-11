import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Memory quality (spec 2026-12-10, mq-0): cases of "this request must / may bring these memories", run through
/// `memory.task`, the same `promptBlock` the prompt hook builds (without its correction capture, which could start a
/// curator). The synthetic cases live here; the real set stays outside git, in the folder `COLLIE_MEMORY_EVAL` names
/// (`memories.json`, `cases.json`), and only its totals and case ids are printed.
private struct Case: Decodable { var id: String; var prompt: String; var must: [String]; var may: [String] }
private struct Outcome { var delivered: Set<String>; var bytes: Int }

/// Vectors by text, so a case never depends on the model being loaded within the hook's 150 ms.
private final class CachedEmbedder: MemoryEmbedder, @unchecked Sendable {
    private let base = NLMemoryEmbedder(), lock = NSLock()
    private var cache: [String: (lang: String, vector: [Float])?] = [:]
    func embed(_ text: String) -> (lang: String, vector: [Float])? {
        if let v = lock.withLock({ cache[text] }) { return v }
        let v = base.embed(text)
        lock.withLock { cache[text] = .some(v) }
        return v
    }
}

private func run(_ records: [MemoryRecord], _ cases: [Case], embedder: (any MemoryEmbedder)? = nil) async throws -> [Outcome] {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    var out: [Outcome] = []
    try await withDaemon(configure: { if let embedder { $0.embedder = embedder } }) { d, p in
        try await d.router.memory.global.run { m in for r in records { try m.store.write(r) } }
        await d.router.memory.global.fillVectors()
        let spawned = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
            args: ["name": .string("Q"), "preset": .string("shell"), "cwd": .string(repo.path)]))
        guard case .object(let o)? = spawned.result, case .string(let id)? = o["id"], let terminal = UUID(uuidString: id) else {
            throw ProtocolError(code: .internal, message: "\(spawned)")
        }
        let token = try await tokenOf(d, id)
        for c in cases {
            _ = embedder?.embed(String(c.prompt.prefix(1_000)))   // warm: the query's vector is there in time
            let r = try await send(p, Request(id: "t", terminalId: id, token: token, command: "memory.task",
                                              args: ["task": .string(c.prompt)]), timeoutSeconds: 60)
            guard case .object(let o)? = r.result, case .string(let text)? = o["output"] else {
                throw ProtocolError(code: .internal, message: "\(c.id): \(r.error?.message ?? "no output")")
            }
            let ids = Set(text.matches(of: /(?m)^- \[\p{L}+ ([0-9a-f]{8})\]/).map { String($0.1) })
            out.append(Outcome(delivered: ids, bytes: ids.isEmpty ? 0 : text.utf8.count))
            await d.router.memory.endSession(terminal)   // the next case has seen nothing
        }
    }
    return out
}

private func short(_ ids: [String]) -> Set<String> { Set(ids.map { String($0.lowercased().prefix(8)) }) }

private func report(_ cases: [Case], _ out: [Outcome]) -> String {
    var delivered = 0, right = 0, must = 0, found = 0, silent = 0, quiet = 0
    var lines: [String] = []
    for (c, o) in zip(cases, out) {
        let wanted = short(c.must), allowed = wanted.union(short(c.may))
        delivered += o.delivered.count; right += o.delivered.intersection(allowed).count
        must += wanted.count; found += wanted.intersection(o.delivered).count
        if wanted.isEmpty { silent += 1; if o.delivered.isEmpty { quiet += 1 } }
        lines.append("  \(c.id): devem \(wanted.intersection(o.delivered).count)/\(wanted.count), entregues \(o.delivered.count) (fora \(o.delivered.subtracting(allowed).count))")
    }
    func ratio(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : String(format: "%.3f (%d/%d)", Double(a) / Double(b), a, b) }
    return (lines + ["precisão  \(ratio(right, delivered))", "cobertura \(ratio(found, must))", "silêncio  \(ratio(quiet, silent))",
                     "custo     \(out.map(\.bytes).reduce(0, +) / max(out.count, 1)) bytes por pedido"]).joined(separator: "\n")
}

private let evalDir = ProcessInfo.processInfo.environment["COLLIE_MEMORY_EVAL"]

@Suite(.serialized, .memoryPT) struct MemoryQualityTests {
    private let release = MemoryRecord(kind: .decision, subject: "release", title: "O check de CI roda antes da reunião de release")
    private let database = MemoryRecord(kind: .decision, subject: "database", title: "Usar Postgres para a fila de pagamentos")

    @Test func requestAboutAMemoryBringsIt() async throws {
        let out = try await run([release, database], [Case(id: "s1", prompt: "qual banco usar na fila de pagamentos?", must: [], may: [])])
        #expect(out[0].delivered.contains(MemoryService.shortId(database.id)), "\(out[0].delivered)")
    }

    /// mq-1 starts red here: one word in common ("reunião") is enough today.
    @Test func unrelatedRequestBringsNothing() async throws {
        let out = try await run([release, database], [Case(id: "s2", prompt: "escreve um convite de reunião para o almoço", must: [], may: [])])
        withKnownIssue("mq-1: sem filtro de relevância, o melhor candidato sempre vai") {
            #expect(out[0].delivered.isEmpty, "\(out[0].delivered)")
        }
    }

    @Test func totals() {
        let cases = [Case(id: "a", prompt: "", must: ["AAAAAAAA-1"], may: ["bbbbbbbb-2"]), Case(id: "b", prompt: "", must: [], may: [])]
        let text = report(cases, [Outcome(delivered: ["aaaaaaaa", "cccccccc"], bytes: 100), Outcome(delivered: [], bytes: 0)])
        #expect(text.contains("precisão  0.500 (1/2)") && text.contains("cobertura 1.000 (1/1)"))
        #expect(text.contains("silêncio  1.000 (1/1)") && text.contains("custo     50 bytes"))
    }

    /// The owner's set. Paddock memories are read as project ones (the test terminal has no paddock of theirs); usage
    /// scores and tiers are not copied.
    @Test(.enabled(if: evalDir != nil)) func realSet() async throws {
        struct Memories: Decodable { var records: [MemoryRecord] }
        let dir = URL(fileURLWithPath: try #require(evalDir))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            let f = ISO8601DateFormatter()
            if let date = f.date(from: s) { return date }
            f.formatOptions.insert(.withFractionalSeconds)
            guard let date = f.date(from: s) else { throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "date")) }
            return date
        }
        var records = try decoder.decode(Memories.self, from: Data(contentsOf: dir.appendingPathComponent("memories.json"))).records
        for i in records.indices where records[i].scope == .paddock { records[i].scope = .project; records[i].paddock = nil }
        let cases = try decoder.decode([Case].self, from: Data(contentsOf: dir.appendingPathComponent("cases.json")))
        let out = try await run(records, cases, embedder: CachedEmbedder())
        print("memory quality: \(records.count) memórias, \(cases.count) casos\n" + report(cases, out))
    }
}
