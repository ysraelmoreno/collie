import Testing
import Foundation
@testable import CollieCore

private func config(_ s: String) -> ProjectWorkConfig? { if case .success(let ok) = ProjectWorkConfig.parse(Data(s.utf8)) { ok.config } else { nil } }

/// M1 T5: `context.budget` of `collie-work.json`, read only through `ContextSwitches.budget`.
@Suite struct ContextBudgetSwitchTests {
    @Test func offWithoutContextOrFile() {
        #expect(!ContextSwitches.budget(project: config("{}")))
        #expect(!ContextSwitches.budget(project: nil))
    }

    @Test func onOnlyWhenTrue() {
        #expect(ContextSwitches.budget(project: config(#"{"context":{"budget":true}}"#)))
        #expect(!ContextSwitches.budget(project: config(#"{"context":{"budget":false}}"#)))
    }

    @Test func otherSwitchesDoNotTurnItOn() {
        #expect(!ContextSwitches.budget(project: config(#"{"context":{"state":true}}"#)))
        #expect(!ContextSwitches.budget(project: config(#"{"context":{"packet":true}}"#)))
        #expect(!ContextSwitches.packet(project: config(#"{"context":{"budget":true}}"#)))
    }

    @Test func wrongTypeIsAnErrorAndNeverOn() {
        let r = ProjectWorkConfig.parse(Data(#"{"context":{"budget":"on"}}"#.utf8))
        guard case .failure(let e) = r else { Issue.record("expected a ConfigError"); return }
        #expect(e == .wrongType(key: "context.budget", expected: "true ou false"))
        #expect(!ContextSwitches.budget(project: config(#"{"context":{"budget":1}}"#)))
    }
}
