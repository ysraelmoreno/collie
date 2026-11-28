import Testing
import Foundation
import CollieCore

private typealias CE = ProjectWorkConfig.ConfigError
private typealias PE = FactoryProfile.ProfileError

private let smokeTop = #""smoke":"swift build","areas":{"core":"swift test --filter Core","ui":"swift test --filter UI"},"#

/// A whole `collie-work.json` with `land` as `factory.land` (nil: no `land` key), `top` before `factory`.
private func file(_ land: String?, top: String = smokeTop) -> Result<ProjectWorkConfig, CE> {
    let f = land.map { #"{"version":1,"land":\#($0)}"# } ?? #"{"version":1}"#
    return ProjectWorkConfig.parse(Data("{\(top)\"factory\":\(f)}".utf8)).map(\.config)
}
/// The landing rules; records an issue (and returns nil) when the file does not parse: a refusal never passes as "ignored".
private func rules(_ land: String, top: String = smokeTop, sourceLocation: SourceLocation = #_sourceLocation) -> LandRules? {
    guard case .success(let c) = file(land, top: top) else { Issue.record("did not parse: \(land)", sourceLocation: sourceLocation); return nil }
    guard let l = c.factory?.landing else { Issue.record("no landing: \(land)", sourceLocation: sourceLocation); return nil }
    return l
}
private func error(_ land: String, top: String = smokeTop) -> CE? {
    if case .failure(let e) = file(land, top: top) { e } else { nil }
}
private func factoryError(_ land: String) -> PE? {
    if case .invalidFactory(let e) = error(land) { e } else { nil }
}

/// l4-2: `factory.land` in `collie-work.json`, read strictly like the rest of `factory`.
@Suite struct AndarLandConfigTests {
    @Test func emptyLandIsTheDefaults() {
        let c = try? file("{}", top: #""smoke":"swift build","#).get()
        #expect(c?.factory?.landing == LandRules(tests: .smoke, mode: .merge, base: .open, areas: nil))
    }

    @Test func emptyLandWithoutTopSmokeIsRefused() {
        #expect(error("{}", top: "") == .landNeedsSmoke(tests: "smoke"))
        #expect(error(#"{"tests":"smoke"}"#, top: "") == .landNeedsSmoke(tests: "smoke"))
        #expect(error(#"{"tests":"areas"}"#, top: "") == .landNeedsSmoke(tests: "areas"))
    }

    @Test func commandTestsNeedNoSmoke() {
        #expect(rules(#"{"tests":{"command":"make check"}}"#, top: "")?.tests == .command("make check"))
    }

    @Test func noLandKeyIsNilAndChangesNothingElse() throws {
        let c = try file(nil).get()
        #expect(c.factory != nil && c.factory?.landing == nil)
        #expect(c.smoke == "swift build" && c.areas.count == 2)
        #expect(c.factory?.land == .manual)   // guardrails.land, the paddock's auto-land, untouched
    }

    @Test func eachTestsValue() {
        #expect(rules(#"{"tests":"smoke"}"#)?.tests == .smoke)
        #expect(rules(#"{"tests":"areas"}"#)?.tests == .areas)
        #expect(rules(#"{"tests":{"command":"scripts/ci/run-tests.sh --fast"}}"#)?.tests == .command("scripts/ci/run-tests.sh --fast"))
        #expect(factoryError(#"{"tests":"all"}"#) == .badChoice(path: "factory.land.tests", value: "all", allowed: ["smoke", "areas"]))
    }

    @Test func eachModeValue() {
        #expect(rules(#"{"mode":"merge"}"#)?.mode == .merge)
        #expect(rules(#"{"mode":"squash"}"#)?.mode == .squash)
        #expect(rules(#"{"mode":"rebase"}"#)?.mode == .rebase)
    }

    @Test func prModeIsRefusedWithTheHint() throws {
        let e = try #require(factoryError(#"{"mode":"pr"}"#))
        #expect(e == .badChoice(path: "factory.land.mode", value: "pr", allowed: ["merge", "squash", "rebase"]))
        L10n.$override.withValue(.pt) { #expect(e.message.contains("botão \"Abrir PR\"")) }
        L10n.$override.withValue(.en) { #expect(e.message.contains("\"Open PR\" button")) }
        // the hint is only for `pr` at factory.land.mode
        let other = try #require(factoryError(#"{"mode":"ff"}"#)).message
        #expect(other.range(of: "PR") == nil, "\(other)")
    }

    @Test func eachBaseValue() {
        #expect(rules(#"{"base":"open"}"#)?.base == .open)
        #expect(rules(#"{"base":"protected"}"#)?.base == .protected)
        #expect(factoryError(#"{"base":"locked"}"#) == .badChoice(path: "factory.land.base", value: "locked", allowed: ["open", "protected"]))
    }

    @Test func unknownFieldsAreRefusedWithThePath() {
        #expect(factoryError(#"{"foo":1}"#) == .unknownField("factory.land.foo"))
        #expect(factoryError(#"{"auto":{"maxFiles":10}}"#) == .unknownField("factory.land.auto"))
        #expect(factoryError(#"{"curator":true}"#) == .unknownField("factory.land.curator"))
        #expect(factoryError(#"{"tests":{"command":"x","run":"y"}}"#) == .unknownField("factory.land.tests.run"))
    }

    @Test func wrongTypesAreRefusedWithThePath() {
        #expect(factoryError("[]") == .wrongType(path: "factory.land", expected: "objeto") || factoryError("[]") == .wrongType(path: "factory.land", expected: "an object"))
        if case .wrongType(let p, _) = factoryError(#"{"tests":3}"#) { #expect(p == "factory.land.tests") } else { Issue.record("tests: 3") }
        if case .wrongType(let p, _) = factoryError(#"{"base":true}"#) { #expect(p == "factory.land.base") } else { Issue.record("base: true") }
        if case .wrongType(let p, _) = factoryError(#"{"mode":1}"#) { #expect(p == "factory.land.mode") } else { Issue.record("mode: 1") }
        #expect(factoryError(#"{"tests":{}}"#) == .missingField("factory.land.tests.command"))
    }

    @Test func badCommandsAreRefusedWithThePath() {
        let k = "factory.land.tests.command"
        #expect(factoryError(#"{"tests":{"command":""}}"#) == .badCommand(.emptyCommand(key: k)))
        #expect(factoryError(#"{"tests":{"command":"make\ncheck"}}"#) == .badCommand(.controlCharacter(key: k)))
        let long = String(repeating: "a", count: ProjectWorkConfig.maxCommand + 1)
        #expect(factoryError(#"{"tests":{"command":"\#(long)"}}"#) == .badCommand(.commandTooLong(key: k, length: long.count)))
        if case .badCommand(.wrongType(let p, _)) = factoryError(#"{"tests":{"command":7}}"#) { #expect(p == k) } else { Issue.record("command: 7") }
    }

    @Test func unknownLandAreaListsTheExistingOnes() {
        #expect(error(#"{"tests":"areas","areas":["core","nope"]}"#) == .unknownArea("nope", available: ["core", "ui"]))
        #expect(error(#"{"tests":"areas","areas":["core"]}"#, top: #""smoke":"swift build","#) == .unknownArea("core", available: []))
    }

    @Test func validLandAreasComposeTheCheck() throws {
        let c = try file(#"{"tests":"areas","areas":["ui","core"]}"#).get()
        let names = try #require(c.factory?.landing?.areas)
        #expect(names == ["ui", "core"])
        #expect(try c.composeCheck(areas: names).get() == "swift test --filter UI && swift test --filter Core && swift build")
    }

    @Test func landAreasAreOnlyReadWhenTestsIsAreas() {
        // parse must succeed (not refused) and leave areas unread
        let ignored = [#"{"areas":["nope"]}"#, #"{"tests":"smoke","areas":["nope"]}"#, #"{"tests":{"command":"x"},"areas":7}"#]
        for land in ignored {
            guard case .success(let c) = file(land) else { Issue.record("refused: \(land)"); continue }
            #expect(c.factory?.landing != nil)
            #expect(c.factory?.landing?.areas == nil)
        }
        #expect(rules(#"{"tests":"areas"}"#)?.areas == nil)   // no list: areas from the changed files
    }

    @Test func badLandAreasListsAreRefused() {
        if case .wrongType(let p, _) = factoryError(#"{"tests":"areas","areas":"core"}"#) { #expect(p == "factory.land.areas") } else { Issue.record("areas: text") }
        #expect(factoryError(#"{"tests":"areas","areas":["Core"]}"#) == .badName(path: "factory.land.areas[0]", name: "Core"))
        #expect(factoryError(#"{"tests":"areas","areas":["core","core"]}"#) == .duplicate(path: "factory.land.areas", value: "core"))
        let many = (0...FactoryProfile.maxPersonas).map { "\"a\($0)\"" }.joined(separator: ",")
        #expect(factoryError(#"{"tests":"areas","areas":[\#(many)]}"#) == .tooMany(path: "factory.land.areas", count: FactoryProfile.maxPersonas + 1, limit: FactoryProfile.maxPersonas))
    }

    @Test func landNeedsSmokeSpeaksBothLanguages() {
        let e = CE.landNeedsSmoke(tests: "smoke")
        L10n.$override.withValue(.pt) { #expect(e.message == "factory.land.tests é 'smoke' mas o arquivo não define smoke") }
        L10n.$override.withValue(.en) { #expect(e.message == "factory.land.tests is 'smoke' but the file defines no smoke") }
    }
}
