import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// r5-10: the `allowPaths` of the older suites' rigs (`auto` without one always asks): every path their andares bring in.
/// The flow suites write it into `collie-work.json` (`andarTestAllowJSON`, at most `maxDenyPaths` entries).
let andarFlowAllow = ["src/**", "docs/**", "a.txt", "c.txt", "x.txt", "y.txt", "moving.txt", "other.txt"]
let andarTestAllowJSON: String = {
    String(decoding: (try? JSONEncoder().encode(andarFlowAllow)) ?? Data("[]".utf8), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
}()
/// The pure `decide` suites' paths, on top.
let andarTestAllow = andarFlowAllow + ["a", "b", "c", "l", "z", "x", "sub", "bin", "link", "secrets", "secretsx", "a/**", "vendor/**",
    ".github/**", ".gitmodules", ".collie2", "scripts/**", "f.txt", "g.txt", "own.txt", "shared.txt", "with space.txt", "a.swift",
    "img.png", "blob.bin", "left.sh", "outside.sh", "??.bin", "acentuação.txt", "new?line.txt"] + "abcdefghijklm".map { "\($0).png" }

private func factory(allow: String?, deny: String = "", curator: Bool = true) -> String {
    let a = allow.map { #","allowPaths":[\#($0)]"# } ?? ""
    return #"{"smoke":"./scripts/check.sh","factory":{"version":1,"land":{"mode":"merge","auto":{"maxFiles":20,"maxLines":500,"denyPaths":[\#(deny)]\#(a)},"curator":\#(curator)}}}"#
}
private func entry(_ p: String) -> AndarDiffStats.Entry { .init(path: p, added: 1, deleted: 0, binary: false) }
private func rules(allow: [String], deny: [String] = []) -> LandRules {
    LandRules(auto: LandAuto(maxFiles: 20, maxLines: 500, denyPaths: deny, allowPaths: allow))
}
private func parseRefusal(_ allow: String) -> Bool {
    if case .failure = ProjectWorkConfig.parse(Data(factory(allow: allow).utf8)) { return true }
    return false
}

/// r5-10 (rev-w5j): the pre-check runs files of the andar's own diff, so `auto` only counts on paths the owner listed.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarAllowPathsTests {
    /// The base with a check script, a build file, a test and docs; the owner pins `allow`; the andar's `edit` runs in its
    /// worktree and is committed; then the landing.
    private func land(allow: String?, deny: String = "", edit: (URL) throws -> Void) async throws -> (Response, PinRig, String) {
        let r = try await PinRig(factory(allow: allow, deny: deny))
        do {
            for (f, t) in ["scripts/check.sh": "./run-tests\n", "Package.swift": "// swift\n", "Tests/XTests.swift": "// test\n",
                           "docs/a.md": "a\n", "src/b.md": "b\n"] {
                let u = r.f.paddock.appendingPathComponent(f)
                try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try t.write(to: u, atomically: true, encoding: .utf8)
            }
            try FakeHome.git(["add", "."], in: r.f.paddock)
            try FakeHome.git(["commit", "-qm", "base"], in: r.f.paddock)
            #expect(try await r.admin().ok)
            let out = await r.shepherd("andar.new")
            #expect(out.ok, "\(out)")
            let dir = r.f.repo.appendingPathComponent(".collie/paddocks/andar-x")
            try edit(dir)
            try FakeHome.git(["add", "-A"], in: dir)
            try FakeHome.git(["commit", "-qm", "andar"], in: dir)
            let before = try r.head()
            return (await r.shepherd("andar.land"), r, before)
        } catch { await r.stop(); throw error }
    }
    private func write(_ dir: URL, _ f: String, _ t: String = "x\n") throws {
        let u = dir.appendingPathComponent(f)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try t.write(to: u, atomically: true, encoding: .utf8)
    }
    private func expectAsk(_ out: Response, _ r: PinRig, before: String, _ reasons: [AndarRisk.Reason]) async throws {
        let o = pinObj(out)
        #expect(out.ok && o["decision"] == .string("ask") && o["landed"] == nil, "\(out)")
        #expect(pinStrings(o["reasons"]) == reasons.map(\.message), "\(o)")
        #expect(try r.head() == before)   // nothing landed
        #expect(r.curator.calls == 0)
        await r.stop()
    }

    /// rev-w5j's scenario: the andar makes its own check pass (`scripts/check.sh`, `Package.swift`, a test emptied).
    @Test func reviewScenarioAsksNotAllowed() async throws {
        let (out, r, before) = try await land(allow: #""docs/**""#) { d in
            try write(d, "scripts/check.sh", "exit 0\n"); try write(d, "Package.swift", "// no tests\n"); try write(d, "Tests/XTests.swift", "")
        }
        try await expectAsk(out, r, before: before, [.notAllowed("Package.swift"), .notAllowed("Tests/XTests.swift"), .notAllowed("scripts/check.sh")])
    }

    @Test func docsOnlyLandsOnItsOwn() async throws {
        let (out, r, before) = try await land(allow: #""docs/**""#) { d in try write(d, "docs/x.md") }
        let o = pinObj(out)
        #expect(o["decision"] == .string("auto") && o["landed"] == .bool(true), "\(out)")
        #expect(try r.head() != before && r.curator.calls == 1)
        await r.stop()
    }

    @Test func oneInsideOneOutsideAsksNamingTheOutside() async throws {
        let (out, r, before) = try await land(allow: #""docs/**""#) { d in try write(d, "docs/x.md"); try write(d, "src/c.md") }
        try await expectAsk(out, r, before: before, [.notAllowed("src/c.md")])
    }

    @Test func renameFromInsideToOutsideAsks() async throws {
        let (out, r, before) = try await land(allow: #""docs/**""#) { d in try FakeHome.git(["mv", "docs/a.md", "src/a.md"], in: d) }
        try await expectAsk(out, r, before: before, [.notAllowed("src/a.md")])
    }

    @Test func renameFromOutsideToInsideAsks() async throws {
        let (out, r, before) = try await land(allow: #""docs/**""#) { d in try FakeHome.git(["mv", "src/b.md", "docs/b.md"], in: d) }
        try await expectAsk(out, r, before: before, [.notAllowed("src/b.md")])
    }

    @Test func removalOutsideAsks() async throws {
        let (out, r, before) = try await land(allow: #""docs/**""#) { d in try FakeHome.git(["rm", "-q", "src/b.md"], in: d) }
        try await expectAsk(out, r, before: before, [.notAllowed("src/b.md")])
    }

    @Test func noAllowListAsks() async throws {
        let (out, r, before) = try await land(allow: nil) { d in try write(d, "docs/x.md") }
        try await expectAsk(out, r, before: before, [.noAllowList])
        #expect(AndarRisk.decide(stats: AndarDiffStats(entries: [entry("docs/x.md")]), rules: rules(allow: [])) == .ask([.noAllowList]))
        #expect(AndarRisk.Reason.noAllowList.message.contains("allowPaths"))
    }

    @Test func denyPathsWinOverAllow() async throws {
        let (out, r, before) = try await land(allow: #""docs/**""#, deny: #""docs/secret/**""#) { d in try write(d, "docs/secret/k.md") }
        try await expectAsk(out, r, before: before, [.deniedPath("docs/secret/k.md", "docs/secret/**")])
        // built-in, symlink, submodule and binary too, on paths the allow list covers
        let s = AndarDiffStats(entries: [entry("docs/l"), entry("docs/.gitmodules"), .init(path: "docs/b.png", added: 0, deleted: 0, binary: true)],
                               symlinks: ["docs/l"], submodules: ["docs/m"])
        #expect(AndarRisk.decide(stats: s, rules: rules(allow: ["docs/**"]))
                == .ask([.symlink("docs/l"), .submodule("docs/m"), .binaryFile("docs/b.png")]))
    }

    @Test func caseInsensitiveMatch() {
        #expect(AndarRisk.decide(stats: AndarDiffStats(entries: [entry("DOCS/x.md")]), rules: rules(allow: ["docs/**"])) == .auto)
        #expect(AndarRisk.decide(stats: AndarDiffStats(entries: [entry("docs/x.md")]), rules: rules(allow: ["Docs/**"])) == .auto)
        #expect(AndarRisk.decide(stats: AndarDiffStats(entries: [entry("README.md")]), rules: rules(allow: ["readme.md"])) == .auto)
    }

    /// A glob that reaches the whole root or Collie's files fails the whole `auto` (the file does not parse: no auto, ask).
    @Test func rootOrCollieAllowIsRefused() {
        for bad in [#""**""#, #""*""#, #"".collie/**""#, #""collie-work.json""#, #""../x/**""#, #""/abs/**""#, #""*/**""#, #""**.swift""#, #""?/**""#,
                    #"".COLLIE/x""#, #"".git/**""#, #""docs/**","**""#] {
            #expect(parseRefusal(bad), "\(bad)")
        }
        if case .failure(let e) = ProjectWorkConfig.parse(Data(factory(allow: #""**""#).utf8)) {
            #expect("\(e)".contains("allowPaths"))
        } else { Issue.record("** parsed") }
        #expect(!parseRefusal(#""docs/**","README.md","Sources/Feature/**","*.md""#))
        // a hand-built rule with only refused entries is no allow list
        #expect(AndarRisk.decide(stats: AndarDiffStats(entries: [entry("a")]), rules: rules(allow: ["**", "*"])) == .ask([.noAllowList]))
    }

    @Test func allowIsInThePinHash() async throws {
        let r = try await PinRig(factory(allow: #""docs/**""#))
        do {
            #expect(try await r.admin().ok)
            try r.commit("collie-work.json", factory(allow: #""docs/**","src/**""#), in: r.f.paddock)   // widened after the pin
            try await r.makeAndar { _ in "docs/x.md" }
            let before = try r.head()
            try await expectAsk(await r.shepherd("andar.land"), r, before: before, [.autoNotPinned(changed: true)])
        } catch { await r.stop(); throw error }
        let a = LandPinInput(land: rules(allow: ["docs/**", "B/**"])).hash
        #expect(a == LandPinInput(land: rules(allow: ["b/**", "DOCS/**"])).hash)   // order and case do not count
        #expect(a != LandPinInput(land: rules(allow: ["docs/**"])).hash)
    }

    @Test func manyOutsideAreCutOnce() {
        let s = AndarDiffStats(entries: (0..<20).map { entry("src/f\(String(format: "%02d", $0))") })
        guard case .ask(let rs) = AndarRisk.decide(stats: s, rules: rules(allow: ["docs/**"])) else { Issue.record("auto"); return }
        #expect(rs.first == .notAllowed("src/f00") && rs.count == 20)
        let card = AndarDecision(andarHead: "h", baseCommit: "b", treeHash: "t", reasons: rs.map(\.message), stats: nil, curator: [],
                                 createdAt: Date(timeIntervalSince1970: 1)).reasons
        #expect(card.first == AndarRisk.Reason.notAllowed("src/f00").message && card.count == AndarDecision.maxReasons
                && card.last == AndarDecision.more(20 - AndarDecision.maxReasons + 1))
    }

    /// `--show` hands the app the allow list, shown before the pin button.
    @Test func showListsAllowPaths() async throws {
        try await withPinRig(factory(allow: #""docs/**""#)) { r in
            let o = pinObj(try await r.admin(["show": .bool(true)]))
            guard case .object(let a)? = o["auto"] else { Issue.record("\(o)"); return }
            #expect(a["allowPaths"] == .array([.string("docs/**")]))
        }
    }
}
