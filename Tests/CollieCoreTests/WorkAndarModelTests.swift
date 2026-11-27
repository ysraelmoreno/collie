import Testing
import Foundation
@testable import CollieCore

/// Andares w3-1: `Work.andarId`, the loop's andar, on disk and as the loop's context.
@Suite struct WorkAndarModelTests {
    private func roundTrip(_ w: Work) throws -> Work {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode(Work.self, from: e.encode(w))
    }
    private func json(_ w: Work) throws -> [String: Any] {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        return try #require(JSONSerialization.jsonObject(with: e.encode(w)) as? [String: Any])
    }
    private func decode(_ o: [String: Any]) throws -> Work {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode(Work.self, from: JSONSerialization.data(withJSONObject: o))
    }

    @Test func roundTripsTheAndar() throws {
        let a = UUID()
        let w = Work(title: "W", terminalId: UUID(), paddockId: UUID(), branch: "collie/andar/x", andarId: a)
        let back = try roundTrip(w)
        #expect(back.andarId == a && back.id == w.id && back.paddockId == w.paddockId && back.branch == w.branch)
    }

    @Test func anOldWorkWithoutTheKeyOpensWithNil() throws {
        var o = try json(Work(title: "Old", terminalId: UUID(), paddockId: UUID()))
        o["andarId"] = nil
        let w = try decode(o)
        #expect(w.andarId == nil && w.title == "Old")
    }

    @Test func anUnreadableAndarIdKeepsTheWork() throws {
        let pid = UUID()
        var o = try json(Work(title: "Kept", terminalId: UUID(), paddockId: pid))
        o["andarId"] = "not-a-uuid"
        let w = try decode(o)
        #expect(w.andarId == nil && w.title == "Kept" && w.paddockId == pid)
        o["andarId"] = 42
        #expect(try decode(o).andarId == nil)
    }

    @Test func contextIdIsTheAndarElseThePaddockElseNil() {
        let a = UUID(), p = UUID()
        #expect(Work(title: "A", terminalId: UUID(), paddockId: p, andarId: a).contextId == a)
        #expect(Work(title: "P", terminalId: UUID(), paddockId: p).contextId == p)
        #expect(Work(title: "N", terminalId: UUID()).contextId == nil)
    }
}
