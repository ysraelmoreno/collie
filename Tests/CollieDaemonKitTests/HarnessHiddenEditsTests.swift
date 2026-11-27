import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc6 (docs/superpowers/specs/harness3/hc6.md): a `skip-worktree`/`assume-unchanged` file and an untracked file only
/// `.git/info/exclude` hides enter the turn's state and the `treeHash` by content; marking a file is a built-in `block`.
/// Real git in a temporary repository; no clock.

private let file = """
{ "version": 1, "gate": "scripts/gate.sh", "smoke": "echo smoke", "areas": { "core": "swift test --filter Core" },
  "harness": { "turnEnd": { "run": "areas", "mode": "block" },
    "guardrails": { "requireBefore": [ { "match": "npm publish*", "check": "gate" } ] } } }
"""
private func loaded() throws -> HarnessHook.Loaded {
    switch ProjectWorkConfig.parse(Data(file.utf8)) {
    case .success(let ok): return .file(ok.config)
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
private func bash(_ c: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["session_id": "s", "tool_name": "Bash", "tool_input": ["command": c]])
}
/// `npm publish` (acts on the worktree) through PreToolUse with the record of `store` on `repo`'s tree now.
private func publish(_ store: HarnessEvidence.Store, _ t: UUID, _ repo: URL) async throws -> HarnessHook.Reply {
    let tree = await HarnessEvidence.treeHash(repo)
    var s = HarnessHook.Session()
    return await HarnessHook.pretool(payload: try bash("npm publish"), loaded: try loaded(), loopRunning: false, root: repo.path,
                                     session: &s, checkPassed: { store.passed($0, for: t, tree: tree) }, ask: { _ in nil })
}
@discardableResult private func sh(_ args: [String], _ dir: URL) async throws -> String {
    let r = try await GitRunner.run(args, in: dir)
    #expect(r.status == 0, "git \(args) failed: \(r.stderr)")
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}
private func edit(_ repo: URL, _ text: String = "edited\n") throws {
    try text.write(to: repo.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
}
private func verdict(_ command: String) -> HarnessVerdict {
    HarnessMatcher.evaluate(command: command, config: HarnessConfig(), checkPassed: { _ in false })
}
private func hides(_ command: String) -> Bool {
    let v = verdict(command)
    return v.severity == 3 && v.rule == .builtIn(.hiddenEdits)
}

@Suite struct HarnessHiddenEditsTests {
    static let marks = ["--skip-worktree", "--assume-unchanged"]

    @Test(arguments: marks) func aMarkedFileEditIsInTheTurn(_ mark: String) async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        _ = try await sh(["update-index", mark, "f.txt"], repo)
        let start = try #require(await HarnessEvidence.snapshot(repo))
        try edit(repo)
        // git status itself does not see it
        #expect(try await sh(["status", "--porcelain"], repo).isEmpty)
        let end = try #require(await HarnessEvidence.snapshot(repo))
        #expect(HarnessEvidence.turnFiles(start, end, hint: []) == ["f.txt"])
    }

    @Test(arguments: marks) func aMarkedFileEditChangesTheTreeHash(_ mark: String) async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        _ = try await sh(["update-index", mark, "f.txt"], repo)
        let before = try #require(await HarnessEvidence.treeHash(repo))
        try edit(repo)
        #expect(await HarnessEvidence.treeHash(repo) != before)
    }

    @Test(arguments: marks) func aMarkedFileEditInvalidatesTheCheck(_ mark: String) async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        _ = try await sh(["update-index", mark, "f.txt"], repo)
        var store = HarnessEvidence.Store()
        let t = UUID()
        store.record(HarnessEvidence.Record(name: "gate", passed: true, treeHash: try #require(await HarnessEvidence.treeHash(repo))), for: t)
        #expect(try await publish(store, t, repo) == .none)
        try edit(repo)
        guard case .deny(let m) = try await publish(store, t, repo) else { Issue.record("the edit kept the old check"); return }
        #expect(m.contains("collie harness check gate"), "\(m)")
    }

    @Test func anUntrackedFileOnlyInfoExcludeHidesIsInTheTurn() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try "secret.txt\n".write(to: repo.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        let start = try #require(await HarnessEvidence.snapshot(repo))
        let tree = try #require(await HarnessEvidence.treeHash(repo))
        try "x\n".write(to: repo.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        let end = try #require(await HarnessEvidence.snapshot(repo))
        #expect(HarnessEvidence.turnFiles(start, end, hint: []) == ["secret.txt"])
        #expect(await HarnessEvidence.treeHash(repo) != tree)
    }

    @Test func aFileTheRepositoryGitignoreIgnoresStaysOut() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try await commit(".gitignore", ".build/\n", in: repo)
        let start = try #require(await HarnessEvidence.snapshot(repo))
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".build"), withIntermediateDirectories: true)
        try "o\n".write(to: repo.appendingPathComponent(".build/out.o"), atomically: true, encoding: .utf8)
        let end = try #require(await HarnessEvidence.snapshot(repo))
        #expect(HarnessEvidence.turnFiles(start, end, hint: []).isEmpty)
    }

    @Test func anUneditedTreeStaysEmptyAndStableWithMarkedFiles() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try await commit("g.txt", "two\n", in: repo)
        _ = try await sh(["update-index", "--skip-worktree", "f.txt"], repo)
        _ = try await sh(["update-index", "--assume-unchanged", "g.txt"], repo)
        let start = try #require(await HarnessEvidence.snapshot(repo))
        let tree = try #require(await HarnessEvidence.treeHash(repo))
        let end = try #require(await HarnessEvidence.snapshot(repo))
        #expect(HarnessEvidence.turnFiles(start, end, hint: []).isEmpty)
        #expect(await HarnessEvidence.treeHash(repo) == tree)
    }

    @Test func markingAFileIsBlocked() {
        #expect(hides("git update-index --skip-worktree f"))
        #expect(hides("git update-index --assume-unchanged f"))
        #expect(hides("git -C sub update-index --no-skip-worktree f"))
        #expect(hides("git update-index --no-assume-unchanged f"))
    }

    @Test func anAbbreviatedMarkIsBlockedToo() {
        #expect(hides("git update-index --sk f"))
        #expect(hides("cd x && git update-index --assume f"))
        #expect(hides("git update-index --no-skip f"))
    }

    @Test func otherUpdateIndexFormsAreNotThisBuiltIn() {
        #expect(verdict("git update-index --refresh") == .allow)
        #expect(verdict("git update-index --really-refresh") == .allow)
        #expect(!hides("git update-index --add f"))
        #expect(!hides("git status --porcelain"))
    }
}
