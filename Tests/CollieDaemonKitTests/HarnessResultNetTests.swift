import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc10 (docs/superpowers/specs/harness3/hc10.md): the result net of `protect` does not go blind. Each base file is
/// hashed on its own (gone, unreadable or not a regular file is changed), a failed batch is fail-closed, git's filters
/// stay off (`hash-object --no-filters`, `git status` through `loopGit`), and configuring them blocks. Real git in a
/// temporary repository; fake runners; no clock.

private func harness(protect: [String] = ["scripts/ci/**"]) -> HarnessConfig {
    var h = HarnessConfig()
    h.protect = protect; h.protectMode = .block
    return h
}
private func verdict(_ command: String) -> HarnessVerdict {
    HarnessMatcher.evaluate(command: command, config: harness(), root: "/r/field-x", checkPassed: { _ in false })
}
private func blocksAsFilters(_ v: HarnessVerdict) -> Bool { v.severity == 3 && v.rule == .builtIn(.gitFilters) }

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
/// A repository with `scripts/ci/lint.sh`, `scripts/ci/README` and `docs/a.md` committed: its root and the base commit.
private func protectedRepo() async throws -> (URL, String) {
    let repo = try await makeRepo()
    try write("exit 1\n", "scripts/ci/lint.sh", in: repo)
    try write("readme\n", "scripts/ci/README", in: repo)
    try write("doc\n", "docs/a.md", in: repo)
    try await git(["add", "."], repo)
    try await git(["commit", "-m", "base"], repo)
    return (repo, try await git(["rev-parse", "HEAD"], repo))
}
private func changed(_ repo: URL, _ base: String, git: HarnessProtect.Git? = nil) async -> [String] {
    await HarnessProtect.changed(base: base, config: harness(), root: repo, git: git)
}
/// A clean filter that hands git the committed content back, as `.git/info/attributes` applies it to `scripts/ci/*`.
private func plantFilter(_ repo: URL) async throws {
    try await git(["config", "filter.x.clean", "git show HEAD:%f"], repo)
    try write("scripts/ci/* filter=x\n", ".git/info/attributes", in: repo)
}

@Suite struct HarnessResultNetTests {
    // MARK: per file

    @Test func anUntouchedBaseIsNotAccused() async throws {
        let (repo, base) = try await protectedRepo()
        #expect(await changed(repo, base) == [])
    }

