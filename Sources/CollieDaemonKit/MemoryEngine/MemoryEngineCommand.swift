import Foundation
import CollieCore
import CollieProtocol

extension RepoMemory {
    /// Queue only: this store's graph, beside its index; the cache dir is out of git before the file exists.
    func graph() throws -> MemoryGraph {
        try excludeCache()
        return try MemoryGraph(file: dbFile.deletingLastPathComponent().appendingPathComponent(MemoryGraph.fileName),
                               privateDir: lotId != nil)
    }
}

/// `memory.engine`: admin only, except the `report` action (counts, rates and latencies, no memory text or ids), which a terminal
/// may run; `memoryCommand` checks it.
extension CommandRouter {
    func memoryEngine(_ r: Request) async throws -> JSONValue {
        let cwd = str(r, "cwd") ?? r.cwd ?? memory.global.path
        let project = await memory.repo(for: cwd)
        let stores = await engineStores(cwd: cwd, project: project)
        let root = project.root, repo = root?.path ?? ""

        switch try need(r, "action") {
        case "mode":
            var settings = CollieSettings.load(config.paths.root)
            if let v = str(r, "mode") {
                guard let m = MemoryEngineMode(rawValue: v) else { throw ProtocolError(code: .invalidArgs, message: "mode must be off|shadow|on") }
                settings.memoryEngine = m.rawValue
                do { try settings.save(config.paths.root) } catch { throw ProtocolError(code: .internal, message: "preferences.json: \(error)") }
            }
            return .object(["mode": .string(settings.memoryEngineMode.rawValue)])

        case "status":
            var memories = 0, edges = 0, memoryEdges = 0
            for s in stores {
                let n = try await s.run { m in m.exists ? try m.graph().counts(repo: repo) : (memories: 0, edges: 0, memoryEdges: 0) }
                memories += n.memories
                edges += n.edges
                memoryEdges += n.memoryEdges
            }
            return .object(["mode": .string(CollieSettings.load(config.paths.root).memoryEngineMode.rawValue),
                            "memories": .number(Double(memories)), "edges": .number(Double(edges)),
                            "memoryEdges": .number(Double(memoryEdges))])

        case "sync":
            // first pass: only the ids a citation may resolve to
            var read: [RepoMemory] = [], ids: [String] = []
            for s in stores {
                // a lot that never saved a memory has no folder, and gets none here
                guard let found = try await s.run({ $0.exists ? $0.store.all().records.map { $0.id.uuidString.lowercased() } : nil }) else { continue }
                read.append(s)
                ids += found
            }
            let known = ids
            var edges = 0, memories = 0
            for s in read {
                // read and rebuild in one queue turn: a shared graph is never overwritten with an older snapshot
                let done = try await s.run { m in
                    let records = m.store.all().records
                    let found = records.reduce(into: Set<GraphEdge>()) { $0.formUnion(MemoryLinks.edges(of: $1, ids: known, root: root)) }
                    try m.graph().replace(records: records, edges: found, repo: repo)
                    return (memories: records.count, edges: found.count)
                }
                memories += done.memories
                edges += done.edges
            }
            return .object(["memories": .number(Double(memories)), "edges": .number(Double(edges))])

        case "links":
            guard let id = UUID(uuidString: try need(r, "id"))?.uuidString.lowercased() else {
                throw ProtocolError(code: .invalidArgs, message: "'id' must be a memory id")
            }
            var links: [JSONValue] = []
            for s in stores {
                let found = try await s.run { m in m.exists ? try m.graph().links(id, repo: repo) : [] }
                links += found.map { .object(["type": .string($0.type), "to": .string($0.to)]) }
            }
            return .object(["links": .array(links)])

        case "recall":
            let raw = try need(r, "moment")
            guard let moment = RecallMoment(rawValue: raw) else {
                throw ProtocolError(code: .invalidArgs, message: "unknown moment '\(raw)' (start|edit|failure|query)")
            }
            // the caller's paddock: given, or the paddock whose worktree the cwd is in (none: paddock memories stay out)
            let paddock = str(r, "paddock") ?? ws.paddocks.first { $0.path == repo }?.name
            let ids = await memory.recall(moment, text: str(r, "text") ?? "", path: str(r, "path"), cwd: cwd, paddock: paddock, stores: stores)
            return .object(["ids": .array(ids.map { .string($0) })])

        case "tick":
            var changed = 0
            for s in stores { changed += try await engineTick(s, root: root) }
            return .object(["changed": .number(Double(changed))])

        case "state":
            guard let id = UUID(uuidString: try need(r, "id")) else {
                throw ProtocolError(code: .invalidArgs, message: "'id' must be a memory id")
            }
            for s in stores {
                let found = try await s.run { m -> EngineVerdict? in
                    guard m.exists, m.store.all().records.contains(where: { $0.id == id }) else { return nil }
                    return try m.graph().state(id.uuidString.lowercased(), repo: repo) ?? EngineVerdict()
                }
                if let found { return .object(["state": .string(found.state.rawValue), "proposal": .bool(found.proposal)]) }
            }
            throw ProtocolError(code: .notFound, message: "no memory \(id.uuidString.lowercased())")

        case "report":
            // the shadow's live table from the event log (spec 2026-12-20 §12); `output` is what the terminal prints
            let now = Date()
            guard let since = MemoryEngineReport.window(str(r, "since"), now: now) else {
                throw ProtocolError(code: .invalidArgs, message: "since must be like 7d, 24h, 2w or an ISO 8601 date")
            }
            let report = MemoryEngineReport.compute(memory.events.read(since: since).filter { $0.at >= since && $0.at <= now })
            guard case .object(var out) = try isoJSON(report) else { throw ProtocolError(code: .internal, message: "report") }
            out["output"] = .string(report.text(english: L10n.current == .en))
            return .object(out)

        case let action:
            throw ProtocolError(code: .invalidArgs, message: "unknown action '\(action)' (status|mode|sync|links|recall|tick|state|report)")
        }
    }

    /// What is visible from `cwd`: its project, the global store and the lots with a member working there.
    private func engineStores(cwd: String, project: RepoMemory) async -> [RepoMemory] {
        var stores = project === memory.global ? [project] : [project, memory.global]
        for lot in ws.lots {
            for t in ws.terminals where lot.members.contains(t.id) {
                var there = t.cwd == cwd
                if !there, project !== memory.global { there = await memory.repo(for: t.cwd) === project }
                if there { stores.append(await memory.lotStore(lot.id)); break }
            }
        }
        return stores
    }
}
