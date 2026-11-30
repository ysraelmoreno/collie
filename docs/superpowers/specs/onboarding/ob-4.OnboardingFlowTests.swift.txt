import Testing
import Foundation
import CollieCore
@testable import CollieApp

/// ob-4 (docs/superpowers/specs/onboarding/ob-4.md): the onboarding screen's pure pieces. Fixed by the spec: the loop's
/// check refuses an attempt that edits this file.

private func terminal() -> TerminalRecord {
    TerminalRecord(id: UUID(), name: "t", preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: nil)
}

@Suite struct OnboardingFlowTests {
    @Test func presentationOnFirstUse() {
        #expect(OnboardingFlow.presentation(done: false, connected: true, terminals: [], hasNewPreset: false) == .show)
    }

    @Test func presentationForExistingUsers() {
        #expect(OnboardingFlow.presentation(done: false, connected: true, terminals: [terminal()], hasNewPreset: false) == .markDoneSilently)
        #expect(OnboardingFlow.presentation(done: false, connected: true, terminals: [], hasNewPreset: true) == .markDoneSilently)
    }

    @Test func presentationNone() {
        #expect(OnboardingFlow.presentation(done: true, connected: true, terminals: [], hasNewPreset: false) == .none)
        #expect(OnboardingFlow.presentation(done: false, connected: false, terminals: [], hasNewPreset: false) == .none)
        #expect(OnboardingFlow.presentation(done: true, connected: true, terminals: [terminal()], hasNewPreset: true) == .none)
    }

    @Test func loginSpawnComesFromTheCatalog() throws {
        let codex = try #require(OnboardingFlow.loginSpawn(for: "codex"))
        #expect(codex.name == "login codex" && codex.preset == .custom && codex.command == "codex login")
        let cursor = try #require(OnboardingFlow.loginSpawn(for: "cursor"))
        #expect(cursor.name == "login cursor-agent" && cursor.command == "cursor-agent login")
        #expect(OnboardingFlow.loginSpawn(for: "custom") == nil)
        #expect(OnboardingFlow.loginSpawn(for: "rm -rf /") == nil)
    }

    @Test func titles() {
        #expect(OnboardingFlow.title(english: true) == "Which AIs do you want to work with?")
        #expect(OnboardingFlow.title(english: false) == "Com quais IAs você quer trabalhar?")
    }

    @Test func finishLabel() {
        #expect(OnboardingFlow.finishLabel(defaultId: "codex", customCommand: "", english: false) == "Abrir Codex")
        #expect(OnboardingFlow.finishLabel(defaultId: "claude", customCommand: "", english: true) == "Open Claude Code")
        #expect(OnboardingFlow.finishLabel(defaultId: "custom", customCommand: "  gemini --yolo", english: false) == "Abrir gemini")
        #expect(OnboardingFlow.finishLabel(defaultId: "custom", customCommand: "  ", english: true) == "Open terminal")
    }
}
