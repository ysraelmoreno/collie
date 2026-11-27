import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc15 (docs/superpowers/specs/harness3/hc15.md, rev-h4): the owner changes the base and the harness does not block.
/// A pasture (empty `baseBranch`) takes its `@{upstream}` as the tip (never HEAD); a paddock also accepts what it inherited,
/// the file at `merge-base HEAD <tip>`. Real git in temporary repositories (branch `work` is the paddock/pasture, `main`
/// the base); no clock.

private let lint = "scripts/ci/lint.sh"
private func harness() -> HarnessConfig {
    var h = HarnessConfig()
    h.protect = ["scripts/ci/**"]; h.protectMode = .block
    return h
}
@discardableResult private func git(_ args: [String], _ dir: URL) async throws -> String {
    let r = try await GitRunner.run(args, in: dir, timeout: .seconds(30))
    guard r.status == 0 else { throw ProtocolError(code: .internal, message: "git \(args): \(r.stderr)") }
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}
private func commit(_ text: String, on branch: String, _ repo: URL) async throws {
    try await git(["checkout", "-q", branch], repo)
    let u = repo.appendingPathComponent(lint)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: u, atomically: true, encoding: .utf8)
    try await git(["add", "."], repo)
    try await git(["commit", "-qm", text], repo)
}
/// `main` with lint.sh v1 (the pin), branch `work` from it (checked out), with `main` as upstream when asked.
private func repo(upstream: Bool) async throws -> (URL, [String: String]) {
    let r = try await makeRepo()
    try await commit("v1\n", on: "main", r)
    try await git(["checkout", "-qb", "work"], r)
    if upstream { try await git(["branch", "-q", "--set-upstream-to=main"], r) }
    let pin = try #require(await HarnessProtect.blobs(at: "HEAD", config: harness(), git: HarnessProtect.git(in: r)))
    return (r, pin)
}
private func outcome(_ repo: URL, _ pin: [String: String], base: String, git g: HarnessProtect.Git? = nil) async -> HarnessProtect.Outcome {
    let g = g ?? HarnessProtect.git(in: repo)
    let a = await HarnessProtect.accepted(baseBranch: base, config: harness(), git: g)
    return await HarnessProtect.outcome(baseline: pin, accepted: a, config: harness(), root: repo, git: g)
}
private let warned = HarnessProtect.Outcome(changed: [], baseMoved: [lint])
private let blocked = HarnessProtect.Outcome(changed: [lint], baseMoved: [])

@Suite struct HarnessBaseMovedTests {
    // MARK: pasture (empty baseBranch)

    @Test func pastureWithUpstreamTakesTheUpstreamAsTip() async throws {
        let (r, pin) = try await repo(upstream: true)
        defer { try? FileManager.default.removeItem(at: r) }
        try await commit("v2\n", on: "main", r)          // the owner (or a pull) moves the base
        try await git(["checkout", "-q", "work"], r)
        try await git(["merge", "-q", "--ff-only", "main"], r)
        let o = await outcome(r, pin, base: "")
        #expect(o == warned)
        #expect(!(HarnessProtect.baseMovedMessage(o.baseMoved) ?? "").lowercased().contains("restaure"))
    }

    @Test func pastureWithoutUpstreamStillBlocks() async throws {
        let (r, pin) = try await repo(upstream: false)
        defer { try? FileManager.default.removeItem(at: r) }
        try await commit("v2\n", on: "main", r)
        try await git(["checkout", "-q", "work"], r)
        try await git(["merge", "-q", "--ff-only", "main"], r)
        #expect(await HarnessProtect.accepted(baseBranch: "", config: harness(), git: HarnessProtect.git(in: r)).isEmpty)
        #expect(await outcome(r, pin, base: "") == blocked)
    }

    @Test func pastureNeverTakesHeadAsTip() async throws {
        let (r, pin) = try await repo(upstream: true)
        defer { try? FileManager.default.removeItem(at: r) }
        try await commit("agent\n", on: "work", r)       // the agent's own commit: HEAD has it, the upstream does not
        #expect(await outcome(r, pin, base: "") == blocked)
    }

    // MARK: paddock (baseBranch set)

    @Test func paddockMergedV2AndOwnerWentToV3OnlyWarns() async throws {
        let (r, pin) = try await repo(upstream: false)
        defer { try? FileManager.default.removeItem(at: r) }
        try await commit("v2\n", on: "main", r)
        try await git(["checkout", "-q", "work"], r)
        try await git(["merge", "-q", "--no-edit", "main"], r)
        try await commit("v3\n", on: "main", r)          // the shared ref moves at once
        try await git(["checkout", "-q", "work"], r)
        #expect(await HarnessProtect.accepted(baseBranch: "main", config: harness(), git: HarnessProtect.git(in: r)).count == 2)
        #expect(await outcome(r, pin, base: "main") == warned)
    }

    @Test func paddockEqualToTheTipStillWarns() async throws {
        let (r, pin) = try await repo(upstream: false)
        defer { try? FileManager.default.removeItem(at: r) }
        try await commit("v2\n", on: "main", r)
        try await git(["checkout", "-q", "work"], r)
        try await git(["merge", "-q", "--no-edit", "main"], r)
        #expect(await outcome(r, pin, base: "main") == warned)
    }

    @Test func paddockAgentsOwnCommitStillBlocks() async throws {
        let (r, pin) = try await repo(upstream: false)
        defer { try? FileManager.default.removeItem(at: r) }
        try await commit("v2\n", on: "main", r)
        try await commit("agent\n", on: "work", r)       // never an ancestor of the tip: the merge-base keeps v1
        #expect(await outcome(r, pin, base: "main") == blocked)
    }

    @Test func failedMergeBaseFallsBackToTheTipOnly() async throws {
        let (r, pin) = try await repo(upstream: false)
        defer { try? FileManager.default.removeItem(at: r) }
        try await commit("v2\n", on: "main", r)
        try await git(["checkout", "-q", "work"], r)
        try await git(["merge", "-q", "--no-edit", "main"], r)
        try await commit("v3\n", on: "main", r)
        try await git(["checkout", "-q", "work"], r)
        let real = HarnessProtect.git(in: r)
        let noMergeBase: HarnessProtect.Git = { args in args.first == "merge-base" ? nil : await real(args) }
        #expect(await HarnessProtect.accepted(baseBranch: "main", config: harness(), git: noMergeBase).count == 1)
        #expect(await outcome(r, pin, base: "main", git: noMergeBase) == blocked)
    }

    @Test func missingBaseBranchAcceptsNothing() async throws {
        let (r, _) = try await repo(upstream: true)
        defer { try? FileManager.default.removeItem(at: r) }
        #expect(await HarnessProtect.accepted(baseBranch: "gone", config: harness(), git: HarnessProtect.git(in: r)).isEmpty)
    }

    // MARK: `!` never moves

    @Test func unreadableFileIsNeverBaseMoved() async throws {
        let (r, pin) = try await repo(upstream: false)
        defer { try? FileManager.default.removeItem(at: r) }
        let p = r.appendingPathComponent(lint).path
        try FileManager.default.removeItem(atPath: p)
        try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: false)   // not a plain file: "!"
        let o = await HarnessProtect.outcome(baseline: pin, accepted: [[lint: "!"]], config: harness(), root: r,
                                             git: HarnessProtect.git(in: r))
        #expect(o == blocked)
    }
}
