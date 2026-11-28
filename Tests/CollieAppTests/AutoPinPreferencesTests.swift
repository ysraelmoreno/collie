import Testing
import Foundation
import CollieProtocol
@testable import CollieApp

/// r5-8: Preferências › Laços › the pin of `factory.land.auto`: the model alone, no UI.
@Suite(.appCuratorPT) struct AutoPinPreferencesTests {
    private func reply(pinned: Bool, matches: Bool? = nil, auto: Bool = true, allow: [String] = ["docs/**"]) -> JSONValue {
        var o: [String: JSONValue] = ["paddock": .string(UUID().uuidString), "name": .string("p"), "pinned": .bool(pinned)]
        if pinned { o["hash12"] = .string("abcdef012345") }
        if let matches { o["matches"] = .bool(matches) }
        if auto { o["auto"] = .object(["maxFiles": .number(5), "maxLines": .number(100), "denyPaths": .array([.string("secret/**")]),
                                     "allowPaths": .array(allow.map(JSONValue.string))]) }
        return .object(o)
    }

    @Test func pinnedShowsTheRule() throws {
        let s = try #require(AutoPinStatus.from(reply: reply(pinned: true, matches: true)))
        #expect(s.line == "Fixada (abcdef012345): até 5 arquivos e 100 linhas, só em docs/**, nunca secret/**" && !s.warns)
    }

    @Test func changedFileWarns() throws {
        let s = try #require(AutoPinStatus.from(reply: reply(pinned: true, matches: false)))
        #expect(s.warns && s.line.contains("mudou depois de fixada (abcdef012345)"), "\(s.line)")
        let gone = try #require(AutoPinStatus.from(reply: reply(pinned: true, matches: false, auto: false)))
        #expect(gone.warns)
    }

    @Test func unpinnedSaysWhatTheFileProposes() throws {
        let s = try #require(AutoPinStatus.from(reply: reply(pinned: false)))
        #expect(s.line == "Não fixada. O arquivo propõe: até 5 arquivos e 100 linhas, só em docs/**, nunca secret/**" && !s.warns)
        let none = try #require(AutoPinStatus.from(reply: reply(pinned: false, auto: false)))
        #expect(none.line.hasPrefix("Sem regra auto"))
        #expect(AutoPinStatus.from(reply: .object([:])) == nil)
    }

    /// r5-10: the screen says where auto counts, and that without `allowPaths` every andar asks.
    @Test func showsAllowPathsBeforeThePin() throws {
        let s = try #require(AutoPinStatus.from(reply: reply(pinned: false, allow: [])))
        #expect(s.line == "Não fixada. O arquivo propõe: até 5 arquivos e 100 linhas, sem allowPaths: todo andar pede você, nunca secret/**")
    }
}

/// r5-9: the row's calls: the pin sends the last `--show`'s hash; a conflict pins nothing and reloads.
@Suite(.appCuratorPT) struct AutoPinFlowTests {
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock(); private var log: [[String: JSONValue]] = []
        var all: [[String: JSONValue]] { lock.withLock { log } }
        func add(_ a: [String: JSONValue]) { lock.withLock { log.append(a) } }
    }
    private func show(hash: String) -> JSONValue {
        .object(["pinned": .bool(false), "hash": .string(hash),
                 "rule": .object(["smoke": .string("echo smoke"),
                                  "land": .object(["tests": .object(["command": .string("make t")]), "mode": .string("merge"),
                                                   "base": .string("open"), "curator": .bool(true)])])])
    }

    @Test func pinSendsTheHashOfTheLastShow() async throws {
        let calls = Calls(), id = UUID(), h = String(repeating: "a", count: 64)
        let shown = try #require(AutoPinStatus.from(reply: show(hash: h)))
        #expect(shown.hash == h)
        let (s, line) = await AutoPinFlow.send(id, [:], shown: shown) { (a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue in
            calls.add(a); return a["show"] != nil ? show(hash: h) : .object(["pinned": .bool(true)])
        }
        #expect(line == nil)
        #expect(calls.all.first?["expect"] == .string(h) && calls.all.first?["paddock"] == .string(id.uuidString))
        #expect(calls.all.last?["show"] == .bool(true) && s?.hash == h)   // reloaded after
    }

    @Test func conflictWarnsAndReloads() async throws {
        let calls = Calls(), old = String(repeating: "a", count: 64), new = String(repeating: "b", count: 64)
        let shown = AutoPinStatus.from(reply: show(hash: old))
        let (s, line) = await AutoPinFlow.send(UUID(), [:], shown: shown) { (a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue in
            calls.add(a)
            if a["show"] != nil { return show(hash: new) }
            throw ProtocolError(code: .conflict, message: "a regra mudou depois de mostrada; recarregue")
        }
        #expect(line?.contains("mudou depois de mostrada") == true, "\(line ?? "")")
        #expect(calls.all.count == 2 && calls.all.last?["show"] == .bool(true))
        #expect(s?.hash == new && s?.pinned == false)
    }

    @Test func showListsCuratorAndTests() throws {
        let s = try #require(AutoPinStatus.from(reply: show(hash: "x")))
        #expect(s.details.contains("Curador: sim") && s.details.contains("Testes: o comando make t") && s.details.contains("smoke: echo smoke"), "\(s.details)")
        #expect(s.details.contains("Base: aberta") && s.details.contains("Modo: merge"))
    }

    @Test func nothingShownPinsNothing() async {
        let calls = Calls()
        let (_, line) = await AutoPinFlow.send(UUID(), [:], shown: nil) { (a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue in
            calls.add(a); return .object(["pinned": .bool(false)])
        }
        #expect(line != nil && calls.all.allSatisfy { $0["show"] == .bool(true) })
    }
}
