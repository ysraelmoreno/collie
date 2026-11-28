import Testing
import Foundation
@testable import CollieCore

/// w2-1: the snapshot carries the bays (lenient: an old daemon or an unreadable bay never breaks it), and the
/// `bay`/`bayRemoved` events.
@Suite struct BaySnapshotTests {
    private func bay(_ n: String) -> Bay {
        Bay(name: n, paddockId: UUID(), branch: "collie/bay/\(n)", base: "abc", path: "/r/.collie/paddocks/bay-\(n)",
              createdAt: Date(timeIntervalSince1970: 1_000), gitDir: "/r/.git/worktrees/bay-\(n)")
    }
    private func roundTrip<T: Codable>(_ v: T) throws -> T { try JSONDecoder().decode(T.self, from: JSONEncoder().encode(v)) }
    private func json(_ d: Data) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: d) as? [String: Any]) }

    @Test func snapshotRoundTripsBays() throws {
        let s = WorkspaceSnapshot(terminals: [], connections: [], badges: [:], bays: [bay("x"), bay("y")])
        let back = try roundTrip(s)
        #expect(back == s && back.bays.map(\.name) == ["x", "y"])
    }

    @Test func snapshotWithoutKeyOpensEmpty() throws {
        let d = Data(#"{"terminals":[],"connections":[],"badges":{}}"#.utf8)
        let s = try JSONDecoder().decode(WorkspaceSnapshot.self, from: d)
        #expect(s.bays.isEmpty && s.terminals.isEmpty)
    }

    @Test func unreadableBayLosesOnlyItself() throws {
        let t = TerminalRecord(id: UUID(), name: "t", preset: .shell, command: nil, cwd: "/", isShepherd: false)
        let s = WorkspaceSnapshot(terminals: [t], connections: [], badges: [:], bays: [bay("x"), bay("y")])
        var o = try json(JSONEncoder().encode(s))
        var rows = try #require(o["bays"] as? [Any])
        rows.insert(["name": 7, "nonsense": true], at: 1)   // a row this build cannot read, in the middle
        o["bays"] = rows
        let back = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONSerialization.data(withJSONObject: o))
        #expect(back.bays.map(\.name) == ["x", "y"] && back.terminals.map(\.name) == ["t"])
        o["bays"] = "not a list"   // the whole key unreadable: an empty list, the rest stays
        let worse = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONSerialization.data(withJSONObject: o))
        #expect(worse.bays.isEmpty && worse.terminals.map(\.name) == ["t"])
    }

    @Test func bayEventsRoundTrip() throws {
        let a = bay("x")
        #expect(try roundTrip(WorkspaceEvent.bay(a)) == .bay(a))
        #expect(try roundTrip(WorkspaceEvent.bayRemoved(a.id)) == .bayRemoved(a.id))
        let up = try json(JSONEncoder().encode(WorkspaceEvent.bay(a)))
        #expect(up["t"] as? String == "bay" && up["d"] != nil)
        let gone = try json(JSONEncoder().encode(WorkspaceEvent.bayRemoved(a.id)))
        #expect(gone["t"] as? String == "bayRemoved" && gone["id"] as? String == a.id.uuidString)
    }

    @Test func unknownEventIsOnlyThatEventsError() throws {
        let bad = Data(#"{"t":"futuro","id":"\#(UUID().uuidString)"}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(WorkspaceEvent.self, from: bad) }
        // the next event still reads
        let id = UUID()
        let next = try JSONDecoder().decode(WorkspaceEvent.self, from: Data(#"{"t":"bayRemoved","id":"\#(id.uuidString)"}"#.utf8))
        #expect(next == .bayRemoved(id))
    }
}
