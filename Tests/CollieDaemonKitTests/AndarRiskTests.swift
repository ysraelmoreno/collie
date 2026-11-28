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

private func entry(_ path: String, _ added: Int = 1, _ deleted: Int = 0, binary: Bool = false) -> AndarDiffStats.Entry {
    .init(path: path, added: added, deleted: deleted, binary: binary)
}
private func stats(_ e: AndarDiffStats.Entry...) -> AndarDiffStats { AndarDiffStats(entries: e) }
private func rules(_ files: Int = 10, _ lines: Int = 100, deny: [String] = ["scripts/ci/**", ".github/**"]) -> LandRules {
    LandRules(auto: LandAuto(maxFiles: files, maxLines: lines, denyPaths: deny, allowPaths: andarTestAllow))
}
private func reasons(_ d: AndarRisk.Decision) -> [AndarRisk.Reason] {
    if case .ask(let r) = d { return r }
    return []
}

/// A real repository with `main` (one commit) and helpers to commit, read trees and the pre-check's tree.
private struct Repo {
    let root: URL
    let host: LoopFakeHost

    static func make() async throws -> Repo {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("andar-risk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let root = d.resolvingSymlinksInPath()
        let r = Repo(root: root, host: LoopFakeHost(dir: root))
        try await git(root, "init", "-q", "-b", "main")
        try await r.write("f.txt", "one\n")
        try await git(root, "add", ".")
        try await git(root, "commit", "-qm", "init")
        return r
    }
    func write(_ file: String, _ text: String) async throws {
        let u = root.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: u, atomically: true, encoding: .utf8)
    }
    func commit(_ files: [String: String], _ msg: String = "c") async throws {
        for (f, t) in files { try await write(f, t) }
        try await git(root, "add", "-A")
        try await git(root, "commit", "-qm", msg)
    }
    func head() async throws -> String { try await git(root, "rev-parse", "HEAD") }
    func tree(_ rev: String = "HEAD") async throws -> String { try await git(root, "rev-parse", "\(rev)^{tree}") }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

struct AndarRiskTests {
    // MARK: decide

    @Test func noAutoRuleAsksForAnySize() {
        for n in [1, 100_000] {
            #expect(AndarRisk.decide(stats: stats(entry("a.swift", n)), rules: LandRules()) == .ask([.noAutoRule]))
        }
        #expect(AndarRisk.decide(stats: nil, rules: LandRules()) == .ask([.noAutoRule]))
    }

    @Test func limitsAreInclusive() {
        let s = stats(entry("a", 50), entry("b", 25, 25))
        #expect(AndarRisk.decide(stats: s, rules: rules(2, 100)) == .auto)
    }

    @Test func oneFileOverAsks() {
        let s = stats(entry("a"), entry("b"), entry("c"))
        #expect(AndarRisk.decide(stats: s, rules: rules(2, 100)) == .ask([.tooManyFiles(3, 2)]))
    }

    @Test func oneLineOverAsks() {
        let s = stats(entry("a", 60), entry("b", 20, 21))
        #expect(AndarRisk.decide(stats: s, rules: rules(2, 100)) == .ask([.tooManyLines(101, 100)]))
    }

    @Test func bothOverListsBothInStableOrder() {
        let s = stats(entry("a", 100), entry("b", 1))
        #expect(AndarRisk.decide(stats: s, rules: rules(1, 100)) == .ask([.tooManyFiles(2, 1), .tooManyLines(101, 100)]))
    }

    @Test func deniedPathNamesItsGlob() {
        let d = AndarRisk.decide(stats: stats(entry(".github/workflows/x.yml")), rules: rules())
        #expect(d == .ask([.deniedPath(".github/workflows/x.yml", ".github/**")]))
    }

    @Test func deniedPathIgnoresCase() {
        let d = AndarRisk.decide(stats: stats(entry("Scripts/CI/run.sh")), rules: rules())
        #expect(d == .ask([.deniedPath("Scripts/CI/run.sh", "scripts/ci/**")]))
        let upperGlob = AndarRisk.decide(stats: stats(entry("scripts/ci/run.sh")), rules: rules(deny: ["SCRIPTS/CI/**"]))
        #expect(upperGlob == .ask([.deniedPath("scripts/ci/run.sh", "SCRIPTS/CI/**")]))
    }

    @Test func denyGlobIsFromTheRoot() {
        #expect(AndarRisk.decide(stats: stats(entry("docs/scripts/ci/x")), rules: rules()) == .auto)
    }

