import Testing
@testable import CollieCore

@Suite struct ContextEngineTests {
    @Test func onUnlessExplicitlyOff() {
        #expect(ContextEngine.isEnabled(environment: [:]))
        #expect(ContextEngine.isEnabled(environment: ["COLLIE_CONTEXT": "on"]))
        #expect(ContextEngine.isEnabled(environment: ["COLLIE_CONTEXT": "1"]))
        #expect(ContextEngine.isEnabled(environment: ["COLLIE_CONTEXT": ""]))
    }

    @Test func offOnlyForTheExactValue() {
        #expect(!ContextEngine.isEnabled(environment: ["COLLIE_CONTEXT": "off"]))
        #expect(!ContextEngine.isEnabled(environment: ["COLLIE_CONTEXT": "OFF"]))
    }
}
