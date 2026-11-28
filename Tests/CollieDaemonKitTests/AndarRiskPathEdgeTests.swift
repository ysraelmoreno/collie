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

private func stats(_ paths: String...) -> AndarDiffStats { AndarDiffStats(entries: paths.map { .init(path: $0, added: 1, deleted: 0, binary: false) }) }
private func rules(deny: [String] = []) -> LandRules { LandRules(auto: LandAuto(maxFiles: 10, maxLines: 100, denyPaths: deny, allowPaths: andarTestAllow)) }

/// A real repository with one commit; `read` is the stats of HEAD against `base`.
private struct Repo {
    let root: URL, host: LoopFakeHost
    static func make() async throws -> Repo {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("andar-edge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let root = d.resolvingSymlinksInPath()
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(root, "add", ".")
        try await git(root, "commit", "-qm", "init")
        return Repo(root: root, host: LoopFakeHost(dir: root))
    }
    func head() async throws -> String { try await git(root, "rev-parse", "HEAD") }
    func commitAll() async throws { try await git(root, "add", "-A"); try await git(root, "commit", "-qm", "c") }
    func read(_ base: String) async throws -> AndarDiffStats? {
        await AndarDiffStats.read(base: base, tree: try await git(root, "rev-parse", "HEAD^{tree}"), dir: root, host: host)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

/// r5-6: the paths the risk rule missed: `.collie` itself, `dir/**` against `dir`, and symlinks (mode `120000`).
struct AndarRiskPathEdgeTests {
    @Test func exactDotCollieIsBuiltIn() {
        #expect(AndarRisk.decide(stats: stats(".collie"), rules: rules()) == .ask([.builtInPath(".collie")]))
    }

    @Test func dotCollieAnyCaseIsBuiltIn() {
        #expect(AndarRisk.decide(stats: stats(".Collie"), rules: rules()) == .ask([.builtInPath(".Collie")]))
        #expect(AndarRisk.decide(stats: stats(".COLLIE/x"), rules: rules()) == .ask([.builtInPath(".COLLIE/x")]))
    }

    @Test func nestedDotCollieIsNot() {
        #expect(AndarRisk.decide(stats: stats("docs/.collie", ".collie2", "docs/.collie/x"), rules: rules()) == .auto)
    }

    @Test func denyGlobMatchesTheDirectoryItself() {
        #expect(AndarRisk.decide(stats: stats("secrets"), rules: rules(deny: ["secrets/**"])) == .ask([.deniedPath("secrets", "secrets/**")]))
        #expect(AndarRisk.decide(stats: stats("Secrets"), rules: rules(deny: ["secrets/**"])) == .ask([.deniedPath("Secrets", "secrets/**")]))
        #expect(AndarRisk.decide(stats: stats("secretsx", "a/secrets"), rules: rules(deny: ["secrets/**"])) == .auto)
        #expect(PersonaRouter.matches(glob: "secrets/**", path: "secrets") == false)   // the router keeps its meaning
    }

    @Test func realSymlinkAsksEvenWithCuratorOk() async throws {
        let repo = try await Repo.make()
        defer { repo.remove() }
        let base = try await repo.head()
        try FileManager.default.createSymbolicLink(atPath: repo.root.appendingPathComponent("link").path, withDestinationPath: "/etc")
        try await repo.commitAll()
        let read = try await repo.read(base)
        let s = try #require(read)
        #expect(s.symlinks == ["link"] && s.files == 1 && s.lines == 1)
        let risk = AndarRisk.decide(stats: s, rules: rules())
        #expect(risk == .ask([.symlink("link")]))
        #expect(AndarRisk.combine(risk, .ok) == .ask([.symlink("link")]))
    }

    @Test func dotCollieSymlinkIsBuiltInAndSymlink() async throws {
        let repo = try await Repo.make()
        defer { repo.remove() }
        let base = try await repo.head()
        try FileManager.default.createSymbolicLink(atPath: repo.root.appendingPathComponent(".collie").path, withDestinationPath: "/tmp")
        try await repo.commitAll()
        let read = try await repo.read(base)
        let s = try #require(read)
        #expect(AndarRisk.decide(stats: s, rules: rules()) == .ask([.symlink(".collie"), .builtInPath(".collie")]))   // r5-7: symlink first
    }

    @Test func plainFileStaysAuto() async throws {
        let repo = try await Repo.make()
        defer { repo.remove() }
        let base = try await repo.head()
        try "two\n".write(to: repo.root.appendingPathComponent("g.txt"), atomically: true, encoding: .utf8)
        try await repo.commitAll()
        let read = try await repo.read(base)
        let s = try #require(read)
        #expect(s.symlinks.isEmpty)
        #expect(AndarRisk.decide(stats: s, rules: rules()) == .auto)
    }

    @Test func rawUnreadableIsNil() {
        func raw(_ out: String, status: Int32 = 0, cut: Bool = false) -> [String]? {
            AndarDiffStats.parseSymlinks(ProcessResult(status: status, stdout: out, stderr: "", truncated: cut))
        }
        let ok = ":000000 120000 0000000 abcdef0 A\0l\0:100644 100644 1111111 2222222 M\0f\0"
        #expect(raw(ok) == ["l"])
        #expect(raw(ok, cut: true) == nil && raw(ok, status: 128) == nil)
        #expect(raw(":000000 120000 0 a A\0") == nil)        // a header without its path
        #expect(raw("garbage\0p\0") == nil)
        #expect(raw("") == [])
    }

    @Test func cardShowsTheSymlinkReason() {
        let m = AndarRisk.Reason.symlink("evil\nlink").message
        #expect(m.contains("evil?link") && m.contains("symlink") && !m.contains("\n"))
    }
}
