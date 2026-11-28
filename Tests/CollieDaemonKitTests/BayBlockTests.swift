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

private let land = #""smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge"}}"#
private func deny(_ mode: String) -> String {
    #"{\#(land),"harness":{"guardrails":{"deny":[{"match":"collie bay land*","mode":"\#(mode)","message":"landing só depois da revisão"}]}}}"#
}
private let noHarness = "{\(land)}"
/// A harness that does not touch the land: the paddock has one, its rule elsewhere.
private let otherHarness = #"{\#(land),"harness":{"guardrails":{"deny":[{"match":"rm -rf*","mode":"block"}]}}}"#

/// The pre-check's runner: its calls counted.
private actor CountingRunner: BayCheckRunner {
    var calls = 0
    func run(command: String, in dir: URL, timeout: Duration, priority: CheckGate.Priority) async throws(ProtocolError) -> ProcessResult {
        calls += 1
        return ProcessResult(status: 0, stdout: "ok", stderr: "", truncated: false)
    }
}

/// A repository with the paddock's worktree on `collie/p` (`collie-work.json` committed there), a bay `a` on
/// `collie/bay/a` cut from it, and a daemon root of its own (where the pins live).
private struct Repo {
    let root: URL, paddockDir: URL, daemon: URL, paddock: Paddock, host: LoopFakeHost
    let integrators = PaddockIntegrators()

    static func make(_ paddockFile: String) async throws -> Repo {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("bay-block-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let top = d.resolvingSymlinksInPath(), root = top.appendingPathComponent("repo"), pd = root.appendingPathComponent(".collie/paddocks/p")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let r = Repo(root: root, paddockDir: pd, daemon: top.appendingPathComponent("daemon"),
                     paddock: Paddock(id: UUID(), name: "p", repoRoot: root.path, path: pd.path, branch: "collie/p", baseBranch: "main"),
                     host: LoopFakeHost(dir: root))
        try await git(root, "init", "-q", "-b", "main")
        try "one\n".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try await git(root, "add", ".")
        try await git(root, "commit", "-qm", "init")
        try await git(root, "worktree", "add", "-q", "-b", "collie/p", pd.path)
        try await r.commit("collie-work.json", paddockFile, in: pd)
        return r
    }
    func commit(_ file: String, _ text: String, in dir: URL) async throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try await git(dir, "add", file)
        try await git(dir, "commit", "-qm", "edit \(file)")
    }
    /// The bay, its own `collie-work.json` (when given) committed on its branch.
    func bay(file: String? = nil) async throws -> Bay {
        let dir = root.appendingPathComponent(".collie/paddocks/bay-a")
        try await git(paddockDir, "worktree", "add", "-q", "-b", "collie/bay/a", dir.path)
        try await commit("a.txt", "a\n", in: dir)
        if let file { try await commit("collie-work.json", file, in: dir) }
        return Bay(name: "a", paddockId: paddock.id, branch: "collie/bay/a", base: try await git(paddockDir, "rev-parse", "HEAD"),
                     path: dir.path, createdAt: Date())
    }
    /// The paddock's base (its pin) as `text`, read at the paddock's HEAD.
    func pin(_ text: String) async throws {
        HarnessPin.save(HarnessPin.Pin(head: try await git(paddockDir, "rev-parse", "HEAD"), data: Data(text.utf8)),
                        to: HarnessPin.file(paddock.id.uuidString, daemonRoot: daemon))
    }
    func gates(_ a: Bay, base: LandBase = .open) async -> BayBlock? {
        await BayLand.gates(bay: a, paddock: paddock, rules: LandRules(base: base), daemonRoot: daemon)
    }
    func prechecks() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".collie/paddocks").path)) ?? [])
            .filter { $0.hasPrefix(LaneWorktree.precheckDirPrefix) }
    }
    func remove() { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
}

private let somePrecheck = BayPrecheck(baseCommit: String(repeating: "b", count: 40), bayHead: String(repeating: "c", count: 40),
                                         treeHash: String(repeating: "a", count: 40), mode: .merge, tests: "echo smoke", at: Date(timeIntervalSince1970: 1))

/// l4-5/l4-7: the gates in front of the land (`harness`, `base-protegida`), the reasons' messages, and `block(_:on:)`.
@Suite struct BayBlockTests {
    // MARK: harness

    @Test func aDenyInBlockIsHarnessWithTheRule() async throws {
        let r = try await Repo.make(deny("block")); defer { r.remove() }
        let b = await r.gates(try await r.bay())
        #expect(b?.kind == .harness && b?.detail.first?.contains("landing só depois da revisão") == true, "\(String(describing: b))")
    }

    @Test func aDenyInAskIsHarnessToo() async throws {
        let r = try await Repo.make(deny("ask")); defer { r.remove() }
        let b = await r.gates(try await r.bay())
        #expect(b?.kind == .harness)
    }

    @Test func aDenyInAdvisoryDoesNotBlock() async throws {
        let r = try await Repo.make(deny("advisory")); defer { r.remove() }
        let b = await r.gates(try await r.bay())
        #expect(b == nil)
    }

    @Test func noHarnessIsFree() async throws {
        let r = try await Repo.make(noHarness); defer { r.remove() }
        let b = await r.gates(try await r.bay())
        #expect(b == nil)
    }

