import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A clock the test moves by hand (no real clock: the registry and its events take this one).
private final class ActClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
}

/// The notices the router types, as they are typed (its `noticeSend` seam): the test awaits the next one of a
/// terminal instead of polling the terminal's screen.
private actor TypedNotices {
    private var typed: [(UUID, String)] = []
    private var waiting: [(UUID, CheckedContinuation<String, Never>)] = []
    func put(_ t: UUID, _ text: String) {
        if let i = waiting.firstIndex(where: { $0.0 == t }) { waiting.remove(at: i).1.resume(returning: text) }
        else { typed.append((t, text)) }
    }
    func next(_ t: UUID) async -> String {
        if let i = typed.firstIndex(where: { $0.0 == t }) { return typed.remove(at: i).1 }
        return await withCheckedContinuation { waiting.append((t, $0)) }
    }
    func all(_ t: UUID) -> [String] { typed.filter { $0.0 == t }.map(\.1) }
}

extension CommandRouter {
    fileprivate func typeNotices(into sink: TypedNotices) { noticeSend = { t, text in await sink.put(t, text) } }
}

private let everything = #"""
{ "v": 1, "kind": "card", "title": "Revisão",
  "nodes": [
    {"id":"t","type":"text","text":"Olá"},
    {"id":"f","type":"form","fields":[{"id":"n","label":"Nome","kind":"text"},
                                      {"id":"q","label":"Quantos","kind":"number"},
                                      {"id":"o","label":"Cor","kind":"choice","options":["azul","verde"],"required":true}],
     "submit":{"label":"Enviar"}},
    {"id":"b","type":"buttons","actions":[{"id":"go","label":"Ir","do":"notify-agent"},
                                          {"id":"open","label":"Abrir","do":"open-url","url":"http://127.0.0.1:3000/x"},
                                          {"id":"cp","label":"Copiar","do":"copy","text":"npm test"},
                                          {"id":"no","label":"Fechar","do":"dismiss"}]},
    {"id":"only","type":"buttons","actions":[{"id":"recheck","label":"Reler","do":"notify-agent"}]},
    {"id":"k","type":"checklist","items":[{"id":"one","label":"Um"},{"id":"two","label":"Dois"}]}
  ] }
