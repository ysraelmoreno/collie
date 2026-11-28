import Testing
import Foundation
import CollieNetwork
@testable import CollieDaemonKit

/// n20 (rev-nete2): a rule copied `--from` another session says "só a forma" only when it holds only the shape
/// (`MapRule.isShapeOnly`); an older n15 one (real body, real headers) says it carries real responses and reaches a
/// `term:` only reduced to its shape. `shapeOnly` turns non-identifier object keys (tokens, e-mails, uuids, long hex)
/// into `<chave-N>`. Pure values and a temp rules store; nothing touches this Mac.
@Suite struct NetworkShapeOnlyHardeningTests {
    static let emu = "emulator-5554"
    static let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJhbmEifQ.c2lnbmF0dXJl"
    static let uuid = "a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d"
    static let hex = "deadbeefcafebabe0123456789abcdef"
    static let email = "ana@example.com"
    /// Every string of the original flow that must not reach a reduced rule: values and non-identifier keys.
    static let flowStrings = ["x@y", "abc-csrf", "ana-real", jwt, uuid, hex, email, "req-77", "SIG9"]
    static let realBody = #"{"user":{"email":"x@y","csrf":"abc-csrf","name":"ana-real"},"sessions":{"\#(jwt)":{"ok":true}},"\#(uuid)":1,"\#(hex)":[2],"\#(email)":"z","id":7,"created_at":"2026"}"#
    static let realHeaders = [Header(name: "Content-Type", value: "application/json"), Header(name: "X-Request-Id", value: "req-77"),
                              Header(name: "Location", value: "https://s3.example.com/o?sig=SIG9")]

    /// A rule n15 saved: copied from the emulator, real body and headers, aimed at a terminal's `term:`.
    static func oldRule(term: String = "term:" + UUID().uuidString, headers: [Header] = realHeaders, body: String? = realBody) -> MapRule {
        MapRule(id: "old001", name: nil, enabled: true, match: .init(host: "api.example.com"),
                action: .local(status: 200, headers: headers, bodyB64: body.map { Data($0.utf8).base64EncodedString() }),
                target: term, copiedFrom: emu)
    }

    static func rules(_ file: Data) throws -> [MapRule] {
        struct F: Decodable { var rules: [MapRule] }
        return try JSONDecoder().decode(F.self, from: file).rules
    }

