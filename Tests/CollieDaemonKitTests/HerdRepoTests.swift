import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}
private func obj(_ r: Response) -> [String: JSONValue] { if case .object(let o)? = r.result { o } else { [:] } }

private func repoDir(_ files: [String: String]) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-repo-\(UUID().uuidString)")
    let herds = dir.appendingPathComponent(".collie/herds")
    try FileManager.default.createDirectory(at: herds, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    for (name, text) in files { try Data(text.utf8).write(to: herds.appendingPathComponent(name)) }
    return dir
}
private func yaml(_ name: String) -> String { "name: \(name)\nterminals:\n  a: {agent: shell}\n" }
private func sources(_ r: Response) -> [String] {
    guard case .array(let a)? = r.result else { return [] }
    return a.compactMap { v -> String? in
        guard case .object(let o) = v, case .string(let id)? = o["id"], case .string(let s)? = o["source"], s != "factory" else { return nil }
        return "\(id):\(s)"
    }.sorted()
}
private let home = URL(fileURLWithPath: NSHomeDirectory())

@Suite(.serialized, .daemonPt) struct HerdRepoTests {
    @Test func repoHerdsAreListed() async throws {
        let dir = try repoDir(["Um Time.yaml": yaml("Time"), "quebrado.yml": "name: [", "leia.md": yaml("Nao")])
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = await HerdStore.repo(root: dir, home: home)
        #expect(found.herds.map(\.id) == ["um-time"])
        #expect(found.warnings.count == 1 && found.warnings.first?.contains("quebrado.yml") == true, "\(found.warnings)")
        #expect(await HerdStore.repo(root: dir, home: dir).herds.isEmpty)
        try await withDaemon { d, p in
            let r = try await admin(d, p, "herd.list", ["cwd": .string(dir.appendingPathComponent(".collie").path)])
            #expect(sources(r) == ["um-time:repo"], "\(r)")
            #expect(sources(try await admin(d, p, "herd.list")).isEmpty)
        }
    }

    @Test func collidingIdsAreAllListed() async throws {
        let long = String(repeating: "a", count: 30)
        let dir = try repoDir(["time.json": "{\"name\": \"Json\", \"terminals\": {\"a\": {\"agent\": \"shell\"}}}", "Time!.yml": yaml("Yml"),
                               "time.yaml": yaml("Yaml"), "time-2.yaml": yaml("Dois"), "\(long)-um.yaml": yaml("Um"), "\(long)-outro.yaml": yaml("Outro")])
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = await HerdStore.repo(root: dir, home: home)
        let byId = Dictionary(found.herds.map { ($0.id, $0.doc.name) }) { a, _ in a }
        #expect(byId == ["time": "Yaml", "time-2": "Dois", "time-3": "Yml", "time-4": "Json", "\(long)-um": "Um", "\(long)-outro": "Outro"])
        #expect(found.herds.count == 6 && found.warnings.isEmpty, "\(found.warnings)")
    }

    @Test func worktreeIsReadNotTheMainCheckout() async throws {
        let dir = try repoDir(["principal.yaml": yaml("Principal")]); defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default, tree = dir.appendingPathComponent(".collie/paddocks/wt")
        try fm.createDirectory(at: tree.appendingPathComponent(".collie/herds"), withIntermediateDirectories: true)
        try Data("gitdir: \(dir.path)/.git/worktrees/wt\n".utf8).write(to: tree.appendingPathComponent(".git"))
        try Data(yaml("Da worktree").utf8).write(to: tree.appendingPathComponent(".collie/herds/worktree.yaml"))
        try await withDaemon { d, p in
            let r = try await admin(d, p, "herd.list", ["cwd": .string(tree.path)])
            #expect(sources(r) == ["worktree:repo"], "\(r)")
        }
    }

    @Test func shepherdListsItsOwnProject() async throws {
        let dir = try repoDir(["time.yaml": yaml("Time")]); defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default, sub = dir.appendingPathComponent("sub")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try await withDaemon { d, p in
            let spawned = try await admin(d, p, "admin.spawn", ["name": .string("M"), "preset": .string("shell"), "cwd": .string(sub.path), "shepherd": .bool(true)])
            guard case .string(let id)? = obj(spawned)["id"] else { Issue.record("\(spawned)"); return }
            let list = Request(id: "t", terminalId: id, token: try await tokenOf(d, id), command: "herd.list")
            let before = try await send(p, list)
            #expect(sources(before) == ["time:repo"], "\(before)")
            try fm.createDirectory(at: sub.appendingPathComponent(".git"), withIntermediateDirectories: true)
            try fm.createDirectory(at: sub.appendingPathComponent(".collie/herds"), withIntermediateDirectories: true)
            try Data(yaml("Plantado").utf8).write(to: sub.appendingPathComponent(".collie/herds/plantado.yaml"))
            let after = try await send(p, list)
            #expect(sources(after) == ["time:repo"], "\(after)")
        }
    }

