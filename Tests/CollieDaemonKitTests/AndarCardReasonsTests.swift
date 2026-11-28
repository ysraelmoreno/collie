import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func entry(_ p: String, binary: Bool = false) -> AndarDiffStats.Entry { .init(path: p, added: binary ? 0 : 1, deleted: 0, binary: binary) }
private func rules(_ files: Int = 100, _ lines: Int = 1000, deny: [String] = []) -> LandRules {
    LandRules(auto: LandAuto(maxFiles: files, maxLines: lines, denyPaths: deny, allowPaths: andarTestAllow))
}
private func reasons(_ d: AndarRisk.Decision) -> [AndarRisk.Reason] { if case .ask(let r) = d { r } else { [] } }
private func card(_ rs: [AndarRisk.Reason]) -> [String] {
    AndarDecision(andarHead: "h", baseCommit: "b", treeHash: "t", reasons: rs.map(\.message), stats: nil, curator: [], createdAt: Date(timeIntervalSince1970: 1)).reasons
}
private func raw(_ out: String) -> ProcessResult { ProcessResult(status: 0, stdout: out, stderr: "", truncated: false) }

/// r5-7: the card never hides a strong reason (one cut, strongest first, "and N more" last), and a submodule asks.
struct AndarCardReasonsTests {
    @Test func symlinkSurvivesThirteenBinaries() {
        let bins = "abcdefghijklm".map { entry("\($0).png", binary: true) }
        let s = AndarDiffStats(entries: bins + [entry("z")], symlinks: ["z"])
        let r = reasons(AndarRisk.decide(stats: s, rules: rules()))
        #expect(r.first == .symlink("z") && r.count == 14)
        let c = card(r)
        #expect(c.count == AndarDecision.maxReasons)
        #expect(c.first == AndarRisk.Reason.symlink("z").message)
        #expect(c.last == AndarRisk.Reason.moreFiles(3).message)   // 14 reasons, 11 shown: 3 binaries left out
    }

    @Test func priorityOrderAcrossGroups() {
        let s = AndarDiffStats(entries: [entry("b.png", binary: true), entry(".github/x"), entry("collie-work.json"), entry("sub"), entry("l"), entry("a.png", binary: true)],
                               symlinks: ["l"], submodules: ["sub"])
        let r = reasons(AndarRisk.decide(stats: s, rules: rules(2, 1000, deny: [".github/**"])))
        #expect(r == [.symlink("l"), .submodule("sub"), .builtInPath("collie-work.json"), .deniedPath(".github/x", ".github/**"),
                      .tooManyFiles(6, 2), .binaryFile("a.png"), .binaryFile("b.png")])
    }

    @Test func curatorIsCutBeforeAStrongReason() {
        let s = AndarDiffStats(entries: [entry("l")], symlinks: ["l"])
        let r = reasons(AndarRisk.combine(AndarRisk.decide(stats: s, rules: rules()), .ask((0..<20).map { "c\($0)" })))
        #expect(r.first == .symlink("l") && r.last == .curator("c19"))
        let c = card(r)
        #expect(c.first == AndarRisk.Reason.symlink("l").message && c.last == AndarRisk.Reason.moreFiles(10).message)
    }

    @Test func noCutAtOrBelowTheCap() {
        let rs: [AndarRisk.Reason] = (0..<AndarDecision.maxReasons).map { .binaryFile("f\($0)") }
        #expect(card(rs) == rs.map(\.message))
        #expect(!card(rs).contains(AndarRisk.Reason.moreFiles(1).message))
    }

    @Test func oneCapOnly() {
        // the decide keeps every reason: no second limit before the card's
        let s = AndarDiffStats(entries: (0..<60).map { entry(String(format: "%02d.bin", $0), binary: true) })
        let r = reasons(AndarRisk.decide(stats: s, rules: rules()))
        #expect(r.count == 60 && !r.contains(.moreFiles(10)))
        let c = card(r)
        #expect(c.count == AndarDecision.maxReasons && c.last == AndarRisk.Reason.moreFiles(60 - AndarDecision.maxReasons + 1).message)
    }

    @Test func gitlinkAsksEvenWithCuratorOk() {
        let s = AndarDiffStats(entries: [entry("vendor/lib")], submodules: ["vendor/lib"])
        #expect(s.lines == 1)   // a bump counts as one line
        let risk = AndarRisk.decide(stats: s, rules: rules())
        #expect(risk == .ask([.submodule("vendor/lib")]))
        #expect(AndarRisk.combine(risk, .ok) == .ask([.submodule("vendor/lib")]))
    }

    @Test func gitmodulesAsks() {
        #expect(AndarRisk.decide(stats: AndarDiffStats(entries: [entry(".gitmodules")]), rules: rules()) == .ask([.submodule(".gitmodules")]))
        #expect(AndarRisk.decide(stats: AndarDiffStats(entries: [entry("docs/.gitmodules")]), rules: rules()) == .auto)
    }

    @Test func rawReadsGitlinksOnEitherSide() {
        let out = ":160000 160000 1111111 2222222 M\0a\0:000000 160000 0000000 3333333 A\0b\0:160000 000000 4444444 0000000 D\0c\0"
            + ":100644 100644 5555555 6666666 M\0f\0:120000 120000 7777777 8888888 M\0l\0"
        let m = AndarDiffStats.parseRaw(raw(out))
        #expect(m?.submodules == ["a", "b", "c"] && m?.symlinks == ["l"])
    }

    @Test func gitlinkMissingFromNumstatStillAsks() {
        let s = AndarDiffStats(entries: [], submodules: ["sub"])
        #expect(AndarRisk.decide(stats: s, rules: rules()) == .ask([.submodule("sub")]))
    }

    @Test func submoduleMessageIsSafe() {
        let m = AndarRisk.Reason.submodule("evil\nsub").message
        #expect(m.contains("evil?sub") && !m.contains("\n"))
    }
}
