import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// b1: `collie-work.json`'s `bays` is the key; the old `andares` is still an alias (never an "unknown key").
@Suite struct BayLegacyConfigTests {
    private func parse(_ json: String) throws -> (config: ProjectWorkConfig, warnings: [String]) {
        try ProjectWorkConfig.parse(Data(json.utf8)).get()
    }

    @Test func theOldKeyIsAnAliasWithTheSameValue() throws {
        let old = try parse(#"{"andares": {"maxChecks": 3}}"#), new = try parse(#"{"bays": {"maxChecks": 3}}"#)
        #expect(old.config.bays?.maxChecks == 3 && old.config == new.config)
        #expect(old.warnings.isEmpty, "never an unknown key: \(old.warnings)")
    }

    @Test func bothKeysTheNewHoldsAndTheOldIsToldIgnored() throws {
        let both = try parse(#"{"bays": {"maxChecks": 2}, "andares": {"maxChecks": 4}}"#)
        #expect(both.config.bays?.maxChecks == 2)
        #expect(both.warnings.count == 1 && both.warnings[0].contains("andares") && both.warnings[0].contains("bays"), "\(both.warnings)")
    }

    @Test func neitherKeyIsNoLimitAsBefore() throws {
        #expect(try parse(#"{"gate": "true"}"#).config.bays == nil)
    }

    @Test func theOldKeyIsCheckedAsTheNewOne() {
        guard case .failure = ProjectWorkConfig.parse(Data(#"{"andares": {"maxChecks": 0}}"#.utf8)) else { Issue.record("out of range accepted"); return }
        guard case .failure = ProjectWorkConfig.parse(Data(#"{"andares": {"other": 1}}"#.utf8)) else { Issue.record("unknown inner key accepted"); return }
    }

    @Test func workConfigShowsTheOldFilesLimitAndTheWarning() async throws {
        try await withLegacyRig { r in
            try #"{"bays": {"maxChecks": 2}, "andares": {"maxChecks": 4}}"#.write(to: r.f.paddock.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
            let out = try await r.d.router.workConfig(r.s)
            guard case .object(let o) = out, case .string(let text)? = o["output"] else { Issue.record("\(out)"); return }
            #expect(text.contains("bays.maxChecks: 2") && text.contains("andares"), "\(text)")
        }
    }
}
