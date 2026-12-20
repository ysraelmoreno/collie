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
/// A capture-rate case (spec 2026-12-20, 4.5): decisions the owner said in a session and the ids of the memories saved
/// from them. In the case file it is an entry with `said` and no `prompt`.
private struct CaptureCase: Decodable { var id: String; var said: [String]; var savedIds: [String] }
private struct RawCase: Decodable {
    var id: String; var prompt: String?; var must: [String]?; var may: [String]?; var said: [String]?; var savedIds: [String]?
}
/// Splits one case file into retrieval cases and capture cases.
private func split(_ raw: [RawCase]) -> (cases: [Case], capture: [CaptureCase]) {
    (raw.compactMap { r in r.prompt.map { Case(id: r.id, prompt: $0, must: r.must ?? [], may: r.may ?? []) } },
     raw.compactMap { r in r.said.map { CaptureCase(id: r.id, said: $0, savedIds: r.savedIds ?? []) } })
}
private func captureRate(_ cases: [CaptureCase]) -> Double? {
    MemoryGate.captureRate(cases.map { (said: $0.said.count, saved: $0.savedIds.count) })
}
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

/// The owner's granite vectors (mq-0b spike, outside git): 30 prompts then the 1 156 memories' `title\nbody[:500]`, 768
/// floats each, tagged `dense`. A text it does not know has none.
private final class BenchEmbedder: MemoryEmbedder, @unchecked Sendable {
    private let byText: [String: [Float]]
    init?(dir: URL, records: [MemoryRecord], cases: [Case]) {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("bench/results/swift-fp16-gpu128.f32")) else { return nil }
        let all = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }, d = 768
        guard all.count == (cases.count + records.count) * d else { return nil }
        func row(_ i: Int) -> [Float] { Array(all[i * d ..< (i + 1) * d]) }
        var m: [String: [Float]] = [:]
        for (i, c) in cases.enumerated() { m[String(c.prompt.prefix(1_000))] = row(i) }
        for (i, r) in records.enumerated() { m[MemoryIndex.vectorText(r)] = row(cases.count + i) }
        byText = m
    }
    func embed(_ text: String) -> (lang: String, vector: [Float])? { byText[text].map { (MemoryRecall.denseLang, $0) } }
}

/// One set through one engine: `off` (today's path) or `on` (the new engine, after `sync`). In `on`, each case's
/// `memory.engine recall` (`start`) is also timed. ponytail: wall clock only measures, never decides a result.
private func run(_ records: [MemoryRecord], _ cases: [Case], mode: MemoryEngineMode = .off,
                 embedder: (any MemoryEmbedder)? = nil) async throws -> (out: [Outcome], ms: [Double]) {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    var out: [Outcome] = [], ms: [Double] = []
    try await withDaemon(configure: { if let embedder { $0.embedder = embedder } }) { d, p in
        func engine(_ action: String, _ args: [String: JSONValue] = [:]) async throws -> JSONValue? {
            var a = args; a["action"] = .string(action); a["cwd"] = .string(repo.path)
            let r = try await send(p, Request(id: "e", token: d.adminToken, command: "memory.engine", args: a), timeoutSeconds: 60)
            guard r.ok else { throw ProtocolError(code: .internal, message: "\(action): \(r.error?.message ?? "")") }
            return r.result
        }
        try await d.router.memory.global.run { m in for r in records { try m.store.write(r) } }
        await d.router.memory.global.fillVectors()
        _ = try await engine("mode", ["mode": .string(mode.rawValue)])
        if mode == .on { _ = try await engine("sync") }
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
            if mode == .on {
                let start = ContinuousClock.now
                _ = try await engine("recall", ["moment": .string("start"), "text": .string(c.prompt)])
                ms.append(Double((ContinuousClock.now - start) / .microseconds(1)) / 1_000)
            }
        }
    }
    return (out, ms)
}

