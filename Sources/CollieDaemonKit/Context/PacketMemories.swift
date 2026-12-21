import Foundation
import CollieCore

/// Module 3, task 10: the memories a loop task's packet names. By reference (id8 + title); the 2 most relevant pitfalls
/// also carry one line of their body (D1). Reads only: it never writes a memory nor changes any ranking.
/// ponytail: no dedup against what the agent's session start injected (that set is `MemoryService`'s private state);
/// a repeat costs one title line. Add it when the measurement shows repeats matter.
enum PacketMemories {
    static let maxPitfalls = 5, maxDecisions = 3, linePitfalls = 2

    /// The focus the index is searched with: the task's title, its memory terms (`TaskMemoryTerms`) and its scope.
    static func focus(_ task: WorkTask, header: String?) -> String {
        let terms = TaskMemoryTerms.terms(title: task.title, specPath: task.spec, scope: task.scope, header: header)
        return ChecklistFocus.build(branch: nil, workTitle: task.title, openTasks: terms, paths: task.scope ?? [])
    }

    /// `pitfalls` and `decisions` already ranked, most relevant first: pitfalls, then decisions; a line on the first 2 pitfalls.
    static func refs(pitfalls: [MemoryRecord], decisions: [MemoryRecord], provisional: Set<UUID> = []) -> [MemoryRef] {
        let p = pitfalls.prefix(maxPitfalls).enumerated().map { i, r in
            MemoryRef(id8: MemoryService.shortId(r.id), kind: r.kind, title: r.title, line: i < linePitfalls ? bodyLine(r.body) : nil,
                      provisional: provisional.contains(r.id) ? true : nil)
        }
        let d = decisions.prefix(maxDecisions).map { MemoryRef(id8: MemoryService.shortId($0.id), kind: $0.kind, title: $0.title) }
        // memory text is data: the packet is a prompt, so markup and role marks are quoted (`MemoryService.neutralize`)
        return (p + d).map { $0.clamped(clean: { StateStore.clean(MemoryService.neutralize($0), $1) }) }
    }

    /// The body's first non-empty line, whitespace folded; nil when the body has none. `MemoryRef.clamped` caps it.
    static func bodyLine(_ body: String) -> String? {
        body.split(separator: "\n").lazy.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.first { !$0.isEmpty }
    }
}

extension MemoryService {
    /// The active, verified pitfalls and decisions of `cwd`'s repo visible to `paddock`, ranked for `focus`: pitfalls by
    /// `ChecklistRanking.pick` (relevance, then hits; another platform's dropped), decisions only when relevant.
    func packetMemories(cwd: String, paddock: String?, focus: String) async -> [MemoryRef] {
        let s = await repo(for: cwd), prov = provenance
        let tiers = await lifecycle.all()
        // trust: the hook's push rule (`MemoryRecall.pushes`: a pitfall must have earned its tier or be the owner's), or pinned;
        // a pitfall an agent saved moments ago does not steer a loop's tasks (context hardening, task 3)
        @Sendable func trusted(_ r: MemoryRecord) -> Bool {
            r.pinned || MemoryRecall.pushes(r, tier: tiers[r.id]?.tier, ownerDeclared: prov.trustedEntry(r)?.origin == MemoryRecall.ownerOrigin)
        }
        // owner decision: a still-provisional pitfall that was really used and is not contested also enters, marked provisional.
        // Use = a recorded `usefulUses` key (a user's next prompt, a loop's 1st-try pass, `flag --useful`: what `LifecycleRules`
        // counts). Not `hits` (the class recurrence count: the curator sets 1 on a new class) nor search/get (`noteGet` counts no use).
        @Sendable func usedProvisional(_ r: MemoryRecord) -> Bool {
            // contested: a live contest, or an open wrong/outdated flag (`LifecycleRules.tier`'s own reading of it)
            r.kind == .pitfall && tiers[r.id]?.usefulUses.isEmpty == false && tiers[r.id]?.contestedNow != true
                && tiers[r.id]?.flags.contains(where: { $0.verdict != .useful }) != true
        }
        let recs = (try? await s.run { m in
            m.store.all().records.filter { [.pitfall, .decision].contains($0.kind) && $0.status == .active && $0.enforcedBy == nil
                && Self.visible($0, paddock: paddock, lot: m.lotId) && prov.isVerified($0) && (trusted($0) || usedProvisional($0)) }
        }) ?? []
        guard !recs.isEmpty else { return [] }
        let terms = Self.significantTerms(focus).joined(separator: " ")
        var relevance: [UUID: Double] = [:]
        if !terms.isEmpty {
            let vector = await embed(focus, wait: Self.promptEmbedWait)
            let found = (try? await s.run { m in (m.index()?.candidates(terms, vector: vector, limit: 50, kinds: [.pitfall, .decision]) ?? []).filter { m.present($0.record) } }) ?? []
            for h in MemoryIndex.rank(found, lang: vector?.lang) { relevance[h.record.id] = h.score }
        }
        let factors = await scores.all(), now = Date()
        func rank(_ r: MemoryRecord) -> Double {
            Double(r.hits ?? 0) * pow(0.5, Swift.max(0, now.timeIntervalSince(r.updatedAt)) / MemoryIndex.halfLife) * (factors[r.id] ?? 1)
        }
        let pitfalls = ChecklistRanking.pick(recs.filter { $0.kind == .pitfall }, relevance: relevance, focus: focus,
                                             max: PacketMemories.maxPitfalls, hitRank: rank)
        let top = relevance.values.max() ?? 0
        let decisions = recs.filter { $0.kind == .decision && top > 0 && (relevance[$0.id] ?? 0) >= top * ChecklistRanking.minRelative }
            .sorted { (relevance[$0.id] ?? 0, $0.updatedAt) > (relevance[$1.id] ?? 0, $1.updatedAt) }
        return PacketMemories.refs(pitfalls: pitfalls, decisions: decisions, provisional: Set(pitfalls.filter { !trusted($0) }.map(\.id)))
    }
}