    static func keys(_ d: Data) throws -> Set<String> {
        Set(try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any]).keys)
    }

    @Test func anOldCopiedRuleWithRealValuesSaysSoOnItsCardAndRuleList() throws {
        let r = Self.oldRule()
        #expect(!r.isShapeOnly)
        let card = CommandRouter.cardText(r)
        #expect(card.contains(NetworkService.realCopiedNote(Self.emu)) && !card.contains(NetworkService.copiedNote(Self.emu)), "\(card)")
        #expect(card.contains("respostas reais") || card.contains("real responses"))
        #expect(card.count <= 300)
        guard case .object(let o) = NetworkService.ruleJSON(r) else { Issue.record("not an object"); return }
        #expect(o["copied"] == .string(NetworkService.realCopiedNote(Self.emu)) && o["copiedFrom"] == .string(Self.emu))
    }

    @Test func anOldCopiedRuleReachesATermOnlyAsItsShape() throws {
        let term = "term:" + UUID().uuidString
        let file = MapRule.activeFile([Self.oldRule(term: term)], target: term)
        let r = try #require(try Self.rules(file).first)
        #expect(r.isShapeOnly && r.body == MapRule.shapeOnly(Data(Self.realBody.utf8)))
        if case .local(let status, let hs, _) = r.action { #expect(status == 200 && hs.map(\.name) == ["Content-Type"]) }
        else { Issue.record("not local: \(r.action)") }
        let text = String(decoding: file, as: UTF8.self) + String(decoding: r.body ?? Data(), as: UTF8.self)
        for s in Self.flowStrings { #expect(!text.contains(s), "\(s) in \(text)") }
    }

    @Test func turningAnOldRuleOnWritesOnlyItsShapeToTheTermFile() async throws {
        let dir = URL(fileURLWithPath: "/tmp/collie-n20-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let term = "term:" + UUID().uuidString, all = dir.appendingPathComponent("all.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode([Self.oldRule(term: term)]).write(to: all)
        let store = RuleStore(file: all, active: dir.appendingPathComponent("run/rules.json"))
        let url = await store.active(for: term)
        try await store.setEnabled("old001", true)
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        let r = try #require(try Self.rules(Data(contentsOf: url)).first)
        #expect(r.enabled && r.isShapeOnly)
        for s in Self.flowStrings { #expect(!text.contains(s) && !String(decoding: r.body ?? Data(), as: UTF8.self).contains(s), "\(s)") }
    }

    @Test func aBodylessOrShapeLikeOldRuleWithRealHeadersIsNotShapeOnly() throws {
        let term = "term:" + UUID().uuidString
        for body in [nil, "{}", "[]", #"{"ok":true}"#] {
            let r = Self.oldRule(term: term, body: body)
            #expect(!r.isShapeOnly, "\(body ?? "nil")")
            #expect(CommandRouter.cardText(r).contains(NetworkService.realCopiedNote(Self.emu)))
            let out = try #require(try Self.rules(MapRule.activeFile([r], target: term)).first)
            if case .local(_, let hs, _) = out.action { #expect(hs.map(\.name) == ["Content-Type"]) } else { Issue.record("\(out.action)") }
            #expect(!String(decoding: MapRule.activeFile([r], target: term), as: UTF8.self).contains("req-77"))
        }
    }

    @Test func aNewShapeOnlyRuleStillSaysShapeOnly() throws {
        let body = MapRule.shapeOnly(Data(Self.realBody.utf8))
        let r = MapRule(id: "new001", name: nil, enabled: false, match: .init(),
                        action: .local(status: 201, headers: Self.realHeaders.filter { MapRule.isShapeHeader($0.name) },
                                       bodyB64: body.base64EncodedString()),
                        creator: UUID(), copiedFrom: Self.emu)
        #expect(r.isShapeOnly && r.shaped == r)
        #expect(CommandRouter.cardText(r).contains(NetworkService.copiedNote(Self.emu)))
        guard case .object(let o) = NetworkService.ruleJSON(r) else { Issue.record("not an object"); return }
        #expect(o["copied"] == .string(NetworkService.copiedNote(Self.emu)))
        let masked = MapRule(id: "msk001", name: nil, enabled: false, match: .init(),
                             action: .local(status: 200, headers: [Header(name: "Set-Cookie", value: MapRule.maskedValue)], bodyB64: "e30="),
                             copiedFrom: Self.emu)
        #expect(masked.isShapeOnly)   // a masked value is not a real one
    }

    @Test func tokenEmailUUIDAndHexKeysBecomePlaceholdersAndIdentifiersStay() throws {
        let out = MapRule.shapeOnly(Data(Self.realBody.utf8))
        let k = try Self.keys(out)
        #expect(k.isSuperset(of: ["user", "sessions", "id", "created_at"]), "\(k)")
        #expect(k.filter { $0.hasPrefix("<chave-") }.count == 3, "\(k)")   // uuid, hex, e-mail at the top level
        let sessions = try #require((try JSONSerialization.jsonObject(with: out) as? [String: Any])?["sessions"] as? [String: Any])
        #expect(Array(sessions.keys) == ["<chave-4>"], "\(sessions.keys)")   // uuid, e-mail, hex, then sessions: depth-first, sorted keys
        for s in [Self.jwt, Self.uuid, Self.hex, Self.email] { #expect(!String(decoding: out, as: UTF8.self).contains(s)) }
        for key in ["user", "id", "created_at", "_x", "a.b-c"] { #expect(MapRule.isPlainKey(key), "\(key)") }
        for key in [Self.jwt, "eyJhbGciOi", Self.uuid, Self.hex, Self.email, "1abc", "has space", String(repeating: "a", count: 42)] {
            #expect(!MapRule.isPlainKey(key), "\(key)")
        }
    }

    @Test func shapeOnlyIsDeterministicAndIdempotent() {
        let a = MapRule.shapeOnly(Data(Self.realBody.utf8)), b = MapRule.shapeOnly(Data(Self.realBody.utf8))
        #expect(a == b && MapRule.shapeOnly(a) == a)
        let many = "{" + (0..<12).map { #""\#(UUID().uuidString.lowercased())":\#($0)"# }.joined(separator: ",") + "}"
        let m = MapRule.shapeOnly(Data(many.utf8))
        #expect(MapRule.shapeOnly(m) == m && (try? Self.keys(m).count) == 12)
    }

    @Test func noStringOfTheFlowValueOrKeyAppearsInTheSerializedReducedRule() throws {
        let r = Self.oldRule().shaped
        let text = String(decoding: try JSONEncoder().encode(r), as: UTF8.self) + String(decoding: r.body ?? Data(), as: UTF8.self)
        for s in Self.flowStrings { #expect(!text.contains(s), "\(s) in \(text)") }
        #expect(text.contains("user") && text.contains("created_at"))
    }

    @Test func theOwnersRulesAndAnOwnTermCopyAreUnchanged() throws {
        let term = "term:" + UUID().uuidString
        let real = Data(Self.realBody.utf8).base64EncodedString()
        let own = MapRule(id: "own001", name: nil, enabled: true, match: .init(),
                          action: .local(status: 200, headers: Self.realHeaders, bodyB64: real), target: term)
        let app = MapRule(id: "app001", name: nil, enabled: true, match: .init(),
                          action: .local(status: 200, headers: Self.realHeaders, bodyB64: real))
        #expect(own.shaped == own && app.shaped == app && own.copiedFrom == nil)
        let file = try Self.rules(MapRule.activeFile([own, app], target: term))
        #expect(file == [own, app])
        #expect(try Self.rules(MapRule.activeFile([app, Self.oldRule()])).map(\.id) == ["app001"])   // the shared file: as before
        #expect(CommandRouter.cardText(app) == CommandRouter.plainCardText(app))
    }
}
