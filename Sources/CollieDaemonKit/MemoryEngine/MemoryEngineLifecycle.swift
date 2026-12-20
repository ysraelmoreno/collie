import Foundation
import CollieCore
import CollieProtocol

/// Where a memory stands in the engine (spec memory-engine §5). Kept in the graph, never in the memory files.
enum MemoryEngineState: String, Sendable { case new, proven, suspect, retired }

struct EngineVerdict: Equatable, Sendable {
    var state = MemoryEngineState.new
    /// A rule or a decision of the user: the engine only proposes.
    var proposal = false
    var reason = ""
}

enum EngineLifecycle {
    /// A code fact (`map`, `pitfall` the user neither pinned nor edited) is the engine's to settle; the rest is only proposed.
    static func codeFact(_ r: MemoryRecord) -> Bool { (r.kind == .map || r.kind == .pitfall) && !r.pinned && !r.reviewed }

    /// `files`: how many files the memory still cites and was ever linked to; `gone`: those of them that left the disk
    /// (all gone retires, some gone is only doubt). `doubts`: failed claims, drift, an open contest. `used`: usage evidence.
    static func verdict(codeFact: Bool, files: Int, gone: [String], doubts: [String], used: Bool) -> EngineVerdict {
        let why = (gone.map { "pathMissing \($0)" } + doubts).joined(separator: ", ")
        if codeFact, !gone.isEmpty, gone.count == files { return EngineVerdict(state: .retired, reason: why) }
        if !why.isEmpty { return EngineVerdict(state: .suspect, proposal: !codeFact, reason: why) }
        return codeFact && used ? EngineVerdict(state: .proven, reason: "usage evidence") : EngineVerdict()
    }
}

extension CommandRouter {
    /// One lifecycle turn over `store`, its files resolved in `root` (nil: no file is judged). Writes only the graph.
    /// Claim checks run only for the store of `root` itself: a global or lot memory's branches and SHAs belong to no repo.
    /// Returns how many memories changed state.
    func engineTick(_ store: RepoMemory, root: URL?) async throws -> Int {
        let repo = root?.path ?? ""
        let loaded = try await store.run { m -> (records: [MemoryRecord], seen: [String: [MemoryGraph.Seen]])? in
            guard m.exists else { return nil }
            let records = m.store.all().records
            let graph = try m.graph()
            if let root {
                for r in records {
                    for p in MemoryLinks.files(of: r, root: root) { try graph.see(r.id.uuidString.lowercased(), p, repo: repo) }
                }
            }
            return (records, try graph.seen(repo: repo))
        }
        guard let loaded else { return 0 }
        let facts = root.map { config.gitFacts($0) }
        let head = await facts?.head()
        let own = store.lotId == nil && root != nil && store.root?.path == repo
        let entries = await memory.lifecycle.all(), now = Date()

        var verdicts: [String: EngineVerdict] = [:], anchors: [(id: String, seen: MemoryGraph.Seen)] = []
        for r in loaded.records where r.status == .active {
            let id = r.id.uuidString.lowercased(), hash = LifecycleRules.textHash(r)
            let cited = MemoryLinks.cited(by: r)
            let linked = (loaded.seen[id] ?? []).filter { cited.contains($0.path) }
            var gone: [String] = [], doubts: [String] = []
            for f in linked {
                guard let facts else { break }
                guard facts.pathExists(f.path) else { gone.append(f.path); continue }
                guard let head else { continue }
                let anchorHere = (id, MemoryGraph.Seen(path: f.path, anchor: head, hash: hash))
                // first look, or another text: it matches the code as of now
                guard !f.anchor.isEmpty, f.hash == hash else { anchors.append(anchorHere); continue }
                guard f.anchor != head else { continue }
                // ponytail: one diff per linked file once HEAD moves; group by anchor as `mapDriftPass` does if it gets slow
                switch await facts.changes(from: f.anchor, to: head, paths: [f.path]) {
                case .unknown: break
                case .anchorGone: anchors.append(anchorHere)
                case .changes(let all):
                    guard let p = MapDrift.norm(f.path), let c = all[p], let x = await facts.extent(p), MapDrift.exceeds(c, x) else { break }
                    // not in the anchor's tree: nothing it could have drifted from
                    switch await facts.existed(at: f.anchor, p) {
                    case true?: doubts.append(MapDrift.reasonPrefix + MapDrift.detail(p, c, x, anchor: f.anchor))
                    case false?: anchors.append(anchorHere)
                    case nil: break
                    }
                }
            }
            if own, let facts {
                doubts += await ClaimChecks.check(r, facts: facts, knownIds: loaded.records.map(\.id)).map { "\($0.kind.rawValue) \($0.detail)" }
            }
            let entry = entries[r.id].map { LifecycleRules.effective($0, r) }
            if entry?.contestedNow == true { doubts.append("contested") }
            verdicts[id] = EngineLifecycle.verdict(codeFact: EngineLifecycle.codeFact(r), files: linked.count, gone: gone,
                                                   doubts: doubts, used: entry.map { LifecycleRules.tier(for: $0, now: now) != .provisional } ?? false)
        }

        let (found, moved) = (verdicts, anchors)
        return try await store.run { m in
            let graph = try m.graph()
            for a in moved { try graph.anchor(a.id, a.seen, repo: repo) }
            var changed = 0
            for (id, v) in found where try graph.setState(id, v, repo: repo) { changed += 1 }
            return changed
        }
    }
}
