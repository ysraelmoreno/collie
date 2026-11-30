import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieApp

/// ob-3 (docs/superpowers/specs/onboarding/ob-3.md): the onboarding's pure pieces in the app: decoding `agents.status`,
/// the first-use gate, Continuar, and what Pular/Concluir write. Fixed by the spec: the loop's check refuses an attempt
/// that edits this file.

private func json(_ s: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) }

private func terminal() -> TerminalRecord {
    TerminalRecord(id: UUID(), name: "t", preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: nil)
}

private func scratchDefaults() -> UserDefaults {
    let name = "collie-onboarding-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

private let mixed = #"""
{"brew":true,"npm":false,
 "items":[{"id":"claude","state":"ok","version":"2.4.1","path":"/opt/homebrew/bin/claude","plan":"brew","command":"brew install --cask claude-code"},
          {"id":"codex","state":"missing","plan":"brew","command":"brew install codex"},
          {"id":"cursor","state":"missing","plan":"brew","command":"brew install --cask cursor-cli","future":1},
          {"state":"ok"}],
 "job":{"id":"codex","phase":"running","lines":["==> Pouring"]}}
"""#

@Suite struct OnboardingModelTests {
    @Test func decodesStatusTolerantly() throws {
        let s = try #require(AgentsStatusDTO.from(try json(mixed)))
        #expect(s.brew && !s.npm)
        #expect(s.items.map(\.id) == ["claude", "codex", "cursor"])   // the item without id is dropped
        #expect(s.items[0].version == "2.4.1" && s.items[1].version == nil)
        #expect(s.items[1].command == "brew install codex")
        #expect(s.job?.phase == "running" && s.job?.lines == ["==> Pouring"] && s.job?.error == nil)
        #expect(AgentsStatusDTO.from(try json(#"{"brew":true}"#)) == nil)
        #expect(AgentsStatusDTO.from(try json(#"[]"#)) == nil)
    }

    @Test func gateShowsOnlyOnARealFirstUse() {
        #expect(OnboardingGate.doneKey == "onboarding.done")
        #expect(OnboardingGate.shows(done: false, connected: true, terminals: [], hasNewPreset: false))
        #expect(!OnboardingGate.shows(done: true, connected: true, terminals: [], hasNewPreset: false))
        #expect(!OnboardingGate.shows(done: false, connected: false, terminals: [], hasNewPreset: false))
        #expect(!OnboardingGate.shows(done: false, connected: true, terminals: [terminal()], hasNewPreset: false))
        #expect(!OnboardingGate.shows(done: false, connected: true, terminals: [], hasNewPreset: true))
    }

    @Test func existingUserIsMarkedDoneSilently() {
        #expect(OnboardingGate.markDoneSilently(done: false, terminals: [terminal()], hasNewPreset: false))
        #expect(OnboardingGate.markDoneSilently(done: false, terminals: [], hasNewPreset: true))
        #expect(!OnboardingGate.markDoneSilently(done: false, terminals: [], hasNewPreset: false))
        #expect(!OnboardingGate.markDoneSilently(done: true, terminals: [terminal()], hasNewPreset: true))
    }

    @Test func continueNeedsAReadySelectionAndNothingChecking() throws {
        let s = try #require(AgentsStatusDTO.from(try json(mixed)))
        #expect(OnboardingPrefs.canContinue(status: s, selected: ["claude"], customFound: false, checking: false))
        #expect(!OnboardingPrefs.canContinue(status: s, selected: ["codex"], customFound: false, checking: false))
        #expect(!OnboardingPrefs.canContinue(status: s, selected: [], customFound: false, checking: false))
        #expect(!OnboardingPrefs.canContinue(status: s, selected: ["claude"], customFound: false, checking: true))
        #expect(OnboardingPrefs.canContinue(status: s, selected: ["custom"], customFound: true, checking: false))
        #expect(!OnboardingPrefs.canContinue(status: s, selected: ["custom"], customFound: false, checking: false))
    }

    @Test func finishWritesTheDefaultPreset() {
        let d = scratchDefaults()
        OnboardingPrefs.finish(defaultId: "codex", customCommand: nil, defaults: d)
        #expect(d.bool(forKey: "onboarding.done"))
        #expect(d.string(forKey: "new.preset") == "codex")
        #expect(d.string(forKey: "new.command") == nil)
    }

    @Test func finishWithCursorWritesItsPreset() {
        let d = scratchDefaults()
        OnboardingPrefs.finish(defaultId: "cursor", customCommand: nil, defaults: d)
        #expect(d.string(forKey: "new.preset") == Preset.cursor.rawValue)
    }

    @Test func finishWithCustomWritesTheCommand() {
        let d = scratchDefaults()
        OnboardingPrefs.finish(defaultId: "custom", customCommand: "  gemini --yolo ", defaults: d)
        #expect(d.string(forKey: "new.preset") == "custom")
        #expect(d.string(forKey: "new.command") == "gemini --yolo")
    }

    @Test func skipOnlyMarksDone() {
        let d = scratchDefaults()
        d.set("claude", forKey: "new.preset")
        OnboardingPrefs.skip(defaults: d)
        #expect(d.bool(forKey: "onboarding.done"))
        #expect(d.string(forKey: "new.preset") == "claude")
    }
}
