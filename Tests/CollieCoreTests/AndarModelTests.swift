import Testing
import Foundation
@testable import CollieCore

/// Andares a1: the `Andar` record and `Workspace.andares`, read back without loss and never at the workspace's cost.
@Suite struct AndarModelTests {
    private func andar(_ state: Andar.State = .pronto) -> Andar {
        Andar(name: "x", paddockId: UUID(), branch: "collie/andar/x", base: "abc1234", path: "/r/.collie/paddocks/andar-x",
              createdAt: Date(timeIntervalSince1970: 1_700_000_000), state: state)
    }

    @Test func roundTrip() throws {
        var w = Workspace(id: UUID(), name: "w")
        w.andares = [andar()]
        let back = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(w))
        #expect(back.andares == w.andares && back == w)
    }

    @Test func oldWorkspaceOpensEmpty() throws {
        let json = #"{"schemaVersion":3,"id":"\#(UUID())","name":"w","terminals":[],"connections":[]}"#
        let w = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
        #expect(w.andares.isEmpty)
        #expect(!String(decoding: try JSONEncoder().encode(w), as: UTF8.self).contains("andares"))
    }

    @Test func unreadableAndaresKeepTerminals() throws {
        let t = #"{"id":"\#(UUID())","name":"bob","preset":"claude","cwd":"/tmp","isShepherd":false}"#
        for bad in ["7", #""x""#, #"[{"name":"x"}]"#, "{}"] {
            let json = #"{"schemaVersion":3,"id":"\#(UUID())","name":"keep","terminals":[\#(t)],"connections":[],"andares":\#(bad)}"#
            let w = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
            #expect(w.andares.isEmpty && w.terminals.map(\.name) == ["bob"] && w.name == "keep", "\(bad)")
        }
    }

    @Test func unknownStateIsAtivo() throws {
        let odd = String(decoding: try JSONEncoder().encode(andar()), as: UTF8.self)
            .replacingOccurrences(of: "\"pronto\"", with: "\"voando\"")
        let a = try JSONDecoder().decode(Andar.self, from: Data(odd.utf8))
        #expect(a.state == .ativo && a.name == "x")
    }
}
