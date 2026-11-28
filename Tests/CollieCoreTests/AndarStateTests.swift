import Testing
import Foundation
@testable import CollieCore

/// Andares l4-1: why an andar is blocked, its last green pre-check, the allowed state moves and the restart recovery.
@Suite struct AndarStateTests {
    private let tree = String(repeating: "a", count: 40)
    private func andar(_ state: Andar.State = .pronto) -> Andar {
        Andar(name: "x", paddockId: UUID(), branch: "collie/andar/x", base: "abc1234", path: "/r/.collie/paddocks/andar-x",
              createdAt: Date(timeIntervalSince1970: 1_700_000_000), state: state)
    }
    private func precheck() -> AndarPrecheck {
        AndarPrecheck(baseCommit: "b1", andarHead: "h1", treeHash: tree, mode: .squash, tests: "swift test --filter X",
                      at: Date(timeIntervalSince1970: 1_700_000_100))
    }
    private func json(_ a: Andar) throws -> String { String(decoding: try JSONEncoder().encode(a), as: UTF8.self) }
    private func decode(_ s: String) throws -> Andar { try JSONDecoder().decode(Andar.self, from: Data(s.utf8)) }

    @Test func roundTripEveryKindWithPrecheck() throws {
        for kind in AndarBlock.Kind.allCases where kind != .desconhecido {
            var a = andar(.bloqueado)
            a.blockedReason = AndarBlock(kind, detail: ["a.swift", "b.swift"]); a.precheck = precheck()
            #expect(try decode(json(a)) == a, "\(kind)")
        }
        #expect(try json(andar()).contains("\"base-mudou\"") == false)
        var a = andar(); a.blockedReason = AndarBlock(.integradorOcupado)
        #expect(try json(a).contains("\"integrador-ocupado\""))   // the raw key
    }

    @Test func newKeysAbsentAreNilAndNotWritten() throws {
        let s = try json(andar())
        #expect(!s.contains("blockedReason") && !s.contains("precheck"))
        let a = try decode(s)
        #expect(a.blockedReason == nil && a.precheck == nil)
    }

    @Test func unknownKindKeepsRawText() throws {
        var a = andar(.bloqueado); a.blockedReason = AndarBlock(.testes, detail: ["d"])
        let odd = try json(a).replacingOccurrences(of: "\"testes\"", with: "\"lua-cheia\"")
        let back = try decode(odd)
        #expect(back.blockedReason == AndarBlock(.desconhecido, detail: ["lua-cheia", "d"]) && back.name == "x")
    }

    @Test func badPrecheckIsNilAndAndarSurvives() throws {
        var a = andar(); a.precheck = precheck()
        let s = try json(a)
        for bad in [s.replacingOccurrences(of: "\"squash\"", with: "7"),
                    s.replacingOccurrences(of: tree, with: "zz"),
                    s.replacingOccurrences(of: "\"verde\"", with: "\"vermelho\"")] {
            let back = try decode(bad)
            #expect(back.precheck == nil)
            #expect(back.id == a.id && back.name == "x" && back.branch == a.branch && back.path == a.path)
        }
    }

    @Test func badReasonIsNilAndAndarSurvives() throws {
        var a = andar(.bloqueado); a.blockedReason = AndarBlock(.conflito, detail: ["f"])
        let back = try decode(try json(a).replacingOccurrences(of: "\"conflito\"", with: "42"))
        #expect(back.blockedReason == nil && back.state == .bloqueado && back.name == "x")
    }

    @Test func workspaceWithBadPrecheckOpensWhole() throws {
        var a = andar(); a.precheck = precheck()
        var w = Workspace(id: UUID(), name: "w"); w.andares = [a, andar(.ativo)]
        let s = String(decoding: try JSONEncoder().encode(w), as: UTF8.self).replacingOccurrences(of: "\"squash\"", with: "{}")
        let back = try JSONDecoder().decode(Workspace.self, from: Data(s.utf8))
        #expect(back.andares.count == 2 && back.unreadableAndares.isEmpty && back.andares[0].precheck == nil)
    }

