import Testing
import Foundation
import CollieProtocol
@testable import CollieCore

@Suite struct CollieRunOverflowTests {
    private let big = String(repeating: "x", count: 50_000)

    @Test func aBigOutputBecomesSummaryFooterAndRef() async {
        let r = await RunOverflow.apply(big) { source, text in
            #expect(source == "collie_run" && text == big)
            return .object(["ref": .string("r-1a2b3c4d"), "summary": .string("short"), "footer": .string("… completo: collie result get r-1a2b3c4d  (index | summary | full)")])
        }
        #expect(r.ref == "r-1a2b3c4d")
        #expect(r.text == "short\n… completo: collie result get r-1a2b3c4d  (index | summary | full)")
    }
    @Test func aSmallOutputNeverCallsTheDaemon() async {
        let r = await RunOverflow.apply("{\"value\":1}") { _, _ in Issue.record("must not be called"); return .null }
        #expect(r.ref == nil && r.text == "{\"value\":1}")
    }
    @Test func anythingElseLeavesTheTextAsToday() async {
        struct Boom: Error {}
        let answers: [() async throws -> JSONValue] = [
            { throw Boom() },                                                        // an old daemon: unknown command
            { .object(["disabled": .bool(true)]) },                                  // switch off
            { .object(["ref": .string("../x"), "summary": .string("s"), "footer": .string("f")]) },   // forged ref
            { .object(["ref": .string("r-1a2b3c4d")]) },                             // malformed
            { .string("nope") },
        ]
        for a in answers {
            let r = await RunOverflow.apply(big) { _, _ in try await a() }
            #expect(r.ref == nil && r.text == big)
        }
    }
}
