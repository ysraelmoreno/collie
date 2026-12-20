import Foundation
import Darwin
import os
import Accelerate
import CollieCore
import CollieProtocol

/// When the engine is asked for memory (spec memory-engine §4).
enum RecallMoment: String, Sendable { case start, edit, failure, query }

struct EngineRecall: Sendable {
    var kept: [(record: MemoryRecord, key: String)] = []
    var collapsed: [(record: MemoryRecord, key: String)] = []
}

/// The pure parts of `memory.engine recall`: words, the relevance filter and paths.
enum MemoryRecall {
    static let maxIds = 5, maxBytes = 2048

    /// Relevance threshold (spec e2): with no direct link, a memory needs `minWords` (2) distinct significant words of
    /// the text, or one rare word: one found in at most `rareShare` (5%) of at least `rareCorpus` (20) memories. One
    /// common word in common is never enough, and a small store has no rare word at all.
    static let minWords = 2, rareCorpus = 20, rareShare = 0.05
    /// In a store of `weightCorpus` (200) or more, the matched words must also weigh enough (spec e2, measured on the owner's
    /// 1 156 memories and 30 cases: a sum of `log(1 + n/df)` of 10, here over `log(1 + n)` so it does not move with the
    /// store's size) and a memory is dropped when it scores under `bestShare` of the best one. Same coverage as the
    /// old two-word filter there, precision 0.15 → 0.26, silence 0.1 → 0.4. A rare word alone no longer passes there (5% of 1 156 is 58 memories, not rare, and
    /// letting it through undid the gain). A trade: 11 keeps the coverage with more
    /// silence, 12 starts losing it. ponytail: two numbers fitted to 30 cases; embeddings are the next step.
    static let minWeight = 1.42, bestShare = 0.5, weightCorpus = 200

    /// A word as compared: case and accents folded, a plural `s` dropped, cut to 6 letters, so Portuguese inflections
    /// meet (pagamento/pagamentos, bloqueado/bloqueados, bloquear/bloqueio).
    static func stem(_ w: String) -> String {
        var s = w.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        if s.count >= 4, s.hasSuffix("s") { s.removeLast() }
        return String(s.prefix(6))
    }

    static func words(_ text: String) -> Set<String> { Set(MemoryService.significantTerms(text).map(stem)) }

    /// What a memory is matched by (its path is a link, not words). Every word counts: `ftsTerms` stops at
    /// `MemoryIndex.maxTerms` (32), which would hide a long title's body, so the text goes in one token at a time.
    static func words(of r: MemoryRecord) -> Set<String> {
        // Stemming every word of every memory dominated a recall (seconds at ~1 000 memories): keep each record's set
        // until the record changes. ponytail: one global dictionary, never trimmed; a retired id costs a few KB.
        let stamp = Self.stamp(of: r)
        if let hit = cache.withLock({ $0[r.id] }), hit.stamp == stamp { return hit.words }
        let w = computeWords(of: r)
        cache.withLock { $0[r.id] = (stamp, w) }
        return w
    }

    struct Stamp: Equatable { var updatedAt: Date; var bytes: Int }
    static func stamp(of r: MemoryRecord) -> Stamp {
        Stamp(updatedAt: r.updatedAt, bytes: r.body.utf8.count + r.title.utf8.count + r.subject.utf8.count + r.aliases.joined().utf8.count
                + (r.quando?.utf8.count ?? 0))
    }

    /// Up to this many memories whose words are not known yet, a hook's recall computes them in place (milliseconds);
    /// past it the store is cold (seconds at ~1 000) and the hook gets nothing while they warm off its path (active
    /// recall §6: a hook never waits for load).
    static let coldMax = 50
    static func known(_ r: MemoryRecord) -> Bool { cache.withLock { $0[r.id] }?.stamp == stamp(of: r) }

    /// `quando`'s code-looking tokens (active recall §4.3, "um `quando` de código"): 3+ characters with one of `(){}[];=<>`,
    /// `::` or `->`, a `.` or `_` between letters or digits, or a lower-to-upper turn (camelCase); a trailing `,;:.` is
    /// prose. ponytail: a shape heuristic, no parser; a dotted word such as "v1.2" counts as code.
    static func codeTokens(_ quando: String) -> [String] {
        quando.split(whereSeparator: \.isWhitespace).map { w -> String in
            var s = String(w)
            while let l = s.last, ",;:.".contains(l) { s.removeLast() }
            return s
        }.filter { t in
            let c = Array(t)
            guard c.count >= 3 else { return false }
            if t.contains(where: { "(){}[];=<>".contains($0) }) || t.contains("::") || t.contains("->") { return true }
            for i in 1..<(c.count - 1) where (c[i] == "." || c[i] == "_") && (c[i - 1].isLetter || c[i - 1].isNumber)
                && (c[i + 1].isLetter || c[i + 1].isNumber) { return true }
            return (1..<c.count).contains { c[$0 - 1].isLowercase && c[$0].isUppercase }
        }
    }

