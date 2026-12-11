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

/// `memory.engine` (admin only; `memoryCommand` checks it).
extension CommandRouter {
    func memoryEngine(_ r: Request) async throws -> JSONValue {
        let cwd = str(r, "cwd") ?? r.cwd ?? memory.global.path
        let project = await memory.repo(for: cwd)
        let stores = await engineStores(cwd: cwd, project: project)
        let root = project.root, repo = root?.path ?? ""

        switch try need(r, "action") {
        case "sync":
            var read: [(store: RepoMemory, records: [MemoryRecord])] = []
            for s in stores {
                // a lot that never saved a memory has no folder, and gets none here
                guard let records = try await s.run({ $0.exists ? $0.store.all().records : nil }) else { continue }
                read.append((s, records))
            }
            let ids = read.flatMap(\.records).map { $0.id.uuidString.lowercased() }
            var edges = 0
            for (s, records) in read {
                edges += try await s.run { m in
                    let found = records.reduce(into: Set<GraphEdge>()) { $0.formUnion(MemoryLinks.edges(of: $1, ids: ids, root: root)) }
                    try m.graph().replace(records: records, edges: found, repo: repo)
                    return found.count
                }
            }
            return .object(["memories": .number(Double(ids.count)), "edges": .number(Double(edges))])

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

        case let action:
            throw ProtocolError(code: .invalidArgs, message: "unknown action '\(action)' (sync|links)")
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
