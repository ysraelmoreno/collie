import Testing
import Foundation
@testable import CollieCore

/// w2-1: the snapshot carries the andares (lenient: an old daemon or an unreadable andar never breaks it), and the
/// `andar`/`andarRemoved` events.
@Suite struct AndarSnapshotTests {
    private func andar(_ n: String) -> Andar {
        Andar(name: n, paddockId: UUID(), branch: "collie/andar/\(n)", base: "abc", path: "/r/.collie/paddocks/andar-\(n)",
              createdAt: Date(timeIntervalSince1970: 1_000), gitDir: "/r/.git/worktrees/andar-\(n)")
    }
    private func roundTrip<T: Codable>(_ v: T) throws -> T { try JSONDecoder().decode(T.self, from: JSONEncoder().encode(v)) }
    private func json(_ d: Data) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: d) as? [String: Any]) }

    @Test func snapshotRoundTripsAndares() throws {
        let s = WorkspaceSnapshot(terminals: [], connections: [], badges: [:], andares: [andar("x"), andar("y")])
        let back = try roundTrip(s)
        #expect(back == s && back.andares.map(\.name) == ["x", "y"])
    }

    @Test func snapshotWithoutKeyOpensEmpty() throws {
        let d = Data(#"{"terminals":[],"connections":[],"badges":{}}"#.utf8)
        let s = try JSONDecoder().decode(WorkspaceSnapshot.self, from: d)
        #expect(s.andares.isEmpty && s.terminals.isEmpty)
    }

    @Test func unreadableAndarLosesOnlyItself() throws {
        let t = TerminalRecord(id: UUID(), name: "t", preset: .shell, command: nil, cwd: "/", isShepherd: false)
        let s = WorkspaceSnapshot(terminals: [t], connections: [], badges: [:], andares: [andar("x"), andar("y")])
        var o = try json(JSONEncoder().encode(s))
        var rows = try #require(o["andares"] as? [Any])
        rows.insert(["name": 7, "nonsense": true], at: 1)   // a row this build cannot read, in the middle
        o["andares"] = rows
        let back = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONSerialization.data(withJSONObject: o))
        #expect(back.andares.map(\.name) == ["x", "y"] && back.terminals.map(\.name) == ["t"])
        o["andares"] = "not a list"   // the whole key unreadable: an empty list, the rest stays
        let worse = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONSerialization.data(withJSONObject: o))
        #expect(worse.andares.isEmpty && worse.terminals.map(\.name) == ["t"])
    }

    @Test func andarEventsRoundTrip() throws {
        let a = andar("x")
        #expect(try roundTrip(WorkspaceEvent.andar(a)) == .andar(a))
        #expect(try roundTrip(WorkspaceEvent.andarRemoved(a.id)) == .andarRemoved(a.id))
        let up = try json(JSONEncoder().encode(WorkspaceEvent.andar(a)))
        #expect(up["t"] as? String == "andar" && up["d"] != nil)
        let gone = try json(JSONEncoder().encode(WorkspaceEvent.andarRemoved(a.id)))
        #expect(gone["t"] as? String == "andarRemoved" && gone["id"] as? String == a.id.uuidString)
    }

    @Test func unknownEventIsOnlyThatEventsError() throws {
        let bad = Data(#"{"t":"futuro","id":"\#(UUID().uuidString)"}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(WorkspaceEvent.self, from: bad) }
        // the next event still reads
        let id = UUID()
        let next = try JSONDecoder().decode(WorkspaceEvent.self, from: Data(#"{"t":"andarRemoved","id":"\#(id.uuidString)"}"#.utf8))
        #expect(next == .andarRemoved(id))
    }
}
