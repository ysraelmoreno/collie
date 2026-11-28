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

private let shaA = "1111111111111111111111111111111111111111", shaB = "2222222222222222222222222222222222222222"
private func rules() -> LandRules { LandRules(auto: LandAuto(maxFiles: 10, maxLines: 100, allowPaths: andarTestAllow)) }

/// A real repository; `gitlink`: a `sub` gitlink at `shaA` (and a `.gitmodules` with `ignore`, when given) in the base.
private struct Repo {
    let root: URL, host: LoopFakeHost
    static func make(gitlink: Bool, ignore: String? = nil) async throws -> Repo {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("andar-subignore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let root = d.resolvingSymlinksInPath()
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        if let ignore {
            try "[submodule \"sub\"]\n\tpath = sub\n\turl = ./sub\n\tignore = \(ignore)\n"
                .write(to: root.appendingPathComponent(".gitmodules"), atomically: true, encoding: .utf8)
        }
        try await git(root, "add", ".")
        if gitlink { try await git(root, "update-index", "--add", "--cacheinfo", "160000,\(shaA),sub") }
        try await git(root, "commit", "-qm", "init")
        return Repo(root: root, host: LoopFakeHost(dir: root))
    }
    func head() async throws -> String { try await git(root, "rev-parse", "HEAD") }
    func bump() async throws {
        try await git(root, "update-index", "--cacheinfo", "160000,\(shaB),sub")
        try await git(root, "commit", "-qm", "bump")
    }
    func read(_ base: String) async throws -> AndarDiffStats? {
        await AndarDiffStats.read(base: base, tree: try await git(root, "rev-parse", "HEAD^{tree}"), dir: root, host: host)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

/// r5-8 (rev-w5f): `ignore = all` (the `.gitmodules`' or the config's) must not hide a gitlink bump from the risk rule.
struct AndarSubmoduleIgnoreTests {
    @Test func gitmodulesIgnoreAllStillAsks() async throws {
        let repo = try await Repo.make(gitlink: true, ignore: "all")
        defer { repo.remove() }
        let base = try await repo.head()
        try await repo.bump()
        let s = try #require(try await repo.read(base))
        #expect(s.submodules == ["sub"], "\(s)")
        #expect(AndarRisk.decide(stats: s, rules: rules()) == .ask([.submodule("sub")]))
    }

    @Test func configIgnoreSubmodulesAllStillAsks() async throws {
        let repo = try await Repo.make(gitlink: true)
        defer { repo.remove() }
        try await git(repo.root, "config", "diff.ignoreSubmodules", "all")
        let base = try await repo.head()
        try await repo.bump()
        let s = try #require(try await repo.read(base))
        #expect(s.submodules == ["sub"], "\(s)")
        #expect(AndarRisk.decide(stats: s, rules: rules()) == .ask([.submodule("sub")]))
    }

    @Test func noSubmoduleStaysAuto() async throws {
        let repo = try await Repo.make(gitlink: false)
        defer { repo.remove() }
        try await git(repo.root, "config", "diff.ignoreSubmodules", "all")
        let base = try await repo.head()
        try "two\n".write(to: repo.root.appendingPathComponent("g.txt"), atomically: true, encoding: .utf8)
        try await git(repo.root, "add", "-A")
        try await git(repo.root, "commit", "-qm", "g")
        let s = try #require(try await repo.read(base))
        #expect(s.submodules.isEmpty && s.files == 1)
        #expect(AndarRisk.decide(stats: s, rules: rules()) == .auto)
    }

    /// The daemon's git (`RouterLoopHost.loopGit`) still hardens a `diff` behind the leading `-c` pairs.
    @Test func routerGitReadsTheBumpToo() async throws {
        let repo = try await Repo.make(gitlink: true, ignore: "all")
        defer { repo.remove() }
        try await git(repo.root, "config", "diff.ignoreSubmodules", "all")
        let base = try await repo.head()
        try await repo.bump()
        let tree = try await git(repo.root, "rev-parse", "HEAD^{tree}")
        let r = try await RouterLoopHost.loopGit(["-c", "diff.ignoreSubmodules=none", "diff", "--ignore-submodules=none", "--raw", "-z",
                                                  "--no-renames", "\(base)^{tree}", tree], in: repo.root, profile: nil)
        #expect(AndarDiffStats.parseRaw(r)?.submodules == ["sub"], "\(r.stdout) \(r.stderr)")
    }
}
