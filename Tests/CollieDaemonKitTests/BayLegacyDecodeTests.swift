import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// b1: every persisted type whose key was renamed decodes the new key and the old one (new first), and encodes only the
/// new; an old bay that does not decode never takes the workspace with it.
@Suite struct BayLegacyDecodeTests {
    private let id = UUID(), other = UUID()
    private let sha = String(repeating: "a", count: 40)

    private func obj(_ v: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as? [String: Any])
    }
    private func decode<T: Decodable>(_ t: T.Type, _ o: [String: Any]) throws -> T {
        try JSONDecoder().decode(t, from: JSONSerialization.data(withJSONObject: o))
    }
    /// `o` with its key `new` moved to `old`.
    private func moved(_ o: [String: Any], _ new: String, _ old: String) -> [String: Any] {
        var o = o; o[old] = o[new]; o[new] = nil; return o
    }
    private func keys(_ v: some Encodable) throws -> Set<String> { Set(try obj(v).keys) }
    private func bay(_ n: String, id: UUID = UUID()) -> Bay {
        Bay(id: id, name: n, paddockId: UUID(), branch: "collie/bay/\(n)", base: "abc", path: "/r/.collie/paddocks/bay-\(n)",
            createdAt: Date(timeIntervalSince1970: 1_000))
    }

    @Test func terminalRecordReadsTheOldId() throws {
        var t = TerminalRecord(id: UUID(), name: "t", preset: .shell, command: nil, cwd: "/", isShepherd: false)
        t.bayId = id
        let new = try obj(t), old = moved(new, "bayId", "andarId")
        #expect(try decode(TerminalRecord.self, new).bayId == id && decode(TerminalRecord.self, old).bayId == id)
        var both = old; both["bayId"] = other.uuidString
        #expect(try decode(TerminalRecord.self, both).bayId == other, "both: the new one")
        var none = new; none["bayId"] = nil
        #expect(try decode(TerminalRecord.self, none).bayId == nil, "neither: none, as before")
        #expect(try keys(decode(TerminalRecord.self, old)).isDisjoint(with: ["andarId"]) && keys(t).contains("bayId"))
    }

    @Test func workReadsTheOldId() throws {
        let w = Work(title: "w", terminalId: UUID(), paddockId: UUID(), bayId: id)
        let new = try obj(w), old = moved(new, "bayId", "andarId")
        #expect(try decode(Work.self, old).bayId == id && decode(Work.self, new).bayId == id)
        var both = old; both["bayId"] = other.uuidString
        #expect(try decode(Work.self, both).bayId == other)
        #expect(try decode(Work.self, moved(new, "bayId", "x")).bayId == nil)
        #expect(try !keys(decode(Work.self, old)).contains("andarId"))
    }

    @Test func precheckReadsTheOldHead() throws {
        let p = BayPrecheck(baseCommit: "b", bayHead: "h", treeHash: sha, mode: .merge, tests: "t", at: Date(timeIntervalSince1970: 5))
        let new = try obj(p), old = moved(new, "bayHead", "andarHead")
        #expect(try decode(BayPrecheck.self, old) == p && decode(BayPrecheck.self, new) == p)
        var both = old; both["bayHead"] = "n"
        #expect(try decode(BayPrecheck.self, both).bayHead == "n")
        #expect(throws: DecodingError.self, "neither: still required") { try decode(BayPrecheck.self, moved(new, "bayHead", "x")) }
        #expect(try keys(decode(BayPrecheck.self, old)).contains("bayHead") && !keys(p).contains("andarHead"))
    }

    @Test func decisionReadsTheOldHead() throws {
        let c = BayDecision(bayHead: "h", baseCommit: "b", treeHash: sha, reasons: ["r"], stats: .init(files: 1, lines: 2),
                            curator: ["c"], createdAt: Date(timeIntervalSince1970: 9))
        let new = try obj(c), old = moved(new, "bayHead", "andarHead")
        #expect(try decode(BayDecision.self, old) == c && decode(BayDecision.self, new) == c)
        var both = old; both["bayHead"] = "n"
        #expect(try decode(BayDecision.self, both).bayHead == "n")
        #expect(throws: DecodingError.self) { try decode(BayDecision.self, moved(new, "bayHead", "x")) }
        #expect(try !keys(decode(BayDecision.self, old)).contains("andarHead"))
    }

    @Test func orphanWarningReadsTheOldId() throws {
        let w = BayOrphanWarning(bayId: id, paddockPath: "/p", motivo: "m", baseCommit: "b", markerKept: true, message: "x")
        let new = try obj(w), old = moved(new, "bayId", "andarId")
        #expect(try decode(BayOrphanWarning.self, old) == w && decode(BayOrphanWarning.self, new) == w)
        var both = old; both["bayId"] = other.uuidString
        #expect(try decode(BayOrphanWarning.self, both).bayId == other)
        #expect(try !keys(decode(BayOrphanWarning.self, old)).contains("andarId"))
    }

    @Test func landMarkerReadsTheOldKeys() throws {
        let m = BayLandMarker(bay: id, paddockPath: "/p", branch: "collie/p", baseCommit: "b", bayHead: "h", made: "m", daemon: other, tree: sha)
        let new = try obj(m), old = moved(moved(new, "bay", "andar"), "bayHead", "andarHead")
        #expect(try decode(BayLandMarker.self, old) == m && decode(BayLandMarker.self, new) == m)
        var both = old; both["bay"] = other.uuidString
        #expect(try decode(BayLandMarker.self, both).bay == other)
        #expect(try keys(decode(BayLandMarker.self, old)) == keys(m) && keys(m).isDisjoint(with: ["andar", "andarHead"]))
    }

    @Test func workspaceReadsTheOldListAndWritesTheNew() throws {
        var ws = Workspace(id: UUID(), name: "w")
        ws.bays = [bay("x", id: id), bay("y")]
        let new = try obj(ws), old = moved(new, "bays", "andares")
        #expect(try decode(Workspace.self, old).bays == ws.bays && decode(Workspace.self, new).bays == ws.bays)
        var both = old; both["bays"] = [try obj(bay("z"))]
        #expect(try decode(Workspace.self, both).bays.map(\.name) == ["z"], "both: the new one")
        #expect(try decode(Workspace.self, moved(new, "bays", "x")).bays.isEmpty)
        let back = try keys(decode(Workspace.self, old))
        #expect(back.contains("bays") && !back.contains("andares"))
    }

    @Test func anUnreadableOldBayLosesOnlyItself() throws {
        var ws = Workspace(id: UUID(), name: "w")
        ws.bays = [bay("x"), bay("y")]
        var old = moved(try obj(ws), "bays", "andares")
        var rows = try #require(old["andares"] as? [Any])
        rows.insert(["name": "bad", "nonsense": true], at: 1)
        old["andares"] = rows
        let back = try decode(Workspace.self, old)
        #expect(back.bays.map(\.name) == ["x", "y"] && back.unreadableBays == ["bad"] && back.name == "w")
        old["andares"] = "not a list"
        #expect(try decode(Workspace.self, old).bays.isEmpty, "the whole key unreadable: none, never the workspace")
    }

    @Test func anOldBayWithAnOldPrecheckKeepsIt() throws {
        var a = bay("x")
        a.state = .pronto
        a.precheck = BayPrecheck(baseCommit: "b", bayHead: "h", treeHash: sha, mode: .merge, tests: "t", at: Date(timeIntervalSince1970: 5))
        a.decision = BayDecision(bayHead: "h", baseCommit: "b", treeHash: sha, reasons: [], createdAt: Date(timeIntervalSince1970: 9))
        var row = try obj(a)
        row["precheck"] = moved(try #require(row["precheck"] as? [String: Any]), "bayHead", "andarHead")
        row["decision"] = moved(try #require(row["decision"] as? [String: Any]), "bayHead", "andarHead")
        #expect(try decode(Bay.self, row) == a, "never silently dropped as unreadable")
    }

    @Test func snapshotReadsTheOldKeys() throws {
        let w = BayOrphanWarning(bayId: id, paddockPath: "/p", motivo: "m", baseCommit: "b", markerKept: false, message: "x")
        let s = WorkspaceSnapshot(terminals: [], connections: [], badges: [:], bays: [bay("x")], bayWarnings: [w])
        let old = moved(moved(try obj(s), "bays", "andares"), "bayWarnings", "andarWarnings")
        #expect(try decode(WorkspaceSnapshot.self, old) == s)
        #expect(try keys(s).isDisjoint(with: ["andares", "andarWarnings"]))
    }

    @Test func eventsReadTheOldTags() throws {
        let a = bay("x", id: id)
        let w = BayOrphanWarning(bayId: id, paddockPath: "/p", motivo: "m", baseCommit: "b", markerKept: false, message: "x")
        let pairs: [(WorkspaceEvent, String, String)] = [(.bay(a), "bay", "andar"), (.bayRemoved(id), "bayRemoved", "andarRemoved"),
                                                         (.bayWarning(w), "bayWarning", "andarWarning"),
                                                         (.bayWarningRemoved(id), "bayWarningRemoved", "andarWarningRemoved")]
        for (e, new, old) in pairs {
            var o = try obj(e)
            #expect(o["t"] as? String == new, "written with the new tag")
            o["t"] = old
            #expect(try decode(WorkspaceEvent.self, o) == e, "\(old)")
        }
    }
}
