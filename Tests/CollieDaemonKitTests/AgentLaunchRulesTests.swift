import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite struct AgentLaunchRulesTests {
    let collie = URL(fileURLWithPath: "/opt/collie")
    func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("alr-\(UUID().uuidString)") }
    func rec(_ p: Preset) -> TerminalRecord { TerminalRecord(id: UUID(), name: "A", preset: p, command: nil, cwd: "/tmp", isShepherd: false) }

    @Test func claudeGetsTheRulesFileFlagOnlyWithRules() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.claude)
        let file = AgentLaunch.rulesFile(r.id, in: dir)
        let with = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", rules: "be kind")
        #expect(with.arguments[1].contains("--append-system-prompt-file '\(file.path)'"))
        #expect(try String(contentsOf: file, encoding: .utf8) == "be kind")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        let without = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(!without.arguments[1].contains("--append-system-prompt-file"))
        #expect(!FileManager.default.fileExists(atPath: file.path))   // a stale file of an earlier launch goes
    }
    @Test func removeHooksDeletesTheRulesFile() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.claude)
        _ = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", rules: "x")
        AgentLaunch.removeHooks(for: r.id, in: dir)
        #expect(!FileManager.default.fileExists(atPath: AgentLaunch.rulesFile(r.id, in: dir).path))
    }
    @Test func reviewerNeverGetsRules() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.claude)
        let s = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", reviewerNoMcp: true, rules: "x")
        #expect(!s.arguments[1].contains("--append-system-prompt-file"))
        #expect(!FileManager.default.fileExists(atPath: AgentLaunch.rulesFile(r.id, in: dir).path))
    }
    @Test func codexGetsDeveloperInstructions() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let s = try AgentLaunch.launchSpec(for: rec(.codex), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", rules: "line1\nline2")
        #expect(s.arguments[1].contains(#"-c 'developer_instructions="line1\nline2"'"#))
    }
    @Test func cursorRuleFileCreatedAndRemoved() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let plugin = try AgentLaunch.cursorPlugin(id, hooksDir: dir, collie: collie, rules: "R1")
        let mdc = plugin.appendingPathComponent("rules/collie-rules.mdc")
        let text = try String(contentsOf: mdc, encoding: .utf8)
        #expect(text.contains("alwaysApply: true") && text.hasSuffix("R1"))
        _ = try AgentLaunch.cursorPlugin(id, hooksDir: dir, collie: collie)
        #expect(!FileManager.default.fileExists(atPath: mdc.path))
    }
}
