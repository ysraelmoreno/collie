import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}
private func obj(_ r: Response) -> [String: JSONValue] { if case .object(let o)? = r.result { o } else { [:] } }
private func ids(_ r: Response) -> [String] {
    guard case .array(let a)? = r.result else { return [] }
    return a.compactMap { if case .object(let o) = $0, case .string(let id)? = o["id"] { id } else { nil } }.sorted()
}
private func project(_ files: [String: String] = [:]) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-fabcmd-\(UUID().uuidString)")
    let folder = dir.appendingPathComponent(".collie/factories")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    for (name, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
    return dir
}
private func flow(_ name: String, spec: String = "faca") -> String { "name: \(name)\nsteps:\n  a:\n    agent: x\n    spec: \(spec)\n" }

private func spawn(_ d: Daemon, _ p: Paths, cwd: URL, shepherd: Bool) async throws -> (id: String, token: String) {
    let r = try await admin(d, p, "admin.spawn", ["name": .string(shepherd ? "M" : "W"), "preset": .string("shell"), "cwd": .string(cwd.path), "shepherd": .bool(shepherd)])
    guard case .string(let id)? = obj(r)["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
    return (id, try await tokenOf(d, id))
}
private func asTerminal(_ p: Paths, _ t: (id: String, token: String), _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "t", terminalId: t.id, token: t.token, command: cmd, args: args), timeoutSeconds: 60)
}

