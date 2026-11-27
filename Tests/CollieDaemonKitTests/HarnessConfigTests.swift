import Testing
import Foundation
import CollieCore

/// h1: the `harness` key of collie-work.json (docs/superpowers/specs/harness/h1.md).
private func parse(_ harness: String, areas: String = #"{"ask": "swift test --filter AskTests"}"#)
    -> Result<(config: ProjectWorkConfig, warnings: [String]), ProjectWorkConfig.ConfigError> {
    ProjectWorkConfig.parse(Data(#"{"version": 1, "areas": \#(areas), "harness": \#(harness)}"#.utf8))
}
private func error(_ harness: String, areas: String = #"{"ask": "swift test --filter AskTests"}"#) -> HarnessConfig.HarnessError? {
    switch parse(harness, areas: areas) {
    case .failure(.invalidHarness(let e)): return e
    case .failure(let e): Issue.record("erro fora da harness: \(e.message)"); return nil
    case .success: return nil
    }
}
private func harness(_ s: String) throws -> HarnessConfig {
    switch parse(s) {
    case .success(let ok):
        guard let h = ok.config.harness else { Issue.record("sem harness"); throw ProjectWorkConfig.ConfigError.notObject }
        return h
    case .failure(let e): Issue.record("\(e.message)"); throw e
    }
}

/// The example of the design, every key in use.
private let example = """
{ "precheck": "scripts/harness-precheck.sh",
  "edit": [ { "paths": ["Sources/**/*.swift", "Tests/**/*.swift"], "run": "scripts/ci/lint.sh", "mode": "advisory", "timeout": 5 },
            { "paths": ["scripts/ci/*"], "run": "scripts/ci/check-architecture.sh", "mode": "block" } ],
  "turnEnd": { "run": "areas", "mode": "ask", "timeout": 300 },
  "commit": { "run": "gate", "mode": "block" },
  "guardrails": {
    "deny": [ { "match": "git push --force", "mode": "block", "message": "push forçado é do dono" },
              { "match": "--no-verify", "mode": "ask" } ],
    "protect": ["scripts/ci/**", "collie-work.json"],
    "requireBefore": [ { "match": "git push", "check": "gate" }, { "match": "git commit", "check": "smoke" },
                       { "match": "swift test", "check": "ask" } ] } }
"""

struct HarnessConfigTests {
    @Test func noHarnessKeyLeavesNil() throws {
        guard case .success(let ok) = ProjectWorkConfig.parse(Data(#"{"gate": "x"}"#.utf8)) else { Issue.record("falhou"); return }
        #expect(ok.config.harness == nil)
        #expect(ok.warnings.isEmpty)
    }

    @Test func emptyHarnessIsValidAndAllDefault() throws {
        let h = try harness("{}")
        #expect(h == HarnessConfig())
        #expect(h.precheck == nil && h.edit.isEmpty && h.turnEnd == nil && h.commit == nil)
        #expect(h.deny.isEmpty && h.protect.isEmpty && h.requireBefore.isEmpty)
        guard case .success(let ok) = parse("{}") else { return }
        #expect(ok.warnings.isEmpty) // `harness` is a known top-level key
    }

    @Test func fullExampleParses() throws {
        let h = try harness(example)
        #expect(h.precheck == "scripts/harness-precheck.sh")
        #expect(h.edit == [.init(paths: ["Sources/**/*.swift", "Tests/**/*.swift"], run: "scripts/ci/lint.sh", mode: .advisory, timeout: 5),
                           .init(paths: ["scripts/ci/*"], run: "scripts/ci/check-architecture.sh", mode: .block, timeout: 5)])
        #expect(h.turnEnd == .init(run: "areas", mode: .ask, timeout: 300))
        #expect(h.commit == .init(run: "gate", mode: .block))
        #expect(h.deny == [.init(match: "git push --force", mode: .block, message: "push forçado é do dono"), .init(match: "--no-verify", mode: .ask)])
        #expect(h.protect == ["scripts/ci/**", "collie-work.json"])
        #expect(h.requireBefore.map(\.check) == ["gate", "smoke", "ask"])
    }

    @Test func modeAndTimeoutDefaults() throws {
        let h = try harness(#"{"edit": [{"paths": ["a"], "run": "x"}], "turnEnd": {"run": "y"}, "commit": {"run": "z"}, "guardrails": {"deny": [{"match": "rm"}]}}"#)
        #expect(h.edit[0].mode == .advisory && h.edit[0].timeout == HarnessConfig.defaultEditTimeout)
        #expect(h.turnEnd == .init(run: "y", mode: .advisory, timeout: HarnessConfig.defaultTurnEndTimeout))
        #expect(h.commit?.mode == .advisory)
        #expect(h.deny[0].mode == .advisory && h.deny[0].message == nil)
        #expect(HarnessConfig.defaultEditTimeout == 5 && HarnessConfig.defaultTurnEndTimeout == 120)
    }

    @Test func invalidModeInEveryLayer() {
        #expect(error(#"{"edit": [{"paths": ["a"], "run": "x", "mode": "warn"}]}"#) == .badMode(path: "harness.edit[0].mode", value: "warn"))
        #expect(error(#"{"turnEnd": {"run": "x", "mode": "Block"}}"#) == .badMode(path: "harness.turnEnd.mode", value: "Block"))
        #expect(error(#"{"commit": {"run": "gate", "mode": "deny"}}"#) == .badMode(path: "harness.commit.mode", value: "deny"))
        #expect(error(#"{"guardrails": {"deny": [{"match": "rm", "mode": ""}]}}"#) == .badMode(path: "harness.guardrails.deny[0].mode", value: ""))
        #expect(error(#"{"commit": {"run": "gate", "mode": 1}}"#) == .wrongType(path: "harness.commit.mode", expected: "texto"))
    }

    @Test func timeoutZeroAndAboveMaxRefused() {
        #expect(error(#"{"turnEnd": {"run": "x", "timeout": 0}}"#) == .badTimeout(path: "harness.turnEnd.timeout"))
        #expect(error(#"{"turnEnd": {"run": "x", "timeout": 601}}"#) == .badTimeout(path: "harness.turnEnd.timeout"))
        #expect(error(#"{"edit": [{"paths": ["a"], "run": "x", "timeout": -1}]}"#) == .badTimeout(path: "harness.edit[0].timeout"))
    }

    @Test func timeoutBoundsAccepted() throws {
        #expect(try harness(#"{"turnEnd": {"run": "x", "timeout": 1}}"#).turnEnd?.timeout == 1)
        #expect(try harness(#"{"turnEnd": {"run": "x", "timeout": 600}}"#).turnEnd?.timeout == 600)
    }

    @Test func timeoutNotIntegerRefused() {
        #expect(error(#"{"turnEnd": {"run": "x", "timeout": 2.5}}"#) == .badTimeout(path: "harness.turnEnd.timeout"))
        #expect(error(#"{"turnEnd": {"run": "x", "timeout": "5"}}"#) == .badTimeout(path: "harness.turnEnd.timeout"))
        #expect(error(#"{"turnEnd": {"run": "x", "timeout": true}}"#) == .badTimeout(path: "harness.turnEnd.timeout"))
        #expect(error(#"{"edit": [{"paths": ["a"], "run": "x", "timeout": 1e12}]}"#) == .badTimeout(path: "harness.edit[0].timeout"))
    }

    @Test func emptyPathsRefused() {
        #expect(error(#"{"edit": [{"paths": [], "run": "x"}]}"#) == .emptyList("harness.edit[0].paths"))
        #expect(error(#"{"edit": [{"paths": [""], "run": "x"}]}"#) == .badPattern(path: "harness.edit[0].paths[0]"))
        #expect(error(#"{"edit": [{"run": "x"}]}"#) == .missingField("harness.edit[0].paths"))
        #expect(error(#"{"edit": [{"paths": "a", "run": "x"}]}"#) == .wrongType(path: "harness.edit[0].paths", expected: "lista"))
    }

    @Test func tooManyRulesAndGlobs() throws {
        let rule = #"{"paths": ["a"], "run": "x"}"#
        #expect(error("{\"edit\": [\(Array(repeating: rule, count: 11).joined(separator: ","))]}") == .tooMany(path: "harness.edit", count: 11, limit: 10))
        #expect(try harness("{\"edit\": [\(Array(repeating: rule, count: 10).joined(separator: ","))]}").edit.count == 10)
        let globs = (1...11).map { "\"g\($0)\"" }.joined(separator: ",")
        #expect(error("{\"edit\": [{\"paths\": [\(globs)], \"run\": \"x\"}]}") == .tooMany(path: "harness.edit[0].paths", count: 11, limit: 10))
    }

    @Test func tooManyGuardrails() {
        let deny = (1...41).map { "{\"match\": \"m\($0)\"}" }.joined(separator: ",")
        #expect(error("{\"guardrails\": {\"deny\": [\(deny)]}}") == .tooMany(path: "harness.guardrails.deny", count: 41, limit: 40))
        let protect = (1...41).map { "\"p\($0)\"" }.joined(separator: ",")
        #expect(error("{\"guardrails\": {\"protect\": [\(protect)]}}") == .tooMany(path: "harness.guardrails.protect", count: 41, limit: 40))
    }

    @Test func longOrControlMatchRefused() throws {
        let long = String(repeating: "a", count: 201)
        #expect(error("{\"guardrails\": {\"deny\": [{\"match\": \"\(long)\"}]}}") == .badPattern(path: "harness.guardrails.deny[0].match"))
        #expect(try harness("{\"guardrails\": {\"deny\": [{\"match\": \"\(String(repeating: "a", count: 200))\"}]}}").deny.count == 1)
        #expect(error(#"{"guardrails": {"deny": [{"match": "git\tpush"}]}}"#) == .badPattern(path: "harness.guardrails.deny[0].match"))
        #expect(error(#"{"guardrails": {"requireBefore": [{"match": "", "check": "gate"}]}}"#) == .badPattern(path: "harness.guardrails.requireBefore[0].match"))
        #expect(error(#"{"guardrails": {"deny": [{"match": "rm", "message": "a\nb"}]}}"#) == .badPattern(path: "harness.guardrails.deny[0].message"))
        // a match is a pattern, not a command: `;` and `#` are fine
        #expect(try harness(#"{"guardrails": {"deny": [{"match": "rm -rf /; #"}]}}"#).deny[0].match == "rm -rf /; #")
    }

    @Test func commandsFollowTheFileRules() {
        let long = String(repeating: "a", count: 1001)
        #expect(error("{\"precheck\": \"\(long)\"}") == .badCommand(.commandTooLong(key: "harness.precheck", length: 1001)))
        #expect(error(#"{"edit": [{"paths": ["a"], "run": "a\nb"}]}"#) == .badCommand(.controlCharacter(key: "harness.edit[0].run")))
        #expect(error(#"{"turnEnd": {"run": "  "}}"#) == .badCommand(.emptyCommand(key: "harness.turnEnd.run")))
        #expect(error(#"{"commit": {"run": 3}}"#) == .badCommand(.wrongType(key: "harness.commit.run", expected: "texto")))
        #expect(error(#"{"turnEnd": {"mode": "block"}}"#) == .missingField("harness.turnEnd.run"))
    }

    @Test func requireBeforeAcceptsGateSmokeAndArea() throws {
        let h = try harness(#"{"guardrails": {"requireBefore": [{"match": "a", "check": "gate"}, {"match": "b", "check": "smoke"}, {"match": "c", "check": "ask"}]}}"#)
        #expect(h.requireBefore == [.init(match: "a", check: "gate"), .init(match: "b", check: "smoke"), .init(match: "c", check: "ask")])
    }

    @Test func requireBeforeUnknownCheckListsAreas() {
        let areas = #"{"ask": "x", "quadro": "y"}"#
        let e = error(#"{"guardrails": {"requireBefore": [{"match": "git push", "check": "full"}]}}"#, areas: areas)
        #expect(e == .unknownCheck(path: "harness.guardrails.requireBefore[0].check", name: "full", areas: ["ask", "quadro"]))
        #expect(e?.message.contains("existem: ask, quadro") == true)
        let none = error(#"{"guardrails": {"requireBefore": [{"match": "a", "check": "ask"}]}}"#, areas: "{}")
        #expect(none?.message.contains("nenhuma área") == true)
        #expect(error(#"{"guardrails": {"requireBefore": [{"match": "a"}]}}"#) == .missingField("harness.guardrails.requireBefore[0].check"))
    }

    @Test func unknownKeysInsideHarnessAreErrors() {
        #expect(error(#"{"pre": "x"}"#) == .unknownField("harness.pre"))
        #expect(error(#"{"edit": [{"paths": ["a"], "run": "x", "when": "always"}]}"#) == .unknownField("harness.edit[0].when"))
        #expect(error(#"{"turnEnd": {"run": "x", "max": 3}}"#) == .unknownField("harness.turnEnd.max"))
        #expect(error(#"{"commit": {"run": "gate", "retries": 5}}"#) == .unknownField("harness.commit.retries"))
        #expect(error(#"{"guardrails": {"allow": []}}"#) == .unknownField("harness.guardrails.allow"))
        #expect(error(#"{"guardrails": {"deny": [{"match": "rm", "why": "x"}]}}"#) == .unknownField("harness.guardrails.deny[0].why"))
    }

    @Test func wrongTypesRefused() {
        #expect(error(#"[]"#) == .wrongType(path: "harness", expected: "objeto"))
        #expect(error(#"{"edit": {}}"#) == .wrongType(path: "harness.edit", expected: "lista"))
        #expect(error(#"{"turnEnd": "areas"}"#) == .wrongType(path: "harness.turnEnd", expected: "objeto"))
        #expect(error(#"{"guardrails": {"protect": "scripts"}}"#) == .wrongType(path: "harness.guardrails.protect", expected: "lista"))
        #expect(error(#"{"guardrails": {"requireBefore": [{"match": "a", "check": 1}]}}"#) == .wrongType(path: "harness.guardrails.requireBefore[0].check", expected: "texto"))
    }

    @Test func fileLimitStillSixteenKB() {
        let pad = String(repeating: "a", count: 200)
        let deny = (1...40).map { _ in "{\"match\": \"\(pad)\", \"message\": \"\(pad)\"}" }.joined(separator: ",")
        let big = "{\"harness\": {\"guardrails\": {\"deny\": [\(deny)]}}}"
        #expect(big.utf8.count > ProjectWorkConfig.maxBytes)
        #expect(ProjectWorkConfig.parse(Data(big.utf8)).failure == .tooLarge(big.utf8.count))
    }

    @Test func messagesAreOneLineAndDistinct() {
        let all: [HarnessConfig.HarnessError] = [.unknownField("harness.x"), .missingField("harness.x"), .wrongType(path: "harness", expected: "objeto"),
                                                 .badCommand(.emptyCommand(key: "harness.precheck")), .badMode(path: "m", value: "v"),
                                                 .badTimeout(path: "t"), .tooMany(path: "l", count: 11, limit: 10), .emptyList("p"),
                                                 .badPattern(path: "p"), .unknownCheck(path: "c", name: "n", areas: ["ask"])]
        #expect(Set(all.map(\.message)).count == all.count)
        #expect(all.allSatisfy { !$0.message.isEmpty && !$0.message.contains("\n") })
        #expect(ProjectWorkConfig.ConfigError.invalidHarness(.emptyList("p")).message == HarnessConfig.HarnessError.emptyList("p").message)
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let e) = self { e } else { nil } }
}
