import Testing
import Foundation
@testable import CollieDaemonKit

/// Slice 2 of `check` from the transcript: the reverse tail reader and the renderer, on the golden synthetic transcripts
/// (`scripts/dev/claude-check-fixtures.py`, lorem text in the real shapes). Counts and shape, never real text.
private let goldens = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/transcripts/claude-check")

/// A projects dir in a fresh temp folder, real path (the reader compares the descriptor's real path with it).
private func projects() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("cc-\(UUID().uuidString)/projects/-tmp-repo")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    let r = realpath(d.deletingLastPathComponent().path, nil)!
    defer { free(r) }
    return URL(fileURLWithPath: String(cString: r))
}

private func place(_ golden: String, in p: URL) throws -> URL {
    let u = p.appendingPathComponent("-tmp-repo/\(UUID().uuidString).jsonl")
    try FileManager.default.copyItem(at: goldens.appendingPathComponent(golden + ".jsonl"), to: u)
    return u
}

private func write(_ lines: [String], in p: URL, trailingNewline: Bool = true) throws -> URL {
    let u = p.appendingPathComponent("-tmp-repo/\(UUID().uuidString).jsonl")
    try Data((lines.joined(separator: "\n") + (trailingNewline ? "\n" : "")).utf8).write(to: u)
    return u
}

private func view(_ golden: String, maxLines: Int = 200, secrets: Set<String> = []) throws -> ClaudeCheck.View {
    let p = try projects()
    return try #require(ClaudeCheck.read(try place(golden, in: p), projects: p, maxLines: maxLines, secrets: secrets)).view
}

