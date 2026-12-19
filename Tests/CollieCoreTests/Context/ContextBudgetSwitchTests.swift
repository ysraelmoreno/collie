import Testing
import Foundation
@testable import CollieCore

private func config(_ s: String) -> ProjectWorkConfig? { if case .success(let ok) = ProjectWorkConfig.parse(Data(s.utf8)) { ok.config } else { nil } }

/// M1 T5: `context.budget` of `collie-work.json`, read only through `ContextSwitches.budget`. On by default (#26).
@Suite struct ContextBudgetSwitchTests {
    @Test func onWithoutContextOrFile() {
        #expect(ContextSwitches.budget(project: config("{}")))
        #expect(ContextSwitches.budget(project: nil))
    }

    @Test func offOnlyWhenFalse() {
        #expect(ContextSwitches.budget(project: config(#"{"context":{"budget":true}}"#)))
        #expect(!ContextSwitches.budget(project: config(#"{"context":{"budget":false}}"#)))
    }

    @Test func otherSwitchesDoNotTurnItOff() {
        #expect(ContextSwitches.budget(project: config(#"{"context":{"state":false}}"#)))
        #expect(ContextSwitches.budget(project: config(#"{"context":{"packet":false}}"#)))
        #expect(ContextSwitches.packet(project: config(#"{"context":{"budget":false}}"#)))
    }

    @Test func wrongTypeIsAnError() {
        let r = ProjectWorkConfig.parse(Data(#"{"context":{"budget":"on"}}"#.utf8))
        guard case .failure(let e) = r else { Issue.record("expected a ConfigError"); return }
        #expect(e == .wrongType(key: "context.budget", expected: "true ou false"))
        #expect(config(#"{"context":{"budget":1}}"#) == nil)   // no config: the daemon reads it as no file
    }
}
