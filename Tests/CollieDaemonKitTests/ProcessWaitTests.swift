import Testing
import Foundation
import CollieProtocol

/// `waitBounded` (ProcessWait.swift): the test helpers' git wait ends at its deadline instead of parking the run.
struct ProcessWaitTests {
    private func spawn(_ args: [String]) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c"] + args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    @Test func aChildThatNeverExitsIsKilledAndNamed() throws {
        let p = try spawn(["exec /bin/sleep 60"])
        #expect(throws: ProtocolError.self) { try waitBounded(p, seconds: 1) }
        try waitBounded(p, seconds: 1)   // already dead: returns, no second timeout
        #expect(!p.isRunning)
    }

    @Test func theTimeoutMessageNamesTheCommandAndItsArguments() throws {
        let p = try spawn(["exec /bin/sleep 61"])
        do { try waitBounded(p, seconds: 1); Issue.record("no timeout") } catch let e as ProtocolError {
            #expect(e.code == .timeout && e.message.contains("/bin/sh") && e.message.contains("sleep 61"), "\(e)")
        }
    }

    @Test func aChildThatExitsReturnsItsStatus() throws {
        let p = try spawn(["exit 3"])
        try waitBounded(p)
        #expect(p.terminationStatus == 3)
    }
}
