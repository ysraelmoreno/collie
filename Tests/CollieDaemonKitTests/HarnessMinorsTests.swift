import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hb6: the minors of the `rev-h` review (docs/superpowers/specs/harness2/hb6.md): the PreToolUse timeout and fail-closed
/// (m1), a narrow fail-closed (m2), the loop frees only its terminals (m3), the texts (m4), NotebookEdit (m5), no lost
/// session update (m6), Cursor's follow-up counter (m7), the doctor's write test and the push refspec (m8). Pure, no clock.

private let root = "/repo"
private let pushRule = HarnessConfig.Deny(match: "git push*", mode: .block, message: "push é do dono")
private func verdict(_ command: String) -> HarnessVerdict {
    var h = HarnessConfig()
    h.deny = [pushRule]
    return HarnessMatcher.evaluate(command: command, config: h, checkPassed: { _ in false })
}
private func parsed(_ text: String) throws -> ProjectWorkConfig {
    switch ProjectWorkConfig.parse(Data(text.utf8)) {
    case .success(let ok): return ok.config
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
private let file = """
{ "version": 1, "smoke": "echo smoke", "gate": "scripts/gate.sh",
  "harness": { "turnEnd": { "run": "scripts/turn.sh", "mode": "block" },
    "guardrails": { "deny": [ { "match": "git push*", "mode": "block" }, { "match": "rm -rf*", "mode": "ask" } ],
                    "protect": ["scripts/ci/**"], "requireBefore": [ { "match": "git push origin main*", "check": "gate" } ] } } }
"""
private func tempDir() throws -> URL {
    let d = URL(fileURLWithPath: FileManager.default.temporaryDirectory.appendingPathComponent("hb6-\(UUID().uuidString)").path).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}
private func remove(_ d: URL) {
    if let e = FileManager.default.enumerator(atPath: d.path) {
        for case let p as String in e { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.appendingPathComponent(p).path) }
    }
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path)
    try? FileManager.default.removeItem(at: d)
}
private actor Runs {
    var commands: [String] = []
    func add(_ c: String) { commands.append(c) }
}

@Suite struct HarnessMinorsTests {
    // MARK: m1

