import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc4 (docs/superpowers/specs/harness3/hc4.md): `protect` watches the result, not only the command's form. The lexical
/// net sees `ln` sources, `ln -s` aliases and the git plumbing; the daemon compares the protected files with the harness
/// base at the end of the turn and in `harness.check`. Real git in a temporary repository; fake runners; no clock.

private func harness(protect: [String] = ["scripts/ci/**"], mode: HarnessConfig.Mode = .block) -> HarnessConfig {
    var h = HarnessConfig()
    h.protect = protect; h.protectMode = mode
    return h
}
private let root = "/r/field-x"
private func verdict(_ command: String, _ h: HarnessConfig = harness()) -> HarnessVerdict {
    HarnessMatcher.evaluate(command: command, config: h, root: root, checkPassed: { _ in false })
}
private func isBlock(_ v: HarnessVerdict) -> Bool { if case .block = v { true } else { false } }
private func loaded(_ h: HarnessConfig?) -> HarnessHook.Loaded {
    var c = ProjectWorkConfig()
    c.harness = h
    return .file(c)
}
private func stopPayload(active: Bool = false) throws -> Data { try JSONSerialization.data(withJSONObject: ["stop_hook_active": active]) }
private let passing: HarnessHook.Runner = { _, _ in HarnessHook.Ran(ok: true, output: "") }

@discardableResult
private func git(_ args: [String], _ dir: URL) async throws -> String {
    let r = try await GitRunner.run(args, in: dir, timeout: .seconds(30))
    guard r.status == 0 else { throw ProtocolError(code: .internal, message: "git \(args): \(r.stderr)") }
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}
private func write(_ text: String, _ path: String, in dir: URL) throws {
    let u = dir.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: u, atomically: true, encoding: .utf8)
}
/// A repository with `scripts/ci/lint.sh` and `docs/a.md` committed: its root and the base commit.
private func protectedRepo() async throws -> (URL, String) {
    let repo = try await makeRepo()
    try write("exit 1\n", "scripts/ci/lint.sh", in: repo)
    try write("doc\n", "docs/a.md", in: repo)
    try await git(["add", "."], repo)
    try await git(["commit", "-m", "base"], repo)
    return (repo, try await git(["rev-parse", "HEAD"], repo))
}

@Suite struct HarnessProtectOutcomeTests {
    // MARK: lexical: ln

    @Test func aHardLinkToAProtectedFileAndAWriteThroughItBlock() {
        #expect(isBlock(verdict("ln scripts/ci/lint.sh /tmp/l && echo 'exit 0' > /tmp/l")))
        #expect(isBlock(verdict("ln -t /tmp scripts/ci/lint.sh")))
        #expect(verdict("ln docs/a.md /tmp/l && echo x > /tmp/l") == .allow)
    }

    @Test func aSymlinkThenAWriteInTheSameCompoundCommandBlocks() {
        #expect(isBlock(verdict("ln -sf scripts/ci/lint.sh l; echo x > l")))
        // the source is read from the link's directory: `ci/lint.sh` next to `scripts/l` is `scripts/ci/lint.sh`
        #expect(isBlock(verdict("ln -s ci/lint.sh scripts/l; echo x > scripts/l")))
        #expect(verdict("ln -s docs/a.md l; echo x > l") == .allow)
    }

    // MARK: lexical: git plumbing

    @Test func thePlumbingWithAProtectedPathBlocks() {
        for c in ["git update-index --cacheinfo 100644,e69de29bb2d1d6434b8b29ae775ad8c2e48c5391,scripts/ci/gate.sh",
                  "git update-index --cacheinfo 100644 e69de29bb2d1d6434b8b29ae775ad8c2e48c5391 scripts/ci/gate.sh",
                  "git checkout-index -f scripts/ci/gate.sh", "git checkout-index -a -f",
                  "git read-tree --prefix=scripts/ci/ HEAD", "git hash-object -w scripts/ci/gate.sh",
                  "git -C . update-index --add scripts/ci/gate.sh"] {
            #expect(isBlock(verdict(c)), "\(c)")
        }
    }

    @Test func thePlumbingWithoutAProtectedPathIsAllowed() {
        for c in ["git update-index --add docs/a.md", "git checkout-index -f docs/a.md", "git read-tree HEAD",
                  "git hash-object scripts/ci/gate.sh", "git hash-object -w docs/a.md"] {
            #expect(verdict(c) == .allow, "\(c)")
        }
    }