    @Test func aRuleOnlyOnTheBaysBranchDoesNotCount() async throws {
        let r = try await Repo.make(otherHarness); defer { r.remove() }
        try await r.pin(otherHarness)
        let b = await r.gates(try await r.bay(file: deny("block")))
        #expect(b == nil)
    }

    @Test func theBayDoesNotRemoveThePaddocksRule() async throws {
        let r = try await Repo.make(deny("block")); defer { r.remove() }
        try await r.pin(deny("block"))
        let b = await r.gates(try await r.bay(file: noHarness))
        #expect(b?.kind == .harness)
    }

    @Test func thePinCountsWhenTheHeadLoosened() async throws {
        let r = try await Repo.make(deny("block")); defer { r.remove() }
        try await r.pin(deny("block"))
        try await r.commit("collie-work.json", noHarness, in: r.paddockDir)   // HEAD looser than the base: ignored
        let b = await r.gates(try await r.bay())
        #expect(b?.kind == .harness)
    }

    @Test func aProtectedBaseIsBaseProtegida() async throws {
        let r = try await Repo.make(noHarness); defer { r.remove() }
        let b = await r.gates(try await r.bay(), base: .protected)
        #expect(b?.kind == .baseProtegida)
    }

    // MARK: the queue's entry (l4-4)

    @Test func theQueueEntryBlocksBeforeTheSlot() async throws {
        let r = try await Repo.make(deny("block")); defer { r.remove() }
        let a = try await r.bay()
        #expect(await r.integrators.beginBayLanding(paddock: r.paddock.id))   // the slot taken: only a gate answers at once
        let base = try await git(r.paddockDir, "rev-parse", "HEAD")
        let p = BayPrecheck(baseCommit: base, bayHead: try await git(r.root, "rev-parse", a.branch), treeHash: String(repeating: "a", count: 40),
                              mode: .merge, tests: "echo smoke", at: Date())
        let naps = Counter()
        let out = await BayLand.land(bay: a, paddock: r.paddock, precheck: p, rules: LandRules(), daemonRoot: r.daemon,
                                       integrators: r.integrators, host: r.host, wait: .seconds(10), nap: { _ in await naps.add() })
        guard case .blocked(let b) = out else { Issue.record("not blocked: \(out)"); return }
        let naps0 = await naps.n, head = try await git(r.paddockDir, "rev-parse", "HEAD")
        #expect(b.kind == .harness && naps0 == 0 && head == base)
    }

    @Test func theFlowBlocksWithNoPrecheckSpent() async throws {
        for (file, kind) in [(deny("block"), BayBlock.Kind.harness),
                             (#"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge","base":"protected"}}}"#, .baseProtegida)] {
            let r = try await Repo.make(file); defer { r.remove() }
            let a = try await r.bay(), runner = CountingRunner()
            let out = await BayLandFlow.run(bay: a, paddock: r.paddock, daemonRoot: r.daemon, integrators: r.integrators,
                                              runner: runner, host: r.host, wait: .seconds(10))
            guard case .blocked(let b) = out else { Issue.record("not blocked: \(out)"); continue }
            let calls = await runner.calls, free = await r.integrators.beginBayLanding(paddock: r.paddock.id)   // never taken
            #expect(b.kind == kind && calls == 0 && r.prechecks().isEmpty && free)
        }
    }

    // MARK: messages and block(_:on:)

    @Test func everyKindHasAOneLineMessageInBothLanguages() {
        for lang in [Lang.pt, .en] {
            L10n.$override.withValue(lang) {
                for k in BayBlock.Kind.allCases {
                    let m = BayBlock(k, detail: ["x"]).message
                    #expect(!m.isEmpty && !m.contains("\n") && m.count <= BayBlock.maxMessage, "\(lang) \(k): \(m)")
                }
                #expect(BayBlock(.harness, detail: ["r"]).message.hasPrefix(lang == .en ? "the paddock's harness" : "a harness do cercado"))
            }
        }
    }

    @Test func fiveHundredConflictsStayShort() {
        let files = (0..<500).map { "Sources/a/very/long/path/to/some/file-number-\($0)-with-a-long-name.swift" }
        let m = BayBlock(.conflito, detail: files).message
        #expect(m.count <= BayBlock.maxMessage && m.contains("500") && !m.contains("\n"), "\(m)")
    }

    @Test func controlAndBidiCharactersComeOutClean() {
        let m = BayBlock(.conflito, detail: ["a\u{202E}b.txt", "c\nd\u{0007}.txt", "e\u{200B}f"]).message
        #expect(!m.unicodeScalars.contains { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }, "\(m)")
        #expect(m.contains("a b.txt"))
    }

    @Test func blockKeepsThePrecheckAndReplacesTheReason() {
        var a = Bay(name: "a", paddockId: UUID(), branch: "b", base: "x", path: "/x", createdAt: Date(), state: .verificando)
        a.precheck = somePrecheck
        #expect(BayLand.block(BayBlock(.testes, detail: ["t"]), on: &a))
        #expect(a.state == .bloqueado && a.blockedReason?.kind == .testes && a.precheck == somePrecheck)
        #expect(BayLand.block(BayBlock(.harness), on: &a))   // a new reason over the old one
        #expect(a.blockedReason == BayBlock(.harness) && a.precheck == somePrecheck)
        a.state = .aterrissado
        #expect(!BayLand.block(BayBlock(.testes), on: &a) && a.state == .aterrissado)
    }
}

private actor Counter {
    var n = 0
    func add() { n += 1 }
}