    @Test func pretoolTimeoutIs65WithAnAskRuleAnd20Otherwise() throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let rec = TerminalRecord(id: UUID(), name: "A", preset: .claude, command: nil, cwd: "/tmp", isShepherd: false)
        func pre(_ p: HarnessHook.PretoolPolicy) throws -> [String: Any] {
            _ = try AgentLaunch.launchSpec(for: rec, env: [:], hooksDir: dir, collie: URL(fileURLWithPath: "/opt/collie"), shell: "/bin/zsh", pretool: p)
            let o = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: AgentLaunch.settingsFile(rec.id, in: dir))) as? [String: Any])
            let e = try #require(((o["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]])?.first)
            return try #require((e["hooks"] as? [[String: Any]])?.first)
        }
        let h = try parsed(file).harness
        let ask = try pre(HarnessHook.PretoolPolicy(h))
        #expect(ask["timeout"] as? Int == 65)
        #expect(ask["command"] as? String == "'/opt/collie' hook claude-pretool --timeout 63 --fail-closed")
        var soft = try #require(h); soft.deny = soft.deny.filter { $0.mode != .ask }
        #expect(try pre(HarnessHook.PretoolPolicy(soft))["timeout"] as? Int == 20)   // 3 s of wait was refusing tool calls on a loaded machine
        #expect(try pre(HarnessHook.PretoolPolicy())["command"] as? String == "'/opt/collie' hook claude-pretool")
        // the hook reads its wait back from argv
        let o = HarnessHook.PretoolPolicy.parse(["claude-pretool", "--timeout", "63", "--fail-closed"])
        #expect(o.timeout == 63 && o.failClosed)
        #expect(HarnessHook.PretoolPolicy.parse(["claude-pretool"]) == (18, false))
    }

    @Test func cursorPretoolTimeoutIs65WithAnAskRule() throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let plugin = try AgentLaunch.cursorPlugin(UUID(), hooksDir: dir, collie: URL(fileURLWithPath: "/opt/collie"),
                                                  pretool: HarnessHook.PretoolPolicy(ask: true, failClosed: true))
        let o = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: plugin.appendingPathComponent("hooks/hooks.json"))) as? [String: Any])
        let pre = try #require((o["hooks"] as? [String: Any])?["preToolUse"] as? [[String: Any]])
        let h = try #require(pre.first { ($0["command"] as? String)?.contains("cursor-pretool") == true })
        #expect(h["timeout"] as? Int == 65)
        #expect(h["command"] as? String == "'/opt/collie' hook cursor-pretool --timeout 63 --fail-closed")
    }

    @Test func noAnswerInTimeIsADenyWithABlockRuleLoaded() {
        let late = ProtocolError(code: .timeout, message: "timed out waiting for daemon")
        guard case .deny(let m) = HarnessHookClient.noAnswer(late, failClosed: true, timeout: 63) else { Issue.record("esperava deny"); return }
        #expect(m.contains("63 s") && m.contains("block"))
        #expect(HarnessHookClient.noAnswer(late, failClosed: false, timeout: 3) == .none)
        // hc7 m1: the daemon down is no answer too (was: allow)
        guard case .deny = HarnessHookClient.noAnswer(ProtocolError(code: .daemonUnavailable, message: "x"), failClosed: true, timeout: 63) else { Issue.record("esperava deny"); return }
    }

    // MARK: m2

    @Test func ordinaryDynamicWordsAreAllowedAndADynamicCommandOnARuleBlocks() {
        for c in ["\"$EDITOR\" f", "$HOME/bin/x --flag", "case \"$1\" in start) echo ok;; *) echo no;; esac"] {
            #expect(verdict(c) == .allow, "\(c): \(verdict(c))")
        }
        #expect(verdict("$cmd push origin main").rule == .deny(pushRule))
        #expect(verdict("$X commit --no-verify").rule == .builtIn(.noVerify))
        // what it cannot read says so, never "blocked as 'git push*'"
        let v = verdict("$SHELL -c 'git status'")
        #expect(v.severity == 3 && v.message?.contains("comando não analisável") == true && v.message?.contains("bloqueado como") == false, "\(v)")
        #expect(verdict("echo 'x").message?.contains("comando não analisável") == true)
    }

    // MARK: m3

    @Test func aRunningLoopFreesOnlyTheTerminalsItRuns() {
        let paddock = UUID(), attempt = UUID(), lane = UUID()
        func term(_ name: String, _ id: UUID = UUID()) -> TerminalRecord {
            TerminalRecord(id: id, name: name, preset: .claude, command: nil, cwd: "/tmp", isShepherd: name == "shepherd", paddockId: paddock)
        }
        var w = Work(title: "W", terminalId: UUID(), paddockId: paddock, jobs: [
            WorkJob(id: "w-a-1", kind: .loop, label: "A", terminal: attempt),
            WorkJob(id: "w-b-1", kind: .loop, label: "B", terminal: lane),
            WorkJob(id: "w-c-1", kind: .loop, label: "C"),                              // summoned, its id not written yet
            WorkJob(id: "w-old", kind: .loop, label: "D", state: .finished, terminal: UUID())])
        w.loop = WorkLoopState(state: .running, task: "a", attempt: 1)
        #expect(CommandRouter.harnessLoopRuns(term("w-a-1", attempt), in: [w]))
        #expect(CommandRouter.harnessLoopRuns(term("lane", lane), in: [w]))
        #expect(CommandRouter.harnessLoopRuns(term("w-c-1"), in: [w]))
        for t in [term("shepherd"), term("worker"), term("humano")] { #expect(!CommandRouter.harnessLoopRuns(t, in: [w]), "\(t.name)") }
        var stopped = w; stopped.loop?.state = .stopped
        #expect(!CommandRouter.harnessLoopRuns(term("w-a-1", attempt), in: [stopped]))
    }

    // MARK: m4

    @Test func theTextsSayClaudeAndCursorRefuseNoVerify() throws {
        #expect(HarnessGitHooks.doctorNote.contains("PreToolUse do Claude e do Cursor"))
        #expect(HarnessGitHooks.doctorNote.contains("sob o perfil do sandbox"))
        let view = try #require(CommandRouter.harnessView((head: "abcdef1234", harness: .success(try parsed(file).harness))))
        #expect(!view.lines.joined().contains("vêm depois"))
        #expect(view.lines.first?.contains("PreToolUse do Claude e do Cursor") == true, "\(view.lines)")
    }

    // MARK: m5

    @Test func notebookEditIsInTheMatcherAndInProtect() async throws {
        #expect(AgentLaunch.pretoolMatcher.split(separator: "|").contains("NotebookEdit"))
        let p = try JSONSerialization.data(withJSONObject: ["session_id": "s1", "tool_name": "NotebookEdit",
                                                            "tool_input": ["notebook_path": "\(root)/scripts/ci/x.ipynb", "new_source": "x"]])
        var s = HarnessHook.Session()
        let r = await HarnessHook.pretool(payload: p, loaded: .file(try parsed(file)), loopRunning: false, root: root, session: &s, ask: { _ in nil })
        guard case .deny(let m) = r else { Issue.record("esperava deny: \(r)"); return }
        #expect(m.contains("scripts/ci/**"))
    }

    // MARK: m6

    @Test func twoParallelCallsOfTheSameSessionLoseNothing() throws {
        var stored: [String: HarnessHook.Session] = [:]
        let key = "t/s1"
        let before = stored[key] ?? HarnessHook.Session()
        // both read the same state, then each one's await ends: a Stop that blocked, a prompt that injected its pre-check
        var stop = before; stop.blocks = 1; stop.files = ["a.swift"]
        var prompt = before; prompt.precheckState = "abc"
        stored[key] = HarnessHook.Session.merge(stored[key], before: before, after: stop)
        stored[key] = HarnessHook.Session.merge(stored[key], before: before, after: prompt)
        #expect(stored[key]?.blocks == 1 && stored[key]?.files == ["a.swift"] && stored[key]?.precheckState == "abc")
        // a PreToolUse that changed nothing writes nothing over them
        stored[key] = HarnessHook.Session.merge(stored[key], before: before, after: before)
        #expect(stored[key]?.blocks == 1 && stored[key]?.precheckState == "abc")
    }

    // MARK: m7

    @Test func cursorsFollowUpCounterStartsOverInANewSession() async throws {
        let tid = UUID(), key = HarnessHook.cursorTurnEndKey(tid)
        var sessions: [String: HarnessHook.Session] = [:]
        var s = HarnessHook.Session()
        let runs = Runs()
        let fail: HarnessHook.Runner = { c, _ in await runs.add(c); return HarnessHook.Ran(ok: false, output: "erro") }
        for _ in 0..<HarnessHook.maxCursorFollowUps {
            _ = await HarnessHook.cursorTurnEnd(loaded: .file(try parsed(file)), loopRunning: false, files: ["a"], session: &s, run: fail)
        }
        #expect(await HarnessHook.cursorTurnEnd(loaded: .file(try parsed(file)), loopRunning: false, files: ["a"], session: &s, run: fail) == nil)
        sessions[key] = s
        HarnessHook.cursorSessionStarted(&sessions, terminal: tid)
        var again = try #require(sessions[key])
        #expect(again.followUps == 0)
        let t = await HarnessHook.cursorTurnEnd(loaded: .file(try parsed(file)), loopRunning: false, files: ["a"], session: &again, run: fail)
        #expect(t?.contains("aviso 1 de") == true)
    }

    // MARK: m8

    @Test func doctorFlagsAHooksDirThisUserCanWrite() throws {
        let base = try tempDir()
        defer { remove(base) }
        let d = try HarnessGitHooks.materialize(HarnessGitHooks.dir(UUID(), root: base), collie: URL(fileURLWithPath: "/opt/collie"))
        #expect(HarnessGitHooks.doctor(d).isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d.path)
        let p = HarnessGitHooks.doctor(d)
        #expect(p.contains { $0.contains("aceita escrita") && $0.contains("sandbox") }, "\(p)")
        // the probe leaves nothing behind
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.path).sorted() == ["pre-commit", "pre-push"])
    }

    @Test func prePushMatchesTheRefspec() async throws {
        let refs = HarnessGitHooks.pushRefs("refs/heads/main 1111 refs/heads/main 0000\nrefs/heads/x 2222 refs/heads/rel 0000\n")
        #expect(refs == ["main", "rel", "x:rel"])
        let c = try parsed(file)
        let runs = Runs()
        let run: HarnessHook.Runner = { cmd, _ in await runs.add(cmd); return HarnessHook.Ran(ok: false, output: "gate falhou") }
        let main = await HarnessGitHooks.decide(.prePush, loaded: .file(c), loopRunning: false, remote: "origin", refs: refs, run: run, ask: { _ in nil })
        #expect(main.exit == 1 && main.message?.contains("gate") == true)
        #expect(await runs.commands == ["scripts/gate.sh"])
        let feature = await HarnessGitHooks.decide(.prePush, loaded: .file(c), loopRunning: false, remote: "origin",
                                                   refs: HarnessGitHooks.pushRefs("refs/heads/f 1 refs/heads/feature 0\n"), run: run, ask: { _ in nil })
        #expect(feature == .pass)
    }
}