    @Test func listSaysWhatItSkipped() async throws {
        let dir = try repoDir(["time.yaml": yaml("Time"), "que\u{202E}brado.yml": "name: ["])
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            let cwd = JSONValue.string(dir.path)
            guard case .array = try await admin(d, p, "herd.list", ["cwd": cwd]).result else { Issue.record("shape changed"); return }
            let r = try await admin(d, p, "herd.list", ["cwd": cwd, "warnings": .bool(true)])
            guard case .array(let items)? = obj(r)["items"], case .array(let w)? = obj(r)["warnings"], case .string(let note)? = w.first else { Issue.record("\(r)"); return }
            #expect(sources(Response(v: 1, id: "a", ok: true, result: .array(items), error: nil)) == ["time:repo"])
            #expect(w.count == 1 && note.contains("brado.yml") && !note.unicodeScalars.contains("\u{202E}"), "\(note)")
            let spawned = try await admin(d, p, "admin.spawn", ["name": .string("M"), "preset": .string("shell"), "cwd": .string("/tmp"), "shepherd": .bool(true)])
            guard case .string(let id)? = obj(spawned)["id"] else { Issue.record("\(spawned)"); return }
            let other = try await send(p, Request(id: "t", terminalId: id, token: try await tokenOf(d, id), command: "herd.list", args: ["cwd": cwd, "warnings": .bool(true)]))
            #expect(obj(other)["warnings"] == .array([]), "\(other)")
        }
    }

    @Test func repoIdDoesNotReplaceSaved() async throws {
        let dir = try repoDir(["time.yaml": yaml("Do repo")]); defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            #expect(try await admin(d, p, "herd.import", ["text": .string(yaml("Time"))]).ok)
            let cwd = JSONValue.string(dir.path), repo = JSONValue.string("repo")
            #expect(sources(try await admin(d, p, "herd.list", ["cwd": cwd])) == ["time:repo", "time:saved"])
            #expect(obj(try await admin(d, p, "herd.get", ["id": .string("time"), "cwd": cwd]))["name"] == .string("Time"))
            let r = try await admin(d, p, "herd.get", ["id": .string("time"), "cwd": cwd, "source": repo])
            #expect(obj(r)["name"] == .string("Do repo") && obj(r)["builtIn"] == .bool(false), "\(r)")
            #expect(try await admin(d, p, "herd.get", ["id": .string("time"), "source": repo]).error?.code == .invalidArgs)
            #expect(try await admin(d, p, "herd.get", ["id": .string("outro"), "cwd": cwd, "source": repo]).error?.code == .notFound)
            #expect(try await admin(d, p, "herd.get", ["id": .string("time"), "source": .string("x")]).error?.code == .invalidArgs)
        }
    }

    @Test func repoLinkOutsideIgnored() async throws {
        let dir = try repoDir([:]), out = try repoDir(["fora.yaml": yaml("Fora")])
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: out) }
        let fm = FileManager.default, herds = dir.appendingPathComponent(".collie/herds")
        let target = out.appendingPathComponent(".collie/herds/fora.yaml")
        try fm.createSymbolicLink(at: herds.appendingPathComponent("atalho.yaml"), withDestinationURL: target)
        try fm.linkItem(at: target, to: herds.appendingPathComponent("duro.yaml"))
        #expect(await HerdStore.repo(root: dir, home: home).herds.isEmpty)
        try fm.removeItem(at: herds)
        try fm.createSymbolicLink(at: herds, withDestinationURL: out.appendingPathComponent(".collie/herds"))
        #expect(await HerdStore.repo(root: dir, home: home).herds.isEmpty)
    }

    @Test func shepherdListsButCannotApplyRepo() async throws {
        let dir = try repoDir(["time.yaml": yaml("Time")]); defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            let spawned = try await admin(d, p, "admin.spawn", ["name": .string("M"), "preset": .string("shell"), "cwd": .string(dir.path), "shepherd": .bool(true)])
            guard case .string(let id)? = obj(spawned)["id"] else { Issue.record("\(spawned)"); return }
            let token = try await tokenOf(d, id)
            func asShepherd(_ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
                try await send(p, Request(id: "t", terminalId: id, token: token, command: cmd, args: args), timeoutSeconds: 60)
            }
            #expect(sources(try await asShepherd("herd.list", ["cwd": .string("/tmp")])) == ["time:repo"])
            let args: [String: JSONValue] = ["id": .string("time"), "source": .string("repo")]
            #expect(try await asShepherd("herd.get", args).error?.code == .unauthorized)
            let r = try await asShepherd("herd.apply", args.merging(["name": .string("x")]) { a, _ in a })
            #expect(r.error?.code == .unauthorized, "\(r)")
        }
    }
}