    /// `text` holds every code token of `quando` (none: a prose `quando`, matched by its words only).
    static func codeMatch(_ quando: String?, in text: String) -> Bool {
        let tokens = quando.map(codeTokens) ?? []
        return !tokens.isEmpty && tokens.allSatisfy(text.contains)
    }

    /// What Collie pushes at a hook (active recall §10, "alto peso"): an active decision or feedback at any tier (an agent's
    /// provisional one too), or a pitfall that earned its place (earned or long-term) or that the owner wrote
    /// (`ownerDeclared`: the provenance's origin is the app). The rest the agent pulls (`memory_search`, `memory.task`).
    static func pushes(_ r: MemoryRecord, tier: LifecycleTier?, ownerDeclared: Bool) -> Bool {
        guard r.status == .active else { return false }
        switch r.kind {
        case .decision, .feedback: return true
        case .pitfall: return tier == .earned || tier == .longTerm || ownerDeclared
        default: return false
        }
    }
    /// A record's `origin` when saved with no terminal: the owner, from the app or the CLI (`memory.save`).
    static let ownerOrigin = "app"

    /// A record's `dense` vector as last read from its index, until the record changes (a changed file loses its vector
    /// row until it is embedded again, so a vector read after the change is the new one). A recall used to read ~1 000
    /// blobs of 768 floats from SQLite each time (+220 ms). ponytail: never trimmed, ~3 KB per memory.
    private static let denseCache = OSAllocatedUnfairLock<[UUID: (stamp: Stamp, vector: [Float])]>(initialState: [:])
    static func cachedDense(_ r: MemoryRecord) -> [Float]? {
        denseCache.withLock { $0[r.id] }.flatMap { $0.stamp == stamp(of: r) ? $0.vector : nil }
    }
    static func keepDense(_ r: MemoryRecord, _ v: [Float]) { denseCache.withLock { $0[r.id] = (stamp(of: r), v) } }
    private static let cache = OSAllocatedUnfairLock<[UUID: (stamp: Stamp, words: Set<String>)]>(initialState: [:])

    private static func computeWords(of r: MemoryRecord) -> Set<String> {
        // `quando` is the memory's own text too (active recall §4.3): its words match like the title's
        let text = [r.subject, r.title, r.body, r.aliases.joined(separator: " "), r.quando ?? ""].joined(separator: "\n")
        var out = Set<String>()
        for t in Set(text.split(whereSeparator: { !($0.isLetter || $0.isNumber || "_./-".contains($0)) })) {
            out.formUnion(words(String(t)))
        }
        return out
    }

    /// The docs that pass the relevance filter for `text`, best first: (index in `docs`, score). Score: the sum of
    /// `log(1 + n/df)` over the matched words; ties keep the order of `docs`.
    static func textHits(_ text: String, docs: [Set<String>]) -> [(i: Int, score: Double)] {
        let q = words(text)
        guard !q.isEmpty, !docs.isEmpty else { return [] }
        let n = Double(docs.count)
        var df: [String: Int] = [:]
        for d in docs { for w in d.intersection(q) { df[w, default: 0] += 1 } }
        let rareMax = max(1, n * rareShare)
        var out: [(i: Int, score: Double)] = []
        for (i, d) in docs.enumerated() {
            let m = d.intersection(q)
            guard !m.isEmpty else { continue }
            let rare = docs.count >= rareCorpus && m.contains { Double(df[$0] ?? 0) <= rareMax }
            guard m.count >= minWords || rare else { continue }
            out.append((i, m.reduce(0.0) { $0 + log(1 + n / Double(df[$1] ?? 1)) }))
        }
        if docs.count >= weightCorpus {
            let floor = minWeight * log(1 + n)
            out.removeAll { $0.score < floor }
            if let best = out.map(\.score).max() { out.removeAll { $0.score < best * bestShare } }
        }
        return out.enumerated().sorted { a, b in
            a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
        }.map(\.element)
    }

