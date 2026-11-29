import Testing
import Foundation
import CollieCore

private func parse(_ s: String) -> Result<AgentCardSpec, AgentCardError> { AgentCardSpec.parse(Data(s.utf8)) }
private func card(_ nodes: String, title: String = "T") -> String { #"{"v":1,"kind":"card","title":"\#(title)","nodes":[\#(nodes)]}"# }

private func ok(_ s: String, sourceLocation: SourceLocation = #_sourceLocation) -> AgentCardSpec? {
    switch parse(s) {
    case .success(let v): return v
    case .failure(let e): Issue.record("refused \(e.code) at \(e.path): \(s.prefix(200))", sourceLocation: sourceLocation); return nil
    }
}
private func body(_ node: String, sourceLocation: SourceLocation = #_sourceLocation) -> AgentCardNode.Body? {
    ok(card(node), sourceLocation: sourceLocation)?.nodes.first?.body
}
private func err(_ s: String) -> AgentCardError? {
    if case .failure(let e) = parse(s) { e } else { nil }
}
private func refuses(_ s: String, _ code: String, _ path: String, sourceLocation: SourceLocation = #_sourceLocation) {
    guard let e = err(s) else { Issue.record("accepted: \(s.prefix(200))", sourceLocation: sourceLocation); return }
    #expect(e.code == code, "\(e.message)", sourceLocation: sourceLocation)
    #expect(e.path == path, "\(e.message)", sourceLocation: sourceLocation)
}
private func button(_ fields: String) -> String { #"{"id":"b","type":"buttons","actions":[{"id":"x","label":"Go",\#(fields)}]}"# }
private func updateErr(_ spec: AgentCardSpec, _ u: String) -> AgentCardError? {
    if case .failure(let e) = spec.applying(update: Data(u.utf8)) { e } else { nil }
}

/// cd1-1: the pure core of agent cards (schema v1): parse, validation, limits, cleaning, loopback URL, update.
@Suite struct CardSpecTests {
    // MARK: accepted

    @Test func devServerProcessExample() throws {
        let s = try #require(ok(#"""
        { "v": 1, "kind": "process", "title": "Servidor de desenvolvimento", "app": "devserver",
          "show": ["state", "port", "health", "log"], "logLines": 20,
          "actions": ["process.start", "process.stop", "process.restart", "open-url"] }
        """#))
        #expect(s.kind == .process)
        #expect(s.title == "Servidor de desenvolvimento")
        #expect(s.nodes.isEmpty)
        let p = try #require(s.process)
        #expect(p.app == "devserver")
        #expect(p.show == [.state, .port, .health, .log])
        #expect(p.logLines == 20)
        #expect(p.actions == [.processStart, .processStop, .processRestart, .openAppURL])
    }

    @Test func processDefaults() throws {
        let p = try #require(ok(#"{"v":1,"kind":"process","title":"Dev","app":"web-1"}"#)?.process)
        #expect(p.show == [.state, .port, .health, .log])
        #expect(p.logLines == 20)
        #expect(p.actions == [.processStart, .processStop, .processRestart, .openAppURL, .dismiss])
        refuses(#"{"v":1,"kind":"process","title":"Dev","app":"Web"}"#, "card.bad_value", "app")
        refuses(#"{"v":1,"kind":"process","title":"Dev","app":"web","logLines":201}"#, "card.bad_value", "logLines")
        refuses(#"{"v":1,"kind":"process","title":"Dev","app":"web","logLines":2.5}"#, "card.bad_type", "logLines")
        refuses(#"{"v":1,"kind":"process","title":"Dev","app":"web","actions":["shell"]}"#, "card.unknown_action", "actions[0]")
        refuses(#"{"v":1,"kind":"process","title":"Dev","app":"web","show":["log","log"]}"#, "card.duplicate_id", "show[1]")
        #expect(ok(#"{"v":1,"kind":"process","title":"Dev","app":"web","logLines":3.0}"#)?.process?.logLines == 3)
    }

    @Test func releaseChecklistExample() throws {
        let s = try #require(ok(#"""
        { "v": 1, "kind": "card", "title": "Antes do v1.0.0",
          "nodes": [ {"id":"ci","type":"status","label":"CI da main","state":"running"},
                     {"id":"run","type":"buttons","actions":[{"id":"recheck","label":"Reler CI","do":"notify-agent"}]} ] }
        """#))
        #expect(s.kind == .card && s.process == nil && s.title == "Antes do v1.0.0")
        #expect(s.nodes.map(\.id) == ["ci", "run"])
        #expect(s.nodes[0].body == .status(label: "CI da main", state: .running, detail: nil))
        #expect(s.nodes[1].body == .buttons([.init(id: "recheck", label: "Reler CI", action: .notifyAgent)]))
    }

    @Test func textNode() {
        #expect(body(#"{"id":"t","type":"text","text":"Olá\nmundo","style":"heading"}"#) == .text("Olá\nmundo", style: .heading))
        #expect(body(#"{"id":"t","type":"text","text":"a\n\n\n\nb"}"#) == .text("a\n\nb", style: .body))
        refuses(card(#"{"id":"t","type":"text","text":"x","style":"huge"}"#), "card.bad_value", "nodes[0].style")
    }

    @Test func statusNode() {
        #expect(body(#"{"id":"s","type":"status","label":"Build","state":"fail","detail":"linha 1\nlinha 2"}"#)
                == .status(label: "Build", state: .fail, detail: "linha 1\nlinha 2"))
        refuses(card(#"{"id":"s","type":"status","label":"Build","state":"red"}"#), "card.bad_value", "nodes[0].state")
        refuses(card(#"{"id":"s","type":"status","label":"Build"}"#), "card.missing_field", "nodes[0].state")
    }

    @Test func listNode() {
        #expect(body(#"{"id":"l","type":"list","items":["um","dois"],"ordered":true}"#) == .list(items: ["um", "dois"], ordered: true))
        #expect(body(#"{"id":"l","type":"list","items":[]}"#) == .list(items: [], ordered: false))
        refuses(card(#"{"id":"l","type":"list","items":["a"],"ordered":1}"#), "card.bad_type", "nodes[0].ordered")
    }

    @Test func tableNode() {
        #expect(body(#"{"id":"t","type":"table","columns":["A","B"],"rows":[["1","2"],["3","4\nx"]]}"#)
                == .table(columns: ["A", "B"], rows: [["1", "2"], ["3", "4x"]]))
        refuses(card(#"{"id":"t","type":"table","columns":[],"rows":[]}"#), "card.missing_field", "nodes[0].columns")
    }

    @Test func codeNode() {
        #expect(body(#"{"id":"c","type":"code","code":"let a = 1\n\n\n  b()","language":"swift"}"#)
                == .code("let a = 1\n\n\n  b()", language: "swift"))
        refuses(card(#"{"id":"c","type":"code","code":"x","language":"sh; rm"}"#), "card.bad_value", "nodes[0].language")
    }

    @Test func codeLongLineIsCutAndTooManyLinesRefused() throws {
        let long = String(repeating: "x", count: 450)
        guard case .code(let text, _)? = body(#"{"id":"c","type":"code","code":"\#(long)\nok"}"#) else { Issue.record("no code"); return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == 2 && lines[0].count == 400 && lines[0].hasSuffix("…") && lines[1] == "ok")
        let many = (0..<201).map { "l\($0)" }.joined(separator: #"\n"#)
        refuses(card(#"{"id":"c","type":"code","code":"\#(many)"}"#), "card.field_too_long", "nodes[0].code")
    }

    @Test func progressNode() {
        #expect(body(#"{"id":"p","type":"progress","label":"Testes","value":3,"total":10}"#) == .progress(label: "Testes", value: 3, total: 10))
        #expect(body(#"{"id":"p","type":"progress","label":"Testes","value":0.5}"#) == .progress(label: "Testes", value: 0.5, total: 1))
        refuses(card(#"{"id":"p","type":"progress","label":"T","value":true}"#), "card.bad_type", "nodes[0].value")
    }

    @Test func chartNode() {
        #expect(body(#"{"id":"c","type":"chart","style":"bar","series":[{"name":"CPU","points":[1,2.5,3]}],"labels":["a","b","c"]}"#)
                == .chart(style: .bar, series: [.init(name: "CPU", points: [1, 2.5, 3])], labels: ["a", "b", "c"]))
        let pts = (0..<201).map(String.init).joined(separator: ",")
        refuses(card(#"{"id":"c","type":"chart","style":"line","series":[{"name":"x","points":[\#(pts)]}]}"#),
                "card.too_many_items", "nodes[0].series[0].points")
        let p150 = (0..<150).map(String.init).joined(separator: ",")
        let s = (0..<3).map { #"{"name":"s\#($0)","points":[\#(p150)]}"# }.joined(separator: ",")
        refuses(card(#"{"id":"c","type":"chart","style":"line","series":[\#(s)]}"#), "card.too_many_items", "nodes[0].series")
    }

    @Test func formNode() {
        let f = #"{"id":"f","type":"form","fields":[{"id":"name","label":"Nome","kind":"text","required":true,"placeholder":"ex.: Ana"},"#
            + #"{"id":"env","label":"Ambiente","kind":"choice","options":["dev","prod"]}],"submit":{"label":"Enviar"}}"#
        #expect(body(f) == .form(fields: [.init(id: "name", label: "Nome", kind: .text, required: true, placeholder: "ex.: Ana"),
                                          .init(id: "env", label: "Ambiente", kind: .choice, options: ["dev", "prod"])],
                                 submit: "Enviar"))
        refuses(card(#"{"id":"f","type":"form","fields":[{"id":"a","label":"A","kind":"choice"}],"submit":{"label":"Ok"}}"#),
                "card.missing_field", "nodes[0].fields[0].options")
        refuses(card(#"{"id":"f","type":"form","fields":[{"id":"a","label":"A","kind":"text","options":["x"]}],"submit":{"label":"Ok"}}"#),
                "card.field_not_allowed", "nodes[0].fields[0].options")
    }

    @Test func buttonsNode() throws {
        let b = #"{"id":"b","type":"buttons","actions":[{"id":"open","label":"Abrir","do":"open-url","url":"http://127.0.0.1:3000/"},"#
            + #"{"id":"cp","label":"Copiar","do":"copy","text":"npm run dev"},{"id":"bye","label":"Fechar","do":"dismiss"}]}"#
        let url = try #require(URL(string: "http://127.0.0.1:3000/"))
        #expect(body(b) == .buttons([.init(id: "open", label: "Abrir", action: .openURL(url)),
                                     .init(id: "cp", label: "Copiar", action: .copy("npm run dev")),
                                     .init(id: "bye", label: "Fechar", action: .dismiss)]))
        refuses(card(button(#""do":"copy","text":"x","url":"http://localhost/""#)), "card.unknown_field", "nodes[0].actions[0].url")
        refuses(card(button(#""do":"copy""#)), "card.missing_field", "nodes[0].actions[0].text")
        let big = String(repeating: "y", count: 4097)
        refuses(card(button(#""do":"copy","text":"\#(big)""#)), "card.field_too_long", "nodes[0].actions[0].text")
    }

    @Test func checklistNode() {
        #expect(body(#"{"id":"c","type":"checklist","items":[{"id":"a","label":"Testes","checked":true},{"id":"b","label":"Docs"}]}"#)
                == .checklist([.init(id: "a", label: "Testes", checked: true), .init(id: "b", label: "Docs")]))
        refuses(card(#"{"id":"c","type":"checklist","items":[]}"#), "card.missing_field", "nodes[0].items")
    }

    @Test func openURLLoopbackAccepted() {
        for u in ["http://127.0.0.1:3000/", "http://localhost:5173/app", "https://[::1]:8443/", "http://LOCALHOST/"] {
            #expect(AgentCardAction.loopbackURL(u) != nil, "\(u)")
            guard case .buttons(let bs)? = body(button(#""do":"open-url","url":"\#(u)""#)), case .openURL(let url) = bs.first?.action
            else { Issue.record("not accepted: \(u)"); continue }
            #expect(url.absoluteString == u)
        }
    }

    @Test func updateReplacesStateAndChecked() throws {
        let s = try #require(ok(card(#"{"id":"intro","type":"text","text":"Oi"},{"id":"ci","type":"status","label":"CI","state":"running"},"#
            + #"{"id":"todo","type":"checklist","items":[{"id":"a","label":"A"},{"id":"b","label":"B"}]}"#, title: "Rel")))
        let u = #"{"v":1,"nodes":{"ci":{"state":"ok"},"todo":{"items":[{"id":"a","label":"A","checked":true},{"id":"b","label":"B"}]}}}"#
        guard case .success(let n) = s.applying(update: Data(u.utf8)) else { Issue.record("update refused"); return }
        #expect(n.title == "Rel" && n.kind == .card && n.nodes.map(\.id) == ["intro", "ci", "todo"])
        #expect(n.nodes[0] == s.nodes[0])
        #expect(n.nodes[1].body == .status(label: "CI", state: .ok, detail: nil))
        #expect(n.nodes[2].body == .checklist([.init(id: "a", label: "A", checked: true), .init(id: "b", label: "B")]))
        // The updated node is validated like a new one.
        #expect(updateErr(s, #"{"v":1,"nodes":{"ci":{"state":"red"}}}"#)?.path == "update.nodes.ci.state")
        #expect(updateErr(s, #"{"v":1,"nodes":{"ci":{"items":[]}}}"#)?.code == "card.unknown_field")
    }

    // MARK: refused and hostile

    @Test func tooLargeWithoutDecoding() {
        let pad = String(repeating: " ", count: 65537 - 2)
        let big = "{" + pad + "}"
        #expect(big.utf8.count == 65537)
        refuses(big, "card.too_large", "")
        let mib = "[" + String(repeating: "1,", count: 524_287) + "1]"
        refuses(mib, "card.too_large", "")
        #expect(err(big)?.message.contains("65537") == true)
    }

    @Test func tooDeepWithoutStackOverflow() {
        let deep = String(repeating: "[", count: 10_000) + String(repeating: "]", count: 10_000)
        refuses(deep, "card.too_deep", "")
        refuses(card(#"{"id":"l","type":"list","items":[[[[[["x"]]]]]]}"#), "card.too_deep", "")
        // Brackets inside strings do not count.
        #expect(body(#"{"id":"l","type":"list","items":["[[[[[[[[[[[[["]}"#) != nil)
    }

    @Test func badJSONAndNotObject() {
        refuses(#"{"v":1,"#, "card.bad_json", "")
        refuses(#"[1,2]"#, "card.not_object", "")
        refuses(#""card""#, "card.not_object", "")
        refuses(card(#""ci""#), "card.not_object", "nodes[0]")
    }

    @Test func badVersionAndMissingV() {
        refuses(#"{"v":2,"kind":"card","title":"T","nodes":[]}"#, "card.bad_version", "v")
        refuses(#"{"kind":"card","title":"T","nodes":[]}"#, "card.missing_field", "v")
        refuses(#"{"v":"1","kind":"card","title":"T","nodes":[]}"#, "card.bad_type", "v")
    }

    @Test func unknownKindAndNode() {
        refuses(#"{"v":1,"kind":"html","title":"T"}"#, "card.unknown_kind", "kind")
        refuses(card(#"{"id":"w","type":"webview"}"#), "card.unknown_node", "nodes[0].type")
        refuses(card(#"{"id":"p","type":"process"}"#), "card.unknown_node", "nodes[0].type")
        #expect(L10n.$override.withValue(.en) { err(card(#"{"id":"p","type":"process"}"#))?.message.contains("kind") } == true)
    }

    @Test func unknownFields() {
        refuses(#"{"v":1,"kind":"card","title":"T","onClick":"x","nodes":[{"id":"a","type":"text","text":"x"}]}"#, "card.unknown_field", "onClick")
        refuses(card(#"{"id":"a","type":"text","text":"x","html":"<b>"}"#), "card.unknown_field", "nodes[0].html")
        refuses(card(button(#""do":"notify-agent","command":"rm -rf /""#)), "card.unknown_field", "nodes[0].actions[0].command")
    }

    @Test func controlAndBidiAreCleaned() throws {
        let t = #"A‮B⁦C‏D؜E​F\u001b[31mG\u0085H­I"#
        let s = try #require(ok(card(#"{"id":"a","type":"text","text":"x"}"#, title: t)))
        let bad: [UInt32] = [0x202E, 0x2066, 0x200F, 0x061C, 0x200B, 0x1B, 0x85, 0xAD]
        #expect(!s.title.unicodeScalars.contains { bad.contains($0.value) })
        #expect(s.title == "ABCDEF[31mGHI")
        #expect(AgentCardText.clean("a\tb\r\nc\rd\u{2028}e", limit: 100, lines: 1) == "a bcd e")
        #expect(AgentCardText.clean("a\r\nb\u{2029}c", limit: 100, lines: 5) == "a\nb\nc")
        #expect(Array(AgentCardText.clean("e\u{301}", limit: 10, lines: 1).unicodeScalars.map(\.value)) == [0xE9])
    }

    @Test func multilineKeepsNewlinesAndCutsAt40Lines() {
        let text = (0..<50).map { "l\($0)" }.joined(separator: #"\n"#)
        guard case .text(let out, _)? = body(#"{"id":"t","type":"text","text":"\#(text)"}"#) else { Issue.record("no text"); return }
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == 40)
        #expect(lines.last == "l39…")
    }

    @Test func longTextIsCutAt2000() {
        let long = String(repeating: "x", count: 5000)
        guard case .text(let out, _)? = body(#"{"id":"t","type":"text","text":"\#(long)"}"#) else { Issue.record("no text"); return }
        #expect(out.count == 2000)
        #expect(out.hasSuffix("…"))
    }

    @Test func graphemeIsNeverSplit() {
        let family = "👨\u{200D}👩\u{200D}👧"
        #expect(family.count == 1)
        let out = AgentCardText.clean(String(repeating: "a", count: 298) + family + "bb", limit: 300, lines: 1)
        #expect(out.count == 300)
        #expect(out.hasSuffix(family + "…"))
        let cut = AgentCardText.clean(String(repeating: "a", count: 299) + family + "b", limit: 300, lines: 1)
        #expect(cut == String(repeating: "a", count: 299) + "…")
        // A ZWJ outside an emoji sequence is invisible text and goes.
        #expect(AgentCardText.clean("a\u{200D}b", limit: 10, lines: 1) == "ab")
    }

    @Test func unknownActionRefused() {
        refuses(card(button(#""do":"shell""#)), "card.unknown_action", "nodes[0].actions[0].do")
        refuses(card(button(#""do":"run""#)), "card.unknown_action", "nodes[0].actions[0].do")
    }

    @Test func actionAndFieldNotAllowed() {
        refuses(card(button(#""do":"process.start""#)), "card.action_not_allowed", "nodes[0].actions[0].do")
        refuses(#"{"v":1,"kind":"process","title":"T","app":"web","nodes":[]}"#, "card.field_not_allowed", "nodes")
        refuses(#"{"v":1,"kind":"card","title":"T","app":"web","nodes":[{"id":"a","type":"text","text":"x"}]}"#, "card.field_not_allowed", "app")
    }

    @Test func urlsOutsideLoopbackRefused() {
        let hostile = [#"http://127.0.0.1@evil.com/"#, #"http://user:pw@localhost/"#, #"http://localhost.evil.com/"#, #"http://evil.com/"#,
                       #"http://[::1]:0/"#, #"http://127.0.0.1:65536/"#, #"http://0.0.0.0/"#, #"http://127.1/"#, #"file:///etc/passwd"#,
                       #"javascript:alert(1)"#, #"data:text/html,x"#, #"http://local‮host/"#, #"http://localhost/../x"#,
                       #"http://localhost./"#, #"http://127.0.0.1.nip.io/"#, #"http://2130706433/"#, #"http://[::ffff:127.0.0.1]/"#,
                       #"HTTP://localhost/"#, #"http://localhost/%2e%2e/x"#, #"http://localhost:/"#]
        for u in hostile {
            refuses(card(button(#""do":"open-url","url":"\#(u)""#)), "card.url_not_loopback", "nodes[0].actions[0].url")
        }
        refuses(card(button(#""do":"open-url","url":"x""#)), "card.bad_url", "nodes[0].actions[0].url")
        refuses(card(button(#""do":"open-url""#)), "card.missing_field", "nodes[0].actions[0].url")
        #expect(AgentCardAction.loopbackURL("http://localhost/" + String(repeating: "a", count: 2048)) == nil)
    }

    @Test func duplicateIDs() {
        refuses(card(#"{"id":"ci","type":"text","text":"a"},{"id":"ci","type":"text","text":"b"}"#), "card.duplicate_id", "nodes[1].id")
        refuses(card(#"{"id":"c","type":"checklist","items":[{"id":"a","label":"A"},{"id":"a","label":"B"}]}"#),
                "card.duplicate_id", "nodes[0].items[1].id")
    }

    @Test func badIDs() {
        for id in ["CI", "", "-x", String(repeating: "a", count: 33), "a b", #"ci​"#] {
            refuses(card(#"{"id":"\#(id)","type":"text","text":"x"}"#), "card.bad_id", "nodes[0].id")
        }
        refuses(card(#"{"id":5,"type":"text","text":"x"}"#), "card.bad_type", "nodes[0].id")
        #expect(body(#"{"id":"\#(String(repeating: "a", count: 32))","type":"text","text":"x"}"#) != nil)
    }

    @Test func countLimits() {
        let nodes = (0..<33).map { #"{"id":"n\#($0)","type":"text","text":"x"}"# }.joined(separator: ",")
        refuses(card(nodes), "card.too_many_nodes", "nodes")
        let items = (0..<101).map { #""i\#($0)""# }.joined(separator: ",")
        refuses(card(#"{"id":"l","type":"list","items":[\#(items)]}"#), "card.too_many_items", "nodes[0].items")
        let bs = (0..<7).map { #"{"id":"b\#($0)","label":"B","do":"dismiss"}"# }.joined(separator: ",")
        refuses(card(#"{"id":"b","type":"buttons","actions":[\#(bs)]}"#), "card.too_many_items", "nodes[0].actions")
        let fs = (0..<13).map { #"{"id":"f\#($0)","label":"F","kind":"bool"}"# }.joined(separator: ",")
        refuses(card(#"{"id":"f","type":"form","fields":[\#(fs)],"submit":{"label":"Ok"}}"#), "card.too_many_items", "nodes[0].fields")
        refuses(card(#"{"id":"a","type":"text","text":"x"}"#, title: String(repeating: "t", count: 121)), "card.field_too_long", "title")
        #expect(ok(card(#"{"id":"a","type":"text","text":"x"}"#, title: String(repeating: "t", count: 120))) != nil)
        refuses(card(button(#""do":"dismiss""#).replacingOccurrences(of: #""Go""#, with: "\"\(String(repeating: "g", count: 41))\"")),
                "card.field_too_long", "nodes[0].actions[0].label")
    }

    @Test func badShapeBadValueAndInfinity() {
        refuses(card(#"{"id":"t","type":"table","columns":["A","B"],"rows":[["1"]]}"#), "card.bad_shape", "nodes[0].rows[0]")
        refuses(card(#"{"id":"p","type":"progress","label":"P","value":2,"total":1}"#), "card.bad_value", "nodes[0].value")
        refuses(card(#"{"id":"p","type":"progress","label":"P","value":-1}"#), "card.bad_value", "nodes[0].value")
        refuses(card(#"{"id":"p","type":"progress","label":"P","value":1,"total":1e400}"#), "card.bad_json", "")
        refuses(card(#"{"id":"p","type":"progress","label":"P","value":0,"total":0}"#), "card.bad_value", "nodes[0].total")
    }

    @Test func updateUnknownIDIsAtomic() throws {
        let s = try #require(ok(card(#"{"id":"ci","type":"status","label":"CI","state":"running"}"#)))
        let e = updateErr(s, #"{"v":1,"nodes":{"ci":{"state":"ok"},"nope":{"state":"ok"}}}"#)
        #expect(e?.code == "card.unknown_id")
        #expect(e?.path == "update.nodes.nope")
        #expect(s.nodes[0].body == .status(label: "CI", state: .running, detail: nil))
        let big = #"{"v":1,"nodes":{"ci":{"detail":""# + String(repeating: "d", count: 16400) + #""}}}"#
        #expect(updateErr(s, big)?.code == "card.too_large")
    }

    @Test func badUpdate() throws {
        let s = try #require(ok(card(#"{"id":"ci","type":"status","label":"CI","state":"running"}"#)))
        for (u, path) in [(#"{"v":1,"kind":"process","nodes":{}}"#, "update.kind"), (#"{"v":1,"title":"x","nodes":{}}"#, "update.title"),
                          (#"{"v":1,"nodes":{"ci":{"type":"text","text":"x"}}}"#, "update.nodes.ci.type"),
                          (#"{"v":1,"nodes":{"ci":{"id":"x"}}}"#, "update.nodes.ci.id")] {
            let e = updateErr(s, u)
            #expect(e?.code == "card.bad_update", "\(u)")
            #expect(e?.path == path, "\(u)")
        }
        let p = try #require(ok(#"{"v":1,"kind":"process","title":"Dev","app":"web"}"#))
        #expect(updateErr(p, #"{"v":1,"nodes":{}}"#)?.code == "card.bad_update")
        #expect(updateErr(p, #"{"v":1,"nodes":{}}"#)?.path == "update")
        #expect(updateErr(s, #"{"v":2,"nodes":{}}"#)?.code == "card.bad_version")
    }

    @Test func messagesInBothLanguages() {
        let pre = #"{"id":"a","type":"text","text":"x"},{"id":"b","type":"text","text":"x"},{"id":"c","type":"text","text":"x"},"#
        let missing = card(pre + #"{"id":"d","type":"checklist","items":[{"id":"i","label":""}]}"#)
        let badType = card(pre + #"{"id":"d","type":"checklist","items":[{"id":"i","label":5}]}"#)
        let action = card(pre + #"{"id":"d","type":"buttons","actions":[{"id":"x","label":"X","do":"shell"}]}"#)
        let p = "nodes[3].items[0].label"
        #expect(L10n.$override.withValue(.pt) { err(missing)?.message } == "card: falta o campo obrigatório \(p)")
        #expect(L10n.$override.withValue(.en) { err(missing)?.message } == "card: the required field \(p) is missing")
        #expect(L10n.$override.withValue(.pt) { err(badType)?.message } == "card: \(p) deve ser uma string")
        #expect(L10n.$override.withValue(.en) { err(badType)?.message } == "card: \(p) must be a string")
        #expect(L10n.$override.withValue(.pt) { err(action)?.message } == #"card: nodes[3].actions[0].do: a ação "shell" não existe"#)
        #expect(L10n.$override.withValue(.en) { err(action)?.message } == #"card: nodes[3].actions[0].do: the action "shell" does not exist"#)
    }
}
