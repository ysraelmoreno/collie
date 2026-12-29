import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// Slice 1 of the terminal chat panel: the transcript as structured entries. The golden synthetic transcripts are the
/// same ones `check` is tested on, so the two views are held against each other: what `check` prints as `› ` / `⏺ `
/// lines must be the entries' users and tool calls, with the same state.
private let goldens = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/transcripts/claude-check")

private func lines(_ golden: String) throws -> [Data] {
    try String(contentsOf: goldens.appendingPathComponent(golden + ".jsonl"), encoding: .utf8)
        .split(separator: "\n").map { Data($0.utf8) }
}

private func projects() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString)/projects/-tmp-repo")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    let r = realpath(d.deletingLastPathComponent().path, nil)!
    defer { free(r) }
    return URL(fileURLWithPath: String(cString: r))
}

private func write(_ ls: [String], in p: URL) throws -> URL {
    let u = p.appendingPathComponent("-tmp-repo/\(UUID().uuidString).jsonl")
    try Data((ls.joined(separator: "\n") + "\n").utf8).write(to: u)
    return u
}

private func append(_ u: URL, _ ls: [String]) throws {
    let h = try FileHandle(forWritingTo: u)
    try h.seekToEnd()
    try h.write(contentsOf: Data((ls.joined(separator: "\n") + "\n").utf8))
    try h.close()
}

private func user(_ text: String, uuid: String = UUID().uuidString) -> String {
    #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":"\#(text)"}}"#
}
private func assistant(_ blocks: String, uuid: String = UUID().uuidString) -> String {
    #"{"type":"assistant","uuid":"\#(uuid)","message":{"role":"assistant","content":[\#(blocks)]}}"#
}
private func toolUse(_ id: String, _ name: String = "Read", path: String = "/tmp/a.swift") -> String {
    #"{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{"file_path":"\#(path)"}}"#
}
private func result(_ id: String, error: Bool = false) -> String {
    #"{"type":"user","uuid":"\#(UUID().uuidString)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":\#(error)}]}}"#
}

@Suite struct ClaudeChatTests {
    @Test func agreesWithCheckOnEveryGolden() throws {
        for g in ["multi-block", "tools", "lifecycle", "secrets", "partial"] {
            let raw = try lines(g)
            let view = ClaudeCheck.render(raw, secrets: [])
            let chat = ClaudeCheck.chat(raw, secrets: [])
            #expect(chat.entries.filter { $0.kind == .user }.count == view.lines.filter { $0.hasPrefix("› ") }.count, "\(g) users")
            let marks = view.lines.filter { $0.hasPrefix("⏺ ") }
            let tools = chat.entries.filter { $0.kind == .tool }
            #expect(tools.count == marks.count, "\(g) tools")
            for (t, m) in zip(tools, marks) {
                #expect(m.hasPrefix("⏺ \(t.tool ?? "?")("), "\(g) \(m)")
                let state = t.state == .running ? "running" : t.state == .error ? "error" : "ok"
                #expect(m.contains(") \(state)"), "\(g) \(m) vs \(state)")
            }
            #expect(chat.open.count == view.open.count, "\(g) open")
            #expect(chat.sidechain == view.sidechain, "\(g) sidechain")
            #expect(chat.entries.filter { $0.kind == .notice }.count == view.lines.filter { $0.hasPrefix("— ") }.count, "\(g) notices")
        }
    }

    @Test func secretsNeverReachAnEntry() throws {
        let chat = ClaudeCheck.chat(try lines("secrets"), secrets: ["COLLIESECRETVALUE99"])
        let all = chat.entries.map { $0.text + ($0.label ?? "") }.joined()
        #expect(!all.contains("COLLIESECRETVALUE99"))
        #expect(all.contains("[hidden]"))
    }