    @Test func aBaseFileWithModeZeroIsChanged() async throws {
        let (repo, base) = try await protectedRepo()
        let readme = repo.appendingPathComponent("scripts/ci/README").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: readme)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: readme) }
        try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
        // the unreadable file no longer hides the other one's edit
        #expect(await changed(repo, base) == ["scripts/ci/README", "scripts/ci/lint.sh"])
    }

    @Test func aRemovedBaseFileIsChanged() async throws {
        let (repo, base) = try await protectedRepo()
        try FileManager.default.removeItem(at: repo.appendingPathComponent("scripts/ci/README"))
        #expect(await changed(repo, base) == ["scripts/ci/README"])
    }

    @Test func aFIFOInPlaceOfABaseFileIsChangedWithoutOpeningIt() async throws {
        let (repo, base) = try await protectedRepo()
        let p = repo.appendingPathComponent("scripts/ci/README").path
        try FileManager.default.removeItem(atPath: p)
        #expect(mkfifo(p, 0o644) == 0)
        #expect(await changed(repo, base) == ["scripts/ci/README"])
    }

    @Test func aFolderInPlaceOfABaseFileIsChanged() async throws {
        let (repo, base) = try await protectedRepo()
        let u = repo.appendingPathComponent("scripts/ci/README")
        try FileManager.default.removeItem(at: u)
        try write("x\n", "scripts/ci/README/inner", in: repo)
        #expect(await changed(repo, base).contains("scripts/ci/README"))
    }

    // MARK: fail-closed batch

    @Test func aFailedHashObjectAccusesEveryFileItOwed() async throws {
        let (repo, base) = try await protectedRepo()
        let real = HarnessProtect.git(in: repo)
        let failing: HarnessProtect.Git = { args in args.first == "hash-object" ? nil : await real(args) }
        #expect(await changed(repo, base, git: failing) == ["scripts/ci/README", "scripts/ci/lint.sh"])
    }

    @Test func aShortHashObjectOutputIsFailClosedToo() async throws {
        let (repo, base) = try await protectedRepo()
        let real = HarnessProtect.git(in: repo)
        let short: HarnessProtect.Git = { args in
            guard args.first == "hash-object" else { return await real(args) }
            return (await real(args))?.split(separator: "\n").first.map { $0 + "\n" }
        }
        #expect(await changed(repo, base, git: short) == ["scripts/ci/README", "scripts/ci/lint.sh"])
    }

    @Test func withoutProtectNothingIsRead() async throws {
        let none: HarnessProtect.Git = { args in Issue.record("git ran: \(args)"); return nil }
        let out = await HarnessProtect.changed(base: "HEAD", config: HarnessConfig(), root: URL(fileURLWithPath: "/nonexistent"), git: none)
        #expect(out == [])
    }

    // MARK: filters off

    @Test func aCleanFilterDoesNotHideAnEditFromProtect() async throws {
        let (repo, base) = try await protectedRepo()
        try await plantFilter(repo)
        try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
        // the filter really blinds plain git: hash-object without --no-filters sees the base blob
        let filtered = try await git(["hash-object", "scripts/ci/lint.sh"], repo)
        let committed = try await git(["rev-parse", "\(base):scripts/ci/lint.sh"], repo)
        #expect(filtered == committed)
        #expect(await changed(repo, base) == ["scripts/ci/lint.sh"])
    }

    @Test func aCleanFilterDoesNotHideAnEditFromTheSnapshot() async throws {
        let (repo, _) = try await protectedRepo()
        try await plantFilter(repo)
        let before = try #require(await HarnessEvidence.snapshot(repo))
        let treeBefore = await HarnessEvidence.treeHash(repo)
        try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
        let after = try #require(await HarnessEvidence.snapshot(repo))
        #expect(HarnessEvidence.changed(before, after).contains("scripts/ci/lint.sh"))
        #expect(await HarnessEvidence.treeHash(repo) != treeBefore)
    }

    @Test func theSnapshotNeverOpensAFIFO() async throws {
        let (repo, _) = try await protectedRepo()
        #expect(mkfifo(repo.appendingPathComponent("pipe").path, 0o644) == 0)
        #expect(HarnessEvidence.contentHash(repo.appendingPathComponent("pipe")) == "-")
        let s = try #require(await HarnessEvidence.snapshot(repo))   // returns: git skips it or lists it unread
        #expect(s["pipe"] == nil || s["pipe"] == "??:-")
    }

    // MARK: lexical: configuring the drivers

    @Test func configuringAFilterOrTheAttributesOrFsmonitorBlocks() {
        for c in ["git config filter.x.clean 'git show HEAD:%f'", "git config --local filter.x.smudge cat",
                  "git config core.attributesFile /tmp/attrs", "git config core.fsmonitor /tmp/m.sh",
                  "git config --unset filter.x.clean", "git config set filter.x.process y",
                  "git config core.hooksPath /tmp/h"] {
            let v = verdict(c)
            #expect(v.severity == 3, "\(c)")
        }
        #expect(blocksAsFilters(verdict("git config filter.x.clean 'git show HEAD:%f'")))
        #expect(blocksAsFilters(verdict("git config core.attributesFile /tmp/attrs")))
        #expect(blocksAsFilters(verdict("git -C . config core.fsmonitor true")))
    }

    @Test func unrelatedOrReadOnlyConfigIsAllowed() {
        #expect(verdict("git config user.name x") == .allow)
        #expect(verdict("git config --get filter.lfs.clean") == .allow)
        #expect(verdict("git config core.editor vim") == .allow)
    }

    @Test func writingInfoAttributesBlocks() {
        for c in ["echo 'scripts/ci/* filter=x' > .git/info/attributes", "printf x >> /Users/u/repo/.git/info/attributes",
                  "cp /tmp/a ../../.git/info/attributes", "tee -a .git/info/attributes < /tmp/a"] {
            #expect(blocksAsFilters(verdict(c)), "\(c)")
        }
        #expect(verdict("echo x > docs/attributes.md") == .allow)
    }
}
