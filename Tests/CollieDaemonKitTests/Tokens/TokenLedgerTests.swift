import Testing
import Foundation
@testable import CollieDaemonKit

/// A clock the test moves by hand.
private final class Clock: @unchecked Sendable {
    var now: Date
    init(_ t: TimeInterval) { now = Date(timeIntervalSince1970: t) }
}

private struct Root {
    let url = URL(fileURLWithPath: "/tmp/collie-tokledger-\(UUID().uuidString.prefix(8))")
    var ledger: URL { url.appendingPathComponent("metrics/tokens.jsonl") }
    var offsets: URL { url.appendingPathComponent("metrics/tokens-offsets.json") }
    func text(_ f: URL) -> String { (try? String(contentsOf: f, encoding: .utf8)) ?? "" }
    func cleanup() { try? FileManager.default.removeItem(at: url) }
}

private let day: TimeInterval = 86_400
private let t0: TimeInterval = 1_797_760_800   // 2026-12-20T10:00:00Z

private func entry(_ session: String = "sess-raw-1", at: TimeInterval = t0, turn: Int = 1, id: String = "m1") -> LedgerEntry {
    LedgerEntry(TokenTurn(messageId: id, at: at, model: "claude-opus-5-5", input: 10, output: 20, cacheRead: 300, cacheWrite: 40,
                          toolOut: 5, userTurn: turn, sidechain: false), session: session, agent: "claude", paddock: "collie")
}

/// Token cost visualizer, Task 2: `<root>/metrics/tokens.jsonl`, counts only, rotated and pruned like `context.jsonl`.
@Suite struct TokenLedgerTests {
    @Test func appendsOneLinePerEntry() async throws {
        let r = Root(); defer { r.cleanup() }
        let l = TokenLedger(root: r.url, now: { Date(timeIntervalSince1970: t0) })
        await l.append([entry(id: "a"), entry(id: "b")])
        await l.append([entry(turn: 2, id: "c")])
        #expect(r.text(r.ledger).split(separator: "\n").count == 3)
        let all = await l.entries(since: nil)
        #expect(all.map(\.turn) == [1, 1, 2])
        // the call's window: input + cache read + cache write; src transcript
        #expect(all[0].window == 350 && all[0].src == "transcript" && all[0].toolOut == 5)
        #expect(await l.entries(since: Date(timeIntervalSince1970: t0 + 1)).isEmpty)
    }

    @Test func rotatesAtMaxBytes() async throws {
        let r = Root(); defer { r.cleanup() }
        let line = try JSONEncoder().encode(entry()).count + 1
        let l = TokenLedger(root: r.url, now: { Date(timeIntervalSince1970: t0) }, maxBytes: line * 3)
        for i in 0..<3 { await l.append([entry(id: "a\(i)")]) }
        #expect(!FileManager.default.fileExists(atPath: r.ledger.path + ".1"))
        await l.append([entry(id: "b")])   // the fourth line rotates: three in .1, one new
        #expect(r.text(URL(fileURLWithPath: r.ledger.path + ".1")).split(separator: "\n").count == 3)
        #expect(r.text(r.ledger).split(separator: "\n").count == 1)
        for i in 0..<3 { await l.append([entry(id: "c\(i)")]) }   // rotates again: the one old file is replaced
        #expect(r.text(URL(fileURLWithPath: r.ledger.path + ".1")).split(separator: "\n").count == 3)
        #expect(!FileManager.default.fileExists(atPath: r.ledger.path + ".2"))
        #expect(await l.entries(since: nil).count == 4)
    }

    @Test func dropsEntriesOlderThan90DaysAtRotation() async throws {
        let r = Root(); defer { r.cleanup() }
        let clock = Clock(t0 + 100 * day)
        let line = try JSONEncoder().encode(entry()).count + 1
        let l = TokenLedger(root: r.url, now: { clock.now }, maxBytes: line * 3)
        await l.append([entry(at: t0, id: "old"), entry(at: t0 + 20 * day, id: "recent")])   // 100 and 80 days old
        await l.append([entry(at: t0 + 99 * day, id: "x"), entry(at: t0 + 99 * day, id: "y")])   // rotates first
        let all = await l.entries(since: nil)
        #expect(all.map(\.at) == [t0 + 20 * day, t0 + 99 * day, t0 + 99 * day])
    }

