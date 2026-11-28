import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A `collie-work.json` with the pinned-by-default `auto {20, 500}`: `land` the other `factory.land` fields, `top` the
/// top-level ones.
private func file(land: String = #""mode":"merge","curator":true"#, top: String = #""smoke":"echo smoke""#) -> String {
    #"{"# + top + #","factory":{"version":1,"land":{"# + land + #","auto":{"maxFiles":20,"maxLines":500,"denyPaths":[],"allowPaths":"# + andarTestAllowJSON + "}}}}"
}
private let areasTop = #""smoke":"echo smoke","areas":{"core":"echo core","ui":"echo ui"}"#

/// r5-9 (rev-w5h, rev-w5i): the pin covers everything the landing reads from the file (`LandPinInput`), not only `auto`.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarAutoPinCoverageTests {
    /// The owner pins `pinned`, an agent commits `changed` without touching `auto`: the andar asks, the curator is never called.
    private func changedAsks(_ pinned: String, _ changed: String) async throws {
        try await withPinRig(pinned) { r in
            #expect(try await r.admin().ok)
            let pin = try #require(await r.pin)
            try r.commit("collie-work.json", changed, in: r.f.paddock)
            try await r.makeAndar()
            let before = try r.head()
            let out = await r.shepherd("andar.land")
            let o = pinObj(out)
            #expect(out.ok && o["decision"] == .string("ask") && o["landed"] == nil, "\(out)")
            #expect(pinStrings(o["reasons"]) == [AndarRisk.Reason.autoNotPinned(changed: true).message], "\(o)")
            #expect(pinStrings(o["reasons"]).first?.contains("mudou depois de fixada") == true)
            #expect(try r.head() == before)
            #expect(r.curator.calls == 0)
            #expect(await r.pin == pin)   // the pin is the owner's: never moved by the file
        }
    }

    /// rev-w5h's scenario: `curator: true` pinned, then `"smoke": "true"` and `"curator": false`, `auto` untouched.
    @Test func smokeTrueAndCuratorOffAsk() async throws {
        try await changedAsks(file(), file(land: #""mode":"merge","curator":false"#, top: #""smoke":"true""#))
    }

    @Test func curatorTrueToFalseAsks() async throws {
        try await changedAsks(file(), file(land: #""mode":"merge","curator":false"#))
    }

    @Test func smokeToTrueAsks() async throws {
        try await changedAsks(file(), file(top: #""smoke":"true""#))
    }

    @Test func baseProtectedToOpenAsks() async throws {
        try await changedAsks(file(land: #""mode":"merge","curator":true,"base":"protected""#), file(land: #""mode":"merge","curator":true,"base":"open""#))
    }

    @Test func testsSwappedForACommandAsks() async throws {
        try await changedAsks(file(), file(land: #""mode":"merge","curator":true,"tests":{"command":"true"}"#))
    }

    @Test func topAreasCommandChangedAsks() async throws {
        try await changedAsks(file(land: #""mode":"merge","curator":true,"tests":"areas""#, top: areasTop),
                              file(land: #""mode":"merge","curator":true,"tests":"areas""#,
                                   top: #""smoke":"echo smoke","areas":{"core":"true","ui":"echo ui"}"#))
    }

    @Test func landAreasChangedAsks() async throws {
        try await changedAsks(file(land: #""mode":"merge","curator":true,"tests":"areas","areas":["core","ui"]"#, top: areasTop),
                              file(land: #""mode":"merge","curator":true,"tests":"areas","areas":["ui"]"#, top: areasTop))
    }

    @Test func modeChangedAsks() async throws {
        try await changedAsks(file(), file(land: #""mode":"squash","curator":true"#))
    }

    /// Key order, spaces and a field the landing does not read (`gate`) do not change the hash: still lands on its own.
    @Test func irrelevantChangeKeepsThePin() async throws {
        try await withPinRig(file()) { r in
            #expect(try await r.admin().ok)
            let reordered = """
            {
              "gate": "echo gate",
              "factory": { "land": { "auto": { "denyPaths": [], "maxLines": 500, "allowPaths": \(andarTestAllowJSON), "maxFiles": 20 }, "curator": true, "mode": "merge" }, "version": 1 },
              "smoke": "echo smoke"
            }
            """
            try r.commit("collie-work.json", reordered, in: r.f.paddock)
            try await r.makeAndar()
            let before = try r.head()
            let out = await r.shepherd("andar.land")
            #expect(pinObj(out)["decision"] == .string("auto") && pinObj(out)["landed"] == .bool(true), "\(out)")
            #expect(try r.head() != before)
            #expect(r.curator.calls == 1)   // pinned with `curator: true`: it judges
        }
        let a = try ProjectWorkConfig.parse(Data(file().utf8)).get().config
        let b = try ProjectWorkConfig.parse(Data((#"{"smoke" : "echo smoke", "full": "x", "factory":{"land":{"curator":true,"auto":{"allowPaths":"# + andarTestAllowJSON + #","maxLines":500,"denyPaths":[],"maxFiles":20},"mode":"merge"},"version":1}}"#).utf8)).get().config
        #expect(LandPinInput(a)?.hash != nil && LandPinInput(a)?.hash == LandPinInput(b)?.hash)
    }

    /// The same input, the same hash, in every run (a literal: no per-process salt, no dictionary order).
    @Test func hashIsStableAcrossRuns() {
        let i = LandPinInput(land: LandRules(auto: LandAuto(maxFiles: 20, maxLines: 500, denyPaths: ["B/**", "a/**"]), curator: true), smoke: "echo smoke")
        #expect(i.hash == "3b992ac45d45f43b28324e03e1be699386f9df74c633198edece9133d9a307fb")
        #expect(LandPinInput(land: i.land, smoke: i.smoke, areas: ["x": "1", "a": "2"]).hash
                == LandPinInput(land: i.land, smoke: i.smoke, areas: ["a": "2", "x": "1"]).hash)
    }

    /// Every field of `LandRules`, `LandAuto` and `LandPinInput` is in the hash: a closed list of one change per field,
    /// and a new field without its line here fails.
    @Test func everyFieldIsInTheHash() {
        let base = LandPinInput(land: LandRules(auto: LandAuto(maxFiles: 20, maxLines: 500, allowPaths: ["src/**"])), smoke: "echo smoke", areas: ["core": "echo core"])
        let land: [String: (inout LandPinInput) -> Void] = [
            "tests": { $0.land.tests = .command("true") }, "mode": { $0.land.mode = .squash }, "base": { $0.land.base = .protected },
            "areas": { $0.land.areas = ["core"] }, "auto": { $0.land.auto = nil }, "curator": { $0.land.curator = true },
        ]
        let auto: [String: (inout LandPinInput) -> Void] = [
            "maxFiles": { $0.land.auto?.maxFiles = 21 }, "maxLines": { $0.land.auto?.maxLines = 501 }, "denyPaths": { $0.land.auto?.denyPaths = ["x/**"] },
            "allowPaths": { $0.land.auto?.allowPaths = ["docs/**"] },
        ]
        let top: [String: (inout LandPinInput) -> Void] = [
            "land": { $0.land.mode = .rebase }, "smoke": { $0.smoke = "true" }, "areas": { $0.areas["core"] = "true" },
        ]
        for (fields, changes) in [(Mirror(reflecting: base.land).children, land), (Mirror(reflecting: base.land.auto!).children, auto),
                                  (Mirror(reflecting: base).children, top)] {
            let labels = Set(fields.compactMap(\.label))
            #expect(labels == Set(changes.keys), "a field without its line here: \(labels.subtracting(changes.keys))")
            for (k, change) in changes {
                var i = base; change(&i)
                #expect(i.hash != base.hash, "\(k) is not in the hash")
            }
        }
    }

    /// `decide` uses the same input as the hash: every covered change after the pin is `autoNotPinned(changed: true)`.
    @Test func decideAsksOnAnyCoveredChange() {
        let s = AndarDiffStats(entries: [.init(path: "a.txt", added: 1, deleted: 0, binary: false)])
        let pinned = LandPinInput(land: LandRules(auto: LandAuto(maxFiles: 20, maxLines: 500, allowPaths: andarFlowAllow), curator: true), smoke: "echo smoke")
        #expect(AndarRisk.decide(stats: s, input: pinned, pin: pinned.hash) == .auto)
        var off = pinned; off.land.curator = false
        var smoke = pinned; smoke.smoke = "true"
        var base = pinned; base.land.base = .protected
        for changed in [off, smoke, base] {
            #expect(AndarRisk.decide(stats: s, input: changed, pin: pinned.hash) == .ask([.autoNotPinned(changed: true)]))
        }
    }

    /// `--show` lists every covered field, readable, with the full hash.
    @Test func showListsEveryCoveredField() async throws {
        try await withPinRig(file(land: #""mode":"merge","curator":true,"tests":"areas","areas":["core"]"#, top: areasTop)) { r in
            let o = pinObj(try await r.admin(["show": .bool(true)]))
            guard case .object(let rule)? = o["rule"], case .object(let land)? = rule["land"] else { Issue.record("no rule: \(o)"); return }
            #expect(rule["smoke"] == .string("echo smoke"))
            #expect(rule["areas"] == .object(["core": .string("echo core"), "ui": .string("echo ui")]))
            #expect(land["curator"] == .bool(true) && land["tests"] == .string("areas") && land["mode"] == .string("merge") && land["base"] == .string("open"))
            #expect(land["areas"] == .array([.string("core")]))
            guard case .string(let h)? = o["hash"] else { Issue.record("no hash: \(o)"); return }
            #expect(h.count == 64 && h.allSatisfy(\.isHexDigit))
        }
    }
}
