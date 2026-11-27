import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc9 (docs/superpowers/specs/harness3/hc9.md, N1 of rev-h3): a clone is a new git common dir with no repository base;
/// the paddock made on it takes its creator's base, never the clone's first read (a commit with no harness).

private let base = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" } ],
                               "protect": ["scripts/ci/**"] } } }
"""
private let advisory = base.replacingOccurrences(of: #""mode": "block""#, with: #""mode": "advisory""#)
private let bare = #"{ "version": 1, "smoke": "echo smoke" }"#

private func git(_ args: [String], _ dir: URL) async throws {
    let r = try await GitRunner.run(args, in: dir)
    #expect(r.status == 0, "git \(args): \(r.stderr)")
}
private func string(_ r: Response, _ k: String) -> String? { if case .object(let o)? = r.result, case .string(let s)? = o[k] { s } else { nil } }

private struct Rig {
    let repo: URL, d: Daemon, p: Paths
    func admin(_ command: String, _ args: [String: JSONValue]) async throws -> Response {
        try await send(p, Request(id: "a", token: d.adminToken, command: command, args: args), timeoutSeconds: 60)
    }
    func spawn(_ name: String, cwd: URL? = nil, paddock: String? = nil, shepherd: Bool = false) async throws -> (String, String) {
        var args: [String: JSONValue] = ["name": .string(name), "preset": .string("shell")]
        if let paddock { args["paddock"] = .string(paddock) } else { args["cwd"] = .string((cwd ?? repo).path) }
        if shepherd { args["shepherd"] = .bool(true) }
        let r = try await admin("admin.spawn", args)
        guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
        return (id, try await tokenOf(d, id))
    }
    func mode(_ t: (String, String)) async throws -> String? {
        string(try await send(p, Request(id: "e", terminalId: t.0, token: t.1, command: "harness.explain", args: ["command": .string("git push origin main")])), "mode")
    }
    /// What applies to terminal `t` (the hooks' read).
    func loaded(_ t: (String, String)) async throws -> HarnessHook.Loaded {
        let rec = try #require(await d.router.ws.terminals.first { $0.id.uuidString == t.0 })
        return await d.router.harnessLoaded(rec, root: try await d.router.projectRoot(of: rec))
            .loaded
    }
    /// `git clone` of the repository at `at` whose HEAD then has `text` (nil: no collie-work.json).
    func clone(_ at: URL, _ text: String? = nil) async throws {
        try await git(["clone", "-q", repo.path, at.path], repo)
        try await git(["config", "user.name", "T"], at)
        try await git(["config", "user.email", "t@t"], at)
        if let text { try await commit("collie-work.json", text, in: at) } else {
            try await git(["rm", "-q", "collie-work.json"], at)
            try await git(["commit", "-qm", "sem harness"], at)
        }
    }
    /// `paddock create name --folder folder` by Shepherd `s`.
    func create(_ name: String, folder: URL, by s: (String, String)) async throws {
        let c = try await send(p, Request(id: "c", terminalId: s.0, token: s.1, command: "paddock.create",
                                          args: ["name": .string(name), "folder": .string(folder.path)]), timeoutSeconds: 60)
        #expect(c.ok, "\(c)")
    }
    /// A folder paddock on `folder` created by `s`, seeded as `paddock.create` does (no project check: a folder outside it).
    func seedOutside(_ name: String, folder: URL, by s: (String, String)) async throws -> Paddock {
        let f = try PaddockManager.createFolder(name: name, folder: folder, createdBy: UUID(uuidString: s.0))
        await d.router.seedHarnessPin(f)
        return f
    }
    func pin(_ f: Paddock) -> HarnessPin.Pin? { HarnessPin.load(HarnessPin.file(f.id.uuidString, daemonRoot: p.root)) }
}

private func rig(_ text: String = base, _ body: (Rig) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try await commit("collie-work.json", text, in: repo)
    try await withDaemon { d, p in try await body(Rig(repo: repo, d: d, p: p)) }
}
private func outside() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("collie-clone-\(UUID().uuidString)").resolvingSymlinksInPath() }

@Suite struct HarnessCloneTests {
    @Test func aCloneInsideTheProjectTakesTheCreatorsDeny() async throws {
        try await rig { r in
            let s = try await r.spawn("S", shepherd: true)
            try await r.clone(r.repo.appendingPathComponent("sub"))
            try await r.create("c1", folder: r.repo.appendingPathComponent("sub"), by: s)
            #expect(try await r.mode(try await r.spawn("W", paddock: "c1")) == "block")
        }
    }

    @Test func aCloneInsideTheProjectTakesTheCreatorsProtect() async throws {
        try await rig { r in
            let s = try await r.spawn("S", shepherd: true)
            try await r.clone(r.repo.appendingPathComponent("sub"))
            try await r.create("c1", folder: r.repo.appendingPathComponent("sub"), by: s)
            let l = try await r.loaded(try await r.spawn("W", paddock: "c1"))
            #expect(l.config?.harness?.protect == ["scripts/ci/**"])
        }
    }

    @Test func theWarningSaysWhereTheBaseCameFrom() async throws {
        try await rig { r in
            let s = try await r.spawn("S", shepherd: true)
            try await r.clone(r.repo.appendingPathComponent("sub"))
            try await r.create("c1", folder: r.repo.appendingPathComponent("sub"), by: s)
            guard case .pinned(_, let w) = try await r.loaded(try await r.spawn("W", paddock: "c1")) else { Issue.record("sem pin"); return }
            #expect(w.contains("herdado de \(r.repo.lastPathComponent)"), "\(w)")
        }
    }

    @Test func aCloneOutsideTheProjectTakesTheCreatorsBase() async throws {
        try await rig { r in
            let s = try await r.spawn("S", shepherd: true)
            let out = outside()
            defer { try? FileManager.default.removeItem(at: out) }
            try await r.clone(out)
            let f = try await r.seedOutside("o1", folder: out, by: s)
            #expect(r.pin(f).map { String(decoding: $0.data, as: UTF8.self) } == base)
            let repo = try #require(await HarnessPin.repoFile(root: out, daemonRoot: r.p.root))
            #expect(HarnessPin.load(repo)?.data == Data(base.utf8))   // the clone's repository base too
        }
    }

    @Test func aCreatorWithNoHarnessLeavesNoBase() async throws {
        try await rig(bare) { r in
            let s = try await r.spawn("S", shepherd: true)
            let out = outside()
            defer { try? FileManager.default.removeItem(at: out) }
            try await r.clone(out)
            let f = try await r.seedOutside("o1", folder: out, by: s)
            #expect(r.pin(f) == nil)
            #expect(await HarnessPin.repoFile(root: out, daemonRoot: r.p.root).flatMap(HarnessPin.load) == nil)
        }
    }

    @Test func theAdminAsCreatorIsHc1s() async throws {
        try await rig { r in
            let sub = r.repo.appendingPathComponent("sub")
            try await r.clone(sub)
            #expect(try await r.admin("paddock.create", ["name": .string("c1"), "folder": .string(sub.path)]).ok)
            #expect(try await r.mode(try await r.spawn("W", paddock: "c1")) != "block")   // no creator: no base, as today
        }
    }

    @Test func twoSuccessiveClonesInheritFromTheSameCreator() async throws {
        try await rig { r in
            let s = try await r.spawn("S", shepherd: true)
            for n in ["a", "b"] {
                let sub = r.repo.appendingPathComponent("sub-\(n)")
                try await r.clone(sub)
                try await r.create("c\(n)", folder: sub, by: s)
                #expect(try await r.mode(try await r.spawn("W\(n)", paddock: "c\(n)")) == "block")
            }
        }
    }

    @Test func aLooserCommitInTheCloneDoesNotClearIt() async throws {
        try await rig { r in
            let s = try await r.spawn("S", shepherd: true)
            let sub = r.repo.appendingPathComponent("sub")
            try await r.clone(sub, advisory)
            try await r.create("c1", folder: sub, by: s)
            let w = try await r.spawn("W", paddock: "c1")
            #expect(try await r.mode(w) == "block")
            try await git(["rm", "-q", "collie-work.json"], sub)
            try await git(["commit", "-qm", "sem harness"], sub)
            #expect(try await r.mode(w) == "block")
        }
    }

    @Test func adoptIsTheAdminsAndAnAgentIsRefused() async throws {
        try await rig { r in
            let s = try await r.spawn("S", shepherd: true)
            let sub = r.repo.appendingPathComponent("sub")
            try await r.clone(sub, advisory)
            try await r.create("c1", folder: sub, by: s)
            let w = try await r.spawn("W", paddock: "c1")
            #expect(try await r.mode(w) == "block")
            let byAgent = try await send(r.p, Request(id: "a", terminalId: w.0, token: w.1, command: "harness.adopt", args: ["terminal": .string(w.0)]))
            #expect(!byAgent.ok && byAgent.error?.code == .unauthorized, "\(byAgent)")
            #expect(try await r.mode(w) == "block")
            #expect(try await r.admin("harness.adopt", ["terminal": .string(w.0)]).ok)
            #expect(try await r.mode(w) == "advisory")
        }
    }

    @Test func effectiveNamesTheOriginOnlyWhenInherited() throws {
        let pin = HarnessPin.Pin(head: "a", data: Data(base.utf8))
        var inherited = pin; inherited.from = "main"
        let none = HarnessHook.Loaded.file(nil)
        guard case .pinned(_, let w1) = HarnessPin.effective(none, sha: "b", data: nil, pin: inherited).loaded,
              case .pinned(_, let w2) = HarnessPin.effective(none, sha: "b", data: nil, pin: pin).loaded else { Issue.record("sem pin"); return }
        #expect(w1 == HarnessPin.looser + " (herdado de main)")
        #expect(w2 == HarnessPin.looser)
    }
}
