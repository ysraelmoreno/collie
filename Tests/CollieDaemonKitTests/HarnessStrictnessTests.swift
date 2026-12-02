import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Was hb1's pin suite; ha-3 (docs/superpowers/specs/harness-adopt/ha-3.md) removed the base and kept what still holds:
/// the strictness order, the default protected files and the git hooks applying the committed harness.

private let base = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" } ],
                               "protect": ["scripts/ci/**"] } } }
"""
private let noHarness = #"{ "version": 1, "smoke": "echo smoke" }"#
private let stricter = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" },
                                         { "match": "rm -rf*", "mode": "block" } ],
                               "protect": ["scripts/ci/**", "docs/**"] } } }
"""

private func cfg(_ text: String) throws -> ProjectWorkConfig {
    switch ProjectWorkConfig.parse(Data(text.utf8)) {
    case .success(let ok): return ok.config
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
private func tool(_ name: String, _ input: [String: String]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["session_id": "s", "tool_name": name, "tool_input": input])
}
private func pretool(_ payload: Data, _ l: HarnessHook.Loaded) async -> HarnessHook.Reply {
    var s = HarnessHook.Session()
    return await HarnessHook.pretool(payload: payload, loaded: l, loopRunning: false, root: "/repo", session: &s, ask: { _ in nil })
}
private func denied(_ r: HarnessHook.Reply, _ text: String) -> Bool { if case .deny(let m) = r { m.contains(text) } else { false } }

@Suite struct HarnessStrictnessTests {
    // MARK: pure

    @Test func strictnessComparesRulesModesAndNamedChecks() throws {
        let gate = #"{ "version": 1, "gate": "make check", "harness": { "commit": { "run": "gate", "mode": "block" } } }"#
        #expect(try cfg(gate).isAtLeastAsStrict(as: cfg(gate)))
        #expect(!(try cfg(gate.replacingOccurrences(of: "make check", with: "true")).isAtLeastAsStrict(as: cfg(gate))))
        #expect(!(try cfg(gate.replacingOccurrences(of: "block", with: "advisory")).isAtLeastAsStrict(as: cfg(gate))))
        #expect(try cfg(stricter).isAtLeastAsStrict(as: cfg(base)))
        #expect(!(try cfg(base).isAtLeastAsStrict(as: cfg(stricter))))   // protect and deny must be supersets
        #expect(try cfg(noHarness).isAtLeastAsStrict(as: cfg(noHarness)))
    }

    @Test func collieWorkJsonAndDotCollieAreProtectedByDefault() async throws {
        let l = HarnessHook.Loaded.file(try cfg(#"{ "version": 1, "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "advisory" } ] } } }"#))
        #expect(denied(await pretool(tool("Edit", ["file_path": "/repo/collie-work.json"]), l), "protect 'collie-work.json'"))
        #expect(denied(await pretool(tool("Write", ["file_path": ".collie/briefs/x.md"]), l), ".collie/**"))
        #expect(denied(await pretool(tool("Bash", ["command": "echo '{}' > collie-work.json"]), l), "protect 'collie-work.json'"))
        #expect(denied(await pretool(tool("Bash", ["command": "sed -i '' s/block/advisory/ collie-work.json"]), l), "protect 'collie-work.json'"))
        // a write target it cannot see fails closed even with no `protect` in the file
        if case .deny = await pretool(tool("Bash", ["command": "echo x > $F"]), l) {} else { Issue.record("escrita dinâmica passou") }
        #expect(await pretool(tool("Edit", ["file_path": "/repo/Sources/a.swift"]), l) == .none)
    }

    @Test func theGitHooksApplyTheCommittedHarness() async throws {
        let gate = try cfg(#"{ "version": 1, "gate": "false", "harness": { "commit": { "run": "gate", "mode": "block" } } }"#)
        let o = await HarnessGitHooks.decide(.preCommit, loaded: .file(gate), loopRunning: false,
                                             run: { _, _ in HarnessHook.Ran(ok: false, output: "falhou") }, ask: { _ in nil })
        #expect(o.exit == 1, "\(o)")
    }

}
