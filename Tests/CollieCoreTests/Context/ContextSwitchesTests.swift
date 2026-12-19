import Testing
import Foundation
@testable import CollieCore

private func parse(_ s: String) -> Result<(config: ProjectWorkConfig, warnings: [String]), ProjectWorkConfig.ConfigError> {
    ProjectWorkConfig.parse(Data(s.utf8))
}
private func config(_ s: String) -> ProjectWorkConfig? { if case .success(let ok) = parse(s) { ok.config } else { nil } }
private func error(_ s: String) -> ProjectWorkConfig.ConfigError? { if case .failure(let e) = parse(s) { e } else { nil } }

/// Revision 2, item 12 (task 1a): the `context` object of `collie-work.json`, read only through `ContextSwitches`.
@Suite struct ContextSwitchesTests {
    @Test func absentContextIsAllOff() throws {
        let c = try #require(config("{}"))
        #expect(c.context == nil)
        #expect(!ContextSwitches.state(project: c))
        #expect(!ContextSwitches.budget(project: c))
        #expect(!ContextSwitches.packet(project: c))
        #expect(!ContextSwitches.state(project: nil))
    }

    @Test func stateTrueTurnsOnlyStateOn() throws {
        let c = try #require(config(#"{"context":{"state":true}}"#))
        #expect(c.context == ContextConfig(state: true))
        #expect(ContextSwitches.state(project: c))
        #expect(!ContextSwitches.budget(project: c))
        #expect(!ContextSwitches.packet(project: c))
        #expect(!ContextSwitches.state(project: config(#"{"context":{"state":false}}"#)))
        #expect(config(#"{"context":{}}"#)?.context == ContextConfig())
    }

    @Test func wrongTypesAreErrors() {
        #expect(error(#"{"context":{"state":1}}"#) == .wrongType(key: "context.state", expected: "true ou false"))
        #expect(error(#"{"context":{"state":"yes"}}"#) == .wrongType(key: "context.state", expected: "true ou false"))
        #expect(error(#"{"context":true}"#) == .wrongType(key: "context", expected: "objeto"))
        #expect(error(#"{"context":{"budget":"on"}}"#) == .wrongType(key: "context.budget", expected: "true ou false"))
    }

    @Test func reservedKeysAreAccepted() throws {
        let c = try #require(config(#"{"context":{"budget":true,"packet":true}}"#))
        #expect(!ContextSwitches.state(project: c))
        #expect(ContextSwitches.budget(project: c))    // M1 owns the field now
        #expect(!ContextSwitches.packet(project: c))   // reserved until M3 adds the field
        if case .success(let ok) = parse(#"{"context":{"budget":false,"packet":false,"state":true}}"#) { #expect(ok.warnings.isEmpty) }
    }

    @Test func unknownKeyInsideContextIsAnError() {
        #expect(error(#"{"context":{"dream":true}}"#) == .unknownContextKey("dream"))
        #expect(error(#"{"context":{"state":true,"zzz":1}}"#) == .unknownContextKey("zzz"))
        #expect(ProjectWorkConfig.ConfigError.unknownContextKey("dream").message.contains("dream"))
    }

    @Test func contextIsAKnownTopLevelKey() {
        if case .success(let ok) = parse(#"{"context":{"state":true}}"#) { #expect(ok.warnings.isEmpty) } else { Issue.record("parse failed") }
    }
}
