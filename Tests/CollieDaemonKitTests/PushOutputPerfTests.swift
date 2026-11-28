import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// f6-2: `PushOutput.shown` is linear on hostile server output (no ReDoS) and still masks credentials.
@Suite struct PushOutputPerfTests {
    static let hostile: [(String, String)] = [
        ("a*131072", String(repeating: "a", count: 131_072)),
        ("http://*20000", String(repeating: "http://", count: 20_000)),
        ("a://*30000", String(repeating: "a://", count: 30_000)),
        ("remote: x*120000", "remote: " + String(repeating: "x", count: 120_000)),
        ("128K no space, :// at end", String(repeating: "a", count: 131_072) + "://u:tok@host/x"),
        ("a:// no cut", String(repeating: "a://", count: 1_900)),
    ]

    @Test(arguments: hostile.map(\.0))
    func hostileInputUnderOneSecond(_ name: String) {
        let input = Self.hostile.first { $0.0 == name }!.1
        let clock = ContinuousClock()
        var s = ""
        let took = clock.measure { s = PushOutput.shown(input, limit: 100_000) }
        #expect(took < .seconds(1), "\(name): \(took)")
        #expect(!s.contains("tok@"))
        let took2000 = clock.measure { _ = PushOutput.shown(input) }
        #expect(took2000 < .seconds(1), "\(name) (limit 2000): \(took2000)")
    }

    @Test func credentialsStillMasked() {
        #expect(PushOutput.shown("https://u:ghp_abc@github.com/x") == "https://***@github.com/x")
        #expect(PushOutput.shown("git+ssh://bot:t@h/x and ftp://a@b/c") == "git+ssh://***@h/x and ftp://***@b/c")
        #expect(PushOutput.shown("1://u:t@h") == "1://u:t@h") // a scheme starts with a letter, as before
        #expect(PushOutput.shown("x9://u:t@h") == "x9://***@h")
        #expect(PushOutput.shown("https://@h") == "https://@h") // empty userinfo: no match, as before
        #expect(PushOutput.shown("see https://h/u:t@x") == "see https://h/u:t@x") // `@` after the path is not userinfo
    }

    @Test func truncatedOutputSaysSo() {
        L10n.$override.withValue(.pt) {
            #expect(PushOutput.shown(String(repeating: "a", count: 131_072)).hasSuffix("(truncado)"))
            #expect(PushOutput.shown(String(repeating: "x ", count: 30), limit: 10).hasSuffix("…\n(truncado)"))
        }
    }

    @Test func tokenAfterTheCutNeverShown() {
        let limit = 50
        let out = String(repeating: "a", count: 4 * limit) + " ghp_LATE https://u:ghp_LATE2@h/x"
        let s = PushOutput.shown(out, limit: limit)
        #expect(!s.contains("ghp_LATE"))
        // a credential split by the cut (before its `@`) is dropped whole, never shown half
        let split = String(repeating: "\n", count: 4 * limit - 20) + "https://u:ghp_HALFSECRETTOKEN@h/x"
        #expect(!PushOutput.shown(split, limit: limit).contains("ghp_"))
    }

    @Test func tokenAtTheStartOfHugeOutputMasked() {
        let out = "https://u:ghp_abc@github.com/x " + String(repeating: "a", count: 200_000)
        let s = PushOutput.shown(out)
        #expect(s.hasPrefix("https://***@github.com/x"))
        #expect(!s.contains("ghp_abc"))
    }
}