private func lines(_ url: URL) -> [String] {
    (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
}

/// The assistant's text blocks of a golden, as written.
private func assistantTexts(_ golden: String) -> [String] {
    lines(goldens.appendingPathComponent(golden + ".jsonl")).compactMap { l in
        guard let e = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any], e["type"] as? String == "assistant",
              let c = (e["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return nil }
        return c.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.first
    }
}

@Suite struct ClaudeCheckTests {
    @Test func multiBlockMessage() throws {
        let v = try view("multi-block")
        let texts = assistantTexts("multi-block")
        #expect(texts.count == 2)
        #expect(v.lines.filter { $0.hasPrefix("› ") }.count == 1)   // the one human prompt; queue ops, bookkeeping out
        #expect(v.lines.filter { $0.hasPrefix("⏺ ") }.count == 1)
        #expect(v.lines.last?.hasPrefix("⏺ ") == false)
        #expect(v.open.isEmpty)
        for t in texts { #expect(v.lines.joined(separator: "\n").contains(t)) }
    }

    @Test func wordsAreByteExact() throws {
        for g in ["multi-block", "tools", "lifecycle"] {
            let out = try view(g).lines.joined(separator: "\n")
            for t in assistantTexts(g) { #expect(out.contains(t), "\(g)") }
        }
    }

    @Test func toolsMarkersAndInFlight() throws {
        let v = try view("tools")
        let marks = v.lines.filter { $0.hasPrefix("⏺ ") }
        #expect(marks.count == 4)
        #expect(marks[0].hasPrefix("⏺ Read(") && marks[0].hasSuffix(") error"))
        #expect(marks[1].hasPrefix("⏺ ask_result(") && marks[1].hasSuffix(") ok"))   // MCP by short name
        #expect(marks[2].hasPrefix("⏺ Agent(") && marks[2].hasSuffix(") ok"))
        #expect(marks[3].hasPrefix("⏺ Bash(swift build --product lorem) running"))   // one line, call-started time
        #expect(v.open.map(\.name) == ["Bash"])
        #expect(v.open.first?.since != nil)
    }

    @Test func lifecycleMarkers() throws {
        let v = try view("lifecycle")
        #expect(v.lines.first == "— resumed —")
        #expect(v.lines.filter { $0 == "— compacted —" }.count == 1)
        #expect(v.lines.contains("› /clear"))
        #expect(v.lines.contains("› [task completed]"))
        #expect(!v.lines.contains { $0.contains("system-reminder") || $0.contains("continued") })   // meta, summary out
        #expect(v.lines.contains { $0.hasPrefix("⏺ Bash(sleep 100) error") })   // Esc interruption
    }

    @Test func secretsScrubbedBeforeCut() throws {
        let v = try view("secrets", secrets: ["COLLIESECRETVALUE99"])
        let out = v.lines.joined(separator: "\n")
        for s in ["sk-live-loremipsum123456", "abcdefghijklmnop", "zzzzlongsecretvalue", "COLLIESECRETVALUE99", "COLLIESECR"] {
            #expect(!out.contains(s), "\(s)")
        }
    }

    @Test func scrubPrefilterMissesNothing() {
        // the plain-text shortcut: a NUL before the secret, a live secret with no marker, an uppercase Bearer
        #expect(!LotBoards.scrub("a\u{0} sk-abcdefghijk").contains("sk-abcdefghijk"))
        #expect(LotBoards.scrub("plain LIVESECRET99 text", secrets: ["LIVESECRET99"]) == "plain [hidden] text")
        #expect(!LotBoards.scrub("BEARER abcdefghijklmnop").contains("abcdefghijklmnop"))
        #expect(LotBoards.scrub("lorem ipsum dolor") == "lorem ipsum dolor")
    }

    @Test func noTuiGlyphEver() throws {
        for g in ["multi-block", "tools", "lifecycle", "secrets", "partial"] {
            let out = try view(g).lines.joined(separator: "\n")
            for glyph in ["✻", "⏵", "⎿", "Jump to bottom", "\u{0}"] { #expect(!out.contains(glyph), "\(g) \(glyph)") }
        }
    }

    @Test func partialLastLineWaits() throws {
        let p = try projects(), u = try place("partial", in: p)
        let r = try #require(ClaudeCheck.read(u, projects: p, maxLines: 50, secrets: []))
        let size = try #require(try FileManager.default.attributesOfItem(atPath: u.path)[.size] as? UInt64)
        #expect(r.cursor.offset < size)
        #expect(r.view.lines.count == 2)
        // completing the line later: the next read from the cursor sees exactly it
        let h = try FileHandle(forWritingTo: u); try h.seekToEnd(); try h.write(contentsOf: Data("\n".utf8)); try h.close()
        let next = try #require(ClaudeCheck.read(u, projects: p, since: r.cursor, maxLines: 50, secrets: []))
        #expect(!next.reset)
        #expect(next.cursor.offset == size + 1)
    }

    @Test func maxLinesKeepsNewest() throws {
        let p = try projects()
        let all = (0..<50).map { #"{"type":"user","message":{"role":"user","content":"line \#($0)"}}"# }
        let u = try write(all, in: p)
        let v = try #require(ClaudeCheck.read(u, projects: p, maxLines: 5, secrets: [])).view
        #expect(v.lines == (45..<50).map { "› line \($0)" })
    }

    @Test func utf8AcrossBlockBoundaries() throws {
        let p = try projects()
        let text = String(repeating: "é日🐕", count: 40)
        let u = try write((0..<6).map { _ in #"{"type":"user","message":{"role":"user","content":"\#(text)"}}"# }, in: p)
        var got: [String] = []
        _ = ClaudeCheck.tail(u, projects: p, block: 7) { got.append(String(decoding: $0, as: UTF8.self)); return true }
        #expect(got.count == 6)
        #expect(got.allSatisfy { $0.contains(text) })
    }

    @Test func hugeToolResultLineBounded() throws {
        let p = try projects()
        let big = String(repeating: "x", count: 300_000)
        let u = try write([
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"cat big"}}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result","content":"\#(big)","is_error":true}]},"toolUseResult":{"stdout":"\#(big)"}}"#,
        ], in: p)
        var sizes: [Int] = []
        _ = ClaudeCheck.tail(u, projects: p, block: 4096, maxLine: 64 << 10) { sizes.append($0.count); return true }
        #expect(sizes.allSatisfy { $0 < 64 << 10 })
        var raw: [Data] = []
        _ = ClaudeCheck.tail(u, projects: p, block: 4096, maxLine: 64 << 10) { raw.append($0); return true }
        #expect(ClaudeCheck.render(raw.reversed(), secrets: []).lines == ["⏺ Bash(cat big) error"])
    }

    @Test func appendDuringReadIsNextRead() throws {
        let p = try projects()
        let u = try write((0..<20).map { #"{"type":"user","message":{"role":"user","content":"m\#($0)"}}"# }, in: p)
        let size = try #require(try FileManager.default.attributesOfItem(atPath: u.path)[.size] as? UInt64)
        var n = 0
        let r = try #require(ClaudeCheck.tail(u, projects: p, block: 64) { _ in
            if n == 0 {
                let h = try! FileHandle(forWritingTo: u); try! h.seekToEnd()
                try! h.write(contentsOf: Data(#"{"type":"user","message":{"role":"user","content":"late"}}"#.utf8 + [10])); try! h.close()
            }
            n += 1; return true
        })
        #expect(n == 20)
        #expect(r.cursor.offset == size)
        let next = try #require(ClaudeCheck.read(u, projects: p, since: r.cursor, maxLines: 10, secrets: []))
        #expect(next.view.lines == ["› late"])
    }

    @Test func replacedOrTruncatedResets() throws {
        let p = try projects()
        let u = try write([#"{"type":"user","message":{"role":"user","content":"a"}}"#, #"{"type":"user","message":{"role":"user","content":"b"}}"#], in: p)
        let first = try #require(ClaudeCheck.read(u, projects: p, maxLines: 10, secrets: []))
        try Data(#"{"type":"user","message":{"role":"user","content":"c"}}"#.utf8 + [10]).write(to: u)   // atomic: new inode
        let again = try #require(ClaudeCheck.read(u, projects: p, since: first.cursor, maxLines: 10, secrets: []))
        #expect(again.reset)
        #expect(again.view.lines == ["› c"])
        var shorter = again.cursor; shorter.offset += 1000
        #expect(try #require(ClaudeCheck.read(u, projects: p, since: shorter, maxLines: 10, secrets: [])).reset)
    }

    @Test func symlinkRefused() throws {
        let p = try projects(), u = try place("tools", in: p)
        let link = p.appendingPathComponent("-tmp-repo/link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: u)
        #expect(ClaudeCheck.read(link, projects: p, maxLines: 10, secrets: []) == nil)
    }

    @Test func outsideProjectsRefused() throws {
        let p = try projects()
        let outside = p.deletingLastPathComponent().appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: goldens.appendingPathComponent("tools.jsonl"), to: outside.appendingPathComponent("t.jsonl"))
        try FileManager.default.createSymbolicLink(at: p.appendingPathComponent("leak"), withDestinationURL: outside)
        // the last component is a regular file, but the directory link leads out: the descriptor's real path says so
        #expect(ClaudeCheck.read(p.appendingPathComponent("leak/t.jsonl"), projects: p, maxLines: 10, secrets: []) == nil)
    }

    @Test func unknownAndSidechainIgnored() throws {
        let raw = [
            #"{"type":"some-future-type","message":{"role":"user","content":"nope"}}"#,
            #"{"type":"user","isSidechain":true,"message":{"role":"user","content":"sub"}}"#,
            #"not json"#,
            #"{"type":"user","message":{"role":"user","content":"yes"}}"#,
        ].map { Data($0.utf8) }
        let v = ClaudeCheck.render(raw, secrets: [])
        #expect(v.lines == ["› yes"])
        #expect(v.sidechain == 1)
    }

    @Test func checkLines200IsFast() throws {
        let p = try projects()
        let u = p.appendingPathComponent("-tmp-repo/big.jsonl")
        let filler = String(repeating: "lorem ipsum ", count: 80)
        var s = ""
        var i = 0
        while s.utf8.count < 20 << 20 {
            s += #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"\#(filler)\#(i)"}]}}"# + "\n"
            i += 1
        }
        try Data(s.utf8).write(to: u)
        var times: [Double] = []
        for _ in 0..<20 {
            let t0 = Date()
            let v = try #require(ClaudeCheck.read(u, projects: p, maxLines: 200, secrets: [])).view
            times.append(Date().timeIntervalSince(t0))
            #expect(v.lines.count == 200)
        }
        // Under a parallel test run the wall clock is noisy: the median is held against a whole forward read of the
        // same file at the same moment (no full read, whatever the load), the best run against the design's 0.1 s.
        let t0 = Date()
        var n = 0
        _ = TranscriptChunk.lines(u, from: 0) { _ in n += 1 }
        let full = Date().timeIntervalSince(t0)
        #expect(n == i)
        #expect(times.sorted()[10] * 5 < full, "median \(times.sorted()[10]) vs full \(full)")
        #expect(times.min()! <= 0.1)
    }
}

/// `now:` is never inferred from an absent event (design §6.3).
@Suite struct ClaudeCheckNowTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func view(_ lines: [String] = [], open: [ClaudeCheck.Open] = []) -> ClaudeCheck.View { .init(lines: lines, open: open, sidechain: 0) }
    func now(_ h: ClaudeHooks, _ v: ClaudeCheck.View? = nil, write: Date? = nil, at s: TimeInterval) -> String {
        ClaudeCheck.now(h, view: v ?? view(), lastWrite: write, at: t0 + s)
    }

    @Test func states() {
        #expect(now(ClaudeHooks(), at: 0) == "unknown")   // a restarted daemon: no signal yet
        #expect(now(ClaudeHooks(start: t0), at: 5) == "starting")
        #expect(now(ClaudeHooks(start: t0, prompt: t0 + 1), at: 13) == "thinking 12s")
        #expect(now(ClaudeHooks(start: t0, prompt: t0 + 1, stop: t0 + 9), at: 13) == "idle")
        #expect(now(ClaudeHooks(prompt: t0 + 1), view(open: [.init(name: "Bash", since: t0 + 3)]), at: 45) == "running Bash 42s")
    }

    @Test func queuedPromptReopensTheTurn() {
        #expect(now(ClaudeHooks(prompt: t0 + 10, stop: t0 + 5), at: 12) == "thinking 2s")
    }

    @Test func escInterruptionIsNotIdle() {
        let v = view(["› go", "⏺ Bash(sleep 100) error", "› [Request interrupted by user for tool use]"])
        #expect(now(ClaudeHooks(prompt: t0), v, at: 3) == "unknown")
    }

    @Test func lostStopGoesUnknown() {
        let h = ClaudeHooks(prompt: t0)
        #expect(now(h, write: t0 + 60, at: 60 + ClaudeCheck.quiet - 1).hasPrefix("thinking"))
        #expect(now(h, write: t0 + 60, at: 61 + ClaudeCheck.quiet) == "unknown")
    }

    @Test func cursorRoundTrip() {
        let c = ClaudeCheck.Cursor(dev: 16_777_234, ino: 99, offset: 1234)
        #expect(ClaudeCheck.decode(ClaudeCheck.encode(c)) == c)
        for bad in ["", "1.2", "1.2.3.4", "a.b.c", "1..3"] { #expect(ClaudeCheck.decode(bad) == nil) }
    }
}