    @Test func thinkingAndSubagentsAreNeverShown() {
        let raw = [
            assistant(#"{"type":"thinking","thinking":"PRIVATE PLAN"},{"type":"text","text":"Done."}"#),
            #"{"type":"assistant","isSidechain":true,"uuid":"s1","message":{"role":"assistant","content":[{"type":"text","text":"SUB"}]}}"#,
        ].map { Data($0.utf8) }
        let chat = ClaudeCheck.chat(raw, secrets: [])
        #expect(chat.entries.map(\.text) == ["Done."])
        #expect(chat.sidechain == 1)
    }

    @Test func toolEntryIsKeyedByItsCallAndSettlesByResult() {
        let a = [assistant(toolUse("toolu_1")), assistant(toolUse("toolu_2", "Bash")), result("toolu_1")].map { Data($0.utf8) }
        let c = ClaudeCheck.chat(a, secrets: [])
        #expect(c.entries.map(\.id) == ["tool:toolu_1", "tool:toolu_2"])
        #expect(c.entries.map(\.state) == [.ok, .running])
        #expect(c.open.map(\.name) == ["Bash"])
        #expect(c.settled == ["toolu_1": .ok])
        let e = ClaudeCheck.chat([Data(result("toolu_2", error: true).utf8)], secrets: [])
        #expect(e.entries.isEmpty && e.settled == ["toolu_2": .error])   // a result whose call an earlier read returned
    }

    @Test func idsAreStableAcrossReads() throws {
        let raw = [user("Lorem?", uuid: "u1"), assistant(#"{"type":"text","text":"Ipsum."}"#, uuid: "a1")].map { Data($0.utf8) }
        #expect(ClaudeCheck.chat(raw, secrets: []).entries.map(\.id) == ["u1#0", "a1#0"])
        #expect(ClaudeCheck.chat(raw, secrets: []) == ClaudeCheck.chat(raw, secrets: []))
    }

    @Test func aLongMessageIsCut() {
        let big = String(repeating: "x", count: ClaudeCheck.entryTextMax + 500)
        let c = ClaudeCheck.chat([Data(assistant(#"{"type":"text","text":"\#(big)"}"#).utf8)], secrets: [])
        #expect(c.entries.first?.text.count == ClaudeCheck.entryTextMax)
    }

    @Test func slashCommandAndTaskNoticeAreUserEntriesWithoutMarkers() {
        let raw = [user("<command-name>/clear</command-name>"),
                   user("<task-notification><status>completed</status></task-notification>")].map { Data($0.utf8) }
        #expect(ClaudeCheck.chat(raw, secrets: []).entries.map(\.text) == ["/clear", "[task completed]"])
    }

    @Test func sinceBringsOnlyWhatCameAfter() throws {
        let p = try projects()
        let f = try write([user("first", uuid: "u1"), assistant(toolUse("toolu_1"), uuid: "a1")], in: p)
        let one = try #require(ClaudeCheck.readChat(f, projects: p, maxLines: 100, secrets: []))
        #expect(one.chat.entries.map(\.id) == ["u1#0", "tool:toolu_1"] && one.chat.entries.last?.state == .running)
        try append(f, [result("toolu_1"), user("second", uuid: "u2")])
        let two = try #require(ClaudeCheck.readChat(f, projects: p, since: one.cursor, maxLines: 100, secrets: []))
        #expect(two.chat.entries.map(\.id) == ["u2#0"])
        #expect(two.chat.settled == ["toolu_1": .ok])
        #expect(!two.reset)
    }

    @Test func aReplacedFileResetsInsteadOfDuplicating() throws {
        let p = try projects()
        let f = try write([user("first", uuid: "u1"), user("second", uuid: "u2")], in: p)
        let one = try #require(ClaudeCheck.readChat(f, projects: p, maxLines: 100, secrets: []))
        try Data((user("fresh", uuid: "n1") + "\n").utf8).write(to: f)   // shorter: truncated
        let two = try #require(ClaudeCheck.readChat(f, projects: p, since: one.cursor, maxLines: 100, secrets: []))
        #expect(two.reset)
        #expect(two.chat.entries.map(\.id) == ["n1#0"])
    }

    @Test func aPartialLastLineWaits() throws {
        let p = try projects()
        let f = try write([user("whole", uuid: "u1")], in: p)
        let h = try FileHandle(forWritingTo: f)
        try h.seekToEnd()
        try h.write(contentsOf: Data(#"{"type":"user","uuid":"u2","message":{"role":"user","content":"half"#.utf8))
        try h.close()
        let r = try #require(ClaudeCheck.readChat(f, projects: p, maxLines: 100, secrets: []))
        #expect(r.chat.entries.map(\.id) == ["u1#0"])
    }

    @Test func maxLinesKeepsTheNewestEntries() throws {
        let p = try projects()
        let f = try write((1...10).map { user("m\($0)", uuid: "u\($0)") }, in: p)
        let r = try #require(ClaudeCheck.readChat(f, projects: p, maxLines: 3, secrets: []))
        #expect(r.chat.entries.map(\.text) == ["m8", "m9", "m10"])
    }
}