    @Test func builtInPathsAskWithoutDenyPaths() {
        for p in ["collie-work.json", "Collie-Work.JSON", ".collie/memory/x", ".Collie/briefs/y.md"] {
            #expect(AndarRisk.decide(stats: stats(entry(p)), rules: rules(deny: [])) == .ask([.builtInPath(p)]), "\(p)")
        }
        #expect(AndarRisk.decide(stats: stats(entry("docs/collie-work.json")), rules: rules(deny: [])) == .auto)
        #expect(AndarRisk.decide(stats: stats(entry("docs/.collie/x")), rules: rules(deny: [])) == .auto)
    }

    @Test func binaryFileAsks() {
        let d = AndarRisk.decide(stats: stats(entry("img.png", 0, 0, binary: true)), rules: rules())
        #expect(d == .ask([.binaryFile("img.png")]))
    }

    @Test func statsUnavailableAsks() {
        #expect(AndarRisk.decide(stats: nil, rules: rules()) == .ask([.statsUnavailable]))
    }

    // r5-7: no cap here any more: the card's one cut is `AndarDecision.init` (AndarCardReasonsTests)
    @Test func pathReasonsAreAllKeptInOrder() {
        let s = AndarDiffStats(entries: (0..<60).map { entry(String(format: ".github/%02d", $0)) })
        let r = reasons(AndarRisk.decide(stats: s, rules: rules(100, 1000)))
        #expect(r.count == 60)
        #expect(r.first == .deniedPath(".github/00", ".github/**"))
        #expect(r.last == .deniedPath(".github/59", ".github/**"))
    }

    // MARK: combine

    @Test func combineIsExhaustiveAndOnlyRaises() {
        let rule: [AndarRisk.Decision] = [.auto, .ask([.noAutoRule])]
        let curators: [AndarCurator.Verdict?] = [nil, .ok, .ask(["look at x"])]
        for r in rule {
            for c in curators {
                let out = AndarRisk.combine(r, c)
                let expected: AndarRisk.Decision
                switch (r, c) {
                case (.auto, nil), (.auto, .ok?): expected = .auto
                case (.auto, .ask?): expected = .ask([.curator("look at x")])
                case (.ask, .ask?): expected = .ask([.noAutoRule, .curator("look at x")])
                case (.ask, _): expected = .ask([.noAutoRule])
                }
                #expect(out == expected, "\(r) ∘ \(String(describing: c))")
                if case .ask = r { #expect(out != .auto) }
            }
        }
    }

    @Test func combineEmptyCuratorAskStillAsks() {
        #expect(AndarRisk.combine(.auto, .ask([])) == .ask([.curator("")]))
    }

    // MARK: messages

    @Test func messagesAreOneCleanLineInBothLanguages() {
        let all: [AndarRisk.Reason] = [.noAutoRule, .tooManyFiles(3, 2), .tooManyLines(9, 8), .deniedPath("a\nb\u{1b}[31m", ".github/**"),
                                       .builtInPath(".collie/x\r"), .binaryFile("x\t.png"), .statsUnavailable, .moreFiles(3),
                                       .curator("a\nb"), .curator(""), .builtInPath(String(repeating: "a", count: 500))]
        for lang in Lang.allCases {
            L10n.$override.withValue(lang) {
                for r in all {
                    let m = r.message
                    #expect(!m.isEmpty)
                    #expect(!m.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }, "\(m)")
                    #expect(m.count <= 260)
                }
            }
        }
        let pt = L10n.$override.withValue(.pt) { AndarRisk.Reason.tooManyFiles(3, 2).message }
        let en = L10n.$override.withValue(.en) { AndarRisk.Reason.tooManyFiles(3, 2).message }
        #expect(pt == "3 arquivos, o limite é 2" && en == "3 files, the limit is 2")
    }

    @Test func reasonsAreCodable() throws {
        let d = AndarRisk.Decision.ask([.deniedPath("a", "b"), .tooManyLines(2, 1), .curator("c")])
        let back = try JSONDecoder().decode(AndarRisk.Decision.self, from: JSONEncoder().encode(d))
        #expect(back == d)
    }

    // MARK: AndarDiffStats

    @Test func parseRejectsTruncatedErrorAndGarbage() {
        let ok = "1\t2\ta b\0-\t-\tbin\0"
        #expect(AndarDiffStats.parse(ProcessResult(status: 0, stdout: ok, stderr: "", truncated: false))
                == stats(entry("a b", 1, 2), entry("bin", 0, 0, binary: true)))
        #expect(AndarDiffStats.parse(ProcessResult(status: 0, stdout: ok, stderr: "", truncated: true)) == nil)
        #expect(AndarDiffStats.parse(ProcessResult(status: 128, stdout: "", stderr: "bad", truncated: false)) == nil)
        #expect(AndarDiffStats.parse(ProcessResult(status: 0, stdout: "x\t2\tp\0", stderr: "", truncated: false)) == nil)
        #expect(AndarDiffStats.parse(ProcessResult(status: 0, stdout: "1\t2\0", stderr: "", truncated: false)) == nil)
        #expect(AndarDiffStats.parse(ProcessResult(status: 0, stdout: "", stderr: "", truncated: false)) == stats())
    }

