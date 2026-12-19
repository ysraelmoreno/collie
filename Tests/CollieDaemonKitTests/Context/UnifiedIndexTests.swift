import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let t1 = Date(timeIntervalSince1970: 1_800_001_000)

/// Module 3, tasks 7-8: specs, attempts and memories in the chunk table, and the search by `kind`.
@Suite struct UnifiedIndexTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unified-index-\(UUID().uuidString.prefix(8))")

    func index() throws -> MemoryIndex {
        try MemoryIndex(dbFile: dir.appendingPathComponent("m.sqlite"), store: MemoryStore(dir: dir.appendingPathComponent("s")), repoRoot: nil)
    }

    func write(_ rel: String, _ text: String) throws {
        let url = dir.appendingPathComponent("repo/" + rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    var root: URL { dir.appendingPathComponent("repo") }

    func attempt(_ n: Int, _ outcome: String, _ failure: String?, store: String = "repo-a", task: String = "t1", ended: Date = t0) -> AttemptRecord {
        AttemptRecord(work: UUID(uuidString: "00000000-0000-0000-0000-00000000000a")!, task: task, attempt: n, agent: "claude", outcome: outcome,
                      failure: failure, store: store, startedAt: ended, endedAt: ended)
    }

    func sources(_ h: [UnifiedIndex.Hit]) -> [String] { h.map(\.source).sorted() }

    // MARK: specs

    @Test func specsAreIndexedByMtimeAndForgottenWhenGone() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("docs/a/specs/pagamentos.md", "# Pagamentos\n\nO checkout usa stripe e webhooks.")
        try write("docs/a/plans/plano.md", "# Plano\n\nmigrar para paypal")
        try write("docs/a/notes/solto.md", "# Solto\n\nstripe fora de specs e plans")   // not a spec/plan folder
        try write("docs/a/specs/img.txt", "stripe")                                     // not markdown
        try write("outside/specs/x.md", "stripe fora de docs")
        let ix = try index()
        let files = UnifiedIndex.specFiles(root: root)
        #expect(files.map(\.path) == ["docs/a/plans/plano.md", "docs/a/specs/pagamentos.md"])
        let first = try UnifiedIndex.sync(ix, kinds: [.spec], specs: files, storeKey: "repo-a")
        #expect(first == .init(indexed: 2, removed: 0))
        #expect(sources(UnifiedIndex.search(ix, query: "stripe", kinds: [.spec], paddock: nil, limit: 5)) == ["spec:docs/a/specs/pagamentos.md"])
        // nothing changed: nothing reindexed
        #expect(try UnifiedIndex.sync(ix, kinds: [.spec], specs: UnifiedIndex.specFiles(root: root), storeKey: "repo-a") == .init())
        // one file changes (size changes the stamp): only it is reindexed
        try write("docs/a/specs/pagamentos.md", "# Pagamentos\n\nagora o checkout usa adyen, sem mais nada do antigo.")
        #expect(try UnifiedIndex.sync(ix, kinds: [.spec], specs: UnifiedIndex.specFiles(root: root), storeKey: "repo-a") == .init(indexed: 1, removed: 0))
        #expect(UnifiedIndex.search(ix, query: "stripe", kinds: [.spec], paddock: nil, limit: 5).isEmpty)
        #expect(sources(UnifiedIndex.search(ix, query: "adyen", kinds: [.spec], paddock: nil, limit: 5)) == ["spec:docs/a/specs/pagamentos.md"])
        // a file that disappears leaves the index
        try FileManager.default.removeItem(at: root.appendingPathComponent("docs/a/plans/plano.md"))
        #expect(try UnifiedIndex.sync(ix, kinds: [.spec], specs: UnifiedIndex.specFiles(root: root), storeKey: "repo-a") == .init(indexed: 0, removed: 1))
        #expect(UnifiedIndex.search(ix, query: "paypal", kinds: [.spec], paddock: nil, limit: 5).isEmpty)
    }

    @Test func symlinkedSpecAndOversizedSpecAreSkipped() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("docs/specs/real.md", "# Real\n\ntexto")
        try write("secret.md", "segredo")
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("docs/specs/link.md").path, withDestinationPath: root.appendingPathComponent("secret.md").path)
        try write("docs/specs/grande.md", String(repeating: "x", count: UnifiedIndex.maxSpecBytes + 1))
        #expect(UnifiedIndex.specFiles(root: root).map(\.path) == ["docs/specs/real.md"])
    }

    /// D8: a `docs` that is itself a link (to another repo's docs) indexes nothing.
    @Test func symlinkedDocsDirectoryIsNotFollowed() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("other/docs/specs/private.md", "# Privado\n\nde outro repo")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("docs").path,
                                                   withDestinationPath: root.appendingPathComponent("other/docs").path)
        #expect(UnifiedIndex.specFiles(root: root).isEmpty)
    }

    /// D9: the attempt reader is the capped one (a huge log never parses whole).
    @Test func attemptsAreReadWithTheByteCap() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = AttemptLog(root: dir), w = UUID()
        for n in 1...40 {
            log.append(AttemptRecord(work: w, task: "a", attempt: n, agent: "x", outcome: "failed", failure: "linha \(n)", store: "k", startedAt: t0, endedAt: t0), now: t1)
        }
        let got = UnifiedIndex.attempts(root: dir, maxBytes: 2_000)
        #expect(!got.isEmpty && got.count < 40 && got.last?.attempt == 40)
    }

    @Test func specTextIsSanitisedAndScrubbed() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("docs/specs/s.md", "# Chaves\n\nusar api_token=abc123 e \u{202E}invertido\u{200B} com \u{1B}[31mcor")
        let ix = try index()
        try UnifiedIndex.sync(ix, kinds: [.spec], specs: UnifiedIndex.specFiles(root: root), storeKey: "k")
        let h = UnifiedIndex.search(ix, query: "invertido", kinds: [.spec], paddock: nil, limit: 3, full: true)
        #expect(h.count == 1)
        let t = h[0].text
        #expect(!t.contains("abc123") && !t.contains("\u{202E}") && !t.contains("\u{200B}") && !t.contains("\u{1B}"))
    }

    // MARK: attempts

    @Test func onlyFailedAttemptsOfThisStoreAppear() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let ix = try index()
        let rs = [attempt(1, "failed", "check falhou: timeout no gateway"), attempt(2, "done", nil),
                  attempt(1, "failed", "timeout em outro repositorio", store: "repo-b", task: "t9"),
                  attempt(3, "failed", "\u{1B}[31mvermelho\u{1B}[0m gateway " + String(repeating: "y", count: 400))]
        try UnifiedIndex.sync(ix, kinds: [.attempt], attempts: rs, storeKey: "repo-a")
        let h = UnifiedIndex.search(ix, query: "gateway", kinds: [.attempt], paddock: nil, limit: 5)
        #expect(sources(h) == ["attempt:00000000-0000-0000-0000-00000000000a/t1/1", "attempt:00000000-0000-0000-0000-00000000000a/t1/3"])
        #expect(UnifiedIndex.search(ix, query: "outro repositorio", kinds: [.attempt], paddock: nil, limit: 5).isEmpty)
        let long = try #require(h.first { $0.source.hasSuffix("/3") })
        #expect(!long.text.contains("\u{1B}") && long.text.count <= 241)
        // the failure is no longer in the log: it leaves the index
        #expect(try UnifiedIndex.sync(ix, kinds: [.attempt], attempts: [], storeKey: "repo-a") == .init(indexed: 0, removed: 2))
    }

    @Test func attemptsLoadFromTheLogDirectory() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = AttemptLog(root: dir)
        let w = UUID()
        log.append(AttemptRecord(work: w, task: "a", attempt: 1, agent: "x", outcome: "failed", failure: "quebrou", store: "k", startedAt: t0, endedAt: t0), now: t1)
        let ix = try index()
        try UnifiedIndex.sync(ix, kinds: [.attempt], attempts: UnifiedIndex.attempts(root: dir), storeKey: "k")
        #expect(UnifiedIndex.search(ix, query: "quebrou", kinds: [.attempt], paddock: nil, limit: 3).count == 1)
        #expect(UnifiedIndex.attempts(root: dir.appendingPathComponent("nada")).isEmpty)
    }

    // MARK: memories

    @Test func activeMemoriesByTitleAndSubjectNeverTheBody() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let ix = try index()
        let lot = UUID()
        let active = MemoryRecord(kind: .pitfall, subject: "Migracao do banco", title: "Rodar migracao antes do deploy", body: "corpo secretissimo zebra", updatedAt: t0)
        let archived = MemoryRecord(kind: .decision, subject: "Fila antiga", title: "Usar fila antiga", status: .archived, updatedAt: t0)
        let mine = MemoryRecord(kind: .decision, scope: .lot, lotId: lot, subject: "Lote meu", title: "Decisao do meu lote", updatedAt: t0)
        let other = MemoryRecord(kind: .decision, scope: .lot, lotId: UUID(), subject: "Lote alheio", title: "Decisao do lote alheio", updatedAt: t0)
        let mem = [active, archived, mine, other]
        try UnifiedIndex.sync(ix, kinds: [.memory], memories: mem, storeKey: "k", lot: lot)
        func find(_ q: String) -> [UnifiedIndex.Hit] { UnifiedIndex.search(ix, query: q, kinds: [.memory], paddock: nil, limit: 5) }
        #expect(sources(find("migracao")) == ["memory:" + active.id.uuidString.lowercased()])
        #expect(find("migracao")[0].heading == "Rodar migracao antes do deploy")
        #expect(find("zebra").isEmpty && find("fila").isEmpty && find("alheio").isEmpty)
        #expect(find("meu").count == 1)
        // archived later: gone on the next sync
        var gone = active; gone.status = .archived; gone.updatedAt = t1
        #expect(try UnifiedIndex.sync(ix, kinds: [.memory], memories: [gone, mine], storeKey: "k", lot: lot) == .init(indexed: 0, removed: 1))
        #expect(find("migracao").isEmpty)
    }

    @Test func paddockMemoryIsHiddenFromOtherPaddocks() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let ix = try index()
        let secret = MemoryRecord(kind: .decision, scope: .paddock, paddock: "p1", subject: "Interno", title: "Segredo do paddock p1", updatedAt: t0)
        let loose = MemoryRecord(kind: .decision, scope: .paddock, subject: "Sem nome", title: "Paddock sem nome", updatedAt: t0)
        try UnifiedIndex.sync(ix, kinds: [.memory], memories: [secret, loose], storeKey: "k")
        func find(_ q: String, _ p: String?) -> Int { UnifiedIndex.search(ix, query: q, kinds: [.memory], paddock: p, limit: 5).count }
        #expect(find("segredo", nil) == 0 && find("segredo", "p2") == 0 && find("segredo", "p1") == 1)
        #expect(find("nome", "p1") == 0)
    }

    // MARK: search

    @Test func kindFilterLimitSummaryAndRef() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("docs/specs/a.md", "# Cache\n\n" + String(repeating: "stripe cache ", count: 60))
        let ix = try index()
        try ix.replaceChunks(source: "manual.md", paddock: nil, [("Manual", "stripe do manual")])
        try UnifiedIndex.sync(ix, kinds: [.spec, .memory], specs: UnifiedIndex.specFiles(root: root),
                              memories: [MemoryRecord(kind: .map, subject: "Stripe", title: "Stripe checkout", updatedAt: t0)], storeKey: "k")
        func kinds(_ k: Set<UnifiedIndex.Kind>?) -> Set<UnifiedIndex.Kind> {
            Set(UnifiedIndex.search(ix, query: "stripe", kinds: k, paddock: nil, limit: 10).map(\.kind))
        }
        #expect(kinds([.doc]) == [.doc] && kinds([.spec]) == [.spec] && kinds([.memory]) == [.memory])
        #expect(kinds([.spec, .memory]) == [.spec, .memory] && kinds(nil) == [.doc, .spec, .memory])
        #expect(kinds([]).isEmpty)
        #expect(UnifiedIndex.search(ix, query: "stripe", kinds: nil, paddock: nil, limit: 2).count == 2)
        let spec = try #require(UnifiedIndex.search(ix, query: "stripe", kinds: [.spec], paddock: nil, limit: 1).first)
        #expect(spec.text.count == UnifiedIndex.summaryChars + 1 && spec.text.hasSuffix("…"))
        #expect(spec.ref == "spec:docs/specs/a.md#Cache")
        let whole = try #require(UnifiedIndex.search(ix, query: "stripe", kinds: [.spec], source: spec.source, paddock: nil, limit: 1, full: true).first)
        #expect(whole.text.count > 600 && whole.source == spec.source)
        #expect(UnifiedIndex.search(ix, query: "stripe", kinds: nil, source: "manual.md", paddock: nil, limit: 5).map(\.source) == ["manual.md"])
    }

    /// The off state: with the extra sources in the table, the document search, the document list and the vector queue are what they were.
    @Test func documentSearchIsUnchangedByTheExtraSources() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("docs/specs/a.md", "# Pagamentos\n\nstripe tambem aqui")
        let ix = try index()
        try ix.replaceChunks(source: "a.md", paddock: nil, [("Pagamentos", "checkout usa stripe")])
        try ix.replaceChunks(source: "b.md", paddock: "p1", [("Segredo", "stripe interno do paddock")])
        func snapshot() -> [[String]] {
            [ix.searchChunks("stripe", paddock: nil, limit: 9).map(\.source), ix.searchChunks("stripe", paddock: "p1", limit: 9).map(\.source),
             ix.chunkSources(paddock: "p1"), ix.missingChunkVectors(limit: 99).map(\.text)]
        }
        let before = snapshot()
        try UnifiedIndex.sync(ix, kinds: [.spec, .memory, .attempt], specs: UnifiedIndex.specFiles(root: root),
                              attempts: [attempt(1, "failed", "stripe falhou")],
                              memories: [MemoryRecord(kind: .map, subject: "Stripe", title: "Stripe", updatedAt: t0)], storeKey: "repo-a")
        #expect(snapshot() == before)
        #expect(before[0] == ["a.md"] && before[2] == ["a.md", "b.md"])
        // and the old call without `kinds` is the same as asking for documents
        #expect(ix.searchChunks("stripe", paddock: nil, limit: 9).map(\.id) == ix.searchChunks("stripe", paddock: nil, limit: 9, kinds: [.doc]).map(\.id))
        // a re-ingested document keeps working next to the extras
        try ix.replaceChunks(source: "a.md", paddock: nil, [("Novo", "paypal")])
        #expect(ix.searchChunks("paypal", paddock: nil, limit: 5).count == 1)
    }

    @Test func filterBuildsBoundSql() {
        #expect(UnifiedIndex.filter(kinds: nil, source: nil, column: "c.source").sql.isEmpty)
        #expect(UnifiedIndex.filter(kinds: Set(UnifiedIndex.Kind.allCases), source: nil, column: "c.source").sql.isEmpty)
        let f = UnifiedIndex.filter(kinds: [.spec], source: "spec:x'; DROP TABLE chunks;--", column: "c.source")
        #expect(!f.sql.contains("DROP") && f.args.count == 2)
        #expect(UnifiedIndex.kind(of: "spec:a") == .spec && UnifiedIndex.kind(of: "attempt:a") == .attempt
                && UnifiedIndex.kind(of: "memory:a") == .memory && UnifiedIndex.kind(of: "manual.md") == .doc)
    }
}
