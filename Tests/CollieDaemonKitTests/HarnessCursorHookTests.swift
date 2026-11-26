import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// h6: Cursor's hooks (preToolUse with the matcher, sessionStart's pre-check) and the end of a turn without a hook
/// (docs/superpowers/specs/harness/h6.md). Pure: fake runner and asker, no process.

private let root = "/repo"
private let file = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "precheck": "scripts/env-check.sh", "turnEnd": { "run": "scripts/turn.sh", "mode": "block" },
    "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" },
                              { "match": "rm -rf*", "mode": "ask", "message": "rm -rf pede o usuário" } ],
                    "protect": ["scripts/ci/**"] } } }
"""
private func loaded(_ text: String = file) throws -> HarnessHook.Loaded {
    switch ProjectWorkConfig.parse(Data(text.utf8)) {
    case .success(let ok): return .file(ok.config)
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
private func tool(_ name: String, _ input: [String: String]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["session_id": "s1", "hook_event_name": "preToolUse", "tool_name": name, "tool_input": input])
}
private func shell(_ c: String) -> Data { tool("Shell", ["command": c]) }
private actor Runs {
    var commands: [String] = []
    func add(_ c: String) { commands.append(c) }
}
private func runner(_ runs: Runs, ok: Bool, output: String = "") -> HarnessHook.Runner {
    { c, _ in await runs.add(c); return HarnessHook.Ran(ok: ok, output: output) }
}
private func pretool(_ p: Data, _ l: HarnessHook.Loaded? = nil, loop: Bool = false,
                     ask: @escaping HarnessHook.Asker = { _ in nil }) async throws -> HarnessHook.Reply {
    var s = HarnessHook.Session()
    return await HarnessHook.cursorPretool(payload: p, loaded: try l ?? loaded(), loopRunning: loop, root: root, session: &s, ask: ask)
}
private func denyJSON(_ r: HarnessHook.Reply) throws -> [String: Any] {
    let json = try #require(HarnessHook.cursorPretoolJSON(r), "\(r)")
    return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
}

@Suite struct HarnessCursorHookTests {
    // MARK: hooks.json

    @Test func pluginHooksAreOneFlatArrayPerEventWithThePretool() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("h6-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let plugin = try AgentLaunch.cursorPlugin(UUID(), hooksDir: dir, collie: URL(fileURLWithPath: "/opt/collie"))
        let o = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: plugin.appendingPathComponent("hooks/hooks.json"))) as? [String: Any])
        let hooks = try #require(o["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == ["sessionStart", "preToolUse", "postToolUse"])
        for (event, v) in hooks {
            // regression: an array inside an array is ignored by cursor-agent in silence
            let entries = try #require(v as? [Any], "\(event)")
            #expect(entries.allSatisfy { $0 is [String: Any] && !($0 is [Any]) }, "\(event): \(entries)")
        }
        let pre = (hooks["preToolUse"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        #expect(pre == ["'/opt/collie' hook cursor-tool", "'/opt/collie' hook cursor-pretool"])
        #expect(AgentLaunch.hookSubcommands.contains("cursor-pretool"))
    }

    // MARK: preToolUse

    @Test func shellGitPushIsDeniedInCursorsFormat() async throws {
        let o = try denyJSON(try await pretool(shell("git push origin main")))
        #expect(o["permission"] as? String == "deny")
        #expect((o["user_message"] as? String)?.contains("push é do dono") == true)
        #expect(Set(o.keys) == ["permission", "user_message"])
    }

    @Test func writeIntoProtectIsDenied() async throws {
        let o = try denyJSON(try await pretool(tool("Write", ["file_path": "\(root)/scripts/ci/x.sh", "contents": "x"])))
        #expect(o["permission"] as? String == "deny" && (o["user_message"] as? String)?.contains("scripts/ci/**") == true)
        // the other write tools on the same path
        #expect(HarnessHook.cursorPretoolJSON(try await pretool(tool("StrReplace", ["path": "scripts/ci/x.sh"]))) != nil)
    }

    @Test func shellRedirectIntoProtectIsDenied() async throws {
        // measured hole: Shell with a redirect writes past Write's matcher
        let o = try denyJSON(try await pretool(shell("echo hi > scripts/ci/x.sh")))
        #expect((o["user_message"] as? String)?.contains("scripts/ci/**") == true)
    }

    @Test func loopRunningOrNoHarnessAllows() async throws {
        #expect(try await pretool(shell("git push origin main"), loop: true) == .none)
        #expect(try await pretool(tool("Write", ["file_path": "scripts/ci/x.sh"]), loop: true) == .none)
        let bare = try loaded(#"{ "version": 1, "smoke": "echo ok" }"#)
        #expect(try await pretool(shell("git push origin main"), bare) == .none)
        #expect(try await pretool(shell("git push origin main"), .file(nil)) == .none)
    }

    @Test func askWithoutAnswerRefusesAndYesLetsThrough() async throws {
        let r = try await pretool(shell("rm -rf build"))
        #expect((try denyJSON(r)["user_message"] as? String)?.contains("recusado") == true)
        #expect(HarnessHook.cursorPretoolJSON(try await pretool(shell("rm -rf build"), ask: { _ in true })) == nil)
    }

    @Test func otherToolsAndAllowsPrintNothing() async throws {
        #expect(try await pretool(tool("Read", ["file_path": "scripts/ci/x.sh"])) == .none)
        #expect(try await pretool(shell("ls -la")) == .none)
        #expect(HarnessHook.cursorPretoolJSON(.none) == nil && HarnessHook.cursorPretoolJSON(.context("x")) == nil)
        #expect(try await pretool(Data("not json".utf8)) == .none)
    }

    // MARK: sessionStart (pre-check)

    @Test func precheckAtSessionStartFitsOneKBAndJoinsTheMemory() async throws {
        var s = HarnessHook.Session()
        let runs = Runs()
        let r = await HarnessHook.prompt(loaded: try loaded(), loopRunning: false, state: "abc", session: &s,
                                         run: runner(runs, ok: true, output: String(repeating: "linha longa\n", count: 500)))
        guard case .context(let text) = r else { Issue.record("\(r)"); return }
        #expect(text.utf8.count <= HarnessHook.maxPrecheck)
        let out = try #require(HarnessHook.mergeCursorStart(r, memory: #"{"additional_context":"memória"}"#))
        let ctx = try #require((try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])?["additional_context"] as? String)
        #expect(ctx.hasPrefix("memória\n\n") && ctx.contains("pre-check da harness"))
        // no memory: the pre-check alone; no pre-check: the memory as it was
        #expect(HarnessHook.mergeCursorStart(r, memory: nil)?.contains("pre-check da harness") == true)
        #expect(HarnessHook.mergeCursorStart(.none, memory: "M") == "M")
    }

    @Test func failingPrecheckIsAWarning() async throws {
        var s = HarnessHook.Session()
        let r = await HarnessHook.prompt(loaded: try loaded(), loopRunning: false, state: "a", session: &s, run: runner(Runs(), ok: false, output: "sem rede"))
        guard case .context(let text) = r else { Issue.record("\(r)"); return }
        #expect(text.hasPrefix("aviso:") && text.contains("sem rede"))
    }

    // MARK: end of turn without a hook

    @Test func idleWithFilesDeliversAtMostThreeFollowUps() async throws {
        var s = HarnessHook.Session()
        let runs = Runs()
        var texts: [String] = []
        for _ in 0..<5 {
            if let t = await HarnessHook.cursorTurnEnd(loaded: try loaded(), loopRunning: false, files: ["Sources/a.swift"], session: &s,
                                                       run: runner(runs, ok: false, output: "1 teste falhou")) { texts.append(t) }
        }
        #expect(texts.count == HarnessHook.maxCursorFollowUps)
        #expect(texts.allSatisfy { $0.contains("1 teste falhou") && $0.contains("scripts/turn.sh") })
        #expect(await runs.commands.count == 3)
    }

    @Test func blockIsDemotedToAdvisoryWithTheWarning() async throws {
        var s = HarnessHook.Session()
        let t = try #require(await HarnessHook.cursorTurnEnd(loaded: try loaded(), loopRunning: false, files: ["a"], session: &s, run: runner(Runs(), ok: false)))
        #expect(t.contains(HarnessHook.cursorNoTurnEndHook))
        let advisory = try loaded(file.replacingOccurrences(of: #""mode": "block" }"#, with: #""mode": "advisory" }"#))
        var s2 = HarnessHook.Session()
        let a = try #require(await HarnessHook.cursorTurnEnd(loaded: advisory, loopRunning: false, files: ["a"], session: &s2, run: runner(Runs(), ok: false)))
        #expect(!a.contains("Cursor não tem hook"))
        // the warning in explain's layer table too
        #expect(HarnessHook.layersText.contains("pode bloquear") && HarnessHook.layersText.contains("Cursor não (sem hook de fim de turno"))
    }

    @Test func nothingWithoutFilesPassingLoopOrTurnEnd() async throws {
        let runs = Runs()
        var s = HarnessHook.Session()
        #expect(await HarnessHook.cursorTurnEnd(loaded: try loaded(), loopRunning: false, files: [], session: &s, run: runner(runs, ok: false)) == nil)
        #expect(await HarnessHook.cursorTurnEnd(loaded: try loaded(), loopRunning: true, files: ["a"], session: &s, run: runner(runs, ok: false)) == nil)
        #expect(await runs.commands.isEmpty)
        #expect(await HarnessHook.cursorTurnEnd(loaded: try loaded(), loopRunning: false, files: ["a"], session: &s, run: runner(runs, ok: true)) == nil)
        #expect(s.followUps == 0)
        #expect(await HarnessHook.cursorTurnEnd(loaded: try loaded(#"{ "version": 1, "smoke": "x", "harness": { "precheck": "y" } }"#),
                                                loopRunning: false, files: ["a"], session: &s, run: runner(runs, ok: false)) == nil)
    }
}
