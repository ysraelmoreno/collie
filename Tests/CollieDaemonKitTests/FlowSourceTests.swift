import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private actor CountingSource: FlowSource {
    private(set) var claims: [String] = []
    private var failNext = false
    func failOnce() { failNext = true }
    func discover() async throws -> FlowDiscovery { FlowDiscovery() }
    func list(query: String) async throws -> [FlowItem] { [] }
    func claim(_ item: FlowItem) async throws {
        if failNext { failNext = false; throw ProtocolError(code: .unavailable, message: "down") }
        claims.append(item.id)
    }
    func report(_ item: FlowItem, _ event: FlowStatusEvent) async throws {}
    func close(_ item: FlowItem, _ result: FlowCloseResult) async throws {}
}

@Suite struct FlowSourceTests {
    private func item(_ id: String, author: String? = "maintainer-a", version: String? = "1", body: String = "b") -> FlowItem {
        FlowItem(id: id, title: "T\(id)", body: body, author: author, version: version)
    }

    @Test func statusAndCloseWordsAreStable() {
        #expect(FlowStatusEvent.allCases.map(\.rawValue) == ["started", "inProgress", "needsHuman", "failed", "done"])
        #expect(FlowCloseResult.allCases.map(\.rawValue) == ["done", "failed", "deferred"])
    }

    @Test func authorOutsideTheListDoesNotPass() async throws {
        let intake = try FlowIntake(accept: FlowAccept(authors: ["Maintainer-A"]))
        let got = await intake.admit([item("1"), item("2", author: "stranger"), item("3", author: nil), item("4", author: "@maintainer-a")])
        #expect(got.map(\.id) == ["1", "4"])
        let seen = await intake.seenVersions
        #expect(seen["2"] == nil && seen["3"] == nil)
    }

    @Test func unverifiedLetsEveryoneIn() async throws {
        let intake = try FlowIntake(accept: FlowAccept(unverified: true))
        let got = await intake.admit([item("1", author: nil), item("2", author: "stranger")])
        #expect(got.count == 2)
    }

    @Test func noFilterAndNotUnverifiedIsAValidationError() {
        #expect(throws: ProtocolError.self) { _ = try FlowIntake(accept: FlowAccept()) }
        #expect(throws: ProtocolError.self) { _ = try FlowIntake(accept: FlowAccept(authors: ["  ", "@"])) }
    }

    @Test func hugeBodyIsTruncated() async throws {
        let intake = try FlowIntake(accept: FlowAccept(authors: ["maintainer-a"]))
        let body = String(repeating: "ação ", count: 1_100_000)
        let got = try #require(await intake.admit([item("1", body: body)]).first)
        #expect(got.body.utf8.count <= FlowLimits.body)
        #expect(got.body.hasSuffix("…") && got.body.hasPrefix("ação ação"))
    }

    @Test func bodyKeepsLinesButLosesEscapes() async throws {
        let intake = try FlowIntake(accept: FlowAccept(authors: ["maintainer-a"]))
        let got = try #require(await intake.admit([item("1", body: "a\r\nb\u{1b}[31m\tc\u{202E}d")]).first)
        #expect(got.body == "a\nb [31m\tc d")
    }

    @Test func hostileTitleIsSanitized() async throws {
        let intake = try FlowIntake(accept: FlowAccept(authors: ["maintainer-a"]))
        var hostile = item("1")
        hostile.title = "ok\n\u{1b}[31mred\u{7}\u{202E}" + String(repeating: "x", count: 5_000)
        hostile.labels = (0..<80).map { "l\($0)\n" }
        hostile.url = "javascript:alert(1)"
        hostile.fields = ["k\u{1b}": "v\nw"]
        let got = try #require(await intake.admit([hostile]).first)
        #expect(got.title.count <= FlowLimits.title && got.title.hasSuffix("…") && got.title.hasPrefix("ok [31mred x"))
        #expect(!got.title.contains("\n") && !got.title.unicodeScalars.contains { $0.value < 0x20 })
        #expect(got.labels.count == FlowLimits.labels && got.labels[0] == "l0")
        #expect(got.url == nil)
        #expect(got.fields == ["k": "v w"])
    }

    @Test func shortTitleIsKeptWhole() async throws {
        let intake = try FlowIntake(accept: FlowAccept(authors: ["maintainer-a"]))
        let got = try #require(await intake.admit([FlowItem(id: "1", title: "  Fix   the bug ", author: "maintainer-a", version: "1")]).first)
        #expect(got.title == "Fix the bug")
    }

    @Test func sameVersionDoesNotEnterAgain() async throws {
        let intake = try FlowIntake(accept: FlowAccept(authors: ["maintainer-a"]))
        #expect(await intake.admit([item("1"), item("1")]).count == 1)
        #expect(await intake.admit([item("1")]).isEmpty)
        #expect(await intake.admit([item("1", version: "2")]).count == 1)
        await intake.forget("1")
        #expect(await intake.admit([item("1", version: "2")]).count == 1)
    }

    @Test func seenVersionsSurviveARestart() async throws {
        let first = try FlowIntake(accept: FlowAccept(authors: ["maintainer-a"]))
        _ = await first.admit([item("1")])
        let second = try FlowIntake(accept: FlowAccept(authors: ["maintainer-a"]), seen: await first.seenVersions)
        #expect(await second.admit([item("1")]).isEmpty)
    }

    @Test func claimIsIdempotent() async throws {
        let intake = try FlowIntake(accept: FlowAccept(authors: ["maintainer-a"]))
        let source = CountingSource()
        let it = item("1")
        try await intake.claim(it, via: source)
        try await intake.claim(it, via: source)
        #expect(await source.claims == ["1"])
        try await intake.claim(item("1", version: "2"), via: source)
        #expect(await source.claims == ["1", "1"])
    }

    @Test func failedClaimCanBeTriedAgain() async throws {
        let intake = try FlowIntake(accept: FlowAccept(authors: ["maintainer-a"]))
        let source = CountingSource()
        await source.failOnce()
        await #expect(throws: ProtocolError.self) { try await intake.claim(item("1"), via: source) }
        try await intake.claim(item("1"), via: source)
        #expect(await source.claims == ["1"])
    }

    @Test func itemDecodesLeniently() throws {
        let json = #"{"id": 42, "title": "t", "labels": ["a", 3, {"x": 1}], "fields": {"n": 1, "ok": true, "o": {"z": 1}}, "version": 7}"#
        let it = try JSONDecoder().decode(FlowItem.self, from: Data(json.utf8))
        #expect(it.id == "42" && it.body == "" && it.labels == ["a", "3"] && it.version == "7")
        #expect(it.fields == ["n": "1", "ok": "true"])
        #expect(throws: (any Error).self) { _ = try JSONDecoder().decode(FlowItem.self, from: Data(#"{"title": "no id"}"#.utf8)) }
    }
}
