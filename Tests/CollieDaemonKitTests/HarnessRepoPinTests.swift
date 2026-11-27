import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc1 (docs/superpowers/specs/harness3/hc1.md, B1 between paddocks of rev-h2): a new paddock's first base comes from the
/// repository's (keyed by the canonical git common dir), never from the branch its creator is on.

private let base = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" } ] } } }
"""
private let advisory = base.replacingOccurrences(of: #""mode": "block""#, with: #""mode": "advisory""#)

private func git(_ args: [String], _ dir: URL) async throws {
    let r = try await GitRunner.run(args, in: dir)
    #expect(r.status == 0, "git \(args): \(r.stderr)")
}
private func string(_ r: Response, _ k: String) -> String? { if case .object(let o)? = r.result, case .string(let s)? = o[k] { s } else { nil } }
private func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("collie-repopin-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private struct Rig {
    let repo: URL, d: Daemon, p: Paths
    func admin(_ command: String, _ args: [String: JSONValue]) async throws -> Response {
        try await send(p, Request(id: "a", token: d.adminToken, command: command, args: args))
    }
    /// A shell terminal in `cwd` or in paddock `paddock`.
    func spawn(_ name: String, cwd: URL? = nil, paddock: String? = nil) async throws -> (String, String) {
        var args: [String: JSONValue] = ["name": .string(name), "preset": .string("shell")]
        if let paddock { args["paddock"] = .string(paddock) } else { args["cwd"] = .string((cwd ?? repo).path) }
        let r = try await admin("admin.spawn", args)
        guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
        return (id, try await tokenOf(d, id))
    }
    func mode(_ t: (String, String)) async throws -> String? {
        string(try await send(p, Request(id: "e", terminalId: t.0, token: t.1, command: "harness.explain", args: ["command": .string("git push origin main")])), "mode")
    }
    func create(_ name: String, folder: URL? = nil, repo r: URL? = nil) async throws {
        var args: [String: JSONValue] = ["name": .string(name)]
        if let folder { args["folder"] = .string(folder.path) } else { args["repo"] = .string((r ?? repo).path) }
        let c = try await admin("paddock.create", args)
        #expect(c.ok, "\(c)")
    }
    /// The main checkout moves to a new branch whose commit has no harness (or `text`).
    func loosen(_ branch: String, to text: String? = nil) async throws {
        try await git(["switch", "-q", "-c", branch], repo)
        if let text { try await commit("collie-work.json", text, in: repo) } else {
            try await git(["rm", "-q", "collie-work.json"], repo)
            try await git(["commit", "-qm", "sem harness"], repo)
        }
    }
    /// The repository's base pinned by a read from a terminal of the main checkout.
    func pinRepo() async throws { #expect(try await mode(try await spawn("T")) == "block") }
}

private func rig(_ text: String = base, _ body: (Rig) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try await commit("collie-work.json", text, in: repo)
    try await withDaemon { d, p in try await body(Rig(repo: repo, d: d, p: p)) }
}

@Suite struct HarnessRepoPinTests {
    @Test func aNewPaddockOffALooseBranchGetsTheRepositorysBase() async throws {
        try await rig { r in
            try await r.pinRepo()
            try await r.loosen("x")
            try await r.create("p2")
            #expect(try await r.mode(try await r.spawn("W", paddock: "p2")) == "block")   // the deny still holds
        }
    }

    @Test func aFolderPaddockOfTheSameRepositoryToo() async throws {
        try await rig { r in
            try await r.pinRepo()
            try await r.loosen("x", to: advisory)
            try await r.create("f2", folder: r.repo)
            #expect(try await r.mode(try await r.spawn("W", paddock: "f2")) == "block")
        }
    }

    @Test func withNoRepositoryBaseTheFirstPaddockSetsItAndTheSecondInherits() async throws {
        try await rig { r in
            try await r.create("p1")
            #expect(try await r.mode(try await r.spawn("A", paddock: "p1")) == "block")   // today's behaviour, and the repo's base
            try await r.loosen("x")
            try await r.create("p2")
            #expect(try await r.mode(try await r.spawn("B", paddock: "p2")) == "block")
        }
    }

    @Test func theSeedHappensAtCreateBeforeAnyTerminal() async throws {
        try await rig { r in
            try await r.pinRepo()
            try await r.loosen("x")
            try await r.create("p2")
            guard let f = await r.d.router.ws.paddocks.first(where: { $0.name == "p2" }) else { Issue.record("sem p2"); return }
            let pin = HarnessPin.load(HarnessPin.file(f.id.uuidString, daemonRoot: r.p.root))
            #expect(pin.map { String(decoding: $0.data, as: UTF8.self) } == base)
        }
    }

    @Test func adoptIsTheAdminsAndMovesTheRepositorysBase() async throws {
        try await rig { r in
            let t = try await r.spawn("T")
            #expect(try await r.mode(t) == "block")
            try await r.loosen("x", to: advisory)
            let byTerminal = try await send(r.p, Request(id: "a", terminalId: t.0, token: t.1, command: "harness.adopt", args: ["terminal": .string(t.0)]))
            #expect(!byTerminal.ok && byTerminal.error?.code == .unauthorized, "\(byTerminal)")
            try await r.create("p1")
            #expect(try await r.mode(try await r.spawn("A", paddock: "p1")) == "block")
            #expect(try await r.admin("harness.adopt", ["terminal": .string(t.0)]).ok)
            #expect(try await r.mode(t) == "advisory")
            try await r.create("p2")   // the next paddock takes the adopted base
            #expect(try await r.mode(try await r.spawn("B", paddock: "p2")) == "advisory")
        }
    }

    @Test func adoptingACommitWithNoHarnessIsRefusedAndKeepsTheBase() async throws {
        try await rig { r in
            let t = try await r.spawn("T")
            #expect(try await r.mode(t) == "block")
            try await r.loosen("x")
            let a = try await r.admin("harness.adopt", ["terminal": .string(t.0)])
            #expect(!a.ok && (a.error?.message ?? "").contains("harness.adopt"), "\(a)")
            #expect(try await r.mode(t) == "block")
            try await r.create("p2")
            #expect(try await r.mode(try await r.spawn("W", paddock: "p2")) == "block")
        }
    }

    @Test func twoRepositoriesDoNotShareABase() async throws {
        try await rig { r in
            try await r.pinRepo()
            let other = try await makeRepo()
            defer { try? FileManager.default.removeItem(at: other) }
            try await commit("collie-work.json", advisory, in: other)
            try await r.create("o1", repo: other)
            #expect(try await r.mode(try await r.spawn("O", paddock: "o1")) == "advisory")
            try await r.create("p1")
            #expect(try await r.mode(try await r.spawn("P", paddock: "p1")) == "block")
        }
    }

    @Test func theRepositoryKeyIsTheCommonDirAndNotAWorktree() async throws {
        let daemon = try tempDir(), repo = try await makeRepo(), other = try await makeRepo(), plain = try tempDir()
        defer { for u in [daemon, repo, other, plain] { try? FileManager.default.removeItem(at: u) } }
        try await commit("a.txt", "a", in: repo)
        let wt = FileManager.default.temporaryDirectory.appendingPathComponent("collie-repopin-wt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: wt) }
        try await git(["worktree", "add", "-q", "-b", "w", wt.path], repo)
        let a = await HarnessPin.repoFile(root: repo, daemonRoot: daemon), w = await HarnessPin.repoFile(root: wt, daemonRoot: daemon)
        let o = await HarnessPin.repoFile(root: other, daemonRoot: daemon)
        #expect(a != nil && a == w && a != o)
        #expect(await HarnessPin.repoFile(root: plain, daemonRoot: daemon) == nil)
    }

    @Test func seededTakesTheRepositorysOnlyWhenThePaddockHasNone() throws {
        let d = try tempDir()
        defer { try? FileManager.default.removeItem(at: d) }
        let own = d.appendingPathComponent("own.json"), repo = d.appendingPathComponent("repo.json")
        #expect(HarnessPin.seeded(own, repo: repo) == nil && HarnessPin.seeded(own, repo: nil) == nil)
        let rp = HarnessPin.Pin(head: "a", data: Data(base.utf8)), op = HarnessPin.Pin(head: "b", data: Data(advisory.utf8))
        HarnessPin.save(rp, to: repo)
        #expect(HarnessPin.seeded(own, repo: repo) == rp && HarnessPin.load(own) == rp)
        HarnessPin.save(op, to: own)
        #expect(HarnessPin.seeded(own, repo: repo) == op)
    }
}
