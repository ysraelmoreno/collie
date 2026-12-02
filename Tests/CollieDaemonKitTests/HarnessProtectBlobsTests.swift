import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc13 (docs/superpowers/specs/harness3/hc13.md, N7 and N8 of rev-h3), without the pin since ha-3: a protected file
/// equal to the tip of the paddock's base branch is not the agent's change, and no message then says to restore it; the
/// turn's state and the `treeHash` do not trust `stat`.
/// Real git in temporary repositories; fake runners where no daemon; no clock.

private func harness(mode: HarnessConfig.Mode = .block) -> HarnessConfig {
    var h = HarnessConfig()
    h.protect = ["scripts/ci/**"]; h.protectMode = mode
    return h
}
private func loaded(_ h: HarnessConfig) -> HarnessHook.Loaded {
    var c = ProjectWorkConfig()
    c.harness = h
    return .file(c)
}
private func stopPayload() throws -> Data { try JSONSerialization.data(withJSONObject: ["stop_hook_active": false]) }
private let passing: HarnessHook.Runner = { _, _ in HarnessHook.Ran(ok: true, output: "") }
private func noRestore(_ s: String?, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(!(s ?? "").lowercased().contains("restaure"), "\(s ?? "")", sourceLocation: sourceLocation)
}
@discardableResult private func git(_ args: [String], _ dir: URL) async throws -> String {
    let r = try await GitRunner.run(args, in: dir, timeout: .seconds(30))
    guard r.status == 0 else { throw ProtocolError(code: .internal, message: "git \(args): \(r.stderr)") }
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}
private func write(_ text: String, _ path: String, in dir: URL) throws {
    let u = dir.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: u, atomically: true, encoding: .utf8)
}
/// A repository with `scripts/ci/lint.sh` committed; the base's blobs.
private func protectedRepo() async throws -> (URL, [String: String]) {
    let repo = try await makeRepo()
    try write("exit 1\n", "scripts/ci/lint.sh", in: repo)
    try await git(["add", "."], repo)
    try await git(["commit", "-qm", "base"], repo)
    let b = try #require(await HarnessProtect.blobs(at: "HEAD", config: harness(), git: HarnessProtect.git(in: repo)))
    return (repo, b)
}
private func outcome(_ repo: URL, _ pin: [String: String], tip: String? = "main") async throws -> HarnessProtect.Outcome {
    let g = HarnessProtect.git(in: repo)
    let t = if let tip { await HarnessProtect.blobs(at: "refs/heads/" + tip, config: harness(), git: g) } else { [String: String]?.none }
    return await HarnessProtect.outcome(baseline: pin, accepted: t.map { [$0] } ?? [], config: harness(), root: repo, git: g)
}

@Suite struct HarnessProtectBlobsTests {
    // MARK: the base moved (N7)

    @Test func theOwnersChangeInTheBaseIsNotTheAgents() async throws {
        let (repo, pin) = try await protectedRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
        try await git(["commit", "-qam", "owner"], repo)   // main's tip has it now; the pin still the old blob
        let o = try await outcome(repo, pin)
        #expect(o == HarnessProtect.Outcome(changed: [], baseMoved: ["scripts/ci/lint.sh"]))
        #expect(HarnessProtect.message(o.changed) == nil)
    }

    @Test func theAgentsOtherContentStillBlocks() async throws {
        let (repo, pin) = try await protectedRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
        try await git(["commit", "-qam", "owner"], repo)
        try write("exit 2\n", "scripts/ci/lint.sh", in: repo)   // neither the pin's nor the base's
        #expect(try await outcome(repo, pin) == HarnessProtect.Outcome(changed: ["scripts/ci/lint.sh"], baseMoved: []))
        // no tip (outside a paddock): the pin alone decides, as before
        try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
        #expect(try await outcome(repo, pin, tip: nil).changed == ["scripts/ci/lint.sh"])
    }