@Suite(.serialized, .daemonPt) struct FabCommandsTests {
    @Test func listaDoProjeto() async throws {
        let dir = try project(["um.yaml": flow("Um"), "dois.yml": flow("Dois"), "quebrado.yaml": "name: ["])
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            let cwd = JSONValue.string(dir.path)
            #expect(ids(try await admin(d, p, "fab.list", ["cwd": cwd])) == ["dois", "um"])
            #expect(ids(try await admin(d, p, "fab.list")).isEmpty)
            let r = try await admin(d, p, "fab.list", ["cwd": cwd, "warnings": .bool(true)])
            guard case .array(let w)? = obj(r)["warnings"], case .array(let items)? = obj(r)["items"] else { Issue.record("\(r)"); return }
            #expect(w.count == 1 && items.count == 2)
            guard case .object(let first) = items[0] else { Issue.record("\(items)"); return }
            #expect(first["name"] == .string("Dois") && first["continuous"] == .bool(false) && first["steps"] == .number(1)
                    && first["lanes"] == .number(0) && first["errors"] == .number(0) && first["running"] == .bool(false))
        }
    }

    @Test func getDevolveDocEIssues() async throws {
        let dir = try project(["um.yaml": flow("Um")])
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            let r = try await admin(d, p, "fab.get", ["id": .string("um"), "cwd": .string(dir.path)])
            let o = obj(r)
            #expect(r.ok && o["id"] == .string("um") && o["name"] == .string("Um") && o["text"] == .string(flow("Um")), "\(r)")
            guard case .object(let doc)? = o["doc"], case .array = o["issues"] else { Issue.record("\(r)"); return }
            #expect(doc["name"] == .string("Um"))
        }
    }

    @Test func idInexistenteNotFound() async throws {
        let dir = try project(["um.yaml": flow("Um")])
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            let r67 = try await admin(d, p, "fab.get", ["id": .string("nao"), "cwd": .string(dir.path)])
            #expect(r67.error?.code == .notFound)
            let r68 = try await admin(d, p, "fab.get", ["id": .string("um")])
            #expect(r68.error?.code == .invalidArgs)
        }
    }

    @Test func agenteNaoPastorRecusado() async throws {
        let dir = try project(["um.yaml": flow("Um")])
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            let worker = try await spawn(d, p, cwd: dir, shepherd: false)
            for cmd in ["fab.list", "fab.get"] {
                let r78 = try await asTerminal(p, worker, cmd, ["id": .string("um")])
                #expect(r78.error?.code == .notShepherd, "\(cmd)")
            }
        }
    }

    @Test func pastorSoLeOProprioProjeto() async throws {
        let dir = try project(["um.yaml": flow("Um")]), other = try project(["fora.yaml": flow("Fora")])
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: other) }
        try await withDaemon { d, p in
            let shepherd = try await spawn(d, p, cwd: dir, shepherd: true)
            #expect(ids(try await asTerminal(p, shepherd, "fab.list")) == ["um"])
            #expect(ids(try await asTerminal(p, shepherd, "fab.list", ["cwd": .string(other.path)])) == ["um"])
            let r90 = try await asTerminal(p, shepherd, "fab.get", ["id": .string("fora"), "cwd": .string(other.path)])
            #expect(r90.error?.code == .notFound)
            let r91 = try await asTerminal(p, shepherd, "fab.get", ["id": .string("um"), "cwd": .string(other.path)])
            #expect(r91.ok)
        }
    }

    // 72798c7e: the app lists a paddock's factories in `<paddock>/.collie/factories`; its Shepherd must read and write
    // there too, never the main repo's folder.
    @Test func pastorDeCercadoUsaAPastaDoCercado() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try await withDaemon { d, p in
            let boss = try await spawn(d, p, cwd: repo, shepherd: true)
            let created = try await asTerminal(p, boss, "paddock.create", ["name": .string("feat")])
            #expect(created.ok, "\(created)")
            let paddock = repo.appendingPathComponent(".collie/paddocks/feat")
            let r = try await admin(d, p, "admin.spawn", ["name": .string("S"), "preset": .string("shell"), "paddock": .string("feat"), "shepherd": .bool(true)])
            guard case .string(let sid)? = obj(r)["id"] else { Issue.record("\(r)"); return }
            let inPaddock = (id: sid, token: try await tokenOf(d, sid))

            // the app saves into the paddock's folder (its cwd), as it lists it
            let args: [String: JSONValue] = ["id": .string("novo"), "text": .string(flow("Novo")), "cwd": .string(paddock.path)]
            #expect(try await admin(d, p, "fab.save", args).ok)
            let fm = FileManager.default
            #expect(fm.fileExists(atPath: paddock.appendingPathComponent(".collie/factories/novo.yaml").path))
            #expect(!fm.fileExists(atPath: repo.appendingPathComponent(".collie/factories/novo.yaml").path))

            // its Shepherd lists and reads that one
            #expect(ids(try await asTerminal(p, inPaddock, "fab.list")) == ["novo"])
            #expect(try await asTerminal(p, inPaddock, "fab.get", ["id": .string("novo")]).ok)

            // a factory only in the main repo's folder is not the paddock Shepherd's
            try fm.createDirectory(at: repo.appendingPathComponent(".collie/factories"), withIntermediateDirectories: true)
            try Data(flow("Raiz").utf8).write(to: repo.appendingPathComponent(".collie/factories/raiz.yaml"))
            #expect(ids(try await asTerminal(p, inPaddock, "fab.list")) == ["novo"])
            let missing = try await asTerminal(p, inPaddock, "fab.get", ["id": .string("raiz")])
            #expect(missing.error?.code == .notFound, "\(missing)")
        }
    }

    @Test func segredoNoTextoLimpoParaPastor() async throws {
        let dir = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            let secret = d.adminToken
            try Data(flow("Seg", spec: "use \(secret) aqui").utf8).write(to: dir.appendingPathComponent(".collie/factories/seg.yaml"))
            let shepherd = try await spawn(d, p, cwd: dir, shepherd: true)
            let theirs = try await asTerminal(p, shepherd, "fab.get", ["id": .string("seg")])
            #expect(theirs.ok && !"\(theirs)".contains(secret), "o Pastor viu o segredo")
            let mine = try await admin(d, p, "fab.get", ["id": .string("seg"), "cwd": .string(dir.path)])
            #expect("\(mine)".contains(secret))
        }
    }

    @Test func saveEremoveSoDoApp() async throws {
        let dir = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            let shepherd = try await spawn(d, p, cwd: dir, shepherd: true)
            let args: [String: JSONValue] = ["id": .string("novo"), "text": .string(flow("Novo")), "cwd": .string(dir.path)]
            for cmd in ["fab.save", "fab.remove", "fab.check"] {
                let r116 = try await asTerminal(p, shepherd, cmd, args)
                #expect(r116.error?.code == .unauthorized, "\(cmd)")
            }
            #expect(ids(try await admin(d, p, "fab.list", ["cwd": .string(dir.path)])).isEmpty)
            let saved = try await admin(d, p, "fab.save", args)
            #expect(saved.ok && obj(saved)["id"] == .string("novo"), "\(saved)")
            #expect(ids(try await admin(d, p, "fab.list", ["cwd": .string(dir.path)])) == ["novo"])
            let r122 = try await admin(d, p, "fab.save", args)
            #expect(r122.error?.code == .conflict)
            let r123 = try await admin(d, p, "fab.save", args.merging(["replace": .bool(true)]) { a, _ in a })
            #expect(r123.ok)
            let r124 = try await admin(d, p, "fab.remove", ["id": .string("novo"), "cwd": .string(dir.path)])
            #expect(r124.ok)
            #expect(ids(try await admin(d, p, "fab.list", ["cwd": .string(dir.path)])).isEmpty)
            let r126 = try await admin(d, p, "fab.remove", ["id": .string("novo"), "cwd": .string(dir.path)])
            #expect(r126.error?.code == .notFound)
            let r127 = try await admin(d, p, "fab.save", ["id": .string("../x"), "text": .string(flow("X")), "cwd": .string(dir.path)])
            #expect(r127.error?.code == .invalidArgs)
        }
    }

    @Test func discoverSoDoAppPorFluxoOuProvedor() async throws {
        let folder = "name: Pasta\nsteps:\n  intake:\n    source:\n      provider: folder\n      query: inbox\n  a:\n    needs: [intake]\n    agent: x\n    spec: faca\n"
        let dir = try project(["pasta.yaml": folder, "um.yaml": flow("Um")])
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            let cwd = JSONValue.string(dir.path)
            let shepherd = try await spawn(d, p, cwd: dir, shepherd: true)
            let theirs = try await asTerminal(p, shepherd, "fab.discover", ["provider": .string("folder")])
            #expect(theirs.error?.code == .unauthorized)
            let byId = try await admin(d, p, "fab.discover", ["id": .string("pasta"), "cwd": cwd])
            #expect(byId.ok, "\(byId)")
            #expect(obj(byId)["statuses"] == .array(FolderSource.subfolders.map { .string($0) }))
            #expect(obj(byId)["tools"] == .array([]) && obj(byId)["suggested"] != nil && obj(byId)["fields"] != nil)
            let direct = try await admin(d, p, "fab.discover", ["provider": .string("folder"), "cwd": cwd])
            #expect(direct.ok && obj(direct)["statuses"] == obj(byId)["statuses"])
            let none = try await admin(d, p, "fab.discover", ["cwd": cwd])
            #expect(none.error?.code == .invalidArgs)
            let noSource = try await admin(d, p, "fab.discover", ["id": .string("um"), "cwd": cwd])
            #expect(noSource.error?.code == .invalidArgs)
            let missing = try await admin(d, p, "fab.discover", ["id": .string("nao"), "cwd": cwd])
            #expect(missing.error?.code == .notFound)
            let unknown = try await admin(d, p, "fab.discover", ["provider": .string("pombo"), "cwd": cwd])
            #expect(unknown.error?.code == .invalidArgs)
            let noCwd = try await admin(d, p, "fab.discover", ["provider": .string("folder")])
            #expect(noCwd.error?.code == .invalidArgs)
        }
    }

    @Test func checkNaoGrava() async throws {
        let dir = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            let r = try await admin(d, p, "fab.check", ["text": .string(flow("Novo")), "cwd": .string(dir.path)])
            guard case .object(let doc)? = obj(r)["doc"], case .array = obj(r)["issues"] else { Issue.record("\(r)"); return }
            #expect(doc["name"] == .string("Novo"))
            #expect(ids(try await admin(d, p, "fab.list", ["cwd": .string(dir.path)])).isEmpty)
            let contents = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(".collie/factories").path)
            #expect(contents.isEmpty)
            let r141 = try await admin(d, p, "fab.check", ["text": .string("name: [")])
            #expect(r141.error?.code == .invalidArgs)
        }
    }
}
