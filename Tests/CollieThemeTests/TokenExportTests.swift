import Foundation
import Testing
import CollieTheme

struct TokenExportTests {
    private static let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("docs/design-system")

    private func check(_ name: String, _ generated: String) throws {
        let saved = try String(contentsOf: Self.docs.appendingPathComponent(name), encoding: .utf8)
        guard saved != generated else { return }
        let fresh = FileManager.default.temporaryDirectory.appendingPathComponent("collie-\(name)")
        try generated.write(to: fresh, atomically: true, encoding: .utf8)
        Issue.record("docs/design-system/\(name) is out of sync with Sources/CollieTheme: cp \(fresh.path) docs/design-system/\(name) and commit it")
    }

    @Test func tokensJsonEstaEmSincronia() throws {
        try check("tokens.json", CollieTokens.documentText)
    }

    @Test func batchEstaEmSincronia() throws {
        try check("tokens.batch.json", CollieTokens.batchText)
    }

    @Test func geracaoEDeterministica() {
        #expect(CollieTokens.documentText == CollieTokens.documentText)
        #expect(CollieTokens.batchText == CollieTokens.batchText)
    }

    @Test func variaveisTemNomeUnicoEValido() {
        let names = CollieTokens.variables().map(\.name)
        #expect(Set(names).count == names.count, "\(names)")
        #expect(names.allSatisfy { (1...200).contains($0.count) && !$0.unicodeScalars.contains { $0.value < 0x20 } }, "\(names)")
        for tier in ["info", "attention", "danger"] {
            #expect(names.contains("tier/\(tier)"), "\(tier)")
        }
        #expect(names.contains("color/surface") && names.contains("space/m") && names.contains("radius/card") && names.contains("type/body"))
    }

    @Test func coresTemModosClaroEEscuro() {
        let colors = CollieTokens.variables().filter { $0.type == "color" }
        let hex = { (v: TokenJSON) -> Bool in
            guard case .string(let s) = v else { return false }
            return RGB(hexString: s) != nil
        }
        #expect(colors.allSatisfy { hex($0.light) && hex($0.dark) }, "\(colors.map(\.name))")
        #expect(colors.contains { $0.light != $0.dark })
        let surface = colors.first { $0.name == "color/surface" }
        #expect(surface?.light == .string(Palette.light.surface.hexString) && surface?.dark == .string(Palette.dark.surface.hexString),
                "\(String(describing: surface))")
        let danger = colors.first { $0.name == "tier/danger" }
        #expect(danger?.dark == .string(Palette.dark.danger.hexString), "\(String(describing: danger))")
    }

    @Test func numerosVemDasEscalas() {
        let vars = CollieTokens.variables()
        let value = { (name: String) -> TokenJSON? in vars.first { $0.name == name }?.light }
        #expect(value("space/m") == .number(Double(CollieSpace.m)), "\(String(describing: value("space/m")))")
        #expect(value("radius/card") == .number(Double(CollieRadius.card)), "\(String(describing: value("radius/card")))")
        #expect(value("opacity/tint") == .number(CollieOpacity.tint), "\(String(describing: value("opacity/tint")))")
        #expect(value("type/heading") == .number(Double(CollieTextStyle.heading.size)), "\(String(describing: value("type/heading")))")
    }

    @Test func batchCriaColecaoEDepoisCadaVariavel() {
        guard case .array(let steps) = CollieTokens.batch else { Issue.record("batch is not an array"); return }
        #expect(steps.count == CollieTokens.variables().count + 1, "\(steps.count)")
        guard case .object(let first)? = steps.first else { Issue.record("no first step"); return }
        #expect(first["command"] == .string("variable.createCollection"), "\(first)")
        let creates = steps.dropFirst().allSatisfy { step in
            guard case .object(let o) = step, case .object(let p)? = o["params"] else { return false }
            return o["command"] == .string("variable.create") && p["collection"] == .object(["$step": .number(0)])
        }
        #expect(creates)
    }

    @Test func serializadorEstavel() {
        #expect(TokenJSON.number(2).text() == "2")
        #expect(TokenJSON.number(0.12).text() == "0.12")
        #expect(TokenJSON.number(1.2).text() == "1.2")
        #expect(TokenJSON.string("a\"b\\c\n").text() == #""a\"b\\c\n""#)
        let o = TokenJSON.object(["b": .bool(true), "a": .array([]), "$s": .object([:])])
        #expect(o.text() == "{\n  \"$s\": {},\n  \"a\": [],\n  \"b\": true\n}", "\(o.text())")
    }
}
