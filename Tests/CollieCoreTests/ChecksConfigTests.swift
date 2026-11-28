import Testing
import Foundation
@testable import CollieCore

private func parse(_ s: String) -> Result<(config: ProjectWorkConfig, warnings: [String]), ProjectWorkConfig.ConfigError> {
    ProjectWorkConfig.parse(Data(s.utf8))
}
private func error(_ s: String) -> ProjectWorkConfig.ConfigError? {
    if case .failure(let e) = parse(s) { e } else { nil }
}

/// Bays w3-9: `collie-work.json`'s `bays.maxChecks`, read strictly.
@Suite struct ChecksConfigTests {
    @Test func maxChecksIsRead() throws {
        guard case .success(let ok) = parse(#"{"version":1,"bays":{"maxChecks":2}}"#) else { Issue.record("not ok"); return }
        #expect(ok.config.bays == ProjectWorkConfig.BaysConfig(maxChecks: 2))
        #expect(ok.warnings.isEmpty, "the key is known now: \(ok.warnings)")
    }

    @Test func absentIsNil() throws {
        guard case .success(let ok) = parse(#"{"version":1,"gate":"g"}"#) else { Issue.record("not ok"); return }
        #expect(ok.config.bays == nil)
        guard case .success(let empty) = parse(#"{"bays":{}}"#) else { Issue.record("not ok"); return }
        #expect(empty.config.bays?.maxChecks == 1, "an empty object: the default")
    }

    @Test func outOfRangeIsAnErrorWithItsMessage() {
        for (n, v) in [(0, "0"), (9, "9"), (-1, "-1")] {
            let e = error(#"{"bays":{"maxChecks":\#(v)}}"#)
            #expect(e == .baysMaxChecks(n), "\(v): \(String(describing: e))")
            #expect(e?.message.contains("bays.maxChecks") == true && e?.message.contains("8") == true)
        }
    }

    @Test func wrongTypeIsAnError() {
        for v in [#""2""#, "true", "1.5", "[1]"] {
            let e = error(#"{"bays":{"maxChecks":\#(v)}}"#)
            #expect(e == .wrongType(key: "bays.maxChecks", expected: tr("número inteiro", "an integer")), "\(v): \(String(describing: e))")
            #expect(e?.message.isEmpty == false)
        }
        #expect(error(#"{"bays":3}"#) == .wrongType(key: "bays", expected: tr("objeto", "an object")))
    }

    @Test func unknownKeyInsideBaysIsAnError() {
        let e = error(#"{"bays":{"maxChecks":2,"maxLoops":3}}"#)
        #expect(e == .unknownBaysKey("maxLoops"))
        #expect(e?.message.contains("maxLoops") == true)
        // every new message reads differently from the others
        let all: [ProjectWorkConfig.ConfigError] = [.baysMaxChecks(9), .unknownBaysKey("x"), .fieldsMax(9)]
        #expect(Set(all.map(\.message)).count == all.count)
    }

    @Test func baysIsNoLongerAnUnknownKeyWarning() throws {
        guard case .success(let ok) = parse(#"{"bays":{"maxChecks":3},"futuro":1}"#) else { Issue.record("not ok"); return }
        #expect(ok.warnings == [tr("chave desconhecida ignorada: futuro", "unknown key ignored: futuro")])
    }
}
