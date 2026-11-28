import Testing
import Foundation
import CollieCore

private typealias PE = FactoryProfile.ProfileError

private func file(_ land: String) -> Result<ProjectWorkConfig, ProjectWorkConfig.ConfigError> {
    ProjectWorkConfig.parse(Data(#"{"smoke":"swift build","factory":{"version":1,"land":\#(land)}}"#.utf8)).map(\.config)
}
private func rules(_ land: String, sourceLocation: SourceLocation = #_sourceLocation) -> LandRules? {
    guard case .success(let c) = file(land), let l = c.factory?.landing else { Issue.record("did not parse: \(land)", sourceLocation: sourceLocation); return nil }
    return l
}
/// The refusal; nil when the file parsed (a refusal never passes as "ignored").
private func refusal(_ land: String) -> PE? {
    if case .failure(.invalidFactory(let e)) = file(land) { e } else { nil }
}
private func auto(_ body: String) -> String { #"{"auto":\#(body)}"# }
private func deny(_ items: String) -> String { auto(#"{"maxFiles":5,"maxLines":100,"denyPaths":[\#(items)]}"#) }
private func path(_ e: PE?) -> String? {
    switch e {
    case .wrongType(let p, _)?, .outOfRange(let p, _, _)?, .badGlob(let p, _)?, .duplicate(let p, _)?, .tooMany(let p, _, _)?: p
    case .missingField(let p)?, .unknownField(let p)?: p
    default: nil
    }
}

/// r5-1: `factory.land.auto` and `factory.land.curator`, strict like the rest of `factory`.
@Suite struct AndarAutoConfigTests {
    @Test func fullAutoRoundTrips() {
        let r = rules(#"{"auto":{"maxFiles":12,"maxLines":400,"denyPaths":["scripts/ci/**",".github/**","Sources/*/Secret?.swift"]},"curator":true}"#)
        #expect(r?.auto == LandAuto(maxFiles: 12, maxLines: 400, denyPaths: ["scripts/ci/**", ".github/**", "Sources/*/Secret?.swift"]))
        #expect(r?.curator == true)
        #expect(rules(#"{"auto":{"maxFiles":1,"maxLines":1},"curator":false}"#)?.auto == LandAuto(maxFiles: 1, maxLines: 1, denyPaths: []))
        #expect(rules(#"{"auto":{"maxFiles":500,"maxLines":20000}}"#)?.auto?.maxLines == 20000)
    }

    @Test func noAutoIsNilAndCuratorOff() {
        #expect(rules("{}")?.auto == nil)
        #expect(rules("{}")?.curator == false)
    }

    @Test func curatorWithoutAutoIsValid() {
        let r = rules(#"{"curator":true}"#)
        #expect(r?.auto == nil && r?.curator == true)
    }

    @Test func missingLimitsAreNeverUnlimited() {
        #expect(refusal(auto("{}")) == .missingField("factory.land.auto.maxFiles"))
        #expect(refusal(auto(#"{"maxFiles":5}"#)) == .missingField("factory.land.auto.maxLines"))
        #expect(refusal(auto(#"{"maxLines":5}"#)) == .missingField("factory.land.auto.maxFiles"))
    }

    @Test func badMaxFilesIsRefusedWithThePath() {
        for v in ["0", "501", "-1", "2.5", #""5""#, "true", "null"] {
            #expect(path(refusal(auto(#"{"maxFiles":\#(v),"maxLines":10}"#))) == "factory.land.auto.maxFiles", "maxFiles: \(v)")
        }
        #expect(refusal(auto(#"{"maxFiles":0,"maxLines":10}"#)) == .outOfRange(path: "factory.land.auto.maxFiles", value: 0, range: 1...500))
        #expect(refusal(auto(#"{"maxFiles":501,"maxLines":10}"#)) == .outOfRange(path: "factory.land.auto.maxFiles", value: 501, range: 1...500))
    }

    @Test func badMaxLinesIsRefusedWithThePath() {
        #expect(refusal(auto(#"{"maxFiles":5,"maxLines":0}"#)) == .outOfRange(path: "factory.land.auto.maxLines", value: 0, range: 1...20000))
        #expect(refusal(auto(#"{"maxFiles":5,"maxLines":20001}"#)) == .outOfRange(path: "factory.land.auto.maxLines", value: 20001, range: 1...20000))
        #expect(path(refusal(auto(#"{"maxFiles":5,"maxLines":"9"}"#))) == "factory.land.auto.maxLines")
    }

    @Test func validDenyPaths() {
        #expect(rules(deny(#""scripts/ci/**", ".github/**""#))?.auto?.denyPaths == ["scripts/ci/**", ".github/**"])
    }

    @Test func badGlobsAreRefusedWithTheIndex() {
        let bad = [#""""#, #""/etc/*""#, #""../x""#, #""a/../b""#, #""a\\b""#, #""a\u0007b""#, #""a\nb""#, #""~/x""#, #""$HOME/x""#,
                   "\"" + String(repeating: "a", count: FactoryProfile.maxGlob + 1) + "\""]
        for b in bad {
            let e = refusal(deny(#""ok/**", \#(b)"#))
            guard case .badGlob(let p, _)? = e else { Issue.record("not refused as a glob: \(b) → \(String(describing: e))"); continue }
            #expect(p == "factory.land.auto.denyPaths[1]", "\(b)")
        }
        #expect(refusal(deny(#""a/../b""#)) == .badGlob(path: "factory.land.auto.denyPaths[0]", value: "a/../b"))
        // 200 characters is still fine; dots inside a name are not a `..` component
        #expect(rules(deny("\"" + String(repeating: "a", count: FactoryProfile.maxGlob) + "\""))?.auto?.denyPaths.count == 1)
        #expect(rules(deny(#""a..b/**", "x/.hidden""#))?.auto?.denyPaths == ["a..b/**", "x/.hidden"])
    }

    @Test func nonTextAndDuplicateGlobs() {
        #expect(path(refusal(deny(#""a/**", 7"#))) == "factory.land.auto.denyPaths[1]")
        if case .wrongType = refusal(deny(#""a/**", 7"#)) {} else { Issue.record("7 not wrongType") }
        #expect(refusal(deny(#""a/**", "b", "a/**""#)) == .duplicate(path: "factory.land.auto.denyPaths[2]", value: "a/**"))
        if case .wrongType(let p, _)? = refusal(auto(#"{"maxFiles":5,"maxLines":5,"denyPaths":"a/**"}"#)) { #expect(p == "factory.land.auto.denyPaths") } else { Issue.record("text list") }
    }

    @Test func tooManyGlobs() {
        let ok = (0..<FactoryProfile.maxDenyPaths).map { "\"d\($0)/**\"" }.joined(separator: ",")
        #expect(rules(deny(ok))?.auto?.denyPaths.count == FactoryProfile.maxDenyPaths)
        let many = (0...FactoryProfile.maxDenyPaths).map { "\"d\($0)/**\"" }.joined(separator: ",")
        #expect(refusal(deny(many)) == .tooMany(path: "factory.land.auto.denyPaths", count: 41, limit: 40))
    }

    @Test func curatorIsAStrictBoolean() {
        for v in [#""yes""#, "1", "null", #""true""#] {
            #expect(path(refusal(#"{"curator":\#(v)}"#)) == "factory.land.curator", "curator: \(v)")
        }
    }

    @Test func autoOffByStrangeValueIsRefused() {
        for v in ["null", "false", "[]", "0", #""off""#] {
            guard case .wrongType(let p, _)? = refusal(auto(v)) else { Issue.record("auto: \(v)"); continue }
            #expect(p == "factory.land.auto")
        }
    }

    @Test func unknownFieldInsideAuto() {
        #expect(refusal(auto(#"{"maxFile":5,"maxLines":5}"#)) == .unknownField("factory.land.auto.maxFile"))
        #expect(refusal(auto(#"{"maxFiles":5,"maxLines":5,"allow":[]}"#)) == .unknownField("factory.land.auto.allow"))
    }

    @Test func badAutoFailsTheWholeFile() {
        guard case .failure(.invalidFactory) = file(#"{"mode":"squash","auto":{"maxFiles":5}}"#) else { Issue.record("a partial rule parsed"); return }
    }

    @Test func badGlobSpeaksBothLanguages() {
        let e = PE.badGlob(path: "factory.land.auto.denyPaths[2]", value: "/etc/*")
        L10n.$override.withValue(.pt) { #expect(e.message.hasPrefix("glob inválido '/etc/*' em 'factory.land.auto.denyPaths[2]'")) }
        L10n.$override.withValue(.en) { #expect(e.message.hasPrefix("invalid glob '/etc/*' in 'factory.land.auto.denyPaths[2]'")) }
        L10n.$override.withValue(.en) { #expect(e.message.contains("no '\\'")) }
    }

    @Test func globRuleMatchesTheSpec() {
        #expect(FactoryProfile.confinedGlob("scripts/ci/**"))
        #expect(FactoryProfile.confinedGlob("**/*.pem"))
        for s in ["", "/a", "~a", "$a", "..", "a/..", "../a", "a\\b", "a\tb"] { #expect(!FactoryProfile.confinedGlob(s), "\(s)") }
    }
}
