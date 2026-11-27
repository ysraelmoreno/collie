import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hb5 (docs/superpowers/specs/harness2/hb5.md): `requireBefore` reads `harness.check`'s record for this terminal and this
/// tree (M8), and `turnEnd` gets the turn's files by state diff, so shell-only edits count (M9). Real git in a temporary
/// repository; fake runners; no clock.

private let file = """
{ "version": 1, "gate": "scripts/gate.sh", "smoke": "echo smoke", "areas": { "core": "swift test --filter Core" },
  "harness": { "turnEnd": { "run": "areas", "mode": "block" },
    "guardrails": { "requireBefore": [ { "match": "git push*", "check": "gate" } ] } } }
"""
private func loaded(_ text: String = file) throws -> HarnessHook.Loaded {
    switch ProjectWorkConfig.parse(Data(text.utf8)) {
    case .success(let ok): return .file(ok.config)
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
private func bash(_ c: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["session_id": "s", "tool_name": "Bash", "tool_input": ["command": c]])
}
private func stopPayload() throws -> Data { try JSONSerialization.data(withJSONObject: ["stop_hook_active": false]) }
private actor Runs {
    var commands: [String] = []
    func add(_ c: String) { commands.append(c) }
}
private func runner(_ runs: Runs, ok: Bool, output: String = "falhou") -> HarnessHook.Runner {
    { c, _ in await runs.add(c); return HarnessHook.Ran(ok: ok, output: ok ? "" : output) }
}
private func run(_ exe: String, _ args: [String], in dir: URL) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe); p.arguments = args; p.currentDirectoryURL = dir
    try p.run(); p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw ProtocolError(code: .internal, message: "\(exe) \(args) exited \(p.terminationStatus)") }
}

/// `git push` through PreToolUse with `checkPassed` from `store` on `repo`'s tree now (what `guard.hook` does).
private func push(_ store: HarnessEvidence.Store, _ t: UUID, _ repo: URL) async throws -> HarnessHook.Reply {
    let tree = await HarnessEvidence.treeHash(repo)
    var s = HarnessHook.Session()
    return await HarnessHook.pretool(payload: try bash("git push origin main"), loaded: try loaded(), loopRunning: false, root: repo.path,
                                     session: &s, checkPassed: { store.passed($0, for: t, tree: tree) }, ask: { _ in nil })
}
/// `harness.check gate` with `ok` on `repo`'s tree now (what `harnessCheck` records).
private func check(_ store: inout HarnessEvidence.Store, _ t: UUID, _ repo: URL, ok: Bool) async throws {
    let tree = try #require(await HarnessEvidence.treeHash(repo))
    store.record(HarnessEvidence.Record(name: "gate", passed: ok, treeHash: tree), for: t)
}
private func isDeny(_ r: HarnessHook.Reply) -> Bool { if case .deny = r { true } else { false } }

@Suite struct HarnessCheckEvidenceTests {
    // MARK: requireBefore reads the record (M8)

