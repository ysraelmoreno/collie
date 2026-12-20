import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Acceptance of the memory engine (spec 2026-12-11-memory-engine-design.md §7), written before it, through the daemon's
/// commands only. The loop's tasks must make these pass and must not edit this file.
private struct Rig {
    var d: Daemon, p: Paths, repo: URL, terminal: String, token: String

    func engine(_ action: String, _ args: [String: JSONValue] = [:]) async throws -> [String: JSONValue] {
        var a = args; a["action"] = .string(action); a["cwd"] = .string(repo.path)
        let r = try await send(p, Request(id: "e", token: d.adminToken, command: "memory.engine", args: a), timeoutSeconds: 60)
        guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(action): \(r.error?.message ?? "no object")") }
        return o
    }

    @discardableResult
    func save(_ kind: String, _ subject: String, _ title: String, body: String = "", path: String? = nil) async throws -> String {
        var a: [String: JSONValue] = ["kind": .string(kind), "subject": .string(subject), "title": .string(title), "body": .string(body)]
        if let path { a["path"] = .string(path) }
        let r = try await send(p, Request(id: "s", terminalId: terminal, token: token, command: "memory.save", args: a), timeoutSeconds: 60)
        guard r.ok else { throw ProtocolError(code: .internal, message: "save: \(r.error?.message ?? "")") }
        let list = try await send(p, Request(id: "l", terminalId: terminal, token: token, command: "memory.list"), timeoutSeconds: 60)
        let found = Self.ids(in: list.result, titled: title)
        return try #require(found, "saved memory not listed: \(title)")
    }

    /// The `id` of the object whose `title` is `title`, anywhere in the reply.
    private static func ids(in value: JSONValue?, titled title: String) -> String? {
        switch value {
        case .object(let o):
            if case .string(let t)? = o["title"], t == title, case .string(let id)? = o["id"] { return id.lowercased() }
            for v in o.values { if let id = ids(in: v, titled: title) { return id } }
        case .array(let a):
            for v in a { if let id = ids(in: v, titled: title) { return id } }
        default: break
        }
        return nil
    }

    func recall(_ moment: String, _ text: String, path: String? = nil) async throws -> [String] {
        var a: [String: JSONValue] = ["moment": .string(moment), "text": .string(text)]
        if let path { a["path"] = .string(path) }
        _ = try await engine("sync")
        guard case .array(let ids)? = try await engine("recall", a)["ids"] else { throw ProtocolError(code: .internal, message: "no ids") }
        return ids.compactMap { if case .string(let s) = $0 { s.lowercased() } else { nil } }
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try FileManager.default.createDirectory(at: repo.appendingPathComponent("Sources"), withIntermediateDirectories: true)
    try "let queue = 1\n".write(to: repo.appendingPathComponent("Sources/Queue.swift"), atomically: true, encoding: .utf8)
    try await withDaemon { d, p in
        let r = try await send(p, Request(id: "a", token: d.adminToken, command: "admin.spawn",
            args: ["name": .string("E"), "preset": .string("shell"), "cwd": .string(repo.path)]))
        guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
        try await body(Rig(d: d, p: p, repo: repo, terminal: id, token: try await tokenOf(d, id)))
    }
}

private func int(_ v: JSONValue?) -> Int {
    guard let v, let data = try? JSONEncoder().encode(v), let n = try? JSONDecoder().decode(Int.self, from: data) else { return -1 }
    return n
}

@Suite(.serialized, .memoryPT) struct MemoryEngineStoreTests {
    @Test func syncBuildsNodesAndEdgesTwiceTheSame() async throws {
        try await withRig { rig in
            let old = try await rig.save("decision", "fila", "A fila usa Sources/Queue.swift")
            try await rig.save("pitfall", "fila cheia", "Fila cheia trava o envio", body: "ver \(old.prefix(8)) e Sources/Queue.swift")
            let first = try await rig.engine("sync"), second = try await rig.engine("sync")
            #expect(int(first["memories"]) == 2 && int(first["edges"]) >= 3, "\(first)")
            #expect(first == second, "\(first) \(second)")
        }
    }

    @Test func linksNameFileAndCitation() async throws {
        try await withRig { rig in
            let a = try await rig.save("decision", "fila", "A fila usa Sources/Queue.swift")
            let b = try await rig.save("pitfall", "fila cheia", "Fila cheia trava o envio", body: "ver \(a.prefix(8))")
            _ = try await rig.engine("sync")
            let la = "\(try await rig.engine("links", ["id": .string(a)]))".lowercased()
            let lb = "\(try await rig.engine("links", ["id": .string(b)]))".lowercased()
            #expect(la.contains("about-file") && la.contains("queue.swift"), "\(la)")
            #expect(lb.contains("cites") && lb.contains(a), "\(lb)")
        }
    }

    @Test func engineIsAdminOnly() async throws {
        try await withRig { rig in
            let r = try await send(rig.p, Request(id: "x", terminalId: rig.terminal, token: rig.token, command: "memory.engine",
                                                  args: ["action": .string("mode"), "mode": .string("on")]))
            #expect(!r.ok && r.error?.code == .unauthorized, "\(r)")
        }
    }
}

@Suite(.serialized, .memoryPT) struct MemoryEngineRecallTests {
    @Test func startBringsTheMatchingMemoryOnly() async throws {
        try await withRig { rig in
            let wanted = try await rig.save("decision", "banco", "Usar Postgres para a fila de pagamentos")
            let other = try await rig.save("decision", "release", "O check de CI roda antes da reunião de release")
            let ids = try await rig.recall("start", "qual banco usar na fila de pagamentos?")
            #expect(ids.first == wanted && !ids.contains(other), "\(ids)")
        }
    }

