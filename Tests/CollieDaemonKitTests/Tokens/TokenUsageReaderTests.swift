import Testing
import Foundation
@testable import CollieDaemonKit

/// A temp folder for transcripts written by a test; `cleanup` removes it.
private struct Dir {
    let url = URL(fileURLWithPath: "/tmp/collie-tokread-\(UUID().uuidString.prefix(8))")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    func file(_ lines: [String], partial: String? = nil) throws -> URL {
        let f = url.appendingPathComponent("s.jsonl")
        try (lines.map { $0 + "\n" }.joined() + (partial ?? "")).write(to: f, atomically: true, encoding: .utf8)
        return f
    }
    func cleanup() { try? FileManager.default.removeItem(at: url) }
}

/// Counts and ids only: the fixture's text is a marker, never a real prompt.
private let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/transcripts/claude-session.jsonl")
private let marker = "FIXTURE-TEXT-NOT-KEPT"

private func assistant(_ id: String, input: Int = 1, output: Int = 1, sidechain: Bool = false) -> String {
    #"{"type":"assistant","isSidechain":\#(sidechain),"timestamp":"2026-12-20T10:00:00.000Z","message":{"id":"\#(id)","model":"claude-opus-5-5","role":"assistant","content":[{"type":"text","text":"\#(marker)"}],"usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#
}
private let prompt = #"{"type":"user","isSidechain":false,"timestamp":"2026-12-20T10:00:00.000Z","message":{"role":"user","content":"\#(marker)"}}"#

private func readAll(_ url: URL, from offset: UInt64 = 0) -> (turns: [TokenTurn], end: UInt64, userTurn: Int)? {
    var seen = Set<String>(), userTurn = 0
    guard let r = TokenUsageReader.read(url, from: offset, seen: &seen, userTurn: &userTurn) else { return nil }
    return (r.turns, r.end, userTurn)
}

/// Token cost visualizer, Task 1: one `TokenTurn` per API call of a Claude transcript, counts only.
@Suite struct TokenUsageReaderTests {
    @Test func streamedMessageCountsOnce() throws {
        let r = try #require(readAll(fixture))
        #expect(r.turns.filter { $0.messageId == "msg_01" }.count == 1)
        #expect(r.turns.map(\.messageId) == ["msg_01", "msg_02", "msg_s1", "msg_03"])
        // across two reads too: the id seen on the first read is not counted again
        let d = try Dir(); defer { d.cleanup() }
        let f = try d.file([assistant("m1")])
        var seen = Set<String>(), ut = 0
        let first = try #require(TokenUsageReader.read(f, from: 0, seen: &seen, userTurn: &ut))
        _ = try d.file([assistant("m1"), assistant("m1")])
        let second = try #require(TokenUsageReader.read(f, from: first.end, seen: &seen, userTurn: &ut))
        #expect(first.turns.count == 1 && second.turns.isEmpty)
    }

    @Test func usageKeysMap() throws {
        let r = try #require(readAll(fixture))
        let t = try #require(r.turns.first)
        #expect(t.input == 10 && t.output == 200 && t.cacheRead == 0 && t.cacheWrite == 5000)
        #expect(t.model == "claude-opus-5-5")
        #expect(t.at == 1_797_760_805)   // 2026-12-20T10:00:05Z
        let t2 = r.turns[1]
        #expect(t2.input == 3 && t2.output == 50 && t2.cacheRead == 5000 && t2.cacheWrite == 400)
    }

    @Test func userPromptStartsANewTurn() throws {
        let r = try #require(readAll(fixture))
        #expect(r.turns.map(\.userTurn) == [1, 1, 1, 2])
        #expect(r.userTurn == 2)
    }

    @Test func toolResultIsNotATurnButCountsToolOut() throws {
        let r = try #require(readAll(fixture))
        // the 400-byte tool_result is read by msg_02, the call after it; it does not start a user turn
        #expect(r.turns.map(\.toolOut) == [0, 100, 0, 0])
        #expect(r.turns[1].userTurn == 1)
    }

    @Test func sidechainIsFlagged() throws {
        let r = try #require(readAll(fixture))
        #expect(r.turns.map(\.sidechain) == [false, false, true, false])
        // the sub-agent's own prompt is not the user's: no new turn, no new session
        #expect(r.turns[2].userTurn == 1)
    }

    @Test func partialLastLineWaits() throws {
        let d = try Dir(); defer { d.cleanup() }
        let full = assistant("m2")
        let f = try d.file([assistant("m1")], partial: String(full.prefix(40)))
        var seen = Set<String>(), ut = 0
        let r = try #require(TokenUsageReader.read(f, from: 0, seen: &seen, userTurn: &ut))
        #expect(r.turns.map(\.messageId) == ["m1"])
        #expect(r.end == UInt64(assistant("m1").utf8.count + 1))
        // the line completes: the next read picks it up from `end`
        _ = try d.file([assistant("m1"), full])
        let next = try #require(TokenUsageReader.read(f, from: r.end, seen: &seen, userTurn: &ut))
        #expect(next.turns.map(\.messageId) == ["m2"])
    }

    @Test func rewrittenFileRestartsAtZero() throws {
        let d = try Dir(); defer { d.cleanup() }
        let f = try d.file([prompt, assistant("m1"), assistant("m2"), prompt, assistant("m3")])
        var seen = Set<String>(), ut = 0
        let first = try #require(TokenUsageReader.read(f, from: 0, seen: &seen, userTurn: &ut))
        #expect(first.turns.count == 3 && ut == 2)
        // rewritten shorter (resumed): from 0 again, the ids already seen are not counted twice, the turn count is redone
        _ = try d.file([prompt, assistant("m1"), assistant("m4")])
        let again = try #require(TokenUsageReader.read(f, from: first.end, seen: &seen, userTurn: &ut))
        #expect(again.turns.map(\.messageId) == ["m4"])
        #expect(again.turns.first?.userTurn == 1 && ut == 1)
        #expect(again.end < first.end)
    }

    @Test func hugeLineIsBounded() throws {
        let d = try Dir(); defer { d.cleanup() }
        let big = String(repeating: "y", count: 1 << 20)
        let tool = #"{"type":"user","isSidechain":false,"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":[{"type":"text","text":"\#(big)"}]}]}}"#
        let f = try d.file([prompt, tool, assistant("m1")])
        let r = try #require(readAll(f))
        #expect(r.turns.count == 1 && r.turns[0].toolOut == (1 << 20) / 4)
        // nothing of the line is kept: one turn encodes small
        #expect(try JSONEncoder().encode(r.turns).count < 512)
        // over the cap: no read at all
        var seen = Set<String>(), ut = 0
        #expect(TokenUsageReader.maxBytes == 8 << 20)
        #expect(TokenUsageReader.read(f, from: 0, maxBytes: 1024, seen: &seen, userTurn: &ut) == nil)
    }

    @Test func noTextEverCarried() throws {
        let r = try #require(readAll(fixture))
        let json = String(decoding: try JSONEncoder().encode(r.turns), as: UTF8.self)
        #expect(!json.contains(marker) && !json.contains("FIXTURE") && !json.contains(#""Read""#) && !json.contains("tu_1"), "\(json)")
    }

    @Test func unreadableIsNil() {
        var seen = Set<String>(), ut = 0
        #expect(TokenUsageReader.read(URL(fileURLWithPath: "/tmp/collie-tokread-gone.jsonl"), from: 0, seen: &seen, userTurn: &ut) == nil)
    }
}