    @Test(arguments: [LandMode.merge, .squash, .rebase])
    func readCountsTheResultNotTheRawBranch(mode: LandMode) async throws {
        let repo = try await Repo.make()
        defer { repo.remove() }
        let fork = try await repo.head()
        try await git(repo.root, "checkout", "-q", "-b", "andar")
        try await repo.commit(["shared.txt": "s\n", "own.txt": "o1\no2\n"], "andar")
        let andarHead = try await repo.head()
        try await git(repo.root, "checkout", "-q", "main")
        try await repo.commit(["shared.txt": "s\n"], "base moved")
        let base = try await repo.head()
        #expect(fork != base)
        let wt = repo.root.appendingPathComponent("wt")
        try await git(repo.root, "worktree", "add", "-q", "--detach", wt.path, base)
        guard case .applied(let tree, _) = await AndarMergeSim.apply(mode: mode, in: wt, base: base, andarHead: andarHead, message: "m", host: repo.host) else {
            Issue.record("apply failed"); return
        }
        let s = try #require(await AndarDiffStats.read(base: base, tree: tree, dir: wt, host: repo.host))
        #expect(s == stats(entry("own.txt", 2, 0)))
        #expect(s.files == 1 && s.lines == 2)
    }

    @Test func readHandlesOddNamesAndBinaries() async throws {
        let repo = try await Repo.make()
        defer { repo.remove() }
        let base = try await repo.head()
        let names = ["with space.txt", "acentuação.txt", "new\nline.txt"]
        try await repo.commit(Dictionary(uniqueKeysWithValues: names.map { ($0, "x\n") }))
        try Data([0, 1, 2, 0, 255]).write(to: repo.root.appendingPathComponent("blob.bin"))
        try await git(repo.root, "add", "-A")
        try await git(repo.root, "commit", "-qm", "bin")
        let s = try #require(await AndarDiffStats.read(base: base, tree: try await repo.tree(), dir: repo.root, host: repo.host))
        #expect(Set(s.entries.map(\.path)) == Set(names + ["blob.bin"]))
        #expect(s.entries.first { $0.path == "blob.bin" }?.binary == true)
        #expect(s.lines == 3)
        let d = reasons(AndarRisk.decide(stats: s, rules: rules()))
        #expect(d == [.binaryFile("blob.bin")])
    }

    @Test func readGitErrorIsNilAndAsks() async throws {
        let repo = try await Repo.make()
        defer { repo.remove() }
        let s = await AndarDiffStats.read(base: String(repeating: "0", count: 40), tree: try await repo.tree(), dir: repo.root, host: repo.host)
        #expect(s == nil)
        #expect(AndarRisk.decide(stats: s, rules: rules()) == .ask([.statsUnavailable]))
    }

    @Test func deletedAndRenamedAcrossDenyPathsCount() async throws {
        let repo = try await Repo.make()
        defer { repo.remove() }
        try await repo.commit(["outside.sh": "a\nb\nc\n", "scripts/ci/leave.sh": "d\ne\nf\n", "scripts/ci/gone.sh": "g\n"])
        let base = try await repo.head()
        try await git(repo.root, "mv", "outside.sh", "scripts/ci/inside.sh")
        try await git(repo.root, "mv", "scripts/ci/leave.sh", "left.sh")
        try await git(repo.root, "rm", "-q", "scripts/ci/gone.sh")
        try await git(repo.root, "commit", "-qm", "moves")
        let s = try #require(await AndarDiffStats.read(base: base, tree: try await repo.tree(), dir: repo.root, host: repo.host))
        #expect(Set(s.entries.map(\.path)) == ["outside.sh", "scripts/ci/inside.sh", "scripts/ci/leave.sh", "left.sh", "scripts/ci/gone.sh"])
        let r = reasons(AndarRisk.decide(stats: s, rules: rules()))
        #expect(r == [.deniedPath("scripts/ci/gone.sh", "scripts/ci/**"), .deniedPath("scripts/ci/inside.sh", "scripts/ci/**"),
                      .deniedPath("scripts/ci/leave.sh", "scripts/ci/**")])
    }
}
