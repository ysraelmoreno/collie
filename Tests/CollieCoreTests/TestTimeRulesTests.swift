import Testing
import Foundation
import CollieCore

/// hr-1 (docs/superpowers/specs/harness-time/hr-1.md): the Tests/ ratchet against sleeping, polling, time limits and
/// Date + interval, and the harness of collie-work.json that runs it. Read-only over the repo (#filePath).
private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func text(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

/// collie-work.json's keys before `harness` as hr-1 left them, with `factory.land` the owner committed after (3ae77d7e).
/// c12-1: compared parsed, never byte for byte, so a reformat of the file does not break it.
private let beforeHarness = #"""
{
  "version": 1,
  "gate": "scripts/ci/lint.sh && scripts/ci/check-architecture.sh",
  "smoke": "swift test --disable-sandbox --filter WorkLoopTests --filter AttemptMachineTests --filter WorkStoreTests --filter LoopJournalTests --filter CommandsTests",
  "areas": {
    "work": "swift test --disable-sandbox --filter WorkCommandTests --filter WorkLoopReviewTests --filter LaneHostTests",
    "factory": "swift test --disable-sandbox --filter FactoryDoctorTests --filter FactoryProfileTests --filter FactoryBaitTests --filter FactoryModelsTests --filter RatchetTests",
    "ask": "swift test --disable-sandbox --filter AskTests --filter AskClockTests"
  },
  "factory": {
    "version": 1,
    "static": {
      "architecture": ["scripts/ci/check-architecture.sh"]
    },
    "review": {
      "personas": ["correcao", "motor-concorrencia", "seguranca", "simplicidade", "testes"],
      "threshold": "major",
      "callOwner": true
    },
    "guardrails": {
      "budgetSeconds": 14400,
      "maxTries": 3,
      "destructive": ["git push", "git reset --hard", "git clean", "rm -rf", "paddock land"],
      "land": "manual"
    },
    "prose": {
      "traps": ["07d5be97", "2f68ae8d", "d38f661a", "0d2e6e32", "1dcc610a", "33d74083"]
    },
    "land": {
      "tests": "smoke",
      "mode": "merge"
    }
  }
}
"""#

/// The top-level keys of the JSON object `s` in file order (JSONSerialization loses the order).
private func topLevelKeys(_ s: String) -> [String] {
    var keys: [String] = [], depth = 0, inString = false, escaped = false, cur = "", pending: String?
    for c in s {
        if inString {
            if escaped { escaped = false; cur.append(c) } else if c == "\\" { escaped = true } else if c == "\"" { inString = false; if depth == 1 { pending = cur } } else { cur.append(c) }
            continue
        }
        switch c {
        case "\"": inString = true; cur = ""
        case "{", "[": depth += 1; pending = nil
        case "}", "]": depth -= 1; pending = nil
        case ":": if let k = pending { keys.append(k) }; pending = nil
        case " ", "\n", "\t", "\r": break
        default: pending = nil
        }
    }
    return keys
}

/// hr-1's claim on collie-work.json `s`: version/gate/smoke/areas/factory as `beforeHarness`, then `harness`, the last key.
private func otherKeysHold(_ s: String) -> Bool {
    guard var json = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any],
          let want = (try? JSONSerialization.jsonObject(with: Data(beforeHarness.utf8))) as? [String: Any] else { return false }
    guard topLevelKeys(s) == ["version", "gate", "smoke", "areas", "factory", "harness"], json.removeValue(forKey: "harness") != nil else { return false }
    return NSDictionary(dictionary: json).isEqual(to: want)
}

private func baseline() throws -> [(rule: String, file: String, n: Int)] {
    try text("scripts/ci/test-time-baseline.txt").split(separator: "\n").map { line in
        let f = line.split(separator: " ")
        guard f.count == 3, let n = Int(f[2]), n > 0 else { Issue.record("linha mal formada: \(line)"); return ("", "", 0) }
        return (String(f[0]), String(f[1]), n)
    }
}
private func harness() throws -> HarnessConfig {
    let json = try #require(try JSONSerialization.jsonObject(with: Data(text("collie-work.json").utf8)) as? [String: Any])
    let areas = Set((json["areas"] as? [String: Any] ?? [:]).keys)
    switch HarnessConfig.parse(try #require(json["harness"]), areas: areas) {
    case .success(let h): return h
    case .failure(let e): Issue.record("harness não parseia: \(e.message)"); throw e
    }
}

struct TestTimeRulesTests {
    @Test func baselineLinesAreWellFormed() throws {
        let b = try baseline()
        #expect(!b.isEmpty)
        let rules: Set = ["test-sleep", "test-poll", "test-timelimit", "test-date"]
        for l in b {
            #expect(rules.contains(l.rule), "regra desconhecida \(l.rule)")
            #expect(l.file.hasPrefix("Tests/") && l.file.hasSuffix(".swift"), "arquivo fora de Tests/: \(l.file)")
        }
    }

    @Test func baselineHoldsTodaysCount() throws {
        let b = try baseline()
        func sum(_ r: String) -> Int { b.filter { $0.rule == r }.reduce(0) { $0 + $1.n } }
        #expect(sum("test-sleep") > 300)
        #expect(sum("test-poll") > 500)
        #expect(sum("test-timelimit") > 0)
        #expect(sum("test-date") > 0)
    }

    @Test func lintHasTheFourRulesAndTheFlags() throws {
        let s = try text("scripts/ci/lint.sh")
        for r in ["test-sleep", "test-poll", "test-timelimit", "test-date", "--tests", "--init-test-baseline", "--no-raise", "test-time-baseline.txt"] {
            #expect(s.contains(r), "lint.sh sem \(r)")
        }
        for p in [#"Task\.sleep"#, #"\bwaitFor\("#, #"\bpollUntil\("#, #"\.timeLimit\("#, #"addingTimeInterval\("#] {
            #expect(s.contains(p), "lint.sh sem o padrão \(p)")
        }
    }

    @Test func harnessParses() throws {
        _ = try harness()
        switch ProjectWorkConfig.parse(Data(try text("collie-work.json").utf8)) {
        case .success(let ok): #expect(ok.config.harness != nil)
        case .failure(let e): Issue.record("collie-work.json não parseia: \(e.message)")
        }
    }

    @Test func editRuleBlocksTestsWithTheFastLint() throws {
        let h = try harness()
        #expect(h.edit.contains { $0.paths == ["Tests/**/*.swift"] && $0.run == "scripts/ci/lint.sh --tests" && $0.mode == .block })
    }

    @Test func commitRunsTheLintInBlock() throws {
        let c = try #require(try harness().commit)
        #expect(c.run == "scripts/ci/lint.sh --no-raise HEAD && scripts/ci/lint.sh")
        #expect(c.mode == .block)
    }

    @Test func protectsTheRatchetAndHasNoDeny() throws {
        let h = try harness()
        // the baselines are not protected: lowering one is a normal edit; raising one is refused by `--no-raise` on commit
        #expect(Set(h.protect) == ["collie-work.json", "scripts/ci/lint.sh", "scripts/ci/test-lint.sh"])
        #expect(h.protectMode == .block)
        #expect(h.deny.isEmpty)
        #expect(h.requireBefore.isEmpty)
    }

    @Test func otherKeysUnchanged() throws {
        #expect(otherKeysHold(try text("collie-work.json")), "version/gate/smoke/areas/factory mudaram ou harness não é a última")
    }

    @Test func policyIsWritten() throws {
        let s = try text("docs/testes-rapidos.md")
        #expect(s.contains("só o dono"))
        for w in ["--update-baseline", "relógio", "evento", "razão de crescimento"] { #expect(s.contains(w), "doc sem \(w)") }
    }
}

/// c12-1 (docs/superpowers/specs/ci-12/c12-1.md): `otherKeysUnchanged` reads the JSON, not its layout. The daemon half
/// of the suite is in `BayCardCommandsTests.swift`.
struct CI12FixesTests {
    /// The file with no whitespace outside its strings: another layout, the same JSON.
    private func minified(_ s: String) -> String {
        var out = "", inString = false, escaped = false
        for c in s {
            if inString { if c == "\"" && !escaped { inString = false }; escaped = !escaped && c == "\\" }
            else if c == "\"" { inString = true }
            else if c.isWhitespace { continue }
            out.append(c)
        }
        return out
    }

    @Test func aReformattedFileStillHolds() throws {
        let s = try text("collie-work.json")
        let m = minified(s)
        #expect(m != s && !m.contains("\n"))
        #expect(otherKeysHold(m))
    }

    @Test func aChangedKeyOrAMovedHarnessFails() throws {
        let s = try text("collie-work.json")
        #expect(!otherKeysHold(s.replacingOccurrences(of: "\"maxTries\": 3", with: "\"maxTries\": 4")))
        #expect(!otherKeysHold(s.replacingOccurrences(of: "{\n  \"version\": 1,", with: "{\n  \"harness\": {},\n  \"version\": 1,", options: .anchored)))
        #expect(topLevelKeys(#"{"a": {"b": 1}, "c": "x:\"y", "d": [1]}"#) == ["a", "c", "d"])
    }
}
