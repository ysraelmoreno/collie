import Testing
@testable import CollieDaemonKit

extension MemoryEngineLifecycleTests {
    @Test func someFilesGoneIsDoubtAndAllGoneRetires() {
        func v(_ fact: Bool, _ gone: [String], used: Bool = false) -> EngineVerdict {
            EngineLifecycle.verdict(codeFact: fact, files: 2, gone: gone, doubts: [], used: used)
        }
        #expect(v(true, ["a"]).state == .suspect && !v(true, ["a"]).proposal)
        #expect(v(true, ["a", "b"]).state == .retired)
        #expect(v(false, ["a", "b"]).state == .suspect && v(false, ["a", "b"]).proposal)
        #expect(v(true, [], used: true).state == .proven && v(false, [], used: true).state == .new)
    }
}