    @Test func pausedAppendsNothing() async throws {
        let r = Root(); defer { r.cleanup() }
        let l = TokenLedger(root: r.url, now: { Date(timeIntervalSince1970: t0) })
        await l.setPaused(true)
        #expect(await l.paused)
        await l.append([entry()])
        #expect(!FileManager.default.fileExists(atPath: r.ledger.path))
        // the switch survives a reopen (a privacy choice is not forgotten at restart)
        let again = TokenLedger(root: r.url, now: { Date(timeIntervalSince1970: t0) })
        #expect(await again.paused)
        await again.setPaused(false)
        await again.append([entry()])
        #expect(await again.entries(since: nil).count == 1)
    }

    /// The lead's call: clear drops the lines but keeps the read marks, so a re-read (or a restart) never brings the
    /// cleared history back.
    @Test func clearKeepsOffsetsSoHistoryDoesNotReturn() async throws {
        let r = Root(); defer { r.cleanup() }
        let line = try JSONEncoder().encode(entry()).count + 1
        let l = TokenLedger(root: r.url, now: { Date(timeIntervalSince1970: t0) }, maxBytes: line * 2)
        await l.append([entry(id: "a"), entry(id: "b")]); await l.append([entry(id: "c")])   // .1 exists
        await l.setOffset(session: "sess-raw-1", offset: 99, userTurn: 3)
        await l.clear()
        for p in [r.ledger.path, r.ledger.path + ".1"] { #expect(!FileManager.default.fileExists(atPath: p), "\(p)") }
        #expect(await l.entries(since: nil).isEmpty)
        #expect(await l.offset(session: "sess-raw-1")?.offset == 99)
        let reopened = TokenLedger(root: r.url)
        #expect(await reopened.offset(session: "sess-raw-1")?.offset == 99)   // a restart rereads from the mark, never from 0
    }

    @Test func offsetsSurviveReopen() async throws {
        let r = Root(); defer { r.cleanup() }
        let l = TokenLedger(root: r.url, now: { Date(timeIntervalSince1970: t0) })
        #expect(await l.offset(session: "s1") == nil)
        await l.setOffset(session: "s1", offset: 1234, userTurn: 7)
        let again = TokenLedger(root: r.url, now: { Date(timeIntervalSince1970: t0) })
        let o = try #require(await again.offset(session: "s1"))
        #expect(o.offset == 1234 && o.userTurn == 7)
        #expect(await again.offset(session: "s2") == nil)
    }

    @Test func sessionIsHashedNotRaw() async throws {
        let r = Root(); defer { r.cleanup() }
        let l = TokenLedger(root: r.url, now: { Date(timeIntervalSince1970: t0) })
        await l.append([entry("4f0c-raw-session-id")])
        await l.setOffset(session: "4f0c-raw-session-id", offset: 1, userTurn: 1)
        for f in [r.ledger, r.offsets] {
            let s = r.text(f)
            #expect(!s.isEmpty && !s.contains("4f0c-raw-session-id") && !s.contains("collie\""), "\(s)")
        }
        let e = try #require(await l.entries(since: nil).first)
        #expect(e.session == ContextMetrics.hash("4f0c-raw-session-id") && e.paddock == ContextMetrics.hash("collie"))
        // the file is the owner's only
        let attrs = try FileManager.default.attributesOfItem(atPath: r.ledger.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test func terminalIsHashedAndOldLinesDecode() throws {
        let tid = UUID()
        let e = LedgerEntry(TokenTurn(messageId: "m", at: t0, model: nil, input: 1, output: 1, cacheRead: 0, cacheWrite: 0, toolOut: 0,
                                      userTurn: 1, sidechain: false), session: "raw-s", agent: "claude", paddock: "collie", terminal: tid)
        #expect(e.terminal == TokenLedger.terminalKey(tid) && e.terminal.count == 8)
        #expect(e.session == TokenLedger.sessionKey(raw: "raw-s"))
        let json = String(decoding: try ContextMetrics.encoder.encode(e), as: UTF8.self)
        #expect(!json.contains(tid.uuidString))
        // a line written before the field existed
        let old = #"{"agent":"claude","at":1,"cacheRead":0,"cacheWrite":0,"input":1,"output":1,"paddock":"0f0f0f0f","session":"a1b2c3d4","sidechain":false,"src":"transcript","toolOut":0,"turn":1,"window":1}"#
        #expect(try JSONDecoder().decode(LedgerEntry.self, from: Data(old.utf8)).terminal == "")
    }
}