    @Test func oneWordInCommonBringsNothing() async throws {
        try await withRig { rig in
            try await rig.save("decision", "release", "O check de CI roda antes da reunião de release")
            #expect(try await rig.recall("start", "escreve um convite de reunião para o almoço") == [])
        }
    }

    @Test func editBringsTheFilesMemoryWithNoWordInCommon() async throws {
        try await withRig { rig in
            let wanted = try await rig.save("pitfall", "envio", "Nunca bloquear o envio", body: "vale em Sources/Queue.swift")
            let ids = try await rig.recall("edit", "", path: "Sources/Queue.swift")
            #expect(ids == [wanted], "\(ids)")
        }
    }

    @Test func failureBringsThePitfall() async throws {
        try await withRig { rig in
            let wanted = try await rig.save("pitfall", "sigpipe", "head fecha o pipe e o sort morre com Broken pipe")
            let ids = try await rig.recall("failure", "sort: write failed: Broken pipe (exit 2)")
            #expect(ids.first == wanted, "\(ids)")
        }
    }

    @Test func queryHopsOneLink() async throws {
        try await withRig { rig in
            let a = try await rig.save("decision", "fila", "Pagamentos entram por fila no Postgres")
            // active recall Task 8: a neighbour needs one word of the request of its own (the link is the other)
            let b = try await rig.save("pitfall", "retentativa", "Retentativa de pagamento duplica o débito", body: "ligada a \(a.prefix(8))")
            let ids = try await rig.recall("query", "fila de pagamentos no Postgres")
            #expect(ids.first == a && ids.contains(b), "\(ids)")
        }
    }
}

@Suite(.serialized, .memoryPT) struct MemoryEngineLifecycleTests {
    private func state(_ rig: Rig, _ id: String) async throws -> (String, Bool) {
        let o = try await rig.engine("state", ["id": .string(id)])
        guard case .string(let s)? = o["state"], case .bool(let proposal)? = o["proposal"] else { throw ProtocolError(code: .internal, message: "\(o)") }
        return (s, proposal)
    }

    /// A code fact is settled by Collie; the user's decision on the same missing file is only proposed.
    @Test func weightDecidesWhoActs() async throws {
        try await withRig { rig in
            let fact = try await rig.save("pitfall", "fila", "Queue.swift trava sob carga", body: "em Sources/Queue.swift")
            let choice = try await rig.save("decision", "fila nome", "A fila mora em Sources/Queue.swift")
            _ = try await rig.engine("sync")
            let before = try await state(rig, fact)
            #expect(before.0 == "new" && !before.1, "\(before)")
            try FileManager.default.removeItem(at: rig.repo.appendingPathComponent("Sources/Queue.swift"))
            _ = try await rig.engine("tick")
            let (f, c) = (try await state(rig, fact), try await state(rig, choice))
            #expect(f.0 == "retired" && !f.1, "\(f)")
            #expect(c.0 == "suspect" && c.1, "\(c)")
            #expect(try await rig.recall("start", "fila trava sob carga").contains(fact) == false)
        }
    }

    /// Nothing the engine decides touches the memory files while it runs in shadow.
    @Test func tickKeepsTheFiles() async throws {
        try await withRig { rig in
            try await rig.save("pitfall", "fila", "Queue.swift trava sob carga", body: "em Sources/Queue.swift")
            func files() throws -> [String: Data] {
                var out: [String: Data] = [:]
                for case let u as URL in FileManager.default.enumerator(at: rig.repo.appendingPathComponent(".collie"), includingPropertiesForKeys: nil) ?? .init()
                where u.pathExtension == "md" { out[u.lastPathComponent] = try Data(contentsOf: u) }
                return out
            }
            let before = try files()
            _ = try await rig.engine("sync")
            try FileManager.default.removeItem(at: rig.repo.appendingPathComponent("Sources/Queue.swift"))
            _ = try await rig.engine("tick")
            #expect(try files() == before && !before.isEmpty)
        }
    }
}

@Suite(.serialized, .memoryPT) struct MemoryEngineModeTests {
    private func prompt(_ rig: Rig, _ text: String) async throws -> String {
        let env = ["COLLIE_SOCKET": rig.p.socket.path, "COLLIE_TERMINAL_ID": rig.terminal, "COLLIE_TOKEN": rig.token]
        return await MemoryHookClient.output(event: .userPromptSubmit, prompt: text, env: env) ?? ""
    }

    @Test func offIsTheDefaultAndModeSticks() async throws {
        try await withRig { rig in
            #expect(try await rig.engine("status")["mode"] == .string("off"))
            _ = try await rig.engine("mode", ["mode": .string("shadow")])
            #expect(try await rig.engine("status")["mode"] == .string("shadow"))
        }
    }

    /// `on`: the new engine decides (one word in common brings nothing); `shadow`: the agent gets what it gets today.
    @Test func onlyOnChangesWhatTheAgentGets() async throws {
        try await withRig { rig in
            try await rig.save("decision", "release", "O check de CI roda antes da reunião de release")
            _ = try await rig.engine("sync")
            let text = "escreve um convite de reunião para o almoço"
            #expect(try await prompt(rig, text).contains("reunião de release"))
        }
        try await withRig { rig in
            try await rig.save("decision", "release", "O check de CI roda antes da reunião de release")
            _ = try await rig.engine("sync")
            _ = try await rig.engine("mode", ["mode": .string("on")])
            #expect(try await !prompt(rig, "escreve um convite de reunião para o almoço").contains("reunião de release"))
        }
    }
}
