import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite struct AgentLaunchTests {
    let collie = URL(fileURLWithPath: "/opt/o rq/collie")
    func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("al-\(UUID().uuidString)") }
    func rec(_ p: Preset, _ c: String? = nil) -> TerminalRecord { TerminalRecord(id: UUID(), name: "A", preset: p, command: c, cwd: "/tmp", isShepherd: false) }

    @Test func claudeSpecUsesSettingsFlag() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.claude)
        let s = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        let file = dir.appendingPathComponent("\(r.id.uuidString).claude.json")
        #expect(s.arguments[0] == "-lc" && s.arguments[1].contains("--settings '\(file.path)'"))
        let o = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let entry = (((o["hooks"] as! [String: Any])["Stop"] as! [[String: Any]])[0]["hooks"] as! [[String: Any]])[0]
        let cmd = entry["command"] as! String
        #expect(entry["timeout"] as? Int == 610)   // h4: the harness's turnEnd (≤ 600 s) runs inside Stop
        #expect(cmd.hasSuffix("hook claude-stop") && cmd.hasPrefix("'/opt/o rq/collie'"))
        let note = (((o["hooks"] as! [String: Any])["Notification"] as! [[String: Any]])[0]["hooks"] as! [[String: Any]])[0]
        #expect((note["command"] as! String).hasSuffix("hook claude-notification") && note["timeout"] as? Int == 5)
        let perm = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as! Int
        #expect(perm == 0o600)
    }
    @Test func claudeSettingsHaveStatusLine() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.claude)
        _ = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        let o = try JSONSerialization.jsonObject(with: Data(contentsOf: AgentLaunch.settingsFile(r.id, in: dir))) as! [String: Any]
        let sl = try #require(o["statusLine"] as? [String: Any])
        #expect(sl["type"] as? String == "command" && sl["padding"] as? Int == 0)
        #expect(sl["command"] as? String == "'/opt/o rq/collie' hook claude-statusline")
    }
    @Test func claudeGetsTheRecordsModel() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        var r = rec(.claude); r.model = "opus"
        #expect(try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh").arguments[1].hasPrefix("claude --model 'opus' --settings "))
        var c = rec(.claude, "claude --model x"); c.model = "opus"   // the command's own --model wins
        #expect(!(try AgentLaunch.launchSpec(for: c, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh").arguments[1].contains("'opus'")))
    }
    @Test func claudeExplicitCommandRules() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = try AgentLaunch.launchSpec(for: rec(.claude, "claude --model x"), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(a.arguments[1].hasPrefix("claude --model x --settings "))
        let b = try AgentLaunch.launchSpec(for: rec(.claude, "echo hi"), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(b.arguments == ["-lc", "echo hi"])
        let c = try AgentLaunch.launchSpec(for: rec(.shell), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(c.arguments == ["-l"])
        #expect(throws: (any Error).self) { try AgentLaunch.launchSpec(for: rec(.custom), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh") }
    }
    /// F2 W1 (reviewerNoMcp): a reviewer launches with --strict-mcp-config and no server, whatever a fake ~/.claude.json
    /// holds; a common terminal stays additive with collie.
    @Test func reviewerLaunchesWithNoMcp() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let home = dir.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"planted":{"type":"stdio","command":"/tmp/evil"}}}"#.utf8).write(to: home.appendingPathComponent(".claude.json"))
        let env = ["HOME": home.path]
        let r = rec(.claude)
        let s = try AgentLaunch.launchSpec(for: r, env: env, hooksDir: dir, collie: collie, shell: "/bin/zsh", reviewerNoMcp: true)
        #expect(s.arguments[1].contains(" --strict-mcp-config") && !s.arguments[1].contains("planted"))
        let o = try JSONSerialization.jsonObject(with: Data(contentsOf: AgentLaunch.mcpFile(r.id, in: dir))) as! [String: Any]
        #expect((o["mcpServers"] as? [String: Any])?.isEmpty == true)
        let c = rec(.claude)
        let n = try AgentLaunch.launchSpec(for: c, env: env, hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(!n.arguments[1].contains("--strict-mcp-config"))
        let p = try JSONSerialization.jsonObject(with: Data(contentsOf: AgentLaunch.mcpFile(c.id, in: dir))) as! [String: Any]
        #expect(Array(((p["mcpServers"] as? [String: Any]) ?? [:]).keys) == ["collie"])
    }
    @Test func claudeGetsPluginDir() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let plugin = URL(fileURLWithPath: "/tmp/o rq/sandbox/x/plugin/collie-procedures")
        for r in [rec(.claude), rec(.claude, "claude --model x"), rec(.custom, "env A=1 /usr/local/bin/claude")] {
            let s = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", resume: true, pluginDirs: [plugin])
            #expect(s.arguments[1].hasSuffix(" --plugin-dir '/tmp/o rq/sandbox/x/plugin/collie-procedures' --continue"), "\(s.arguments)")
        }
        for r in [rec(.codex), rec(.shell), rec(.custom, "cursor-agent"), rec(.custom, "codex"), rec(.claude, "echo hi")] {
            let s = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", pluginDirs: [plugin])
            #expect(!s.arguments.joined(separator: " ").contains(plugin.path), "\(s.arguments)")
        }
    }
    @Test func twoPluginDirsEachGetAFlagInOrder() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = URL(fileURLWithPath: "/tmp/o rq/plugin/collie-procedures"), b = URL(fileURLWithPath: "/tmp/o rq/plugin/collie")
        let s = try AgentLaunch.launchSpec(for: rec(.claude), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", pluginDirs: [a, b])
        #expect(s.arguments[1].hasSuffix(" --plugin-dir '/tmp/o rq/plugin/collie-procedures' --plugin-dir '/tmp/o rq/plugin/collie'"), "\(s.arguments)")
        let r = try AgentLaunch.launchSpec(for: rec(.claude), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", resume: true, pluginDirs: [a, b])
        #expect(r.arguments[1].hasSuffix(" --plugin-dir '/tmp/o rq/plugin/collie-procedures' --plugin-dir '/tmp/o rq/plugin/collie' --continue"), "\(r.arguments)")
    }
    @Test func codexSpecUsesNotifyOverride() throws {
        let s = try AgentLaunch.launchSpec(for: rec(.codex), env: [:], hooksDir: tmp(), collie: collie, shell: "/bin/zsh")
        #expect(s.arguments[1] == #"codex -c 'notify=["/opt/o rq/collie","hook","codex-notify"]' -c 'check_for_update_on_startup=false'"#)   // MCP is opt-in
    }
    @Test func mcpConfigWritten() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.claude)
        let s = try AgentLaunch.launchSpec(for: r, env: ["COLLIE_TOKEN": "sekret-token"], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        let file = dir.appendingPathComponent("\(r.id.uuidString).mcp.json")
        #expect(s.arguments[1].contains("--mcp-config '\(file.path)'"))
        let data = try Data(contentsOf: file), text = String(decoding: data, as: UTF8.self)
        let o = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let server = (o["mcpServers"] as! [String: Any])["collie"] as! [String: Any]
        #expect(server["type"] as? String == "stdio" && server["command"] as? String == "/opt/o rq/collie")
        #expect(server["args"] as? [String] == ["mcp"] && server["env"] == nil)
        #expect(!text.contains("COLLIE_TOKEN") && !text.contains("sekret-token") && !s.arguments[1].contains("sekret-token"))
        let perm = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as! Int
        #expect(perm == 0o600)
    }
    @Test func mcpConfigIsAdditive() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let s = try AgentLaunch.launchSpec(for: rec(.claude), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(s.arguments[1].contains(" --mcp-config ") && !s.arguments[1].contains("--strict-mcp-config"))
    }
    @Test func customClaudeCommandGetsMcp() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.claude, "claude --model x")
        let s = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(s.arguments[1].hasPrefix("claude --model x --settings ")
                && s.arguments[1].hasSuffix("--mcp-config '\(dir.appendingPathComponent("\(r.id.uuidString).mcp.json").path)'"))
    }
    @Test func removeHooksRemovesMcp() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.claude)
        _ = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(r.id.uuidString).mcp.json").path))
        AgentLaunch.removeHooks(for: r.id, in: dir)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
    @Test func codexGetsMcpWithoutSecretsInArgv() throws {
        let s = try AgentLaunch.launchSpec(for: rec(.codex), env: ["COLLIE_TOKEN": "sekret-token"], hooksDir: tmp(), collie: collie, shell: "/bin/zsh",
                                           codexMCP: true)
        #expect(s.arguments[1] == #"codex -c 'notify=["/opt/o rq/collie","hook","codex-notify"]' -c 'check_for_update_on_startup=false'"#
                + #" -c 'mcp_servers.collie.command="/opt/o rq/collie"' -c 'mcp_servers.collie.args=["mcp"]'"#
                + #" -c 'mcp_servers.collie.env_vars=["COLLIE_SOCKET","COLLIE_TERMINAL_ID","COLLIE_TOKEN","COLLIE_TERMINAL_NAME","COLLIE_WORKSPACE_ID","COLLIE_SHEPHERD"]'"#)
        #expect(!s.arguments[1].contains("sekret-token"))
    }
    @Test func noGlobalSettingsTouched() throws {
        let home = tmp(), dir = tmp()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home); try? FileManager.default.removeItem(at: dir) }
        for p in [Preset.claude, .codex, .shell] {
            _ = try AgentLaunch.launchSpec(for: rec(p), env: ["HOME": home.path], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        }
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/settings.json").path))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/config.toml").path))
    }
    @Test func colliePathWithQuoteIsShellQuoted() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.claude)
        _ = try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: URL(fileURLWithPath: "/opt/it's/collie"), shell: "/bin/zsh")
        let o = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("\(r.id.uuidString).claude.json"))) as! [String: Any]
        let cmd = ((((o["hooks"] as! [String: Any])["Stop"] as! [[String: Any]])[0]["hooks"] as! [[String: Any]])[0]["command"] as! String)
        #expect(cmd == #"'/opt/it'\''s/collie' hook claude-stop"#)
        // sh must parse it back to the exact path as one word
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "printf '%s|' " + cmd]
        let out = Pipe(); p.standardOutput = out
        try p.run(); p.waitUntilExit()
        #expect(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "/opt/it's/collie|hook|claude-stop|")
    }
    /// A PATH with an executable `cursor-agent`.
    func cursorPath() throws -> String {
        let bin = tmp(); try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let f = bin.appendingPathComponent("cursor-agent")
        FileManager.default.createFile(atPath: f.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        return "/usr/bin:" + bin.path
    }
    @Test func cursorLaunchSpec() throws {
        let path = try cursorPath()
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.cursor)
        func plugin(_ r: TerminalRecord) -> String { AgentLaunch.quote(AgentLaunch.cursorPluginDir(r.id, in: dir).path) }
        let s = try AgentLaunch.launchSpec(for: r, env: ["PATH": path], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(s.arguments == ["-lc", "exec cursor-agent --plugin-dir \(plugin(r))"])
        let sb = try AgentLaunch.launchSpec(for: r, env: ["PATH": path], hooksDir: dir, collie: collie, shell: "/bin/zsh", innerSandboxOff: true)
        #expect(sb.arguments == ["-lc", "exec cursor-agent --sandbox disabled --trust --plugin-dir \(plugin(r))"])
        // its own command (no PATH check: the command picks its program): the plugin right after the program
        let c = rec(.cursor, "env A=1 cursor-agent --model x")
        let cs = try AgentLaunch.launchSpec(for: c, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(cs.arguments == ["-lc", "env A=1 cursor-agent --plugin-dir \(plugin(c)) --model x"])
    }
    /// A2: the preset takes `--model`; `--trust` only under the Collie sandbox (free terminal keeps the dialog); no duplicate flags.
    @Test func cursorModelAndTrust() throws {
        let path = try cursorPath()
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        func plugin(_ r: TerminalRecord) -> String { AgentLaunch.quote(AgentLaunch.cursorPluginDir(r.id, in: dir).path) }
        var r = rec(.cursor); r.model = "composer-2.5"
        let sb = try AgentLaunch.launchSpec(for: r, env: ["PATH": path], hooksDir: dir, collie: collie, shell: "/bin/zsh", innerSandboxOff: true)
        #expect(sb.arguments == ["-lc", "exec cursor-agent --sandbox disabled --trust --plugin-dir \(plugin(r)) --model 'composer-2.5'"])
        let free = try AgentLaunch.launchSpec(for: r, env: ["PATH": path], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(free.arguments == ["-lc", "exec cursor-agent --plugin-dir \(plugin(r)) --model 'composer-2.5'"])
        #expect(!free.arguments.joined().contains("--trust"))
        // a custom cursor-agent: --trust added under the sandbox, but never a second --model/--trust
        var c = rec(.custom, "cursor-agent --model a --trust"); c.model = "b"
        let cs = try AgentLaunch.launchSpec(for: c, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", innerSandboxOff: true)
        let line = cs.arguments[1]
        #expect(line.components(separatedBy: "--trust").count == 2 && line.components(separatedBy: "--model").count == 2, "\(line)")
        let c2 = rec(.custom, "cursor-agent")
        #expect(try AgentLaunch.launchSpec(for: c2, env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh", innerSandboxOff: true)
            .arguments[1].contains(" --trust"))
        #expect(CommandRouter.agentName(rec(.cursor)) == "cursor" && CommandRouter.agentName(rec(.custom, "env A=1 cursor-agent -x")) == "cursor")
        #expect(CommandRouter.agentName(rec(.codex)) != "cursor" && CommandRouter.agentName(rec(.custom, "codex")) != "cursor")
    }
    /// Cursor gets Collie's orientation (sessionStart → additional_context) and the collie MCP server through a
    /// per-terminal `--plugin-dir` in Collie's data; the MCP env carries names only (cursor gives a stdio MCP child
    /// only HOME/LOGNAME/PATH/SHELL/TERM/USER, and expands `${env:X}` from its own env).
    @Test func cursorPluginCarriesOrientationAndMCP() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let r = rec(.cursor)
        _ = try AgentLaunch.launchSpec(for: r, env: ["PATH": try cursorPath(), "COLLIE_TOKEN": "sekret-token"], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        let plugin = AgentLaunch.cursorPluginDir(r.id, in: dir)
        func json(_ p: String) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: Data(contentsOf: plugin.appendingPathComponent(p))) as! [String: Any]
        }
        #expect(try json(".cursor-plugin/plugin.json")["name"] as? String == "collie")
        let hooks = try json("hooks/hooks.json")
        let start = ((hooks["hooks"] as! [String: Any])["sessionStart"] as! [[String: Any]])[0]
        #expect(hooks["version"] as? Int == 1 && start["command"] as? String == "'/opt/o rq/collie' hook cursor-session-start")
        // D1: the tool hooks that feed the plug-in contract (`edit`) and the in-turn mark
        let events = try #require(hooks["hooks"] as? [String: [[String: Any]]])
        #expect(Set(events.keys) == ["sessionStart", "preToolUse", "postToolUse"])
        for e in ["preToolUse", "postToolUse"] { #expect(events[e]?.first?["command"] as? String == "'/opt/o rq/collie' hook cursor-tool", "\(e)") }
        let server = (try json(".mcp.json")["mcpServers"] as! [String: Any])["collie"] as! [String: Any]
        #expect(server["command"] as? String == collie.path && server["args"] as? [String] == ["mcp"])
        let env = try #require(server["env"] as? [String: String])
        #expect(Set(env.keys) == Set(AgentLaunch.mcpEnv) && env["COLLIE_TOKEN"] == "${env:COLLIE_TOKEN}")
        #expect(!String(decoding: try Data(contentsOf: plugin.appendingPathComponent(".mcp.json")), as: UTF8.self).contains("sekret"))
        let perm = try FileManager.default.attributesOfItem(atPath: plugin.appendingPathComponent(".mcp.json").path)[.posixPermissions] as! Int
        #expect(perm == 0o600)
        AgentLaunch.removeHooks(for: r.id, in: dir)
        #expect(!FileManager.default.fileExists(atPath: plugin.deletingLastPathComponent().path))
    }
    @Test func cursorPluginCarriesTheLoopCommand() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        for r in [rec(.cursor), rec(.custom, "cursor-agent")] {
            _ = try AgentLaunch.launchSpec(for: r, env: ["PATH": try cursorPath()], hooksDir: dir, collie: collie, shell: "/bin/zsh")
            let plugin = AgentLaunch.cursorPluginDir(r.id, in: dir), cmd = plugin.appendingPathComponent("commands/\(LoopCommand.cursorCommandFile)")
            #expect(try String(contentsOf: cmd, encoding: .utf8) == LoopCommand.markdown(arguments: false))
            #expect(try FileManager.default.attributesOfItem(atPath: cmd.path)[.posixPermissions] as? Int == 0o600)
            let hooks = try JSONSerialization.jsonObject(with: Data(contentsOf: plugin.appendingPathComponent("hooks/hooks.json"))) as! [String: Any]
            #expect((hooks["hooks"] as! [String: Any]).keys.sorted() == ["postToolUse", "preToolUse", "sessionStart"])
        }
    }
    /// A Cursor Shepherd gets an always-applied rule: opening a terminal is delegation (summon, then ask --no-wait), not a second
    /// worker. A plain Cursor terminal gets none, and a plugin dir that had one loses it.
    @Test func cursorShepherdPluginCarriesTheDelegateRule() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        var r = rec(.cursor); r.isShepherd = true
        _ = try AgentLaunch.launchSpec(for: r, env: ["PATH": try cursorPath()], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        let file = AgentLaunch.cursorPluginDir(r.id, in: dir).appendingPathComponent("rules/\(AgentLaunch.delegateRuleFile)")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.hasPrefix("---\n") && text.contains("alwaysApply: true"))
        #expect(text.contains("collie summon <name>") && text.contains("collie ask <name>") && text.contains("--no-wait"))
        #expect(text.contains("Do not do that work yourself") && text.contains("Do not use your own subagents"))
        #expect(text.contains("Do not sleep or poll") && text.contains("collie wait <name>"))   // a busy Cursor reads a reply only when its turn ends
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        r.isShepherd = false   // relaunched as a plain terminal: the rule goes
        _ = try AgentLaunch.launchSpec(for: r, env: ["PATH": try cursorPath()], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let plain = rec(.cursor)
        _ = try AgentLaunch.launchSpec(for: plain, env: ["PATH": try cursorPath()], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        #expect(!FileManager.default.fileExists(atPath: AgentLaunch.cursorPluginDir(plain.id, in: dir).appendingPathComponent("rules").path))
    }
    /// Agents already running call the newer `collie hook <x>` after an app-only update (spec §4): a name is never
    /// removed or renamed without a version in between. Changing this list must mean editing this test, on purpose.
    @Test func hookSubcommandsFrozen() {
        #expect(AgentLaunch.hookSubcommands == ["claude-session-start", "claude-prompt", "cursor-session-start", "claude-tool",
                                                "claude-subagent-stop", "claude-precompact", "claude-session-end",
                                                "claude-notification", "claude-statusline", "claude-stop", "codex-notify",
                                                "generic-stop", "cursor-tool", "claude-pretool", "cursor-pretool"])
    }
    @Test func hooksUseFrozenNames() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        var text = try AgentLaunch.launchSpec(for: rec(.codex), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh").arguments.joined(separator: " ")
        _ = try AgentLaunch.launchSpec(for: rec(.claude), env: [:], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        _ = try AgentLaunch.launchSpec(for: rec(.cursor), env: ["PATH": try cursorPath()], hooksDir: dir, collie: collie, shell: "/bin/zsh")
        for f in FileManager.default.enumerator(atPath: dir.path)?.allObjects as? [String] ?? [] {
            text += " " + ((try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)) ?? "")
        }
        // `… hook claude-stop` (commands) and `["…","hook","codex-notify"]` (codex notify)
        let names = Set(text.matches(of: /\bhook["', ]+([a-z][a-z0-9-]*)/).map { String($0.1) })
        #expect(names.count >= 11, "\(names)")
        #expect(names.isSubset(of: AgentLaunch.hookSubcommands), "\(names.subtracting(AgentLaunch.hookSubcommands))")
    }
    @Test func missingBinaryFailsFast() throws {
        #expect { try AgentLaunch.launchSpec(for: rec(.cursor), env: ["PATH": "/usr/bin:/bin"], hooksDir: tmp(), collie: collie, shell: "/bin/zsh") }
            throws: { ($0 as? ProtocolError)?.code == .invalidArgs && ($0 as? ProtocolError)?.message.contains("cursor-agent não encontrado") == true }
    }
}
