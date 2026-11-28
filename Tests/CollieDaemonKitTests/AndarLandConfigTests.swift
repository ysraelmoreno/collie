import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@discardableResult
private func git(_ dir: URL, _ args: String...) async throws -> String {
    let r = try await GitRunner.run(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args, in: dir)
    #expect(r.status == 0, "git \(args): \(r.stderr)")
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func land(_ land: String) -> String { #"{"smoke":"swift build","factory":{"version":1,"land":\#(land)}}"# }

/// A real repository: `main`, the paddock's worktree on `collie/p`, an andar's worktree on `collie/p-a` (from the paddock).
private struct Repo {
    let root: URL, paddockDir: URL, andarDir: URL
    var paddock: Paddock { Paddock(id: UUID(), name: "p", repoRoot: root.path, path: paddockDir.path, branch: "collie/p", baseBranch: "main") }

    static func make(base: String?) async throws -> Repo {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("andar-land-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let r = Repo(root: root, paddockDir: root.appendingPathComponent(".collie/paddocks/p"), andarDir: root.appendingPathComponent(".collie/paddocks/andar-a"))
        try await git(root, "init", "-q", "-b", "main")
        try "x\n".write(to: root.appendingPathComponent("README"), atomically: true, encoding: .utf8)
        try await git(root, "add", "README")
        try await git(root, "commit", "-qm", "init")
        try await git(root, "worktree", "add", "-q", "-b", "collie/p", r.paddockDir.path)
        if let base { try await r.commit(base, in: r.paddockDir, "rule at the base") }
        try await git(r.paddockDir, "worktree", "add", "-q", "-b", "collie/p-a", r.andarDir.path)
        return r
    }
    func commit(_ json: String, in dir: URL, _ msg: String) async throws {
        try json.write(to: dir.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
        try await git(dir, "add", "collie-work.json")
        try await git(dir, "commit", "-qm", msg)
    }
    func head(_ dir: URL) async throws -> String { try await git(dir, "rev-parse", "HEAD") }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

/// l4-2: `AndarLandConfig.load` reads `factory.land` from the commit at the paddock's HEAD, never the andar's.
@Suite struct AndarLandConfigTests {
    @Test func theRuleIsTheBasesNotTheAndars() async throws {
        let r = try await Repo.make(base: land(#"{"mode":"merge"}"#))
        defer { r.remove() }
        // the andar loosens its own rule on its branch and in its tree
        try await r.commit(land(#"{"mode":"squash","tests":{"command":"true"}}"#), in: r.andarDir, "loosen")
        let c = try await AndarLandConfig.load(paddock: r.paddock).get()
        #expect(c.rules == LandRules(tests: .smoke, mode: .merge, base: .open))
        #expect(c.baseCommit == (try await r.head(r.paddockDir)))
        #expect(c.baseCommit != (try await r.head(r.andarDir)))
    }

    @Test func uncommittedChangeAtTheBaseDoesNotCount() async throws {
        let r = try await Repo.make(base: land(#"{"mode":"rebase"}"#))
        defer { r.remove() }
        try land(#"{"mode":"squash"}"#).write(to: r.paddockDir.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
        #expect(try await AndarLandConfig.load(paddock: r.paddock).get().rules?.mode == .rebase)
    }

    @Test func noFileAtTheBaseIsNil() async throws {
        let r = try await Repo.make(base: nil)
        defer { r.remove() }
        try await r.commit(land("{}"), in: r.andarDir, "andar only")
        let c = try await AndarLandConfig.load(paddock: r.paddock).get()
        #expect(c.rules == nil)
        #expect(c.baseCommit == (try await r.head(r.paddockDir)))
    }

    @Test func noLandKeyAtTheBaseIsNil() async throws {
        let r = try await Repo.make(base: #"{"smoke":"swift build","factory":{"version":1}}"#)
        defer { r.remove() }
        #expect(try await AndarLandConfig.load(paddock: r.paddock).get().rules == nil)
    }

    @Test func unreadableFileAtTheBaseFailsWithAMessage() async throws {
        let r = try await Repo.make(base: land(#"{"mode":"pr"}"#))
        defer { r.remove() }
        guard case .failure(let e) = await AndarLandConfig.load(paddock: r.paddock) else { Issue.record("a bad rule loaded"); return }
        #expect(e.code == .invalidArgs)
        #expect(e.message.contains("factory.land.mode"))
        #expect(e.message.hasPrefix("collie-work.json do HEAD do cercado: ") || e.message.hasPrefix("collie-work.json at the paddock's HEAD: "))
    }

    /// r5-1: a bad `auto` fails the whole rule, never a partial rule without it.
    @Test func badAutoAtTheBaseFailsWithAMessage() async throws {
        let r = try await Repo.make(base: land(#"{"mode":"merge","auto":{"maxFiles":5}}"#))
        defer { r.remove() }
        guard case .failure(let e) = await AndarLandConfig.load(paddock: r.paddock) else { Issue.record("a rule without its auto loaded"); return }
        #expect(e.code == .invalidArgs)
        #expect(e.message.contains("factory.land.auto.maxLines"))
    }

    @Test func symlinkAtTheBaseFails() async throws {
        let r = try await Repo.make(base: nil)
        defer { r.remove() }
        try land("{}").write(to: r.paddockDir.appendingPathComponent("real.json"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: r.paddockDir.appendingPathComponent("collie-work.json").path, withDestinationPath: "real.json")
        try await git(r.paddockDir, "add", "real.json", "collie-work.json")
        try await git(r.paddockDir, "commit", "-qm", "link")
        guard case .failure(let e) = await AndarLandConfig.load(paddock: r.paddock) else { Issue.record("a symlink loaded"); return }
        #expect(e.message.contains("collie-work.json"))
    }

    @Test func notARepositoryFails() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("andar-land-norepo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = Paddock(id: UUID(), name: "p", repoRoot: dir.path, path: dir.path, branch: "collie/p", baseBranch: "main")
        guard case .failure = await AndarLandConfig.load(paddock: p) else { Issue.record("loaded outside a repo"); return }
    }
}