    /// The vector model whose cosine the engine trusts alone (the multilingual granite, mq-0b): an embedder tags its
    /// vectors `dense` for it. NLEmbedding's `pt`/`en` stay out: in Portuguese it measured as noise. A model with another
    /// scale needs its own tag and numbers. The four numbers are the ones fixed before the results were seen.
    static let denseLang = "dense", denseWeight = 0.1, denseK = 10.0, denseMin = 0.713

    /// The docs that have a vector and score `denseMin` or more, best first (indexes in `docs`). Score: cosine +
    /// `denseWeight × b/(b + denseK)`, `b` the sum of `log(1 + n/df)` over the words the doc shares with `text` (0 with none).
    static func denseHits(_ text: String, query: [Float], vectors: [Int: [Float]], docs: [Set<String>]) -> [Int] {
        guard !vectors.isEmpty else { return [] }
        let q = words(text), n = Double(docs.count)
        var df: [String: Int] = [:]
        for d in docs { for w in d.intersection(q) { df[w, default: 0] += 1 } }
        let qn = Double(vDSP.sumOfSquares(query)).squareRoot()
        guard qn > 0 else { return [] }
        var out: [(i: Int, score: Double)] = []
        for (i, v) in vectors where v.count == query.count {
            let vn = Double(vDSP.sumOfSquares(v))
            guard vn > 0 else { continue }
            let b = docs[i].intersection(q).reduce(0.0) { $0 + log(1 + n / Double(df[$1] ?? 1)) }
            let score = Double(vDSP.dot(query, v)) / (qn * vn.squareRoot()) + denseWeight * b / (b + denseK)
            if score >= denseMin { out.append((i, score)) }
        }
        return out.sorted { $0.score != $1.score ? $0.score > $1.score : $0.i < $1.i }.map(\.i)
    }

    /// `raw` (absolute, relative to `cwd`, or already relative to the repo) as repo-relative paths: against each of
    /// `bases` (the repo root and `cwd`'s git toplevel, which differ in a bay's worktree). Symlinks resolve on both sides;
    /// a deleted file keeps its name.
    static func relative(_ raw: String, cwd: String, bases: [String]) -> Set<String> {
        let p = MemoryLinks.cleanPath(raw)
        guard !p.isEmpty, p != "." else { return [] }
        let roots = bases.map(resolved)
        func rel(_ abs: String) -> String? {
            let a = resolved(abs)
            return roots.first { a.hasPrefix($0 + "/") }.map { String(a.dropFirst($0.count + 1)) }
        }
        if p.hasPrefix("/") { return Set([rel(p)].compactMap { $0 }) }
        var out: Set<String> = [p]
        if let r = rel(cwd + "/" + p) { out.insert(r) }
        return out
    }

    /// `path` with the symlinks of its existing part resolved; the missing rest is appended as is.
    static func resolved(_ path: String) -> String {
        var cur = URL(fileURLWithPath: path).standardizedFileURL, tail: [String] = []
        while true {
            if let r = realpath(cur.path, nil) {
                let base = URL(fileURLWithPath: String(cString: r))
                free(r)
                return tail.reversed().reduce(base) { $0.appendingPathComponent($1) }.path
            }
            let parent = cur.deletingLastPathComponent()
            guard parent.path != cur.path else { return path }
            tail.append(cur.lastPathComponent)
            cur = parent
        }
    }
}

extension MemoryService {
    /// `memory.engine recall`: the ids (lowercase, in order) of the memories for `moment` among `stores`.
    /// Order: `edit` file links, code `quando`s its content holds, then text; `failure` code `quando`s, text, then the files
    /// the error cites; `start`/`query` code `quando`s, text, then one relevant hop in the graph. Today's filters stay: active, visible, the daemon's own text, not enforced, near copies joined
    /// (by vector only in `vectorOnlyLangs`), at most 5 in 2 048 bytes.
    func recall(_ moment: RecallMoment, text: String, path: String?, cwd: String, paddock: String?, stores: [RepoMemory]) async -> [String] {
        await recalled(moment, text: text, path: path, cwd: cwd, paddock: paddock, stores: stores).kept
            .map { $0.record.id.uuidString.lowercased() }
    }

