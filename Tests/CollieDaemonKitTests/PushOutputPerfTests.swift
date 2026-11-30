import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// f6-2: `PushOutput.shown` is linear on hostile server output (no ReDoS) and still masks credentials.
@Suite struct PushOutputPerfTests {
    /// Each hostile family at a size `n` (repeats); the table's name is its full (128 K-ish) size.
    static let hostile: [(String, Int, @Sendable (Int) -> String)] = [
        ("a*131072", 131_072, { String(repeating: "a", count: $0) }),
        ("http://*20000", 20_000, { String(repeating: "http://", count: $0) }),
        ("a://*30000", 30_000, { String(repeating: "a://", count: $0) }),
        ("remote: x*120000", 120_000, { "remote: " + String(repeating: "x", count: $0) }),
        ("128K no space, :// at end", 131_072, { String(repeating: "a", count: $0) + "://u:tok@host/x" }),
        ("a:// no cut", 1_900, { String(repeating: "a://", count: $0) }),
    ]

    /// p1-2/p1-3: what this proves is "not quadratic" (the old regex took 110 s for 64 K chars, 280 s for 128 K), not a
    /// speed that 6 CI shards on 3 cores cannot keep: 1/8 of the size to the full size by `expectLinear`.
    @Test(arguments: hostile.map(\.0))
    func hostileInputStaysLinear(_ name: String) async {
        let (_, n, make) = Self.hostile.first { $0.0 == name }!
        let small = n / 8, inputs = [small: make(small), small * 8: make(small * 8)]
        await expectLinear(small: small) { k in _ = PushOutput.shown(inputs[k]!, limit: 100_000) }
        let input = make(n)
        #expect(!PushOutput.shown(input, limit: 100_000).contains("tok@"))
        let clock = ContinuousClock()
        let took2000 = clock.measure { _ = PushOutput.shown(input) }
        #expect(took2000 < .seconds(5), "\(name) (limit 2000): \(took2000)")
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
