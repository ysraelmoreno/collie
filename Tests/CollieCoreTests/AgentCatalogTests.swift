import Testing
@testable import CollieCore

/// ob-1 (docs/superpowers/specs/onboarding/ob-1.md): the agent CLI catalog and the install plan choice. Fixed by the
/// spec: the loop's check refuses an attempt that edits this file.
@Suite struct AgentCatalogTests {
    @Test func catalogOrderAndPresets() {
        #expect(AgentCatalog.all.map(\.id) == ["claude", "codex", "cursor"])
        #expect(AgentCatalog.all.map(\.preset) == [.claude, .codex, .cursor])
        #expect(AgentCatalog.all.map(\.bin) == ["claude", "codex", "cursor-agent"])
        #expect(AgentCatalog.entry("codex")?.name == "Codex")
        #expect(AgentCatalog.entry("nope") == nil)
    }

    @Test func entriesAreComplete() {
        for e in AgentCatalog.all {
            #expect(!e.name.isEmpty && !e.vendor.isEmpty && !e.script.isEmpty && !e.login.isEmpty)
            #expect(e.versionArgs == ["--version"])
            #expect(e.brew?.first == "install")
        }
        #expect(AgentCatalog.entry("codex")?.needs == "npm")
        #expect(AgentCatalog.entry("claude")?.needs == nil)
        #expect(AgentCatalog.entry("cursor")?.needs == nil)
    }

    @Test func brewWinsWhenPresent() throws {
        let claude = try #require(AgentCatalog.entry("claude"))
        #expect(AgentInstallPlan.choose(claude, hasBrew: true, hasNpm: false) == .brew(["install", "--cask", "claude-code"]))
        let codex = try #require(AgentCatalog.entry("codex"))
        #expect(AgentInstallPlan.choose(codex, hasBrew: true, hasNpm: false) == .brew(["install", "codex"]))
    }

    @Test func scriptWithoutBrew() throws {
        let claude = try #require(AgentCatalog.entry("claude"))
        #expect(AgentInstallPlan.choose(claude, hasBrew: false, hasNpm: false) == .script(claude.script))
        let codex = try #require(AgentCatalog.entry("codex"))
        #expect(AgentInstallPlan.choose(codex, hasBrew: false, hasNpm: true) == .script("npm install -g @openai/codex"))
    }

    @Test func codexBlockedWithoutBrewNorNpm() throws {
        let codex = try #require(AgentCatalog.entry("codex"))
        guard case .blocked(let why) = AgentInstallPlan.choose(codex, hasBrew: false, hasNpm: false) else {
            Issue.record("expected .blocked"); return
        }
        #expect(!why.isEmpty)
    }

    @Test func entryWithoutBrewFallsBackToScript() {
        let e = AgentCatalogEntry(id: "x", name: "X", vendor: "V", preset: .custom, bin: "x", brew: nil,
                                  script: "curl x | bash", needs: nil, versionArgs: ["--version"], login: "x login")
        #expect(AgentInstallPlan.choose(e, hasBrew: true, hasNpm: true) == .script("curl x | bash"))
    }

    @Test func binaryNames() {
        for ok in ["gemini", "opencode", "aider", "cursor-agent", "a.b_c-1", String(repeating: "a", count: 64)] {
            #expect(AgentCatalog.validBinaryName(ok), "\(ok)")
        }
        for bad in ["", ".", "..", "../x", "a/b", "a b", "a;b", "$(x)", "x\n", String(repeating: "a", count: 65)] {
            #expect(!AgentCatalog.validBinaryName(bad), "\(bad)")
        }
    }
}