    /// `recall` with the records and the near copies each kept one stands for; `excluding`: what the session already got.
    /// `content`: an edit's new text (matched against code `quando`s only). `push`: Collie hands it unasked, so only high
    /// weight (`MemoryRecall.pushes`). `hook`: a hook waits on it, so a cold store gives nothing and warms off the hook.
    func recalled(_ moment: RecallMoment, text: String, path: String?, cwd: String, paddock: String?, stores: [RepoMemory],
                  excluding: Set<UUID> = [], content: String = "", push: Bool = false, hook: Bool = false) async -> EngineRecall {
        // Debug Mode `memory.recall`: moment, candidates, kept, cold; never the text
        let span = Debug.begin("memory.recall", ["moment": moment.rawValue, "push": push ? "1" : "0"])
        var spanEnd = ["cold": "0"]
        defer { Debug.end(span, spanEnd) }
        let project = await repo(for: cwd)
        let repoKey = project.root?.path ?? ""
        var bases = [repoKey].filter { !$0.isEmpty }
        if let g = try? await GitRunner.run(["rev-parse", "--show-toplevel"], in: URL(fileURLWithPath: cwd)), g.status == 0 {
            let top = g.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !top.isEmpty, !bases.contains(top) { bases.append(top) }
        }

        // the candidates: what an injection may carry today
        let prov = provenance
        var recs: [MemoryRecord] = [], from: [String: RepoMemory] = [:]
        for s in stores {
            let found = (try? await s.run { m -> [MemoryRecord] in
                guard m.exists else { return [] }
                let retired = (try? m.graph().retired(repo: repoKey)) ?? []
                return m.store.all().records.filter {
                    !retired.contains($0.id.uuidString.lowercased()) && $0.status == .active && $0.enforcedBy == nil && MemoryService.visible($0, paddock: paddock, lot: m.lotId)
                        && m.present($0) && prov.isVerified($0)
                }
            }) ?? []
            for r in found where from[r.id.uuidString.lowercased()] == nil {
                recs.append(r); from[r.id.uuidString.lowercased()] = s
            }
        }
        recs.sort { $0.id.uuidString < $1.id.uuidString }
        let ids = recs.map { $0.id.uuidString.lowercased() }
        spanEnd["n"] = String(recs.count)

        if hook {
            let cold = recs.filter { !MemoryRecall.known($0) }
            if cold.count > MemoryRecall.coldMax {
                spanEnd["cold"] = "1"
                // detached: not under the hook's span nor on its task; the next hook finds the words known
                recallWarm = Task.detached {
                    let h = Debug.begin("memory.recall.warm", ["n": String(cold.count)])
                    for r in cold { _ = MemoryRecall.words(of: r) }
                    Debug.end(h)
                }
                return EngineRecall()
            }
        }

        let docs = recs.map(MemoryRecall.words(of:))
        var wordHits = MemoryRecall.textHits(text, docs: docs).map { ids[$0.i] }
        // meaning: with a `dense` vector for the request, a memory that has one is judged by it (and a little by its words);
        // the ones without a vector stay on the words. Only at the moments that carry a request's text.
        if moment == .start || moment == .query, let q = await embed(text, wait: Self.promptEmbedWait), q.lang == MemoryRecall.denseLang {
            var vectors: [Int: [Float]] = [:]
            let at = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
            for s in stores {
                var asked: [UUID] = []
                for r in recs where from[r.id.uuidString.lowercased()] === s {
                    if let v = MemoryRecall.cachedDense(r), let i = at[r.id.uuidString.lowercased()] { vectors[i] = v } else { asked.append(r.id) }
                }
                guard !asked.isEmpty else { continue }
                let want = asked
                let found = (try? await s.run { m in m.index()?.vectors(want) ?? [:] }) ?? [:]
                for (id, v) in found where v.lang == MemoryRecall.denseLang {
                    if let i = at[id.uuidString.lowercased()] { vectors[i] = v.vector; MemoryRecall.keepDense(recs[i], v.vector) }
                }
            }
            if !vectors.isEmpty {
                let dense = MemoryRecall.denseHits(text, query: q.vector, vectors: vectors, docs: docs).map { ids[$0] }
                let judged = Set(vectors.keys.map { ids[$0] })
                wordHits = dense + wordHits.filter { !judged.contains($0) }
            }
        }
        let byText = wordHits

        var files = Set<String>()
        if let path { files.formUnion(MemoryRecall.relative(path, cwd: cwd, bases: bases)) }
        if moment == .failure { for c in MemoryLinks.cited(in: text) { files.formUnion(MemoryRecall.relative(c, cwd: cwd, bases: bases)) } }
        var byFile: [String] = []
        if !files.isEmpty {
            // the graph's edges (files that existed at sync), and what each memory cites now (a file new in a bay)
            var linked = Set<String>()
            let paths = files.sorted()
            for s in stores {
                linked.formUnion((try? await s.run { m in m.exists ? try m.graph().aboutFile(paths, repo: repoKey) : [] }) ?? [])
            }
            for (i, r) in recs.enumerated() where !MemoryLinks.cited(by: r).isDisjoint(with: files) { linked.insert(ids[i]) }
            byFile = ids.filter { linked.contains($0) }
        }

        // a code `quando` the text holds (an edit: its content) is a direct signal, like a file link
        let codeText = moment == .edit ? content : text
        let byQuando = codeText.isEmpty ? [] : ids.indices.filter { MemoryRecall.codeMatch(recs[$0].quando, in: codeText) }.map { ids[$0] }

        // one hop from what was found; the neighbour still needs a word of the request of its own (the edge stands for
        // the second word of the relevance filter), so a linked memory about something else never comes.
        // ponytail: one shared word, no weight floor; contradicts edges count too (rebuilt on every sync, never relied on)
        var hop: [String] = []
        let found = byQuando + byText
        if moment == .start || moment == .query, !found.isEmpty {
            var near = Set<String>()
            for s in stores {
                near.formUnion((try? await s.run { m in m.exists ? try m.graph().neighbors(found, repo: repoKey) : [] }) ?? [])
            }
            let q = MemoryRecall.words(text)
            hop = ids.indices.filter { near.contains(ids[$0]) && !docs[$0].isDisjoint(with: q) }.map { ids[$0] }
        }

        let parts: [[String]] = switch moment {
        case .edit: [byFile, byQuando, byText]
        case .failure: [byQuando, byText, byFile]
        case .start, .query: [byQuando, byText, hop]
        }
        var order: [String] = []
        let seen = Set(excluding.map { $0.uuidString.lowercased() })
        for id in parts.joined() where !order.contains(id) && !seen.contains(id) { order.append(id) }
        let byId = Dictionary(uniqueKeysWithValues: zip(ids, recs))
        if push {
            let entries = await lifecycle.all()
            order.removeAll { id in
                let r = byId[id]!
                return !MemoryRecall.pushes(r, tier: entries[r.id]?.tier, ownerDeclared: prov.trustedEntry(r)?.origin == MemoryRecall.ownerOrigin)
            }
        }
        let out = await capped(order, recs: byId, from: from)
        spanEnd["kept"] = String(out.kept.count)
        return out
    }

