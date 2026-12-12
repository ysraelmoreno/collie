import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// h4: Claude's hooks (PreToolUse, Stop, UserPromptSubmit's pre-check) against the committed harness
/// (docs/superpowers/specs/harness/h4.md). The decision is pure: fake runner and asker, no process.

private let root = "/repo"
private let file = """
{ "version": 1, "smoke": "echo smoke", "areas": { "colliecore": "swift test --filter Core" },
  "harness": { "precheck": "scripts/env-check.sh", "turnEnd": { "run": "scripts/turn.sh", "mode": "block" },
    "edit": [ { "paths": ["Sources/*"], "run": "scripts/ci/lint.sh" } ],
    "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" },
                              { "match": "rm -rf*", "mode": "ask", "message": "rm -rf pede o usuário" },
                              { "match": "git reset*", "mode": "advisory", "message": "cuidado com o reset" } ],
                    "protect": ["scripts/ci/**"] } } }
"""
private func config(_ text: String = file) throws -> ProjectWorkConfig {
    switch ProjectWorkConfig.parse(Data(text.utf8)) {
    case .success(let ok): return ok.config
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
private func loaded(_ text: String = file) throws -> HarnessHook.Loaded { .file(try config(text)) }
private func tool(_ name: String, _ input: [String: String]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["session_id": UUID().uuidString, "tool_name": name, "tool_input": input])
}
private func bash(_ c: String) -> Data { tool("Bash", ["command": c]) }
private func stopPayload(active: Bool) -> Data { try! JSONSerialization.data(withJSONObject: ["stop_hook_active": active]) }

/// Counts the runs and answers with `ok`/`output`.
private actor Runs {
    var commands: [String] = []
    func add(_ c: String) { commands.append(c) }
}
private func runner(_ runs: Runs, ok: Bool, output: String = "") -> HarnessHook.Runner {
    { c, _ in await runs.add(c); return HarnessHook.Ran(ok: ok, output: output) }
}
private let noAnswer: HarnessHook.Asker = { _ in nil }

private func pretool(_ payload: Data, _ l: HarnessHook.Loaded? = nil, loop: Bool = false, ask: HarnessHook.Asker = noAnswer) async throws -> HarnessHook.Reply {
    var s = HarnessHook.Session()
    return await HarnessHook.pretool(payload: payload, loaded: try l ?? loaded(), loopRunning: loop, root: root, session: &s, ask: ask)
}
private func isDeny(_ r: HarnessHook.Reply, _ text: String) -> Bool { if case .deny(let s) = r { s.contains(text) } else { false } }

@Suite struct HarnessClaudeHookTests {
    // MARK: PreToolUse

    @Test func gitPushWithDenyIsDeniedWithTheMessage() async throws {
        let r = try await pretool(bash("git push origin main"))
        #expect(isDeny(r, "push é do dono"), "\(r)")
        let json = try #require(r.json(.pretool))
        let o = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let h = try #require(o["hookSpecificOutput"] as? [String: Any])
        #expect(h["hookEventName"] as? String == "PreToolUse" && h["permissionDecision"] as? String == "deny")
        #expect((h["permissionDecisionReason"] as? String)?.contains("push é do dono") == true)
    }

    @Test func writeToAProtectedPathIsDenied() async throws {
        #expect(isDeny(try await pretool(tool("Write", ["file_path": "\(root)/scripts/ci/x.sh", "content": "x"])), "scripts/ci/**"))
        #expect(isDeny(try await pretool(tool("Edit", ["file_path": "scripts/ci/lint.sh"])), "protegido"))
        #expect(try await pretool(tool("Write", ["file_path": "\(root)/docs/x.md"])) == .none)
    }

    @Test func bashRedirectToAProtectedPathIsDenied() async throws {
        #expect(isDeny(try await pretool(bash("echo hi > scripts/ci/x.sh")), "scripts/ci/**"))
        #expect(isDeny(try await pretool(bash("ls && sed -i '' s/a/b/ scripts/ci/lint.sh")), "protegido"))
        #expect(try await pretool(bash("echo hi > /tmp/x")) == .none)
    }

    @Test func askWithoutAnAnswerIsRefusedAndAYesGoesOn() async throws {
        let refused = try await pretool(bash("rm -rf build"))
        #expect(isDeny(refused, "rm -rf pede o usuário") && isDeny(refused, "60 s"), "\(refused)")
        let asked = AskedBox()
        let yes = try await pretool(bash("rm -rf build"), ask: { m in await asked.set(m); return true })
        #expect(yes == .none)
        #expect(await asked.message == "rm -rf pede o usuário")
        #expect(isDeny(try await pretool(bash("rm -rf build"), ask: { _ in false }), "recusado"))
    }

    @Test func advisoryIsContextNotARefusal() async throws {
        let r = try await pretool(bash("git reset --hard"))
        guard case .context(let t) = r else { Issue.record("\(r)"); return }
        #expect(t.contains("cuidado com o reset"))
        #expect(try #require(r.json(.pretool)).contains("additionalContext"))
        // an `edit` rule over the file: its check is named, never run before the edit
        let e = try await pretool(tool("Edit", ["file_path": "\(root)/Sources/x.swift"]))
        #expect(e == .context("harness.edit: depois desta edição rode `scripts/ci/lint.sh` (advisory)"))
    }

    @Test func aLoopInThePaddockOrNoHarnessAllowsEverything() async throws {
        #expect(try await pretool(bash("git push origin main"), loop: true) == .none)
        #expect(try await pretool(tool("Write", ["file_path": "scripts/ci/x.sh"]), loop: true) == .none)
        let bare = try loaded(#"{"version": 1, "gate": "echo g"}"#)
        #expect(try await pretool(bash("git push origin main"), bare) == .none)
        #expect(try await pretool(bash("git push --no-verify"), .file(nil)) == .none)
    }

    @Test func anUnreadableConfigAllowsWithAWarningUnlessTheSessionHasOne() async throws {
        let r = try await pretool(bash("git push origin main"), .unreadable("JSON inválido"))
        guard case .context(let t) = r else { Issue.record("\(r)"); return }
        #expect(t.contains("aviso") && t.contains("JSON inválido") && t.contains("nada foi bloqueado"))
        // a block already loaded in this session keeps guarding
        var s = HarnessHook.Session()
        _ = await HarnessHook.pretool(payload: bash("git status"), loaded: try loaded(), loopRunning: false, root: root, session: &s, ask: noAnswer)
        let kept = await HarnessHook.pretool(payload: bash("git push"), loaded: .unreadable("x"), loopRunning: false, root: root, session: &s, ask: noAnswer)
        #expect(isDeny(kept, "push é do dono"), "\(kept)")
    }

    // MARK: Stop

    @Test func aFailingTurnEndBlocksWithItsOutput() async throws {
        let runs = Runs()
        var s = HarnessHook.Session()
        let r = await HarnessHook.stop(payload: stopPayload(active: false), loaded: try loaded(), loopRunning: false, files: ["Sources/a.swift"],
                                       session: &s, run: runner(runs, ok: false, output: "error: a.swift:3 falhou"))
        guard case .block(let reason) = r else { Issue.record("\(r)"); return }
        #expect(reason.contains("error: a.swift:3 falhou") && reason.contains("scripts/turn.sh"))
        #expect(await runs.commands == ["scripts/turn.sh"])
        #expect(s.blocks == 1)
        let stopJSON = try #require(r.json(.stop))
        let o = try #require(try JSONSerialization.jsonObject(with: Data(stopJSON.utf8)) as? [String: Any])
        #expect(o["decision"] as? String == "block")
    }

    @Test func theFourthBlockInARowIsLetThrough() async throws {
        let runs = Runs()
        var s = HarnessHook.Session()
        let l = try loaded()
        for (i, active) in [false, true, true].enumerated() {
            let r = await HarnessHook.stop(payload: stopPayload(active: active), loaded: l, loopRunning: false, files: i == 0 ? ["Sources/a.swift"] : [],
                                           session: &s, run: runner(runs, ok: false, output: "falhou"))
            guard case .block = r else { Issue.record("\(i): \(r)"); return }
        }
        #expect(s.blocks == 3)
        // the continuation re-checks the blocked turn's files even when it wrote nothing new
        #expect(await runs.commands.count == 3)
        let fourth = await HarnessHook.stop(payload: stopPayload(active: true), loaded: l, loopRunning: false, files: [],
                                            session: &s, run: runner(runs, ok: false, output: "falhou"))
        guard case .notice(let t) = fourth else { Issue.record("\(fourth)"); return }
        #expect(t.contains("3 vezes"))
        #expect(s.blocks == 0 && s.files.isEmpty)
        #expect(await runs.commands.count == 3)
    }

    @Test func aCleanTurnResetsTheCount() async throws {
        let l = try loaded(), runs = Runs()
        var s = HarnessHook.Session()
        _ = await HarnessHook.stop(payload: stopPayload(active: false), loaded: l, loopRunning: false, files: ["a"], session: &s, run: runner(runs, ok: false))
        _ = await HarnessHook.stop(payload: stopPayload(active: true), loaded: l, loopRunning: false, files: [], session: &s, run: runner(runs, ok: false))
        #expect(s.blocks == 2)
        let clean = await HarnessHook.stop(payload: stopPayload(active: true), loaded: l, loopRunning: false, files: [], session: &s, run: runner(runs, ok: true))
        #expect(clean == .none && s.blocks == 0 && s.files.isEmpty)
    }

    @Test func stopHookActiveFalseIsANewTurn() async throws {
        let l = try loaded(), runs = Runs()
        var s = HarnessHook.Session()
        s.blocks = 3; s.files = ["old"]
        // not a continuation: the user's next turn, so it may block again; only the new turn's files count
        let r = await HarnessHook.stop(payload: stopPayload(active: false), loaded: l, loopRunning: false, files: ["b"], session: &s, run: runner(runs, ok: false))
        guard case .block = r else { Issue.record("\(r)"); return }
        #expect(s.blocks == 1 && s.files == ["b"])
    }

    @Test func noFilesNoLoopOrAdvisoryNeverBlock() async throws {
        let runs = Runs()
        var s = HarnessHook.Session()
        #expect(await HarnessHook.stop(payload: stopPayload(active: false), loaded: try loaded(), loopRunning: false, files: [], session: &s, run: runner(runs, ok: false)) == .none)
        #expect(await HarnessHook.stop(payload: stopPayload(active: false), loaded: try loaded(), loopRunning: true, files: ["a"], session: &s, run: runner(runs, ok: false)) == .none)
        #expect(await runs.commands.isEmpty)
        let advisory = try loaded(file.replacingOccurrences(of: #""run": "scripts/turn.sh", "mode": "block""#, with: #""run": "scripts/turn.sh""#))
        let r = await HarnessHook.stop(payload: stopPayload(active: false), loaded: advisory, loopRunning: false, files: ["a"], session: &s, run: runner(runs, ok: false, output: "x"))
        guard case .notice = r else { Issue.record("\(r)"); return }
        #expect(s.blocks == 0)
    }

    @Test func turnEndAreasRunsTheAreasOfTheFiles() throws {
        let c = try config(file.replacingOccurrences(of: #""run": "scripts/turn.sh""#, with: #""run": "areas""#))
        let t = try #require(c.harness?.turnEnd)
        #expect(HarnessHook.turnEndCommand(t, config: c, files: ["Sources/CollieCore/x.swift"]) == "swift test --filter Core && echo smoke")
        #expect(HarnessHook.turnEndCommand(t, config: c, files: ["docs/x.md"]) == "echo smoke")
    }

    // MARK: pre-check

    @Test func thePrecheckIsInjectedOnceUntilTheStateChanges() async throws {
        let l = try loaded(), runs = Runs()
        var s = HarnessHook.Session()
        let first = await HarnessHook.prompt(loaded: l, loopRunning: false, state: "abc", session: &s, run: runner(runs, ok: true, output: "árvore limpa"))
        guard case .context(let t) = first else { Issue.record("\(first)"); return }
        #expect(t.contains("árvore limpa") && t.utf8.count <= HarnessHook.maxPrecheck + 4)
        #expect(await HarnessHook.prompt(loaded: l, loopRunning: false, state: "abc", session: &s, run: runner(runs, ok: true)) == .none)
        guard case .context = await HarnessHook.prompt(loaded: l, loopRunning: false, state: "def", session: &s, run: runner(runs, ok: true, output: "x")) else {
            Issue.record("no pre-check after the state changed"); return
        }
        #expect(await runs.commands == ["scripts/env-check.sh", "scripts/env-check.sh"])
    }

    @Test func aFailingPrecheckIsAShortWarningNeverABlock() async throws {
        var s = HarnessHook.Session()
        let r = await HarnessHook.prompt(loaded: try loaded(), loopRunning: false, state: "a", session: &s,
                                         run: runner(Runs(), ok: false, output: String(repeating: "x", count: 5000) + " sem daemon"))
        guard case .context(let t) = r else { Issue.record("\(r)"); return }
        #expect(t.hasPrefix("aviso: o pre-check") && t.hasSuffix("sem daemon") && t.utf8.count <= HarnessHook.maxPrecheck + 4)
        #expect(try #require(r.json(.prompt)).contains("UserPromptSubmit"))
    }

    // MARK: output

    @Test func everyOutputIsCleanAndBounded() throws {
        let dirty = "a\u{07}b\u{1B}[31mc\u{202E}d\n" + String(repeating: "é", count: 9000)
        for (r, e) in [(HarnessHook.Reply.deny(dirty), HarnessHook.Event.pretool), (.context(dirty), .pretool), (.context(dirty), .prompt),
                       (.block(dirty), .stop), (.notice(dirty), .stop)] {
            let json = try #require(r.json(e))
            #expect(json.utf8.count <= HarnessHook.maxOutput, "\(r.kind)")
            let o = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let text = "\(o)"
            #expect(!text.unicodeScalars.contains { $0 == "\u{07}" || $0 == "\u{1B}" || $0 == "\u{202E}" }, "\(r.kind)")
        }
        #expect(HarnessHook.Reply.none.json(.pretool) == nil)
    }

    @Test func stopAndPromptMergeWithTheOtherHooks() throws {
        let memoryBlock = HookPayload.claudeStopBlock(reason: "grave o que aprendeu")
        let merged = try #require(HarnessHookClient.mergeStop(.block("turnEnd falhou"), other: memoryBlock))
        #expect(merged.contains("turnEnd falhou") && merged.contains("grave o que aprendeu") && merged.contains(#""decision":"block""#))
        #expect(HarnessHookClient.mergeStop(.none, other: memoryBlock) == memoryBlock)
        #expect(HarnessHookClient.mergeStop(.notice("n"), other: nil) == HarnessHook.Reply.notice("n").json(.stop))
        let memory = #"{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"memória"}}"#
        let p = try #require(HarnessHookClient.mergePrompt(.context("pre-check ok"), memory: memory))
        #expect(p.contains("memória\\n\\npre-check ok") || p.contains("memória\n\npre-check ok"), "\(p)")
        #expect(HarnessHookClient.mergePrompt(.none, memory: memory) == memory)
    }

    // MARK: the daemon

    @Test func theDaemonAnswersNoneToANonClaudeTerminal() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try await commit("collie-work.json", file, in: repo)
        try await withDaemon { d, p in
            let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                              args: ["name": .string("T"), "preset": .string("shell"), "cwd": .string(repo.path)]))
            guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { Issue.record("\(r)"); return }
            let token = try await tokenOf(d, id)
            let h = try await send(p, Request(id: "h", terminalId: id, token: token, command: "guard.hook",
                                              args: ["event": .string("pretool"), "payload": .string(String(decoding: bash("git push"), as: UTF8.self))]))
            #expect(h.ok && h.result == .object(["kind": .string("none")]), "\(h)")
        }
        #expect(AgentLaunch.hookSubcommands.contains("claude-pretool"))
    }

    @Test func claudeSettingsWirePreToolUse() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let rec = TerminalRecord(id: UUID(), name: "A", preset: .claude, command: nil, cwd: "/tmp", isShepherd: false)
        _ = try AgentLaunch.launchSpec(for: rec, env: [:], hooksDir: dir, collie: URL(fileURLWithPath: "/opt/collie"), shell: "/bin/zsh")
        let o = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: AgentLaunch.settingsFile(rec.id, in: dir))) as? [String: Any])
        let pre = try #require(((o["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]])?.first)
        #expect(pre["matcher"] as? String == "Bash|Edit|Write|MultiEdit|NotebookEdit")   // hb6 m5
        let h = try #require((pre["hooks"] as? [[String: Any]])?.first)
        #expect((h["command"] as? String)?.hasSuffix("hook claude-pretool") == true && h["timeout"] as? Int == 20)
    }
}

private actor AskedBox {
    var message: String?
    func set(_ m: String) { message = m }
}