    @Test func a1WorkspaceOpensAndReencodesWithoutNewKeys() throws {
        let a1 = #"{"id":"\#(UUID())","name":"x","paddockId":"\#(UUID())","branch":"collie/andar/x","base":"abc","path":"/p","createdAt":0,"state":"bloqueado"}"#
        let ws = #"{"schemaVersion":3,"id":"\#(UUID())","name":"w","terminals":[],"connections":[],"andares":[\#(a1)]}"#
        let w = try JSONDecoder().decode(Workspace.self, from: Data(ws.utf8))
        #expect(w.andares.count == 1 && w.andares[0].state == .bloqueado && w.andares[0].blockedReason == nil)
        let out = String(decoding: try JSONEncoder().encode(w), as: UTF8.self)
        #expect(!out.contains("blockedReason") && !out.contains("precheck"))
    }

    @Test func canGoTable() {
        typealias S = Andar.State
        let live: [S] = [.ativo, .pronto, .verificando, .bloqueado, .aguardandoPR]
        var allowed: Set<String> = ["ativo>pronto", "pronto>ativo", "pronto>verificando",
                                    "verificando>pronto", "verificando>bloqueado", "verificando>aterrissado", "verificando>aguardandoPR",
                                    "bloqueado>ativo", "bloqueado>pronto", "bloqueado>verificando",
                                    "aguardandoPR>aterrissado", "aguardandoPR>pronto", "aguardandoPR>bloqueado"]
        for s in live { allowed.insert("\(s.rawValue)>descartado") }
        for from in S.allCases { for to in S.allCases {
            #expect(from.canGo(to: to) == allowed.contains("\(from.rawValue)>\(to.rawValue)"), "\(from)→\(to)")
        } }
    }

    @Test func finalStatesNeverLeave() {
        for to in Andar.State.allCases { #expect(!Andar.State.aterrissado.canGo(to: to) && !Andar.State.descartado.canGo(to: to)) }
        var a = andar(.aterrissado)
        let moved = a.go(.ativo)
        #expect(!moved && a.state == .aterrissado)
    }

    @Test func blockNeedsReason() {
        var a = andar(.verificando)
        let bare = a.go(.bloqueado)
        #expect(!bare && a.state == .verificando)
        let withReason = a.go(.bloqueado, block: AndarBlock(.testes, detail: ["X falhou"]))
        #expect(withReason && a.blockedReason?.kind == .testes)
    }

    @Test func leavingBlockedClearsReasonKeepsPrecheck() {
        var a = andar(.bloqueado); a.blockedReason = AndarBlock(.baseMudou); a.precheck = precheck()
        let toPronto = a.go(.pronto)
        #expect(toPronto && a.state == .pronto && a.blockedReason == nil && a.precheck == precheck())
        let toCheck = a.go(.verificando)
        #expect(toCheck && a.precheck == precheck())
    }

    @Test func recoverVerificandoToPronto() {
        var v = andar(.verificando); v.precheck = precheck()
        var b = andar(.bloqueado); b.blockedReason = AndarBlock(.conflito, detail: ["f"])
        var w = Workspace(id: UUID(), name: "w"); w.andares = [v, b, andar(.ativo)]
        w.recoverAndares()
        #expect(w.andares.map(\.state) == [.pronto, .bloqueado, .ativo])
        #expect(w.andares[0].precheck == precheck() && w.andares[0].name == "x" && w.andares[1] == b)
    }

    @Test func precheckMatches() {
        let p = precheck()
        #expect(p.matches(base: "b1", head: "h1", mode: .squash))
        #expect(!p.matches(base: "b2", head: "h1", mode: .squash))
        #expect(!p.matches(base: "b1", head: "h2", mode: .squash))
        #expect(!p.matches(base: "b1", head: "h1", mode: .merge))
    }

    @Test func treeHash64Accepted() throws {
        var a = andar(); a.precheck = precheck(); a.precheck?.treeHash = String(repeating: "0f", count: 32)
        #expect(try decode(json(a)).precheck == a.precheck)
    }

    @Test func labels() {
        #expect(Andar.State.allCases.map(\.label).count == 7)
        #expect(Set(Andar.State.allCases.map(\.label)).count == 7)
    }
}