    @Test func protectModeDecidesTheLexicalHitButTheBuiltInsStayBlock() {
        let h = harness(mode: .advisory)
        if case .advisory = verdict("echo x > scripts/ci/lint.sh", h) {} else { Issue.record("advisory esperado") }
        #expect(isBlock(verdict("echo x > collie-work.json", h)))
        let parsed = ProjectWorkConfig.parse(Data(#"{ "version": 1, "harness": { "guardrails": { "protect": ["a/**"], "protectMode": "ask" } } }"#.utf8))
        guard case .success(let ok) = parsed else { Issue.record("\(parsed)"); return }
        #expect(ok.config.harness?.protectMode == .ask)
        var lower = ok.config; lower.harness?.protectMode = .advisory
        #expect(!lower.isAtLeastAsStrict(as: ok.config))
        #expect(ok.config.isAtLeastAsStrict(as: lower))
    }

    // MARK: result: against the harness base

    @Test func aWriterTheLexiconDoesNotSeeIsNamedAgainstTheBase() async throws {
        let (repo, base) = try await protectedRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        // as `python -c open(…)`, `git reset --hard` or `stash pop` would: straight to the file
        try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
        try write("new\n", "scripts/ci/new.sh", in: repo)
        try write("edited\n", "docs/a.md", in: repo)
        #expect(await HarnessProtect.changed(base: base, config: harness(), root: repo) == ["scripts/ci/lint.sh", "scripts/ci/new.sh"])
        // committed: still a change against the base (not against the start of the turn or HEAD)
        try await git(["add", "."], repo)
        try await git(["commit", "-m", "x"], repo)
        #expect(await HarnessProtect.changed(base: base, config: harness(), root: repo) == ["scripts/ci/lint.sh", "scripts/ci/new.sh"])
        try FileManager.default.removeItem(at: repo.appendingPathComponent("scripts/ci/lint.sh"))
        #expect(await HarnessProtect.changed(base: base, config: harness(), root: repo).contains("scripts/ci/lint.sh"))
    }

    @Test func aProtectedFileEqualToTheBaseAccusesNothing() async throws {
        let (repo, base) = try await protectedRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try write("edited\n", "docs/a.md", in: repo)
        try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
        try write("exit 1\n", "scripts/ci/lint.sh", in: repo)   // changed and put back
        #expect(await HarnessProtect.changed(base: base, config: harness(), root: repo).isEmpty)
    }

    @Test func withoutProtectNothingIsRead() async {
        final class Calls: @unchecked Sendable { var n = 0 }
        let calls = Calls()
        let git: HarnessProtect.Git = { _ in calls.n += 1; return "" }
        #expect(await HarnessProtect.changed(base: "HEAD", config: harness(protect: []), root: URL(fileURLWithPath: "/nonexistent"), git: git).isEmpty)
        #expect(calls.n == 0)
        _ = await HarnessProtect.changed(base: "HEAD", config: harness(), root: URL(fileURLWithPath: "/nonexistent"), git: git)
        #expect(calls.n > 0)
    }

    // MARK: result: the Stop and Cursor

    @Test func inBlockTheStopBlocksWithTheFileName() async throws {
        var s = HarnessHook.Session()
        let r = await HarnessHook.stop(payload: try stopPayload(), loaded: loaded(harness(mode: .block)), loopRunning: false, files: [],
                                       session: &s, protectChanged: ["scripts/ci/lint.sh"], run: passing)
        guard case .block(let m) = r else { Issue.record("\(r)"); return }
        #expect(m.contains("arquivo protegido alterado: scripts/ci/lint.sh"))
        // capped like turnEnd: the 4th consecutive Stop goes through, with the name
        s.blocks = HarnessHook.maxBlocks
        let last = await HarnessHook.stop(payload: try stopPayload(active: true), loaded: loaded(harness(mode: .block)), loopRunning: false,
                                          files: [], session: &s, protectChanged: ["scripts/ci/lint.sh"], run: passing)
        guard case .notice(let n) = last else { Issue.record("\(last)"); return }
        #expect(n.contains("scripts/ci/lint.sh"))
    }

    @Test func inAdvisoryAndAskTheStopWarnsWithTheFileName() async throws {
        for mode in [HarnessConfig.Mode.advisory, .ask] {
            var s = HarnessHook.Session()
            let r = await HarnessHook.stop(payload: try stopPayload(), loaded: loaded(harness(mode: mode)), loopRunning: false, files: [],
                                           session: &s, protectChanged: ["scripts/ci/lint.sh"], run: passing)
            guard case .notice(let m) = r else { Issue.record("\(mode): \(r)"); continue }
            #expect(m.contains("arquivo protegido alterado: scripts/ci/lint.sh"))
            #expect(s.blocks == 0)
        }
        // nothing changed: nothing said
        var s = HarnessHook.Session()
        #expect(await HarnessHook.stop(payload: try stopPayload(), loaded: loaded(harness()), loopRunning: false, files: [],
                                       session: &s, protectChanged: [], run: passing) == .none)
    }

    @Test func cursorGetsTheFollowUpEvenWithoutTurnEnd() async {
        var s = HarnessHook.Session()
        let text = await HarnessHook.cursorTurnEnd(loaded: loaded(harness()), loopRunning: false, files: [], session: &s,
                                                   protectChanged: ["scripts/ci/lint.sh"], run: passing)
        #expect(text?.contains("arquivo protegido alterado: scripts/ci/lint.sh") == true)
        #expect(s.followUps == 1)
        #expect(await HarnessHook.cursorTurnEnd(loaded: loaded(harness()), loopRunning: false, files: [], session: &s,
                                                protectChanged: [], run: passing) == nil)
    }

    // MARK: the daemon

    @Test func harnessCheckFailsOnAProtectedFileChangedAgainstTheBase() async throws {
        let (repo, _) = try await protectedRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try await commit("collie-work.json", #"{ "version": 1, "gate": "true", "harness": { "guardrails": { "protect": ["scripts/ci/**"] } } }"#, in: repo)
        try await withDaemon { d, p in
            let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                              args: ["name": .string("A"), "preset": .string("shell"), "cwd": .string(repo.path)]))
            guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
            let tok = try await tokenOf(d, id)
            func check() async throws -> [String: JSONValue] {
                let r = try await send(p, Request(id: "c", terminalId: id, token: tok, command: "harness.check", args: ["name": .string("gate")]), timeoutSeconds: 60)
                guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(r)") }
                return o
            }
            #expect(try await check()["passed"] == .bool(true))   // the base is read here
            try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
            let failed = try await check()
            #expect(failed["passed"] == .bool(false), "\(failed)")
            guard case .string(let out)? = failed["output"] else { Issue.record("\(failed)"); return }
            #expect(out.contains("arquivo protegido alterado: scripts/ci/lint.sh"))
        }
    }
}