private func short(_ ids: [String]) -> Set<String> { Set(ids.map { String($0.lowercased().prefix(8)) }) }

/// The four numbers of one run.
private struct Score {
    var right = 0, delivered = 0, found = 0, must = 0, quiet = 0, silent = 0, bytes = 0
    var lines: [String] = []

    init(_ cases: [Case], _ out: [Outcome]) {
        for (c, o) in zip(cases, out) {
            let wanted = short(c.must), allowed = wanted.union(short(c.may))
            delivered += o.delivered.count; right += o.delivered.intersection(allowed).count
            must += wanted.count; found += wanted.intersection(o.delivered).count
            if wanted.isEmpty { silent += 1; if o.delivered.isEmpty { quiet += 1 } }
            lines.append("  \(c.id): devem \(wanted.intersection(o.delivered).count)/\(wanted.count), entregues \(o.delivered.count) (fora \(o.delivered.subtracting(allowed).count))")
        }
        bytes = out.map(\.bytes).reduce(0, +) / max(out.count, 1)
    }

    var precision: Double { delivered == 0 ? 0 : Double(right) / Double(delivered) }
    var coverage: Double { must == 0 ? 0 : Double(found) / Double(must) }
    var silence: Double { silent == 0 ? 0 : Double(quiet) / Double(silent) }

    var rows: [(String, String)] {
        func ratio(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : String(format: "%.3f (%d/%d)", Double(a) / Double(b), a, b) }
        return [("precisão ", ratio(right, delivered)), ("cobertura", ratio(found, must)), ("silêncio ", ratio(quiet, silent)),
                ("custo    ", "\(bytes) bytes por pedido")]
    }
}

private func report(_ cases: [Case], _ out: [Outcome]) -> String {
    let s = Score(cases, out)
    return (s.lines + s.rows.map { "\($0.0) \($0.1)" }).joined(separator: "\n")
}

/// Nearest-rank quantile of `ms` (0 when empty).
private func quantile(_ ms: [Double], _ q: Double) -> Double {
    let s = ms.sorted()
    return s.isEmpty ? 0 : s[min(s.count - 1, Int((q * Double(s.count)).rounded(.up)) - 1)]
}

/// p50 and p95 (nearest rank) of `ms`.
private func percentiles(_ ms: [Double]) -> String {
    guard !ms.isEmpty else { return "recall: sem medidas" }
    func at(_ q: Double) -> Double { quantile(ms, q) }
    return String(format: "recall (motor novo): p50 %.1f ms, p95 %.1f ms em %d casos", at(0.5), at(0.95), ms.count)
}

/// Both engines on the same set, side by side: `atual` (`off`) and `motor novo` (`on`).
private func compare(_ cases: [Case], _ now: [Outcome], _ new: [Outcome], ms: [Double],
                     capture: [CaptureCase]? = nil, perCase: Bool = true) -> String {
    let a = Score(cases, now), b = Score(cases, new)
    let w = max(22, a.rows.map(\.1.count).max() ?? 0) + 2
    func pad(_ s: String) -> String { s.padding(toLength: w, withPad: " ", startingAt: 0) }
    var lines = perCase ? ["atual:"] + a.lines + ["motor novo:"] + b.lines : []
    lines.append("          " + pad("atual") + "motor novo")
    for (x, y) in zip(a.rows, b.rows) { lines.append("\(x.0) " + pad(x.1) + y.1) }
    lines.append(percentiles(ms))
    lines.append(gate(cases, now, new, ms: ms, capture: capture))
    return lines.joined(separator: "\n")
}