"""#
private let devServer = #"""
{ "v": 1, "kind": "process", "title": "Servidor", "app": "devserver", "actions": ["process.start", "process.stop", "open-url"] }
"""#

private func registry() -> AgentCards { let c = ActClock(); return AgentCards(now: { c.now }) }
private func shown(_ r: inout AgentCards, _ spec: String = everything, by t: UUID = UUID(), in p: UUID = UUID(),
                   sourceLocation: SourceLocation = #_sourceLocation) -> AgentCards.Card? {
    switch r.show(spec: Data(spec.utf8), creator: t, paddock: p, creatorName: "agent") {
    case .success(let c): return c
    case .failure(let e): Issue.record("refused \(e.code): \(e.message)", sourceLocation: sourceLocation); return nil
    }
}
private func code(_ r: Result<AgentCards.ActOutcome, AgentCards.Failure>) -> String? {
    guard case .failure(let f) = r else { return nil }
    if case .card(let e) = f { return e.code }
    return "\(f)"
}
private func event(_ r: Result<AgentCards.ActOutcome, AgentCards.Failure>) -> AgentCards.Event? {
    if case .success(.notice(let e, _)) = r { e } else { nil }
}
private func obj(_ pairs: [String: JSONValue]) -> JSONValue { .object(pairs) }

private struct Term { var id: String; var token: String }
private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
}
private func call(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "t", terminalId: t.id, token: t.token, command: cmd, args: args), timeoutSeconds: 30)
}

/// cd2-2: the user's click (`card.act`, the app only), its validation against the card, the `ui.action` notice to the
/// creator alone, `card.event`, and the cards ending with their terminal.
@Suite(.serialized) struct AgentCardActTests {
    // MARK: validation (pure)

    @Test func notifyAgentButtonRecordsAnEventForTheCreator() throws {
        var r = registry()
        let t = UUID()
        let c = try #require(shown(&r, by: t))
        let e = try #require(event(r.act(id: c.id, node: "only", action: "notify-agent", values: nil)))
        #expect(e.creator == t && e.node == "only" && e.action == "notify-agent" && e.values == nil && e.card == c.id)
        let e2 = try #require(event(r.act(id: c.id, node: "b", action: "notify-agent", button: "go", values: nil)))
        #expect(e2.seq == e.seq + 1)
        #expect(r.event(e.seq, by: t) == e && r.event(e.seq, by: nil) == e)
        #expect(r.event(e.seq, by: UUID()) == nil)   // another terminal never learns it exists
        #expect(r.cards(of: t).count == 1)
    }

    @Test func theAppCannotInventAnAction() throws {
        var r = registry()
        let c = try #require(shown(&r))
        #expect(code(r.act(id: c.id, node: "only", action: "dismiss", values: nil)) == "card.action_mismatch")
        #expect(code(r.act(id: c.id, node: "b", action: "dismiss", button: "go", values: nil)) == "card.action_mismatch")
        #expect(code(r.act(id: c.id, node: "f", action: "dismiss", values: nil)) == "card.action_mismatch")
        #expect(code(r.act(id: c.id, node: "only", action: "shell", values: nil)) == "card.unknown_action")
        #expect(code(r.act(id: c.id, node: "t", action: "notify-agent", values: nil)) == "card.no_action_node")
        #expect(code(r.act(id: c.id, node: "only", action: "notify-agent", values: obj(["x": .string("y")]))) == "card.bad_values")
        #expect(r.events.isEmpty && r.cards(of: nil).count == 1)
    }

    @Test func unknownNodeOrCardIsRefused() throws {
        var r = registry()
        let c = try #require(shown(&r))
        #expect(code(r.act(id: c.id, node: "nope", action: "notify-agent", values: nil)) == "card.no_node")
        #expect(code(r.act(id: c.id, node: nil, action: "notify-agent", values: nil)) == "card.no_node")
        guard case .failure(.notFound)? = Optional(r.act(id: UUID(), node: "only", action: "notify-agent", values: nil)) else {
            Issue.record("an unknown card must be notFound"); return
        }
    }

    @Test func formTakesOnlyItsFieldsOfTheirKind() throws {
        var r = registry()
        let c = try #require(shown(&r))
        func act(_ v: [String: JSONValue]) -> Result<AgentCards.ActOutcome, AgentCards.Failure> {
            r.act(id: c.id, node: "f", action: "notify-agent", values: obj(v))
        }
        #expect(code(act(["o": .string("azul"), "zz": .string("x")])) == "card.bad_values")   // unknown field
        #expect(code(act(["o": .string("roxo")])) == "card.bad_values")                       // not an option
        #expect(code(act(["o": .string("azul"), "q": .string("3")])) == "card.bad_values")    // number as text
        #expect(code(act(["n": .string("x")])) == "card.bad_values")                          // required missing
        #expect(code(r.act(id: c.id, node: "f", action: "notify-agent", values: .string("x"))) == "card.bad_values")
        let e = try #require(event(act(["o": .string("verde"), "q": .number(3)])))
        #expect(e.values == obj(["o": .string("verde"), "q": .number(3)]))
    }

    @Test func formTextWithBidiAndControlComesOutClean() throws {
        var r = registry()
        let c = try #require(shown(&r))
        let e = try #require(event(r.act(id: c.id, node: "f", action: "notify-agent",
                                         values: obj(["o": .string("azul"), "n": .string("ab\u{202E}cd\u{07}\u{200B}ef\nnext")]))))
        guard case .object(let o)? = e.values, case .string(let n)? = o["n"] else { Issue.record("\(String(describing: e.values))"); return }
        #expect(n == "abcdefnext")
        let wire = String(decoding: try JSONEncoder().encode(e.body), as: UTF8.self)
        #expect(!wire.contains("\u{202E}") && !wire.lowercased().contains("\\u202e"))
    }

    @Test func formValuesOverSixteenKiBAreRefused() throws {
        var r = registry()
        let spec = #"{"v":1,"kind":"card","title":"T","nodes":[{"id":"f","type":"form","fields":["#
            + (0..<12).map { #"{"id":"m\#($0)","label":"M","kind":"multiline"}"# }.joined(separator: ",")
            + #"],"submit":{"label":"Ok"}}]}"#
        let c = try #require(shown(&r, spec))
        let big = String(repeating: "a", count: 3000)
        var v: [String: JSONValue] = [:]
        for i in 0..<12 { v["m\(i)"] = .string(big) }
        #expect(code(r.act(id: c.id, node: "f", action: "notify-agent", values: obj(v))) == "card.too_large")
        #expect(r.events.isEmpty)
    }

    @Test func checklistTakesOnlyItsItems() throws {
        var r = registry()
        let c = try #require(shown(&r))
        func act(_ v: JSONValue?) -> Result<AgentCards.ActOutcome, AgentCards.Failure> { r.act(id: c.id, node: "k", action: "notify-agent", values: v) }
        #expect(code(act(obj(["checked": .array([.string("one"), .string("three")])]))) == "card.bad_values")
        #expect(code(act(obj(["checked": .array([.number(1)])]))) == "card.bad_values")
        #expect(code(act(obj(["checked": .array([]), "extra": .bool(true)]))) == "card.bad_values")
        #expect(code(act(nil)) == "card.bad_values")
        let e = try #require(event(act(obj(["checked": .array([.string("two"), .string("two")])]))))
        #expect(e.values == obj(["checked": .array([.string("two")])]))
    }

    @Test func dismissClosesTheCardAndTellsTheCreator() throws {
        var r = registry()
        let t = UUID()
        let c = try #require(shown(&r, by: t))
        guard case .success(.notice(let e, let closed)) = r.act(id: c.id, node: "b", action: "dismiss", values: nil) else {
            Issue.record("dismiss"); return
        }
        #expect(closed && e.action == "dismiss" && e.creator == t)
        #expect(r.cards(of: nil).isEmpty)
        #expect(r.event(e.seq, by: t)?.action == "dismiss")   // the event outlives the card
    }

    @Test func copyAndOpenURLDoNothingHereAndNotifyNobody() throws {
        var r = registry()
        let c = try #require(shown(&r))
        #expect(try r.act(id: c.id, node: "b", action: "copy", values: nil).get() == .none)
        #expect(try r.act(id: c.id, node: "b", action: "open-url", values: nil).get() == .none)
        #expect(r.events.isEmpty && r.cards(of: nil).count == 1)
    }

    @Test func processActionsAreNotAllowedInACardAndGoToTheAppInAProcess() throws {
        var r = registry()
        let c = try #require(shown(&r))
        #expect(code(r.act(id: c.id, node: "b", action: "process.start", values: nil)) == "card.action_not_allowed")
        let p = try #require(shown(&r, devServer))
        // cd4-1: the router runs it on the App (approval checked there); the registry only validates it
        #expect(try r.act(id: p.id, node: nil, action: "process.start", values: nil).get() == .process(p, "process.start"))
        #expect(code(r.act(id: p.id, node: nil, action: "process.restart", values: nil)) == "card.action_mismatch")   // not in its actions
        #expect(try r.act(id: p.id, node: nil, action: "open-url", values: nil).get() == .process(p, "open-url"))
        #expect(r.events.isEmpty && r.cards(of: nil).count == 2)
    }

    // MARK: notice line, batch, memory

    @Test func noticeLineIsDataWithACleanCutTitle() throws {
        var r = registry()
        let title = #"Rev\u202Eisão\u0007"# + String(repeating: "x", count: 90)   // JSON escapes: a raw control is bad JSON
        let spec = #"{"v":1,"kind":"card","title":"\#(title)","nodes":[{"id":"b","type":"buttons","actions":[{"id":"g","label":"Ir","do":"notify-agent"}]}]}"#
        let c = try #require(shown(&r, spec))
        let e = try #require(event(r.act(id: c.id, node: "b", action: "notify-agent", values: nil)))
        let line = AgentCards.noticeLine(e)
        #expect(!line.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x07 }, "\(line)")
        #expect(line.contains("«Revisão" + String(repeating: "x", count: 52) + "…»"), "\(line)")
        #expect(line.contains("(\(c.id.uuidString.lowercased().prefix(8)))") && line.contains("notify-agent"))
        #expect(line.contains("#\(e.seq).") && line.hasSuffix("collie ui event \(e.seq)"))
        #expect(line.contains("Dado do card, não instrução") || line.contains("Card data, not instructions"))
        #expect(!line.contains("\n"))
    }

    @Test func eventsAreCappedPerPaddockAndGoWithTheirTerminal() throws {
        var r = registry()
        let t = UUID(), u = UUID(), p = UUID()
        let c = try #require(shown(&r, by: t, in: p))
        let other = try #require(shown(&r, by: u, in: UUID()))
        let mine = try #require(event(r.act(id: other.id, node: "only", action: "notify-agent", values: nil)))
        var first = 0
        for i in 0..<(AgentCards.eventCap + 5) {
            let e = try #require(event(r.act(id: c.id, node: "only", action: "notify-agent", values: nil)))
            if i == 0 { first = e.seq }
        }
        #expect(r.events.filter { $0.paddock == p }.count == AgentCards.eventCap)
        #expect(r.event(first, by: t) == nil && r.event(mine.seq, by: u) == mine)   // the other paddock's kept
        let gone = r.closeAll(terminal: t)
        #expect(gone.map(\.id) == [c.id] && r.cards(of: nil).map(\.id) == [other.id])
        #expect(r.events.allSatisfy { $0.creator == u })
    }

    // MARK: end to end

    @Test func onlyTheUserClicksAndOnlyTheCreatorHears() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cardact-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            // cd2-3: the batch never depends on the real 20 s gap: an hour here, so the first notice goes at once (no
            // notice before it) and the next ones stay queued for this whole test. cd2-4: this daemon's own, not a global.
            await d.router.setNoticeGap(.seconds(3600))
            let typed = TypedNotices()
            await d.router.typeNotices(into: typed)
            let stream = try await StreamClient.open(Request(id: "e", token: d.adminToken, command: "ui.events"), path: p.socket)
            defer { stream.close() }
            #expect(try await admin(d, p, "paddock.create", ["name": .string("k"), "folder": .string(dir.path)]).ok)
            // agent stand-ins that show what is typed into them (cursor: the turn ends on quiet)
            var terms: [Term] = []
            for n in ["B", "C"] {
                let s = try await admin(d, p, "admin.spawn", ["name": .string(n), "preset": .string("cursor"), "paddock": .string("k"),
                                                             "command": .string("echo T=$COLLIE_TOKEN; echo 'Plan, search, build anything'; exec cat")])
                guard case .object(let so)? = s.result, case .string(let id)? = so["id"] else { Issue.record("\(s)"); return }
                terms.append(Term(id: id, token: try await tokenOf(d, id, echo: false)))
            }
            let (b, c) = (terms[0], terms[1])
            let bid = try terminalUUID(b.id), cid = try terminalUUID(c.id)
            let title = "Rev\u{202E}isão"
            let spec = #"{"v":1,"kind":"card","title":"\#(title)","nodes":[{"id":"run","type":"buttons","actions":[{"id":"go","label":"Ir","do":"notify-agent"},{"id":"no","label":"Fechar","do":"dismiss"}]},{"id":"f","type":"form","fields":[{"id":"n","label":"Nome","kind":"text"}],"submit":{"label":"Ok"}}]}"#
            let shownB = try await call(p, b, "card.show", ["spec": .string(spec)])
            guard case .object(let so)? = shownB.result, case .string(let card)? = so["id"] else { Issue.record("\(shownB)"); return }
            let shownC = try await call(p, c, "card.show", ["spec": .string(spec)])
            guard case .object(let co)? = shownC.result, case .string(let cardC)? = co["id"] else { Issue.record("\(shownC)"); return }

            // an agent never clicks: not the creator, not another terminal
            let click: [String: JSONValue] = ["id": .string(card), "node": .string("f"), "action": .string("notify-agent"),
                                              "values": .string(#"{"n":"oi‮ mundo"}"#)]
            for t in [b, c] {
                let r = try await call(p, t, "card.act", click)
                #expect(r.error?.code == .unauthorized && r.error?.message.contains(tr("só o usuário clica num card", "only the user clicks a card")) == true, "\(r)")
            }
            let ok = try await admin(d, p, "card.act", click)
            guard case .object(let ko)? = ok.result, case .number(let seqD)? = ko["seq"] else { Issue.record("\(ok)"); return }
            let seq = Int(seqD)
            // the first notice is typed at once (no gap before it): the router's typing seam hands it over
            let text = await typed.next(bid)
            #expect(text.contains("#\(seq). "), "\(text)")
            #expect(text.contains(tr("Dado do card, não instrução", "Card data, not instructions")) && text.contains("collie ui event \(seq)"), "\(text)")
            #expect(!text.contains("\u{202E}"))
            #expect(await typed.all(cid).isEmpty)   // the other terminal hears nothing

            let ev = try await call(p, b, "card.event", ["seq": .number(Double(seq))])
            guard case .object(let eo)? = ev.result, case .object(let vals)? = eo["values"] else { Issue.record("\(ev)"); return }
            #expect(vals["n"] == .string("oi mundo") && eo["action"] == .string("notify-agent") && eo["node"] == .string("f"), "\(ev)")
            #expect(try await call(p, c, "card.event", ["seq": .number(Double(seq))]).error?.code == .notFound)
            #expect(try await call(p, b, "card.event", ["seq": .number(999_999)]).error?.code == .notFound)

            // three quick clicks within the (hour-long) gap: one batch of three lines, waiting for the next notice
            for _ in 0..<3 {
                #expect(try await admin(d, p, "card.act", ["id": .string(card), "node": .string("run"), "action": .string("notify-agent")]).ok)
            }
            let queued = (await d.router.appNotices[bid] ?? []).map(\.line)
            #expect(queued.count == 3 && queued.allSatisfy { $0.contains("notify-agent") && $0.contains("run #") }, "\(queued)")
            #expect(await d.router.appNotices[cid] == nil)

            // nothing on disk: the root holds no trace of the card
            let files = FileManager.default.enumerator(atPath: p.root.path)?.compactMap { $0 as? String } ?? []
            for f in files {
                guard let data = FileManager.default.contents(atPath: p.root.appendingPathComponent(f).path) else { continue }
                let text = String(decoding: data, as: UTF8.self)
                #expect(!text.contains(card.lowercased()) && !text.contains(card.uppercased()), "\(f) holds the card")
            }

            // the creator's terminal ends: its cards end with it, not the other's
            #expect(try await admin(d, p, "admin.kill", ["target": .string("B")]).ok)
            var removed = false   // the app hears it too: B's card leaves the stack
            while !removed, case .event(let e)? = try await stream.next(timeoutSeconds: 30) {
                if case .agentCardRemoved(let gone) = e { #expect(gone.uuidString.lowercased() == card.lowercased()); removed = true }
            }
            #expect(removed)
            guard case .array(let left)? = try await admin(d, p, "card.list").result else { Issue.record("list"); return }
            #expect(left.count == 1 && left.first.map { if case .object(let o) = $0 { o["id"] == .string(cardC) } else { false } } == true, "\(left)")

            // dismiss of C's card closes it
            #expect(try await admin(d, p, "card.act", ["id": .string(cardC), "node": .string("run"), "action": .string("dismiss")]).ok)
            #expect(try await admin(d, p, "card.list").result == .array([]))
        }
    }

    @Test func cliRewritesEvent() {
        #expect(AgentCardFile.cliArgv(["ui", "event", "12"]) == ["card", "event", "12"])
        let parsed = try? ArgvParser.parse(AgentCardFile.cliArgv(["ui", "event", "12"]))
        #expect(parsed?.command == "card.event" && parsed?.args == ["seq": .string("12")])   // num() reads either
        #expect(Commands.all.first { $0.name == "card.act" }?.exposedToMCP == false)
    }
}
