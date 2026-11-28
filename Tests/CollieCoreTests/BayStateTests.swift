import Testing
import Foundation
@testable import CollieCore

/// Bays l4-1: why a bay is blocked, its last green pre-check, the allowed state moves and the restart recovery.
@Suite struct BayStateTests {
    private let tree = String(repeating: "a", count: 40)
    private func bay(_ state: Bay.State = .pronto) -> Bay {
        Bay(name: "x", paddockId: UUID(), branch: "collie/bay/x", base: "abc1234", path: "/r/.collie/paddocks/bay-x",
              createdAt: Date(timeIntervalSince1970: 1_700_000_000), state: state)
    }
    private func precheck() -> BayPrecheck {
        BayPrecheck(baseCommit: "b1", bayHead: "h1", treeHash: tree, mode: .squash, tests: "swift test --filter X",
                      at: Date(timeIntervalSince1970: 1_700_000_100))
    }
    private func json(_ a: Bay) throws -> String { String(decoding: try JSONEncoder().encode(a), as: UTF8.self) }
    private func decode(_ s: String) throws -> Bay { try JSONDecoder().decode(Bay.self, from: Data(s.utf8)) }

    @Test func roundTripEveryKindWithPrecheck() throws {
        for kind in BayBlock.Kind.allCases where kind != .desconhecido {
            var a = bay(.bloqueado)
            a.blockedReason = BayBlock(kind, detail: ["a.swift", "b.swift"]); a.precheck = precheck()
            #expect(try decode(json(a)) == a, "\(kind)")
        }
        #expect(try json(bay()).contains("\"base-mudou\"") == false)
        var a = bay(); a.blockedReason = BayBlock(.integradorOcupado)
        #expect(try json(a).contains("\"integrador-ocupado\""))   // the raw key
    }

    @Test func newKeysAbsentAreNilAndNotWritten() throws {
        let s = try json(bay())
        #expect(!s.contains("blockedReason") && !s.contains("precheck"))
        let a = try decode(s)
        #expect(a.blockedReason == nil && a.precheck == nil)
    }

    @Test func unknownKindKeepsRawText() throws {
        var a = bay(.bloqueado); a.blockedReason = BayBlock(.testes, detail: ["d"])
        let odd = try json(a).replacingOccurrences(of: "\"testes\"", with: "\"lua-cheia\"")
        let back = try decode(odd)
        #expect(back.blockedReason == BayBlock(.desconhecido, detail: ["lua-cheia", "d"]) && back.name == "x")
    }

    @Test func badPrecheckIsNilAndBaySurvives() throws {
        var a = bay(); a.precheck = precheck()
        let s = try json(a)
        for bad in [s.replacingOccurrences(of: "\"squash\"", with: "7"),
                    s.replacingOccurrences(of: tree, with: "zz"),
                    s.replacingOccurrences(of: "\"verde\"", with: "\"vermelho\"")] {
            let back = try decode(bad)
            #expect(back.precheck == nil)
            #expect(back.id == a.id && back.name == "x" && back.branch == a.branch && back.path == a.path)
        }
    }

    @Test func badReasonIsNilAndBaySurvives() throws {
        var a = bay(.bloqueado); a.blockedReason = BayBlock(.conflito, detail: ["f"])
        let back = try decode(try json(a).replacingOccurrences(of: "\"conflito\"", with: "42"))
        #expect(back.blockedReason == nil && back.state == .bloqueado && back.name == "x")
    }

    @Test func workspaceWithBadPrecheckOpensWhole() throws {
        var a = bay(); a.precheck = precheck()
        var w = Workspace(id: UUID(), name: "w"); w.bays = [a, bay(.ativo)]
        let s = String(decoding: try JSONEncoder().encode(w), as: UTF8.self).replacingOccurrences(of: "\"squash\"", with: "{}")
        let back = try JSONDecoder().decode(Workspace.self, from: Data(s.utf8))
        #expect(back.bays.count == 2 && back.unreadableBays.isEmpty && back.bays[0].precheck == nil)
    }

    @Test func a1WorkspaceOpensAndReencodesWithoutNewKeys() throws {
        let a1 = #"{"id":"\#(UUID())","name":"x","paddockId":"\#(UUID())","branch":"collie/bay/x","base":"abc","path":"/p","createdAt":0,"state":"bloqueado"}"#
        let ws = #"{"schemaVersion":3,"id":"\#(UUID())","name":"w","terminals":[],"connections":[],"bays":[\#(a1)]}"#
        let w = try JSONDecoder().decode(Workspace.self, from: Data(ws.utf8))
        #expect(w.bays.count == 1 && w.bays[0].state == .bloqueado && w.bays[0].blockedReason == nil)
        let out = String(decoding: try JSONEncoder().encode(w), as: UTF8.self)
        #expect(!out.contains("blockedReason") && !out.contains("precheck"))
    }

    @Test func canGoTable() {
        typealias S = Bay.State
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
        for to in Bay.State.allCases { #expect(!Bay.State.aterrissado.canGo(to: to) && !Bay.State.descartado.canGo(to: to)) }
        var a = bay(.aterrissado)
        let moved = a.go(.ativo)
        #expect(!moved && a.state == .aterrissado)
    }

    @Test func blockNeedsReason() {
        var a = bay(.verificando)
        let bare = a.go(.bloqueado)
        #expect(!bare && a.state == .verificando)
        let withReason = a.go(.bloqueado, block: BayBlock(.testes, detail: ["X falhou"]))
        #expect(withReason && a.blockedReason?.kind == .testes)
    }

    @Test func leavingBlockedClearsReasonKeepsPrecheck() {
        var a = bay(.bloqueado); a.blockedReason = BayBlock(.baseMudou); a.precheck = precheck()
        let toPronto = a.go(.pronto)
        #expect(toPronto && a.state == .pronto && a.blockedReason == nil && a.precheck == precheck())
        let toCheck = a.go(.verificando)
        #expect(toCheck && a.precheck == precheck())
    }

    @Test func recoverVerificandoToPronto() {
        var v = bay(.verificando); v.precheck = precheck()
        var b = bay(.bloqueado); b.blockedReason = BayBlock(.conflito, detail: ["f"])
        var w = Workspace(id: UUID(), name: "w"); w.bays = [v, b, bay(.ativo)]
        w.recoverBays()
        #expect(w.bays.map(\.state) == [.pronto, .bloqueado, .ativo])
        #expect(w.bays[0].precheck == precheck() && w.bays[0].name == "x" && w.bays[1] == b)
    }

    @Test func precheckMatches() {
        let p = precheck()
        #expect(p.matches(base: "b1", head: "h1", mode: .squash))
        #expect(!p.matches(base: "b2", head: "h1", mode: .squash))
        #expect(!p.matches(base: "b1", head: "h2", mode: .squash))
        #expect(!p.matches(base: "b1", head: "h1", mode: .merge))
    }

    @Test func treeHash64Accepted() throws {
        var a = bay(); a.precheck = precheck(); a.precheck?.treeHash = String(repeating: "0f", count: 32)
        #expect(try decode(json(a)).precheck == a.precheck)
    }

    @Test func labels() {
        #expect(Bay.State.allCases.map(\.label).count == 7)
        #expect(Set(Bay.State.allCases.map(\.label)).count == 7)
    }
}