/// The six criteria of the `on` gate on this run. The new engine's capture rate only exists in live use (shadow), so a
/// run with the case file alone prints the baseline and leaves that row failing, which is what "not shown yet" is.
private func gate(_ cases: [Case], _ now: [Outcome], _ new: [Outcome], ms: [Double], capture: [CaptureCase]?) -> String {
    func numbers(_ s: Score, p95: Double, capture: Double?) -> MemoryGate.Numbers {
        .init(precision: s.precision, coverage: s.coverage, silence: s.silence, bytesPerRequest: s.bytes, p95ms: p95, captureRate: capture)
    }
    let base = capture.flatMap(captureRate) ?? 0
    let v = MemoryGate.evaluate(old: numbers(Score(cases, now), p95: 0, capture: base),
                                new: numbers(Score(cases, new), p95: quantile(ms, 0.95), capture: nil))
    return v.rendered + "\ncaptura (linha de base, motor atual): " + (capture.flatMap(captureRate).map { String(format: "%.3f", $0) } ?? "sem casos de captura")
}

private let evalDir = ProcessInfo.processInfo.environment["COLLIE_MEMORY_EVAL"]

@Suite(.serialized, .memoryPT) struct MemoryQualityTests {
    private let release = MemoryRecord(kind: .decision, subject: "release", title: "O check de CI roda antes da reunião de release")
    private let database = MemoryRecord(kind: .decision, subject: "database", title: "Usar Postgres para a fila de pagamentos")
    /// Linked to a file only: no word of an edit's (empty) text in common.
    private let queue = MemoryRecord(kind: .pitfall, subject: "lote", title: "Lotes grandes travam o envio",
                                     body: "vale para Sources/Queue.swift")
    private let cache = MemoryRecord(kind: .pitfall, subject: "build", title: "Build falha com module cache stale",
                                     body: "apague .build/ModuleCache e rode de novo")

    /// The synthetic set (spec memory-engine e5): one request with an answer, one with none.
    private var synthetic: [Case] {
        [Case(id: "s1", prompt: "qual banco usar na fila de pagamentos?", must: [database.id.uuidString], may: []),
         Case(id: "s2", prompt: "escreve um convite de reunião para o almoço", must: [], may: [])]
    }

    @Test func requestAboutAMemoryBringsIt() async throws {
        let out = try await run([release, database], [synthetic[0]]).out
        #expect(out[0].delivered.contains(MemoryService.shortId(database.id)), "\(out[0].delivered)")
    }

    /// mq-1 starts red here: one word in common ("reunião") is enough today.
    @Test func unrelatedRequestBringsNothing() async throws {
        let out = try await run([release, database], [synthetic[1]]).out
        withKnownIssue("mq-1: sem filtro de relevância, o melhor candidato sempre vai") {
            #expect(out[0].delivered.isEmpty, "\(out[0].delivered)")
        }
    }

    /// Both engines on the synthetic set. The relevance threshold (`MemoryRecall.minWords` 2, rare word only from 20
    /// memories) was calibrated here: s2 shares one common word ("reunião") and must stay silent, s1 shares two.
    @Test func syntheticSetBothEngines() async throws {
        let records = [release, database, queue, cache]
        let now = try await run(records, synthetic).out, new = try await run(records, synthetic, mode: .on)
        print("memory quality, sintético: \(records.count) memórias, \(synthetic.count) casos\n" + compare(synthetic, now, new.out, ms: new.ms))
        #expect(new.out[0].delivered == [MemoryService.shortId(database.id)], "\(new.out[0].delivered)")
        #expect(new.out[1].delivered.isEmpty, "\(new.out[1].delivered)")
    }

