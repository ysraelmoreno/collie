import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc8 (docs/superpowers/specs/harness3/hc8.md): the check's record is not forgeable (the tree before and after, and its
/// `head`) and a push is judged by what it sends. Every test goes through the daemon's own paths: `harness.check` and
/// `harness.git` by request, the PreToolUse's `checkPassed` by the router's `harnessCheckPassed` (the function `guard.hook`
/// hands `HarnessHook.pretool`). Real git in a temporary repository; no clock.

private let pushGate = #"{ "version": 1, "gate": "true", "harness": { "guardrails": { "requireBefore": [ { "match": "git push*", "check": "gate" } ] } } }"#
private let zero = String(repeating: "0", count: 40)

private func loaded(_ text: String) throws -> HarnessHook.Loaded {
    switch ProjectWorkConfig.parse(Data(text.utf8)) {
    case .success(let ok): return .file(ok.config)
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
@discardableResult
private func git(_ args: [String], _ dir: URL) async throws -> String {
    let r = try await GitRunner.run(args, in: dir)
    guard r.status == 0 else { throw ProtocolError(code: .internal, message: "git \(args): \(r.stderr)") }
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// One shell terminal in `repo` (with `file` committed) under a daemon.
private struct Rig {
    let d: Daemon, p: Paths, repo: URL, id: String, tid: UUID, token: String, file: String

    func call(_ command: String, _ args: [String: JSONValue] = [:]) async throws -> [String: JSONValue] {
        let r = try await send(p, Request(id: "c", terminalId: id, token: token, command: command, args: args), timeoutSeconds: 60)
        guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(r)") }
        return o
    }
    /// `collie harness check gate`.
    func check() async throws -> [String: JSONValue] { try await call("harness.check", ["name": .string("gate")]) }
    /// The pre-push hook with git's stdin; its exit and message.
    func prePush(_ stdin: String) async throws -> (exit: JSONValue?, output: String) {
        let o = try await call("harness.git", ["hook": .string("pre-push"), "remote": .string("origin"), "refs": .string(stdin)])
        if case .string(let m)? = o["output"] { return (o["exit"], m) }
        return (o["exit"], "")
    }
    /// The PreToolUse of a Bash `command`, with the router's own `checkPassed`. nil: allowed; else the refusal.
    func pretool(_ command: String) async throws -> String? {
        let l = try loaded(file)
        let passed = await d.router.harnessCheckPassed(tid, root: repo, loaded: l, command: command)
        let payload = try JSONSerialization.data(withJSONObject: ["session_id": "s", "tool_name": "Bash", "tool_input": ["command": command]])
        var s = HarnessHook.Session()
        let r = await HarnessHook.pretool(payload: payload, loaded: l, loopRunning: false, root: repo.path, session: &s, checkPassed: passed, ask: { _ in nil })
        switch r {
        case .none: return nil
        case .deny(let m): return m
        default: return "\(r)"
        }
    }
    func head(_ rev: String = "HEAD") async throws -> String { try await git(["rev-parse", rev], repo) }
}

private func rig(_ file: String = pushGate, _ body: (Rig) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try await commit("collie-work.json", file, in: repo)
    try await withDaemon { d, p in
        let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                          args: ["name": .string("A"), "preset": .string("shell"), "cwd": .string(repo.path)]))
        guard case .object(let o)? = r.result, case .string(let id)? = o["id"], let tid = UUID(uuidString: id) else { throw ProtocolError(code: .internal, message: "\(r)") }
        try await body(Rig(d: d, p: p, repo: repo, id: id, tid: tid, token: try await tokenOf(d, id), file: file))
    }
}
private func line(_ ref: String, _ sha: String) -> String { "\(ref) \(sha) \(ref) \(zero)\n" }

@Suite struct HarnessPushEvidenceTests {
    // MARK: the check's record

    @Test func aTreeChangedDuringTheCheckIsNoEvidence() async throws {
        let racy = #"{ "version": 1, "gate": "echo x >> race.txt", "harness": { "guardrails": { "requireBefore": [ { "match": "git push*", "check": "gate" } ] } } }"#
        try await rig(racy) { r throws in
            let o = try await r.check()
            #expect(o["passed"] == .bool(false), "\(o)")
            if case .string(let out)? = o["output"] { #expect(out.contains("a árvore mudou durante o check"), "\(out)") }
            // the tree it left is the one now: still nothing passed on it
            #expect(try await r.pretool("git push origin main")?.contains("rode `collie harness check gate`") == true)
            #expect(try await r.prePush(line("refs/heads/main", try await r.head())).exit == .number(1))
        }
    }

    @Test func aStableTreeRecordsItsHeadAndThePushOfHEADPasses() async throws {
        try await rig { r throws in
            let o = try await r.check(), head = try await r.head()
            #expect(o["passed"] == .bool(true) && o["head"] == .string(head), "\(o)")
            #expect(try await r.pretool("git push origin HEAD:main") == nil)
            #expect(try await r.pretool("git push") == nil)
            #expect(try await r.pretool("git push -u origin main") == nil)
            #expect(try await r.prePush(line("refs/heads/main", try await r.head())).exit == .number(0))
        }
    }

    @Test func anEditAfterTheCheckBlocks() async throws {
        try await rig { r throws in
            _ = try await r.check()
            try "edited\n".write(to: r.repo.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
            #expect(try await r.pretool("git push origin main") != nil)
            #expect(try await r.prePush(line("refs/heads/main", try await r.head())).exit == .number(1))
        }
    }

    @Test func aBranchOnAnotherCommitBlocksWithTheTreeUnchanged() async throws {
        try await rig { r throws in
            try await git(["switch", "-c", "x"], r.repo)
            try await commit("g.txt", "other\n", in: r.repo)
            let x = try await r.head()
            try await git(["switch", "main"], r.repo)
            _ = try await r.check()
            #expect(try await r.pretool("git push origin x:main") != nil)
            #expect(try await r.pretool("git push origin +x:main") != nil)
            #expect(try await r.pretool("git push origin \(x):refs/heads/main") != nil)
            #expect(try await r.pretool("git push origin main:main") == nil, "main is the checked commit")
        }
    }

    // MARK: removals

    @Test func removingARemoteBranchNeedsNoCheck() async throws {
        try await rig { r throws in
            // no check ran, and `x` exists only on the remote
            #expect(try await r.pretool("git push --delete origin x") == nil)
            #expect(try await r.pretool("git push -d origin x") == nil)
            #expect(try await r.pretool("git push origin :x") == nil)
            #expect(try await r.pretool("git push origin --delete v1") == nil)
            // a removal next to a real push still owes the check
            #expect(try await r.pretool("git push origin :x main") != nil)
        }
    }

    @Test func thePrePushOfARemovalNeedsNoCheck() async throws {
        try await rig { r throws in
            #expect(try await r.prePush("(delete) \(zero) refs/heads/x \(try await r.head())\n").exit == .number(0))
        }
    }

    // MARK: tags

    @Test func anAnnotatedTagOfTheCheckedCommitPasses() async throws {
        try await rig { r throws in
            try await git(["tag", "-a", "v1", "-m", "v1"], r.repo)
            let tagObject = try await r.head("v1")
            let head = try await r.head()
            #expect(tagObject != head, "an annotated tag is its own object")
            _ = try await r.check()
            #expect(try await r.pretool("git push origin v1") == nil)
            #expect(try await r.pretool("git push origin refs/tags/v1") == nil)
            #expect(try await r.prePush(line("refs/tags/v1", tagObject)).exit == .number(0))
        }
    }

    @Test func anAnnotatedTagOfAnotherCommitBlocks() async throws {
        try await rig { r throws in
            try await git(["tag", "-a", "old", "-m", "old", "HEAD~1"], r.repo)
            _ = try await r.check()
            #expect(try await r.pretool("git push origin old") != nil)
            #expect(try await r.prePush(line("refs/tags/old", try await r.head("old"))).exit == .number(1))
        }
    }

    // MARK: fail-closed

    @Test func manyRefsAndRevisionsThatDoNotResolveBlock() async throws {
        try await rig { r throws in
            _ = try await r.check()
            #expect(try await r.pretool("git push --all origin") != nil)
            #expect(try await r.pretool("git push --mirror origin") != nil)
            #expect(try await r.pretool("git push --tags origin") != nil)
            #expect(try await r.pretool("git push origin nope:main") != nil)
            #expect(try await r.pretool("git push origin :") != nil)
            #expect(try await r.prePush(line("refs/heads/main", String(repeating: "a", count: 40))).exit == .number(1))
        }
    }

    @Test func aRepositoryWithoutACommitNeverPasses() async throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("hpe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        try await git(["init", "-b", "main"], repo)
        let tree = try #require(await HarnessEvidence.treeHash(repo))
        // a record made there has an empty `head`: the push of HEAD (or of anything) does not resolve to it
        var store = HarnessEvidence.Store()
        let t = UUID()
        store.record(HarnessEvidence.Record(name: "gate", passed: true, treeHash: tree, head: ""), for: t)
        for line in ["git push origin main", "git push", "git push origin HEAD:main"] {
            let heads = await PushHeads.resolve(command: line, resolveRev: HarnessEvidence.resolver(repo))
            #expect(heads.isPush && !store.passed("gate", for: t, tree: tree, heads: heads), "\(line): \(heads)")
        }
        let none = await PushHeads.resolve(prePush: "refs/heads/main \(String(repeating: "b", count: 40)) refs/heads/main \(zero)", resolveRev: HarnessEvidence.resolver(repo))
        #expect(!store.passed("gate", for: t, tree: tree, heads: none))
    }

    // MARK: a commit in the same line

    @Test func aCommitBeforeThePushInTheSameLineAsksForTheCheckAfterIt() async throws {
        try await rig { r throws in
            _ = try await r.check()
            #expect(try await r.pretool("git commit -am y && git push origin HEAD:main") == "rode `collie harness check gate` depois do commit")
            #expect(try await r.pretool("git commit -m y; git push") == "rode `collie harness check gate` depois do commit")
            #expect(try await r.pretool("git push && git commit -m y") == nil, "the push came first")
        }
    }

    // MARK: pre-push

    @Test func thePrePushComparesTheLocalShaWithTheRecordedHead() async throws {
        try await rig { r throws in
            let old = try await r.head("HEAD~1")
            _ = try await r.check()
            let refused = try await r.prePush(line("refs/heads/main", old))
            #expect(refused.exit == .number(1) && refused.output.contains("rode `collie harness check gate`"), "\(refused)")
            #expect(try await r.prePush(line("refs/heads/main", try await r.head())).exit == .number(0))
            // a removal beside the checked commit: fine
            #expect(try await r.prePush(line("refs/heads/main", try await r.head()) + "(delete) \(zero) refs/heads/x \(old)\n").exit == .number(0))
        }
    }

    // MARK: wiring

    /// The router's heads are the ones that decide: a heads function that always said "ok" would let HEAD~1 out here.
    @Test func theRouterJudgesThePushByTheRecordedHead() async throws {
        try await rig { r throws in
            let o = try await r.check()
            let head = try await r.head(), old = try await r.head("HEAD~1")
            #expect(o["head"] == .string(head), "\(o)")
            #expect(try await r.prePush(line("refs/heads/main", old)).exit == .number(1))
            #expect(try await r.prePush(line("refs/heads/main", head)).exit == .number(0))
            #expect(try await r.pretool("git push origin HEAD~1:main") != nil)
            #expect(try await r.pretool("git push origin \(head):main") == nil)
        }
    }

    @Test func withoutARequireBeforeForThePushNothingChanges() async throws {
        try await rig(#"{ "version": 1, "gate": "true" }"#) { r throws in
            #expect(try await r.pretool("git push origin nope:main") == nil)
            #expect(try await r.pretool("git commit -am y && git push --all origin") == nil)
            #expect(try await r.prePush(line("refs/heads/main", String(repeating: "a", count: 40))).exit == .number(0))
        }
    }
}
