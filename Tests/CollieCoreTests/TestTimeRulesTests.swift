import Testing
import Foundation
import CollieCore

/// hr-1 (docs/superpowers/specs/harness-time/hr-1.md): the Tests/ ratchet against sleeping, polling, time limits and
/// Date + interval, and the harness of collie-work.json that runs it. Read-only over the repo (#filePath).
private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func text(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

/// collie-work.json up to the end of `factory`, byte for byte as it was before hr-1 added `harness`.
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
    }
  }
"""#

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
        let s = try text("collie-work.json")
        #expect(s.hasPrefix(beforeHarness + ",\n  \"harness\""), "version/gate/smoke/areas/factory mudaram")
    }

    @Test func policyIsWritten() throws {
        let s = try text("docs/testes-rapidos.md")
        #expect(s.contains("só o dono"))
        for w in ["--update-baseline", "relógio", "evento", "razão de crescimento"] { #expect(s.contains(w), "doc sem \(w)") }
    }
}
