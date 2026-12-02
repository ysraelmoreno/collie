import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieApp

/// bl-3: Preferências › Laços › "Aterrissagem validada": the row's state, the rule copied, the calls (only reads).
@Suite(.appCuratorPT) struct LandRuleHintTests {
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock(); private var log: [[String: JSONValue]] = []
        var all: [[String: JSONValue]] { lock.withLock { log } }
        func add(_ a: [String: JSONValue]) { lock.withLock { log.append(a) } }
    }

    private func off(factory: Bool = false, branch: String = "main") -> JSONValue {
        .object(["pinned": .bool(false),
                 "landRule": .object(["on": .bool(false), "branch": .string(branch), "hasFactory": .bool(factory)])])
    }

    @Test func offCarriesTheRuleTheBranchAndTheCommit() throws {
        let h = try #require(LandRuleHint.state(reply: off(branch: "feat/x")))
        #expect(!h.on && h.line == "desligada: falta `factory.land`")
        #expect(h.copy == #"{ "factory": { "land": { "tests": "smoke", "mode": "merge" } } }"#)
        #expect(h.copy?.contains(BayLandBlock.minimalRule) == true)
        #expect(h.steps.first == "Cole no `collie-work.json` do cercado, no branch `feat/x`, e faça commit: a regra só vale commitada.")
        #expect(!h.steps.contains { $0.contains("acrescente a chave `land`") })
    }

    @Test func aFactoryWithoutLandSaysToAddTheKeyInside() throws {
        let h = try #require(LandRuleHint.state(reply: off(factory: true)))
        #expect(h.steps.contains("O arquivo já tem `factory`: acrescente a chave `land` dentro de `factory`, sem substituir o resto."))
        #expect(h.copy != nil)
    }

    @Test func onShowsTheSummaryAndNothingToCopy() throws {
        let reply: JSONValue = .object(["pinned": .bool(false),
                                        "rule": .object(["land": .object(["tests": .string("areas"), "mode": .string("squash")])]),
                                        "landRule": .object(["on": .bool(true), "branch": .string("main"), "hasFactory": .bool(true)])])
        let h = try #require(LandRuleHint.state(reply: reply))
        #expect(h.on && h.line == "ligada: tests areas, mode squash" && h.copy == nil && h.steps.isEmpty)
        let cmd: JSONValue = .object(["rule": .object(["land": .object(["tests": .object(["command": .string("make t")])])]),
                                      "landRule": .object(["on": .bool(true)])])
        #expect(LandRuleHint.state(reply: cmd)?.line == "ligada: tests o comando make t, mode merge")
    }

    @Test func unreadableFileOrOldDaemonHasNothingToCopy() throws {
        let bad: JSONValue = .object(["landRule": .object(["on": .bool(false), "error": .string("não é JSON")])])
        let h = try #require(LandRuleHint.state(reply: bad))
        #expect(!h.on && h.copy == nil && h.line.contains("não é JSON"))
        #expect(LandRuleHint.state(reply: .object(["pinned": .bool(false)])) == nil)   // a daemon without `landRule`
    }

    /// What is copied is JSON on its own and, merged into an example file's `factory`, the real parser takes it.
    @Test func theCopiedRuleIsValidJSONTheParserAccepts() throws {
        let copied = try #require(LandRuleHint.state(reply: off(factory: true))?.copy)
        let rule = try #require(try JSONSerialization.jsonObject(with: Data(copied.utf8)) as? [String: Any])
        let land = try #require((rule["factory"] as? [String: Any])?["land"])
        var file = try #require(try JSONSerialization.jsonObject(with: Data(
            #"{"version":1,"smoke":"swift build","factory":{"version":1,"guardrails":{"land":"manual"}}}"#.utf8)) as? [String: Any])
        var factory = try #require(file["factory"] as? [String: Any])
        factory["land"] = land
        file["factory"] = factory
        guard case .success(let parsed) = ProjectWorkConfig.parse(try JSONSerialization.data(withJSONObject: file)) else {
            Issue.record("the merged file does not parse"); return
        }
        let rules = try #require(parsed.config.factory?.landing)
        #expect(rules.tests == .smoke && rules.mode == .merge)
    }

    @Test func listsEveryNonFolderPaddockTheBaseIncluded() {
        let base = Paddock(id: UUID(), name: "base", repoRoot: "/r", path: "/r", branch: "main", baseBranch: "main")
        let work = Paddock(id: UUID(), name: "w", repoRoot: "/r", path: "/r/.collie/paddocks/w", branch: "collie/w", baseBranch: "main")
        let folder = Paddock.folder(name: "f", path: "/f")
        #expect(LandRuleHint.paddocks([base, folder, work]).map(\.name) == ["base", "w"])
    }

    /// The section never writes: its only call is `--show` (no `expect`, no `clear`), whatever the reply.
    @Test func onlyReadsNeverAsksToChangeTheRule() async {
        let calls = Calls(), id = UUID()
        let h = await LandRuleHint.load(id) { (a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue in
            calls.add(a); return off()
        }
        #expect(h?.copy != nil)
        #expect(calls.all == [["paddock": .string(id.uuidString), "show": .bool(true)]])
    }
}
