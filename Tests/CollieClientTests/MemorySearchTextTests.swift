import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieClient

@Suite struct MemorySearchTextTests {
    private static func hit(_ i: Int, body: String = String(repeating: "word ", count: 400), title: String? = nil,
                            extra: [String: JSONValue] = [:]) -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(String(format: "%08X-0000-4000-8000-%012X", i, i)), "kind": .string("decision"),
            "title": .string(title ?? "Title \(i) " + String(repeating: "long ", count: 40)),
            "subject": .string("subject-\(i)"), "body": .string(body), "status": .string("active"), "scope": .string("project"),
            "file": .string("/var/data/project/.collie/memory/decision/subject-\(i).md"),
            "createdAt": .string("2026-12-01T10:00:00Z"), "updatedAt": .string("2026-12-02T10:00:00Z"),
            "score": .number(0.7925379540821457), "origin": .string("app"), "pinned": .bool(false), "reviewed": .bool(false)]
        o.merge(extra) { _, b in b }
        return .object(o)
    }

    @Test func fiveLongHitsStayUnderTwoKilobytes() throws {
        let out = try #require(MemorySearchText.text(.array((1...5).map { Self.hit($0) })))
        #expect(out.utf8.count < 2_048, "\(out.utf8.count) bytes")
    }

    @Test func eachHitKeepsIdKindTitleAndShortSnippet() throws {
        let out = try #require(MemorySearchText.text(.array([Self.hit(1, body: "First line of the body.\n\nSecond   paragraph " + String(repeating: "x", count: 500), title: "Use Postgres")])))
        #expect(out.contains("00000001-0000-4000-8000-000000000001"))
        #expect(out.contains("decision") && out.contains("Use Postgres"))
        #expect(out.contains("First line of the body. Second paragraph"))
        let snippet = try #require(out.split(separator: "\n").last)
        #expect(snippet.trimmingCharacters(in: .whitespaces).count <= 160)
    }

    @Test func dropsPathsTimestampsAndScores() throws {
        let out = try #require(MemorySearchText.text(.array([Self.hit(1)])))
        #expect(!out.contains("/var/data") && !out.contains("2026-12-01") && !out.contains("0.79") && !out.contains("\"score\""))
    }

    @Test func showsLotStatusAndEnforcementWhenPresent() throws {
        let out = try #require(MemorySearchText.text(.array([Self.hit(1, extra: ["lot": .string("alpha"), "status": .string("superseded"),
                                                                                  "enforced": .string("imposta por lint")])])))
        #expect(out.contains("lot alpha") && out.contains("superseded") && out.contains("imposta por lint"))
        #expect(!(try #require(MemorySearchText.text(.array([Self.hit(2)])))).contains("active"))
    }

    @Test func noHitsSaysSo() {
        #expect(MemorySearchText.text(.array([])) == tr("Nenhuma memória encontrada.", "No memory matches.") + "\n")
    }

    @Test func notASearchResultIsNil() {
        #expect(MemorySearchText.text(.object([:])) == nil)
    }
}
