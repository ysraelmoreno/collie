import Testing
import Foundation
@testable import CollieCore

private func parse(_ s: String) -> Result<(config: ProjectWorkConfig, warnings: [String]), ProjectWorkConfig.ConfigError> {
    ProjectWorkConfig.parse(Data(s.utf8))
}
private func error(_ s: String) -> ProjectWorkConfig.ConfigError? {
    if case .failure(let e) = parse(s) { e } else { nil }
}

/// Andares w3-9: `collie-work.json`'s `andares.maxChecks`, read strictly.
@Suite struct ChecksConfigTests {
    @Test func maxChecksIsRead() throws {
        guard case .success(let ok) = parse(#"{"version":1,"andares":{"maxChecks":2}}"#) else { Issue.record("not ok"); return }
        #expect(ok.config.andares == ProjectWorkConfig.AndaresConfig(maxChecks: 2))
        #expect(ok.warnings.isEmpty, "the key is known now: \(ok.warnings)")
    }

    @Test func absentIsNil() throws {
        guard case .success(let ok) = parse(#"{"version":1,"gate":"g"}"#) else { Issue.record("not ok"); return }
        #expect(ok.config.andares == nil)
        guard case .success(let empty) = parse(#"{"andares":{}}"#) else { Issue.record("not ok"); return }
        #expect(empty.config.andares?.maxChecks == 1, "an empty object: the default")
    }

    @Test func outOfRangeIsAnErrorWithItsMessage() {
        for (n, v) in [(0, "0"), (9, "9"), (-1, "-1")] {
            let e = error(#"{"andares":{"maxChecks":\#(v)}}"#)
            #expect(e == .andaresMaxChecks(n), "\(v): \(String(describing: e))")
            #expect(e?.message.contains("andares.maxChecks") == true && e?.message.contains("8") == true)
        }
    }

    @Test func wrongTypeIsAnError() {
        for v in [#""2""#, "true", "1.5", "[1]"] {
            let e = error(#"{"andares":{"maxChecks":\#(v)}}"#)
            #expect(e == .wrongType(key: "andares.maxChecks", expected: tr("número inteiro", "an integer")), "\(v): \(String(describing: e))")
            #expect(e?.message.isEmpty == false)
        }
        #expect(error(#"{"andares":3}"#) == .wrongType(key: "andares", expected: tr("objeto", "an object")))
    }

    @Test func unknownKeyInsideAndaresIsAnError() {
        let e = error(#"{"andares":{"maxChecks":2,"maxLoops":3}}"#)
        #expect(e == .unknownAndaresKey("maxLoops"))
        #expect(e?.message.contains("maxLoops") == true)
        // every new message reads differently from the others
        let all: [ProjectWorkConfig.ConfigError] = [.andaresMaxChecks(9), .unknownAndaresKey("x"), .fieldsMax(9)]
        #expect(Set(all.map(\.message)).count == all.count)
    }

    @Test func andaresIsNoLongerAnUnknownKeyWarning() throws {
        guard case .success(let ok) = parse(#"{"andares":{"maxChecks":3},"futuro":1}"#) else { Issue.record("not ok"); return }
        #expect(ok.warnings == [tr("chave desconhecida ignorada: futuro", "unknown key ignored: futuro")])
    }
}
