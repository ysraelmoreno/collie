import Testing
import Foundation
import CollieProtocol
@testable import CollieApp

/// r5-8: Preferências › Laços › the pin of `factory.land.auto`: the model alone, no UI.
@Suite(.appCuratorPT) struct AutoPinPreferencesTests {
    private func reply(pinned: Bool, matches: Bool? = nil, auto: Bool = true) -> JSONValue {
        var o: [String: JSONValue] = ["paddock": .string(UUID().uuidString), "name": .string("p"), "pinned": .bool(pinned)]
        if pinned { o["hash12"] = .string("abcdef012345") }
        if let matches { o["matches"] = .bool(matches) }
        if auto { o["auto"] = .object(["maxFiles": .number(5), "maxLines": .number(100), "denyPaths": .array([.string("secret/**")])]) }
        return .object(o)
    }

    @Test func pinnedShowsTheRule() throws {
        let s = try #require(AutoPinStatus.from(reply: reply(pinned: true, matches: true)))
        #expect(s.line == "Fixada (abcdef012345): até 5 arquivos e 100 linhas, nunca secret/**" && !s.warns)
    }

    @Test func changedFileWarns() throws {
        let s = try #require(AutoPinStatus.from(reply: reply(pinned: true, matches: false)))
        #expect(s.warns && s.line.contains("mudou depois de fixada (abcdef012345)"), "\(s.line)")
        let gone = try #require(AutoPinStatus.from(reply: reply(pinned: true, matches: false, auto: false)))
        #expect(gone.warns)
    }

    @Test func unpinnedSaysWhatTheFileProposes() throws {
        let s = try #require(AutoPinStatus.from(reply: reply(pinned: false)))
        #expect(s.line == "Não fixada. O arquivo propõe: até 5 arquivos e 100 linhas, nunca secret/**" && !s.warns)
        let none = try #require(AutoPinStatus.from(reply: reply(pinned: false, auto: false)))
        #expect(none.line.hasPrefix("Sem regra auto"))
        #expect(AutoPinStatus.from(reply: .object([:])) == nil)
    }
}
