import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Memory active recall, Task 4 (spec 2026-12-20 §4.1): the orientation tells every agent to save what the owner states
/// that should outlive the session, unasked; search before saving; supersede a related memory. An instruction, not a detector.
/// The rule rides after the orientation, outside its 1500-character cap (full of pinned lines); `text` itself is unchanged.
private func rule(_ lang: Lang) -> [String] {
    lang == .pt
        ? ["Gravar memória:", "decisão, preferência, restrição ou \"assim não\"", "mesmo sem ele pedir", "em qualquer idioma", "só da tarefa atual",
           "o que o código já mostra", "collie memory search", "collie memory supersede", "duplicar", "--links", "--quando"]
        : ["Save memory:", "decision, preference, constraint or \"not like that\"", "even if the owner did not ask", "in any language", "only about this task",
           "what the code already shows", "collie memory search", "collie memory supersede", "duplicate", "--links", "--quando"]
}
/// The orientation every agent gets, from the one place that builds it (hook, launch text and MCP profile all use it).
private func given(_ d: Daemon, agent: String) async throws -> String {
    let rec = try #require(await d.router.ws.terminals.first)
    return await d.router.orientationText(for: rec, agent: agent)
}

@Suite(.memoryPT, .serialized) struct MemorySavingRulePTTests {
    @Test func theRuleStatesTheWholeInstruction() {
        let o = CollieOrientation.withSavingRule("base")
        #expect(o.hasPrefix("base\n"))
        for part in rule(.pt) { #expect(o.contains(part), "\(part)\n\(o)") }
    }

    @Test func textKeepsItsCapAndCarriesNoRule() {
        let t = CollieOrientation.text(terminal: "Ana", isShepherd: true, paddock: "p", peers: (1...30).map { "peer\($0)" }, panels: [], agent: "claude")
        #expect(t.count <= CollieOrientation.limit && !t.contains("Gravar memória:"))
    }

    @Test func everyPresetGetsTheRule() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            _ = try await UnixSocketClient.send(Request(id: "x", token: d.adminToken, command: "admin.spawn", args: [
                "name": .string("T"), "preset": .string("shell"), "cwd": .string(repo.path)]), to: p.socket, timeoutSeconds: 60)
            for agent in ["claude", "codex", "cursor"] {
                let o = try await given(d, agent: agent)
                #expect(o.hasPrefix("You are running inside Collie") && o.hasSuffix(CollieOrientation.savingRule), "\(agent)\n\(o)")
            }
        }
    }

    /// Cursor's rule file never reaches the model: the MCP orientation (what `memory.mcp-profile` serves) carries the rule,
    /// and a Shepherd's delegation block still comes last.
    @Test func cursorMcpOrientationCarriesTheRule() {
        let o = CollieOrientation.withSavingRule(CollieOrientation.text(terminal: "Ana", isShepherd: true, paddock: "p", peers: [], panels: [], agent: "cursor", memoryTask: true))
        let mcp = CollieOrientation.mcpOrientation(o, isShepherd: true, agent: "cursor")
        #expect(mcp.contains("collie memory supersede") && mcp.hasSuffix(CollieOrientation.cursorDelegate))
    }
}

@Suite(.memoryEN) struct MemorySavingRuleENTests {
    @Test func theRuleStatesTheWholeInstruction() {
        let o = CollieOrientation.withSavingRule("base")
        for part in rule(.en) { #expect(o.contains(part), "\(part)\n\(o)") }
    }
}

/// `memory.save` answers with its line first ("guardei: <title>" / "saved: <title>"), for the CLI and MCP alike.
@Suite(.serialized) struct MemorySaveReplyTests {
    private func save(_ title: String) async throws -> JSONValue {
        let repo = try await makeRepo()
        var result = JSONValue.null
        try await withDaemon { d, p in
            let r = try await UnixSocketClient.send(Request(id: "s", token: d.adminToken, command: "memory.save", args: [
                "kind": .string("decision"), "subject": .string("db"), "title": .string(title), "repo": .string(repo.path)]), to: p.socket, timeoutSeconds: 60)
            result = r.result ?? .null
        }
        return result
    }

    @Test(.memoryPT) func portugueseLine() async throws {
        let r = try await save("Usar SQLite")
        guard case .object(let o) = r, case .string(let line)? = o["line"] else { Issue.record("no line: \(r)"); return }
        #expect(line == "guardei: Usar SQLite")
        #expect(MemorySaveReply.text(r)?.hasPrefix("guardei: Usar SQLite\n{") == true)
    }

    /// The daemon's handler tasks do not inherit a test's language scope: the English line is the pure function.
    @Test(.memoryEN) func englishLine() {
        #expect(CommandRouter.saveLine("Use SQLite\nnow") == "saved: Use SQLite now")   // one line, whatever the title holds
        #expect(MemorySaveReply.text(.object(["line": .string("saved: x")]))?.hasPrefix("saved: x\n{") == true)
    }

    @Test func otherResultsHaveNoLine() {
        #expect(MemorySaveReply.text(.object(["id": .string("x")])) == nil && MemorySaveReply.text(.null) == nil)
    }
}