    @Test func aFileTheOwnerDeletedOrAddedInTheBaseIsNotTheAgentsEither() async throws {
        let (repo, pin) = try await protectedRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try await git(["rm", "-q", "scripts/ci/lint.sh"], repo)
        try write("new\n", "scripts/ci/gate.sh", in: repo)
        try await git(["add", "."], repo)
        try await git(["commit", "-qm", "owner"], repo)
        #expect(try await outcome(repo, pin) == HarnessProtect.Outcome(changed: [], baseMoved: ["scripts/ci/gate.sh", "scripts/ci/lint.sh"]))
        // a FIFO in the place of a base file is never "equal to the base"
        try FileManager.default.removeItem(at: repo.appendingPathComponent("scripts/ci/gate.sh"))
        #expect(mkfifo(repo.appendingPathComponent("scripts/ci/gate.sh").path, 0o644) == 0)
        #expect(try await outcome(repo, pin).changed == ["scripts/ci/gate.sh"])
    }

    @Test func theStopDoesNotBlockOnTheBaseMovingAndNeverSaysRestore() async throws {
        let notice: String? = "aviso: a base mudou (scripts/ci/lint.sh)"
        for mode in [HarnessConfig.Mode.block, .ask, .advisory] {
            var s = HarnessHook.Session()
            let r = await HarnessHook.stop(payload: try stopPayload(), loaded: loaded(harness(mode: mode)), loopRunning: false, files: [],
                                           session: &s, protectChanged: [], protectNotice: notice, run: passing)
            guard case .notice(let m) = r else { Issue.record("\(mode): \(r)"); continue }
            #expect(m.contains("a base mudou"))
            noRestore(m)
            #expect(s.blocks == 0)
        }
        // an agent's change next to it still blocks, with the warning appended
        var s = HarnessHook.Session()
        let r = await HarnessHook.stop(payload: try stopPayload(), loaded: loaded(harness()), loopRunning: false, files: [],
                                       session: &s, protectChanged: ["scripts/ci/gate.sh"], protectNotice: notice, run: passing)
        guard case .block(let m) = r else { Issue.record("\(r)"); return }
        #expect(m.contains("arquivo protegido alterado: scripts/ci/gate.sh") && m.contains("a base mudou"))
    }

    // MARK: the turn's state does not trust `stat` (N8)

    @Test func aSameSizeEditUnderCheckStatMinimalAndTouchIsSeen() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let f = repo.appendingPathComponent("f.txt"), old = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: f.path)
        try await git(["config", "core.checkStat", "minimal"], repo)
        try await git(["config", "core.trustctime", "false"], repo)
        try await git(["update-index", "--refresh"], repo)
        let start = try #require(await HarnessEvidence.snapshot(repo))
        let tree = try #require(await HarnessEvidence.treeHash(repo))
        try "two\n".write(to: f, atomically: false, encoding: .utf8)   // same size as "one\n"
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: f.path)   // `touch -r`
        #expect(try await git(["status", "--porcelain"], repo).isEmpty)   // git itself is fooled
        let end = try #require(await HarnessEvidence.snapshot(repo))
        #expect(HarnessEvidence.turnFiles(start, end, hint: []) == ["f.txt"])
        #expect(await HarnessEvidence.treeHash(repo) != tree)
    }

    @Test(arguments: ["git config core.checkStat minimal", "git config core.trustctime false", "git config core.fsmonitor true",
                      "git config --local core.checkstat minimal", "git -C . config core.trustCtime false"])
    func configuringStatIsABuiltInBlock(_ c: String) {
        let v = HarnessMatcher.evaluate(command: c, config: HarnessConfig(), checkPassed: { _ in false })
        #expect(v.severity == 3 && v.rule == .builtIn(.gitFilters), "\(c): \(v)")
    }

    @Test func readingTheStatConfigIsAllowed() {
        for c in ["git config --get core.checkStat", "git config -l", "git status"] {
            #expect(HarnessMatcher.evaluate(command: c, config: HarnessConfig(), checkPassed: { _ in false }) == .allow, "\(c)")
        }
    }
}