    private static let collapseWindow = 30

    /// Near copies joined into the first one (vectors only in `vectorOnlyLangs`), then at most 5 in 2 048 bytes, in order.
    private func capped(_ order: [String], recs: [String: MemoryRecord], from: [String: RepoMemory]) async -> EngineRecall {
        // Only the best 30 are joined: at most 5 are kept. ponytail: 25+ near copies among them would show fewer.
        let ordered = order.prefix(Self.collapseWindow).compactMap { recs[$0] }
        var vectors: InjectionDedup.Vectors = [:]
        var stores: [RepoMemory] = []
        for id in order { if let s = from[id], !stores.contains(where: { $0 === s }) { stores.append(s) } }
        for s in stores {
            let want = ordered.filter { from[$0.id.uuidString.lowercased()] === s }.map(\.id)
            let found = (try? await s.run { m in m.index()?.vectors(want) ?? [:] }) ?? [:]
            vectors.merge(found.filter { MemoryIndex.vectorOnlyLangs.contains($0.value.lang) }) { a, _ in a }
        }
        let rank = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element.id, Double(ordered.count - $0.offset)) })
        let groups = InjectionDedup.collapse(ordered, score: { rank[$0.id] ?? 0 }, vectors: vectors)
        let entries = await lifecycle.all()
        var used = Self.relevantHeader.utf8.count, out = EngineRecall()
        func entry(_ r: MemoryRecord) -> (record: MemoryRecord, key: String) { (r, from[r.id.uuidString.lowercased()]!.key) }
        for r in groups.kept where out.kept.count < MemoryRecall.maxIds {
            let line = Self.relevantLine(r, entries).utf8.count + 1
            guard used + line <= MemoryRecall.maxBytes else { continue }
            used += line; out.kept.append(entry(r))
        }
        let chosen = Set(out.kept.map(\.record.id))
        out.collapsed = groups.collapsed.filter { chosen.contains($0.by) }.map { entry($0.record) }
        return out
    }
}