    /// The moments only the new engine has: a file's first edit, a failed command, and a request it must keep quiet on.
    @Test func momentsOnlyTheNewEngineHas() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try "let queue = 1\n".write(to: repo.appendingPathComponent("Sources/Queue.swift"), atomically: true, encoding: .utf8)
        try await withDaemon { d, p in
            func engine(_ action: String, _ args: [String: JSONValue] = [:]) async throws -> [String] {
                var a = args; a["action"] = .string(action); a["cwd"] = .string(repo.path)
                let r = try await send(p, Request(id: "e", token: d.adminToken, command: "memory.engine", args: a), timeoutSeconds: 60)
                guard r.ok else { throw ProtocolError(code: .internal, message: "\(action): \(r.error?.message ?? "")") }
                guard case .object(let o)? = r.result, case .array(let ids)? = o["ids"] else { return [] }
                return ids.compactMap { if case .string(let s) = $0 { String(s.prefix(8)) } else { nil } }
            }
            try await d.router.memory.global.run { m in for r in [release, database, queue, cache] { try m.store.write(r) } }
            _ = try await engine("mode", ["mode": .string("on")])
            _ = try await engine("sync")
            var ms: [Double] = []
            func timed(_ args: [String: JSONValue]) async throws -> [String] {
                let start = ContinuousClock.now
                defer { ms.append(Double((ContinuousClock.now - start) / .microseconds(1)) / 1_000) }
                return try await engine("recall", args)
            }
            let edit = try await timed(["moment": .string("edit"), "text": .string(""), "path": .string(repo.path + "/Sources/Queue.swift")])
            let failure = try await timed(["moment": .string("failure"),
                                           "text": .string("error: module cache stale, rebuild .build/ModuleCache")])
            let quiet = try await timed(["moment": .string("start"), "text": .string("escreve um convite de reunião para o almoço")])
            print("memory quality, momentos (motor novo): edit \(edit), failure \(failure), silêncio \(quiet)\n" + percentiles(ms))
            #expect(edit.first == MemoryService.shortId(queue.id), "\(edit)")
            #expect(failure.first == MemoryService.shortId(cache.id), "\(failure)")
            #expect(quiet.isEmpty, "\(quiet)")
        }
    }

    @Test func totals() {
        let cases = [Case(id: "a", prompt: "", must: ["AAAAAAAA-1"], may: ["bbbbbbbb-2"]), Case(id: "b", prompt: "", must: [], may: [])]
        let text = report(cases, [Outcome(delivered: ["aaaaaaaa", "cccccccc"], bytes: 100), Outcome(delivered: [], bytes: 0)])
        #expect(text.contains("precisão  0.500 (1/2)") && text.contains("cobertura 1.000 (1/1)"))
        #expect(text.contains("silêncio  1.000 (1/1)") && text.contains("custo     50 bytes"))
    }

    /// The invented example file (the real one stays outside git) parses into retrieval and capture cases.
    @Test func exampleFileHasBothKinds() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/superpowers/specs/memory-eval-examples/cases.example.json")
        let (cases, capture) = split(try JSONDecoder().decode([RawCase].self, from: Data(contentsOf: url)))
        #expect(!cases.isEmpty && !capture.isEmpty)
        #expect(captureRate([CaptureCase(id: "x", said: ["a", "b"], savedIds: ["1"]), CaptureCase(id: "y", said: ["c"], savedIds: ["2"])]) == 2.0 / 3.0)
        #expect(captureRate([]) == nil)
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
        let (cases, capture) = split(try decoder.decode([RawCase].self, from: Data(contentsOf: dir.appendingPathComponent("cases.json"))))
        // the capture baseline (old engine's agents) lives in its own file; entries in cases.json count too
        let captureFile = dir.appendingPathComponent("capture-cases.json")
        let extra = (try? decoder.decode([RawCase].self, from: Data(contentsOf: captureFile))).map { split($0).capture } ?? []
        // The dense loop is deferred: the gate is read without granite vectors, on words alone.
        let now = try await run(records, cases, embedder: CachedEmbedder()).out
        print("memory quality: new engine with words only (no granite vectors)")
        let new = try await run(records, cases, mode: .on, embedder: CachedEmbedder())
        // aggregates only: the repo is public, so no case id and no text of the owner's set is printed
        print("memory quality: \(records.count) memórias, \(cases.count) casos, \(capture.count + extra.count) casos de captura\n"
              + compare(cases, now, new.out, ms: new.ms, capture: capture + extra, perCase: false))
    }
}
