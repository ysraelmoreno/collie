import Testing
import Foundation
@testable import CollieCore

/// Bays a1: the `Bay` record and `Workspace.bays`, read back without loss and never at the workspace's cost.
@Suite struct BayModelTests {
    private func bay(_ state: Bay.State = .pronto) -> Bay {
        Bay(name: "x", paddockId: UUID(), branch: "collie/bay/x", base: "abc1234", path: "/r/.collie/paddocks/bay-x",
              createdAt: Date(timeIntervalSince1970: 1_700_000_000), state: state)
    }

    @Test func roundTrip() throws {
        var w = Workspace(id: UUID(), name: "w")
        w.bays = [bay()]
        let back = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(w))
        #expect(back.bays == w.bays && back == w)
    }

    @Test func oldWorkspaceOpensEmpty() throws {
        let json = #"{"schemaVersion":3,"id":"\#(UUID())","name":"w","terminals":[],"connections":[]}"#
        let w = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
        #expect(w.bays.isEmpty)
        #expect(!String(decoding: try JSONEncoder().encode(w), as: UTF8.self).contains("bays"))
    }

    @Test func unreadableBaysKeepTerminals() throws {
        let t = #"{"id":"\#(UUID())","name":"bob","preset":"claude","cwd":"/tmp","isShepherd":false}"#
        for bad in ["7", #""x""#, #"[{"name":"x"}]"#, "{}"] {
            let json = #"{"schemaVersion":3,"id":"\#(UUID())","name":"keep","terminals":[\#(t)],"connections":[],"bays":\#(bad)}"#
            let w = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
            #expect(w.bays.isEmpty && w.terminals.map(\.name) == ["bob"] && w.name == "keep", "\(bad)")
        }
    }

    @Test func unknownStateIsAtivo() throws {
        let odd = String(decoding: try JSONEncoder().encode(bay()), as: UTF8.self)
            .replacingOccurrences(of: "\"pronto\"", with: "\"voando\"")
        let a = try JSONDecoder().decode(Bay.self, from: Data(odd.utf8))
        #expect(a.state == .ativo && a.name == "x")
    }
}
