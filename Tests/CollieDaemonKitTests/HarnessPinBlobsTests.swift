import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc13 (docs/superpowers/specs/harness3/hc13.md, N7 and N8 of rev-h3): the pin keeps the protected files' blobs (only
/// `harness.adopt` moves them); a protected file equal to the tip of the paddock's base branch only warns (the owner
/// changed the base), and no message then says to restore it; the turn's state and the `treeHash` do not trust `stat`.
/// Real git in temporary repositories; fake runners where no daemon; no clock.

private let work = #"{ "version": 1, "gate": "true", "harness": { "guardrails": { "protect": ["scripts/ci/**"] } } }"#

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

@Suite struct HarnessPinBlobsTests {
    // MARK: the base moved (N7)

    @Test func theOwnersChangeInTheBaseOnlyWarns() async throws {
        let (repo, pin) = try await protectedRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
        try await git(["commit", "-qam", "owner"], repo)   // main's tip has it now; the pin still the old blob
        let o = try await outcome(repo, pin)
        #expect(o == HarnessProtect.Outcome(changed: [], baseMoved: ["scripts/ci/lint.sh"]))
        let m = HarnessProtect.baseMovedMessage(o.baseMoved)
        #expect(m?.contains("harness.adopt") == true && m?.contains("scripts/ci/lint.sh") == true)
        noRestore(m)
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

    @Test func aFileTheOwnerDeletedOrAddedInTheBaseOnlyWarnsToo() async throws {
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
        let notice = HarnessProtect.baseMovedMessage(["scripts/ci/lint.sh"])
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

    @Test func noFilesNoWarning() {
        #expect(HarnessProtect.baseMovedMessage([]) == nil)
        let many = HarnessProtect.baseMovedMessage((0..<12).map { "scripts/ci/\($0).sh" })
        #expect(many?.contains("e mais 2") == true)
        noRestore(many)
    }

    // MARK: the pin's blobs

    @Test func aStricterHeadKeepsThePinsBlobs() throws {
        let strict = #"{ "version": 1, "harness": { "guardrails": { "protect": ["scripts/ci/**"], "deny": [ { "match": "rm *", "mode": "block" } ] } } }"#
        guard case .success(let ok) = ProjectWorkConfig.parse(Data(strict.utf8)) else { Issue.record("fixture"); return }
        let pin = HarnessPin.Pin(head: "old", data: Data(work.utf8), blobs: ["scripts/ci/lint.sh": "aaa"])
        let e = HarnessPin.effective(.file(ok.config), sha: "new", data: Data(strict.utf8), pin: pin)
        #expect(e.save?.head == "new")
        #expect(e.save?.blobs == ["scripts/ci/lint.sh": "aaa"])
        // a pin from before hc13 decodes, without blobs
        let old = try JSONDecoder().decode(HarnessPin.Pin.self, from: Data(#"{"head":"h","data":"\#(Data(work.utf8).base64EncodedString())"}"#.utf8))
        #expect(old.blobs == nil && old.head == "h")
    }

    @Test func thePaddockMergingTheOwnersBaseWarnsAndTheAgentsEditFails() async throws {
        try await paddockRig { r in
            #expect(try await r.check().passed)   // the base (and its blobs) is read here
            let pin = try #require(r.pin())
            #expect(pin.blobs?.keys.sorted() == ["scripts/ci/lint.sh"])
            try await r.ownerChangesLint()
            try await git(["merge", "-q", "--ff-only", r.base], r.dir)
            let warned = try await r.check()
            #expect(warned.passed, "\(warned.output)")
            #expect(warned.output.contains("a base mudou"))
            noRestore(warned.output)
            #expect(r.pin()?.blobs == pin.blobs)   // the agent's reads never move them
            try write("exit 2\n", "scripts/ci/lint.sh", in: r.dir)
            let failed = try await r.check()
            #expect(!failed.passed && failed.output.contains("arquivo protegido alterado: scripts/ci/lint.sh"), "\(failed.output)")
        }
    }

    @Test func adoptByTheAdminMovesTheBlobsTheAgentCannot() async throws {
        try await paddockRig { r in
            _ = try await r.check()
            let before = r.pin()?.blobs
            try await r.ownerChangesLint()
            try await git(["merge", "-q", "--ff-only", r.base], r.dir)
            let byTerminal = try await send(r.p, Request(id: "a", terminalId: r.t.0, token: r.t.1, command: "harness.adopt",
                                                         args: ["paddock": .string(r.paddock.id.uuidString)]))
            #expect(!byTerminal.ok && byTerminal.error?.code == .unauthorized, "\(byTerminal)")
            #expect(r.pin()?.blobs == before)
            let a = try await send(r.p, Request(id: "a", token: r.d.adminToken, command: "harness.adopt", args: ["paddock": .string(r.paddock.id.uuidString)]))
            #expect(a.ok, "\(a)")
            #expect(r.pin()?.blobs != before && r.pin()?.blobs?["scripts/ci/lint.sh"] != nil)
            let clean = try await r.check()
            #expect(clean.passed && !clean.output.contains("a base mudou") && !clean.output.contains("arquivo protegido"), "\(clean.output)")
        }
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

// MARK: - a daemon, a paddock off `main`, a shell terminal in it

private struct PaddockRig {
    let repo: URL, d: Daemon, p: Paths, paddock: Paddock, t: (String, String)
    var dir: URL { URL(fileURLWithPath: paddock.path) }
    var base: String { paddock.baseBranch }
    func check() async throws -> (passed: Bool, output: String) {
        let r = try await send(p, Request(id: "c", terminalId: t.0, token: t.1, command: "harness.check", args: ["name": .string("gate")]), timeoutSeconds: 60)
        guard r.ok, case .object(let o)? = r.result, case .bool(let ok)? = o["passed"], case .string(let out)? = o["output"] else {
            throw ProtocolError(code: .internal, message: "\(r)")
        }
        return (ok, out)
    }
    func pin() -> HarnessPin.Pin? { HarnessPin.load(HarnessPin.file(paddock.id.uuidString, daemonRoot: p.root)) }
    /// The owner commits a legitimate change to `scripts/ci/lint.sh` on the base branch (the main checkout).
    func ownerChangesLint() async throws {
        try write("exit 0\n", "scripts/ci/lint.sh", in: repo)
        try await git(["commit", "-qam", "owner: lint"], repo)
    }
}

private func paddockRig(_ body: (PaddockRig) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try write("exit 1\n", "scripts/ci/lint.sh", in: repo)
    try await commit("collie-work.json", work, in: repo)
    try await withDaemon { d, p in
        let c = try await send(p, Request(id: "a", token: d.adminToken, command: "paddock.create", args: ["name": .string("p"), "repo": .string(repo.path)]))
        #expect(c.ok, "\(c)")
        let paddock = try #require(await d.router.ws.paddocks.first(where: { $0.name == "p" }))
        let s = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                          args: ["name": .string("W"), "preset": .string("shell"), "paddock": .string("p")]))
        guard case .object(let o)? = s.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(s)") }
        try await body(PaddockRig(repo: repo, d: d, p: p, paddock: paddock, t: (id, try await tokenOf(d, id))))
    }
}