    @Test func withoutARecordThePushIsRefusedWithTheExactCommand() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let r = try await push(HarnessEvidence.Store(), UUID(), repo)
        guard case .deny(let m) = r else { Issue.record("\(r)"); return }
        #expect(m.contains("rode `collie harness check gate`"), "\(m)")
    }

    @Test func aPassingCheckOnTheSameTreeLetsThePushThrough() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try "dirty\n".write(to: repo.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try "new\n".write(to: repo.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        var store = HarnessEvidence.Store()
        let t = UUID()
        try await check(&store, t, repo, ok: true)
        #expect(try await push(store, t, repo) == .none)
    }

    @Test func anEditAfterTheCheckAsksForItAgain() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        var store = HarnessEvidence.Store()
        let t = UUID()
        try await check(&store, t, repo, ok: true)
        try "edited\n".write(to: repo.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        #expect(isDeny(try await push(store, t, repo)))
        // an untracked file and a new commit are new trees too
        try await check(&store, t, repo, ok: true)
        try "x\n".write(to: repo.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
        #expect(isDeny(try await push(store, t, repo)))
        try await commit("other.txt", "x\n", in: repo)
        #expect(isDeny(try await push(store, t, repo)))
    }

    @Test func aFailedCheckIsNoEvidence() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        var store = HarnessEvidence.Store()
        let t = UUID()
        try await check(&store, t, repo, ok: false)
        #expect(isDeny(try await push(store, t, repo)))
    }

    @Test func anotherTerminalDoesNotInheritTheRecord() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        var store = HarnessEvidence.Store()
        let a = UUID(), b = UUID()
        try await check(&store, a, repo, ok: true)
        #expect(try await push(store, a, repo) == .none)
        #expect(isDeny(try await push(store, b, repo)))
        store.drop(a)
        #expect(isDeny(try await push(store, a, repo)))
    }

    @Test func theGitHookTakesTheRecordInsteadOfRunningTheCheck() async throws {
        let runs = Runs()
        let o = await HarnessGitHooks.decide(.prePush, loaded: try loaded(), loopRunning: false, remote: "origin",
                                             checkPassed: { $0 == "gate" }, run: runner(runs, ok: false), ask: { _ in nil })
        #expect(o == .pass)
        #expect(await runs.commands.isEmpty)
        let refused = await HarnessGitHooks.decide(.prePush, loaded: try loaded(), loopRunning: false, remote: "origin",
                                                   run: runner(runs, ok: false), ask: { _ in nil })
        #expect(refused.exit == 1)
        #expect(await runs.commands == ["scripts/gate.sh"])
    }

    // MARK: the turn's files by state diff (M9)

    @Test func aShellOnlyEditIsInTheTurnAndTheStopBlocks() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("Sources/Core"), withIntermediateDirectories: true)
        try "let a = 1\n".write(to: repo.appendingPathComponent("Sources/Core/a.swift"), atomically: true, encoding: .utf8)
        try "dirty before\n".write(to: repo.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        let start = try #require(await HarnessEvidence.snapshot(repo))
        try run("/usr/bin/sed", ["-i", "", "-e", "s/1/2/", "Sources/Core/a.swift"], in: repo)
        let end = try #require(await HarnessEvidence.snapshot(repo))
        // no write tool saw it (empty hint); f.txt was dirty before the turn and untouched in it
        let files = HarnessEvidence.turnFiles(start, end, hint: [])
        #expect(files == ["Sources/Core/a.swift"])
        var s = HarnessHook.Session()
        let runs = Runs()
        let r = await HarnessHook.stop(payload: try stopPayload(), loaded: try loaded(), loopRunning: false, files: files, session: &s,
                                       run: runner(runs, ok: false, output: "1 teste falhou"))
        guard case .block(let m) = r else { Issue.record("\(r)"); return }
        #expect(m.contains("1 teste falhou"))
        let ran = await runs.commands
        #expect(ran.first?.contains("swift test --filter Core") == true, "\(ran)")
    }

    @Test func aShellOnlyEditGetsCursorAFollowUpAtMostThreeTimes() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        var s = HarnessHook.Session()
        var texts: [String] = []
        for i in 0..<5 {
            let start = try #require(await HarnessEvidence.snapshot(repo))
            try run("/usr/bin/sed", ["-i", "", "-e", "s/$/\(i)/", "f.txt"], in: repo)
            let files = HarnessEvidence.turnFiles(start, try #require(await HarnessEvidence.snapshot(repo)), hint: [])
            #expect(files == ["f.txt"])
            if let t = await HarnessHook.cursorTurnEnd(loaded: try loaded(), loopRunning: false, files: files, session: &s,
                                                       run: runner(Runs(), ok: false)) { texts.append(t) }
        }
        #expect(texts.count == HarnessHook.maxCursorFollowUps)
    }

    @Test func theWriteToolsListOnlyOrdersTheFiles() {
        let before: HarnessEvidence.Snapshot = ["a": " M:1", "b": " M:1"]
        let after: HarnessEvidence.Snapshot = ["a": " M:2", "b": " M:1", "c": "??:3"]
        // b did not change in the turn: a hint for it is dropped; a hinted file goes first
        #expect(HarnessEvidence.turnFiles(before, after, hint: ["c", "b"]) == ["c", "a"])
        // a file reverted to HEAD in the turn changed too
        #expect(HarnessEvidence.changed(["a": " M:1"], [:]) == ["a"])
    }

    @Test func moreThanFiveHundredFilesRunSmoke() throws {
        guard case .file(let c?) = try loaded(), let t = c.harness?.turnEnd else { Issue.record("fixture"); return }
        let after = Dictionary(uniqueKeysWithValues: (0...HarnessEvidence.maxTurnFiles).map { ("Sources/Core/f\($0).swift", "??:x") })
        let files = HarnessEvidence.turnFiles([:], after, hint: [])
        #expect(files.count == HarnessEvidence.maxTurnFiles + 1)
        #expect(HarnessHook.turnEndCommand(t, config: c, files: files) == "echo smoke")
        #expect(HarnessHook.turnEndCommand(t, config: c, files: Array(files.prefix(HarnessEvidence.maxTurnFiles))) != "echo smoke")
    }

    // MARK: the daemon

    @Test func theDaemonRecordsHarnessCheckPerTerminalAndTheGitHookReadsIt() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try await commit(".gitignore", "ok.flag\n", in: repo)
        try await commit("collie-work.json", #"{ "version": 1, "gate": "test -f ok.flag", "harness": { "guardrails": { "requireBefore": [ { "match": "git push*", "check": "gate" } ] } } }"#, in: repo)
        let flag = repo.appendingPathComponent("ok.flag")
        try await withDaemon { d, p in
            func terminal(_ name: String) async throws -> (String, String) {
                let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                                  args: ["name": .string(name), "preset": .string("shell"), "cwd": .string(repo.path)]))
                guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
                return (id, try await tokenOf(d, id))
            }
            let (a, ta) = try await terminal("A"), (b, tb) = try await terminal("B")
            func call(_ id: String, _ tok: String, _ command: String, _ args: [String: JSONValue]) async throws -> [String: JSONValue] {
                let r = try await send(p, Request(id: "c", terminalId: id, token: tok, command: command, args: args), timeoutSeconds: 60)
                guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(r)") }
                return o
            }
            let failed = try await call(a, ta, "harness.check", ["name": .string("gate")])
            #expect(failed["passed"] == .bool(false), "\(failed)")
            // the flag is ignored: the tree stays the same; the gate passes while it exists
            try "".write(to: flag, atomically: true, encoding: .utf8)
            let ok = try await call(a, ta, "harness.check", ["name": .string("gate")])
            #expect(ok["passed"] == .bool(true), "\(ok)")
            try FileManager.default.removeItem(at: flag)
            // A's record lets the push through without running the gate (which now fails); B never ran it
            #expect(try await call(a, ta, "harness.git", ["hook": .string("pre-push")])["exit"] == .number(0))
            #expect(try await call(b, tb, "harness.git", ["hook": .string("pre-push")])["exit"] == .number(1))
            try "edited\n".write(to: repo.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
            #expect(try await call(a, ta, "harness.git", ["hook": .string("pre-push")])["exit"] == .number(1))
            let unknown = try await send(p, Request(id: "u", terminalId: a, token: ta, command: "harness.check", args: ["name": .string("nope")]))
            #expect(!unknown.ok && unknown.error?.code == .invalidArgs, "\(unknown)")
        }
    }
}
