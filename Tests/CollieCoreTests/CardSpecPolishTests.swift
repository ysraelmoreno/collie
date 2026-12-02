import Testing
import Foundation
import CollieCore

private func parse(_ s: String) -> Result<AgentCardSpec, AgentCardError> { AgentCardSpec.parse(Data(s.utf8)) }
private func card(_ nodes: String) -> String { #"{"v":1,"kind":"card","title":"T","nodes":[\#(nodes)]}"# }
private func refuses(_ s: String, _ code: String, _ path: String, sourceLocation: SourceLocation = #_sourceLocation) {
    guard case .failure(let e) = parse(s) else { Issue.record("accepted: \(s.prefix(200))", sourceLocation: sourceLocation); return }
    #expect(e.code == code, "\(e.message)", sourceLocation: sourceLocation)
    #expect(e.path == path, "\(e.message)", sourceLocation: sourceLocation)
}
private func accepted(_ s: String, sourceLocation: SourceLocation = #_sourceLocation) -> AgentCardSpec? {
    switch parse(s) {
    case .success(let v): return v
    case .failure(let e): Issue.record("refused \(e.code) at \(e.path): \(s.prefix(200))", sourceLocation: sourceLocation); return nil
    }
}

/// cd1-2: the review follow-ups of cd1-1 (required text empty after cleaning, documented divergences, one action table,
/// one host/port check, no magic limit).
@Suite struct CardSpecPolishTests {
    // MARK: 1. required text empty after `clean`

    @Test func textOfOnlyControlIsMissing() {
        refuses(card(#"{"id":"t","type":"text","text":"\u0007"}"#), "card.missing_field", "nodes[0].text")
        refuses(card(#"{"id":"t","type":"text","text":"​‮⁦"}"#), "card.missing_field", "nodes[0].text")
    }

    @Test func listItemOfOnlyZeroWidthIsMissing() {
        refuses(card(#"{"id":"l","type":"list","items":["​⁠"]}"#), "card.missing_field", "nodes[0].items[0]")
        refuses(card(#"{"id":"l","type":"list","items":["a","b","﻿"]}"#), "card.missing_field", "nodes[0].items[2]")
    }

    @Test func checklistItemOfOnlyZeroWidthIsMissing() {
        refuses(card(#"{"id":"c","type":"checklist","items":[{"id":"a","label":"​"}]}"#),
                "card.missing_field", "nodes[0].items[0].label")
    }

    @Test func codeAndCopyOfOnlyControlAreMissing() {
        refuses(card(#"{"id":"c","type":"code","code":"\u0007\u0008"}"#), "card.missing_field", "nodes[0].code")
        refuses(card(#"{"id":"b","type":"buttons","actions":[{"id":"x","label":"Go","do":"copy","text":"‍"}]}"#),
                "card.missing_field", "nodes[0].actions[0].text")
    }

    // MARK: 2–3. cleaning (ZWJ, NFC, no limit)

    @Test func zwjKeptOnlyBetweenEmoji() {
        let family = "👨\u{200D}👩\u{200D}👧"
        let out = AgentCardText.clean(family, lines: 1)
        #expect(out.count == 1)
        #expect(out.unicodeScalars.filter { $0.value == 0x200D }.count == 2)
        #expect(AgentCardText.clean("a\u{200D}b", lines: 1) == "ab")
        #expect(Array(AgentCardText.clean("a\u{200D}b", lines: 1).unicodeScalars.map(\.value)) == [0x61, 0x62])
    }

    @Test func nfcByScalars() {
        #expect(Array(AgentCardText.clean("e\u{301}", lines: 1).unicodeScalars.map(\.value)) == [0xE9])
    }

    @Test func cleanWithoutLimitDoesNotCut() {
        let long = String(repeating: "a", count: 10_000)
        let out = AgentCardText.clean(long, lines: 1)
        #expect(out.count == 10_000)
        #expect(!out.hasSuffix("…"))
    }

    // MARK: 4. one action table

    @Test func actionTableDrivesCardAndProcess() throws {
        #expect(AgentCardAction.names == AgentCardAction.table.map(\.name))
        #expect(AgentCardAction.names == ["notify-agent", "process.start", "process.stop", "process.restart", "open-url", "copy", "dismiss"])
        for e in AgentCardAction.table {
            let extra = e.name == "open-url" ? #","url":"http://127.0.0.1:3000/""# : e.name == "copy" ? #","text":"x""# : ""
            let button = card(#"{"id":"b","type":"buttons","actions":[{"id":"x","label":"Go","do":"\#(e.name)"\#(extra)}]}"#)
            if e.inCard {
                #expect(accepted(button) != nil, "\(e.name) in card")
            } else {
                refuses(button, "card.action_not_allowed", "nodes[0].actions[0].do")
            }
            let process = #"{"v":1,"kind":"process","title":"Dev","app":"web","actions":["\#(e.name)"]}"#
            if let c = e.inProcess {
                #expect(accepted(process)?.process?.actions == [c], "\(e.name) in process")
            } else {
                // cd1-1 behavior kept: a known name not valid in `process` is `card.bad_value` listing the valid ones.
                refuses(process, "card.bad_value", "actions[0]")
            }
        }
        // The default process actions are the table's process cases, in order.
        let p = try #require(accepted(#"{"v":1,"kind":"process","title":"Dev","app":"web"}"#)?.process)
        #expect(p.actions == AgentCardAction.table.compactMap(\.inProcess))
    }

    // MARK: 4. one host and port check

    @Test(arguments: [
        ("http://[::1]:8080/x", true), ("http://localhost", true), ("https://127.0.0.1:65535", true),
        ("http://LOCALHOST:3000/", true),
        ("http://127.0.0.1@evil.com/", false), ("http://user:pw@localhost/", false), ("http://localhost.evil.com/", false),
        ("http://evil.com/", false), ("http://127.1/", false), ("http://2130706433/", false), ("http://localhost:0/", false),
        ("http://localhost:65536/", false), ("http://localhost:/", false), ("http://[::1]x/", false), ("ftp://localhost/", false),
        ("http://localhost/../etc", false), ("http://[::2]/", false),
        // The hostile cases of cd1-1 (`urlsOutsideLoopbackRefused`), unchanged.
        ("http://[::1]:0/", false), ("http://127.0.0.1:65536/", false), ("http://0.0.0.0/", false), ("file:///etc/passwd", false),
        ("javascript:alert(1)", false), ("data:text/html,x", false), ("http://local\u{202E}host/", false),
        ("http://localhost/../x", false), ("http://localhost./", false), ("http://127.0.0.1.nip.io/", false),
        ("http://[::ffff:127.0.0.1]/", false), ("HTTP://localhost/", false), ("http://localhost/%2e%2e/x", false),
    ])
    func loopbackURL(_ url: String, _ ok: Bool) {
        #expect((AgentCardAction.loopbackURL(url) != nil) == ok, "\(url)")
    }
}
