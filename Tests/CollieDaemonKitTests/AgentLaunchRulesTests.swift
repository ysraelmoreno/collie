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
    @Test func codexOrientationGoesFirstThenTheRules() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let both = try AgentLaunch.launchSpec(for: rec(.codex), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", rules: "R", orientation: "ORI")
        #expect(both.arguments[1].contains(#"-c 'developer_instructions="ORI\n\nR"'"#))
        let only = try AgentLaunch.launchSpec(for: rec(.codex), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", orientation: "ORI")
        #expect(only.arguments[1].contains(#"-c 'developer_instructions="ORI"'"#))
        let none = try AgentLaunch.launchSpec(for: rec(.codex), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(!none.arguments[1].contains("developer_instructions"))
    }
    @Test func codexNeverStopsAtAnUpdateDialog() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let preset = try AgentLaunch.launchSpec(for: rec(.codex), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(preset.arguments[1].contains("-c 'check_for_update_on_startup=false'"))
        let custom = TerminalRecord(id: UUID(), name: "A", preset: .custom, command: "codex --model x", cwd: "/tmp", isShepherd: false)
        let c = try AgentLaunch.launchSpec(for: custom, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(c.arguments[1].contains("-c 'check_for_update_on_startup=false'"))
        let own = TerminalRecord(id: UUID(), name: "B", preset: .custom, command: "codex -c check_for_update_on_startup=true", cwd: "/tmp", isShepherd: false)
        let o = try AgentLaunch.launchSpec(for: own, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(!o.arguments[1].contains("check_for_update_on_startup=false"))
    }
    @Test func aCustomCodexCommandGetsTheOrientationToo() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = TerminalRecord(id: UUID(), name: "A", preset: .custom, command: "codex --model x", cwd: "/tmp", isShepherd: false)
        let s = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", orientation: "ORI")
        #expect(s.arguments[1].contains(#"developer_instructions="ORI""#))
    }
    @Test func aCustomCodexCommandWithItsOwnInstructionsKeepsThemUntouched() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = TerminalRecord(id: UUID(), name: "A", preset: .custom, command: "codex -c developer_instructions='mine'", cwd: "/tmp", isShepherd: false)
        let s = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", orientation: "ORI")
        #expect(s.arguments[1].contains("developer_instructions='mine'") && !s.arguments[1].contains("ORI"))
    }
    @Test func reviewerNeverGetsTheOrientation() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let s = try AgentLaunch.launchSpec(for: rec(.codex), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", reviewerNoMcp: true, orientation: "ORI")
        #expect(!s.arguments[1].contains("developer_instructions"))
    }
    @Test func repoRulesAreReadFromTheMainCheckoutOfAWorktree() async throws {
        let main = try await makeRepo()
        let wt = main.deletingLastPathComponent().appendingPathComponent("wt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: main); try? FileManager.default.removeItem(at: wt) }
        let add = try await GitRunner.run(["worktree", "add", "-b", "b-\(UUID().uuidString.prefix(6))", wt.path], in: main)
        #expect(add.status == 0, "\(add.stderr)")
        let wtReal = SignedAppCheck.realPath(wt)
        let mainReal = SignedAppCheck.realPath(main)
        #expect(CommandRouter.rulesRepoRoot(wtReal) == mainReal)   // a worktree: the main checkout
        #expect(CommandRouter.rulesRepoRoot(main.path) == mainReal)
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("np-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        #expect(CommandRouter.rulesRepoRoot(plain.path) == plain.path)   // no git: itself
        // composed from there, the repo file of the main checkout reaches the worktree's terminal
        let store = RulesStore(collieRoot: plain)
        try store.write("REPO RULE", to: store.repoFile(projectRoot: mainReal))
        let t = TerminalRecord(id: UUID(), name: "a", preset: .claude, command: nil, cwd: wtReal, isShepherd: false)
        let out = RulesComposer(store: store).compose(terminal: t, paddock: nil, projectRoot: CommandRouter.rulesRepoRoot(wtReal))
        #expect(out?.contains("REPO RULE") == true)
    }
    @Test func cursorOrientationRuleIsAlwaysAppliedAndRemoved() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let plugin = try AgentLaunch.cursorPlugin(id, hooksDir: dir, collie: collie, orientation: "ORI")
        let mdc = plugin.appendingPathComponent("rules/collie-orientation.mdc")
        let text = try String(contentsOf: mdc, encoding: .utf8)
        #expect(text.contains("alwaysApply: true") && text.hasSuffix("ORI"))
        _ = try AgentLaunch.cursorPlugin(id, hooksDir: dir, collie: collie)
        #expect(!FileManager.default.fileExists(atPath: mdc.path))
    }
    @Test func aCursorAgentCommandGetsTheOrientationRule() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = TerminalRecord(id: UUID(), name: "A", preset: .custom, command: "cursor-agent", cwd: "/tmp", isShepherd: false)
        _ = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", orientation: "ORI")
        let mdc = AgentLaunch.cursorPluginDir(r.id, in: dir).appendingPathComponent("rules/collie-orientation.mdc")
        #expect(try String(contentsOf: mdc, encoding: .utf8).hasSuffix("ORI"))
        let rev = TerminalRecord(id: UUID(), name: "B", preset: .custom, command: "cursor-agent", cwd: "/tmp", isShepherd: false)
        _ = try AgentLaunch.launchSpec(for: rev, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", reviewerNoMcp: true, orientation: "ORI")
        #expect(!FileManager.default.fileExists(atPath: AgentLaunch.cursorPluginDir(rev.id, in: dir).appendingPathComponent("rules/collie-orientation.mdc").path))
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
