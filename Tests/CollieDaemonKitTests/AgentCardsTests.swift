import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A clock the test moves by hand.
private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t += s; lock.unlock() }
}

private let devServer = #"""
{ "v": 1, "kind": "process", "title": "Servidor de desenvolvimento", "app": "devserver",
  "show": ["state", "port", "health", "log"], "logLines": 20,
  "actions": ["process.start", "process.stop", "process.restart", "open-url"] }
"""#
private let release = #"""
{ "v": 1, "kind": "card", "title": "Antes do v1.0.0",
  "nodes": [ {"id":"ci","type":"status","label":"CI da main","state":"running"},
             {"id":"run","type":"buttons","actions":[{"id":"recheck","label":"Reler CI","do":"notify-agent"}]} ] }
"""#
private let allNodes = #"""
{ "v": 1, "kind": "card", "title": "Todos os nós",
  "nodes": [
    {"id":"t","type":"text","text":"Olá\nmundo","style":"heading"},
    {"id":"s","type":"status","label":"Build","state":"warn","detail":"2 avisos"},
    {"id":"l","type":"list","items":["a","b"],"ordered":true},
    {"id":"tb","type":"table","columns":["k","v"],"rows":[["x","1"],["y","2"]]},
    {"id":"c","type":"code","code":"let x = 1\n\nprint(x)","language":"swift"},
    {"id":"p","type":"progress","label":"Testes","value":3,"total":7},
    {"id":"ch","type":"chart","style":"line","series":[{"name":"ms","points":[1.5,2,3.25]}],"labels":["a","b","c"]},
    {"id":"f","type":"form","fields":[{"id":"n","label":"Nome","kind":"text","placeholder":"seu nome"},
                                      {"id":"o","label":"Cor","kind":"choice","options":["azul","verde"],"required":true}],
     "submit":{"label":"Enviar"}},
    {"id":"b","type":"buttons","actions":[{"id":"go","label":"Ir","do":"notify-agent"},
                                          {"id":"open","label":"Abrir","do":"open-url","url":"http://127.0.0.1:3000/x"},
                                          {"id":"cp","label":"Copiar","do":"copy","text":"npm test"},
                                          {"id":"no","label":"Fechar","do":"dismiss"}]},
    {"id":"k","type":"checklist","items":[{"id":"one","label":"Um","checked":true},{"id":"two","label":"Dois"}]}
  ] }
"""#
private func textCard(_ text: String = "v0") -> String {
    #"{"v":1,"kind":"card","title":"T","nodes":[{"id":"t","type":"text","text":"\#(text)"}]}"#
}
private func textUpdate(_ text: String) -> Data { Data(#"{"v":1,"nodes":{"t":{"text":"\#(text)"}}}"#.utf8) }

private func registry(_ c: FakeClock = FakeClock()) -> AgentCards { AgentCards(now: { c.now }) }
private func shown(_ r: inout AgentCards, _ spec: String = textCard(), by t: UUID, in p: UUID, sourceLocation: SourceLocation = #_sourceLocation) -> AgentCards.Card? {
    switch r.show(spec: Data(spec.utf8), creator: t, paddock: p, creatorName: "agent") {
    case .success(let c): return c
    case .failure(let e): Issue.record("refused \(e.code): \(e.message)", sourceLocation: sourceLocation); return nil
    }
}
private func showError(_ r: inout AgentCards, _ spec: Data, by t: UUID = UUID(), in p: UUID = UUID()) -> AgentCardError? {
    if case .failure(let e) = r.show(spec: spec, creator: t, paddock: p, creatorName: "agent") { e } else { nil }
}
private func text(_ c: AgentCards.Card?) -> String? {
    if case .text(let s, _)? = c?.spec.nodes.first?.body { s } else { nil }
}
private func failure<T>(_ r: Result<T, AgentCards.Failure>) -> AgentCards.Failure? {
    if case .failure(let f) = r { f } else { nil }
}

private struct Term { var id: String; var token: String }
private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
}
private func call(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "t", terminalId: t.id, token: t.token, command: cmd, args: args), timeoutSeconds: 30)
}

/// cd2-1: the daemon's card registry (pure, fake clock), `wire()`, the frames, the CLI rewrite and file reader, and
/// `card.show`/`card.list` end to end.
@Suite struct AgentCardsTests {
    // MARK: show

    @Test func showValidGivesAnID() throws {
        var r = registry()
        let t = UUID(), p = UUID()
        let c = try #require(shown(&r, release, by: t, in: p))
        #expect(c.createdBy == t && c.paddock == p && c.spec.title == "Antes do v1.0.0")
        #expect(r.cards(of: t).map(\.id) == [c.id])
    }

    @Test func bothDesignExamplesAccepted() throws {
        var r = registry()
        let t = UUID(), p = UUID()
        let a = try #require(shown(&r, release, by: t, in: p))
        let b = try #require(shown(&r, devServer, by: t, in: p))
        #expect(a.spec.kind == .card && b.spec.kind == .process && b.spec.process?.app == "devserver")
        #expect(a.id != b.id)
    }

    @Test func invalidSpecCarriesItsCodeInTheMessage() throws {
        var r = registry()
        let big = try #require(showError(&r, Data(repeating: 0x20, count: AgentCardSpec.maxBytes + 1)))
        #expect(big.code == "card.too_large")
        #expect(AgentCards.Failure.card(big).protocolError.message.hasPrefix("card.too_large: card:"))
        #expect(AgentCards.Failure.card(big).protocolError.code == .invalidArgs)
        let shell = #"{"v":1,"kind":"card","title":"T","nodes":[{"id":"b","type":"buttons","actions":[{"id":"x","label":"Go","do":"shell"}]}]}"#
        let act = try #require(showError(&r, Data(shell.utf8)))
        #expect(act.code == "card.unknown_action")
        #expect(AgentCards.Failure.card(act).protocolError.message.hasPrefix("card.unknown_action: "))
        #expect(r.cards(of: nil).isEmpty)
    }

    // MARK: limits

    @Test func fifthCardOfATerminalIsRefused() throws {
        var r = registry()
        let t = UUID(), p = UUID()
        for _ in 0..<4 { _ = try #require(shown(&r, by: t, in: p)) }
        let e = try #require(showError(&r, Data(textCard().utf8), by: t, in: p))
        #expect(e.code == "card.too_many_cards")
        #expect(r.cards(of: t).count == 4)   // the oldest is never closed
        #expect(shown(&r, by: UUID(), in: p) != nil)   // another terminal still may
    }

    @Test func seventeenthCardOfAPaddockIsRefused() throws {
        var r = registry()
        let p = UUID(), terms = (0..<5).map { _ in UUID() }
        for t in terms.prefix(4) { for _ in 0..<4 { _ = try #require(shown(&r, by: t, in: p)) } }
        let e = try #require(showError(&r, Data(textCard().utf8), by: terms[4], in: p))
        #expect(e.code == "card.too_many_cards" && r.cards(of: nil).count == 16)
        #expect(shown(&r, by: terms[4], in: UUID()) != nil)   // another paddock is its own count
    }

    @Test func closingOneFreesTheSlot() throws {
        var r = registry()
        let t = UUID(), p = UUID()
        var ids: [UUID] = []
        for _ in 0..<4 { ids.append(try #require(shown(&r, by: t, in: p)).id) }
        #expect(showError(&r, Data(textCard().utf8), by: t, in: p)?.code == "card.too_many_cards")
        #expect(failure(r.close(id: ids[0], by: t)) == nil)
        #expect(shown(&r, by: t, in: p) != nil)
    }

    // MARK: update

    @Test func creatorUpdateIsApplied() throws {
        var r = registry()
        let t = UUID(), p = UUID()
        let c = try #require(shown(&r, by: t, in: p))
        guard case .success(.applied(let u)) = r.update(id: c.id, data: textUpdate("v1"), by: t) else { Issue.record("not applied"); return }
        #expect(text(u) == "v1" && text(r.cards(of: t).first) == "v1")
        guard case .success(.applied) = r.update(id: c.id, data: textUpdate("v2"), by: nil) else { Issue.record("admin refused"); return }
    }

    @Test func updateFromAnotherTerminalIsUnauthorized() throws {
        var r = registry()
        let t = UUID(), p = UUID()
        let c = try #require(shown(&r, by: t, in: p))
        guard case .unauthorized? = failure(r.update(id: c.id, data: textUpdate("x"), by: UUID())) else { Issue.record("accepted"); return }
        #expect(text(r.cards(of: t).first) == "v0")
        #expect(failure(r.update(id: c.id, data: textUpdate("x"), by: UUID()))?.protocolError.code == .unauthorized)
    }

    @Test func updateOfAnUnknownIDIsNotFound() {
        var r = registry()
        #expect(failure(r.update(id: UUID(), data: textUpdate("x"), by: nil))?.protocolError.code == .notFound)
    }

    @Test func updateIsAtomic() throws {
        var r = registry()
        let t = UUID(), p = UUID()
        let c = try #require(shown(&r, by: t, in: p))
        let bad = Data(#"{"v":1,"nodes":{"t":{"text":"changed"},"zz":{"text":"no"}}}"#.utf8)
        guard case .card(let e)? = failure(r.update(id: c.id, data: bad, by: t)) else { Issue.record("accepted"); return }
        #expect(e.code == "card.unknown_id")
        #expect(r.cards(of: t).first?.spec == c.spec)
    }

    // MARK: rate

    @Test func elevenAtOnceAppliesTenDropsOne() throws {
        let clock = FakeClock()
        var r = registry(clock)
        let t = UUID(), p = UUID()
        let c = try #require(shown(&r, by: t, in: p))
        var applied = 0, dropped = 0
        for i in 1...11 {
            switch r.update(id: c.id, data: textUpdate("v\(i)"), by: t) {
            case .success(.applied): applied += 1
            case .success(.dropped): dropped += 1
            case .failure(let f): Issue.record("\(f)")
            }
        }
        #expect(applied == 10 && dropped == 1)
        #expect(text(r.cards(of: t).first) == "v10")
    }

    @Test func droppedKeepOnlyTheLastAppliedWhenTheWindowOpens() throws {
        let clock = FakeClock()
        var r = registry(clock)
        let t = UUID(), p = UUID()
        let c = try #require(shown(&r, by: t, in: p))
        for i in 1...10 { _ = r.update(id: c.id, data: textUpdate("v\(i)"), by: t) }
        for i in 0..<30 {
            guard case .success(.dropped) = r.update(id: c.id, data: textUpdate("d\(i)"), by: t) else { Issue.record("not dropped \(i)"); return }
        }
        #expect(r.flush().isEmpty)   // the window is still full
        #expect(text(r.cards(of: t).first) == "v10")
        clock.advance(1)
        let out = r.flush()
        #expect(out.count == 1 && text(out.first) == "d29")
        #expect(text(r.cards(of: t).first) == "d29")
        #expect(r.flush().isEmpty)   // no queue: nothing else was kept
    }

    // MARK: close

    @Test func closeByTheCreatorAndByTheAdmin() throws {
        var r = registry()
        let t = UUID(), p = UUID()
        let a = try #require(shown(&r, by: t, in: p)), b = try #require(shown(&r, by: t, in: p))
        #expect(failure(r.close(id: a.id, by: t)) == nil)
        #expect(failure(r.close(id: b.id, by: nil)) == nil)
        #expect(r.cards(of: nil).isEmpty)
        #expect(failure(r.close(id: a.id, by: t))?.protocolError.code == .notFound)
    }

    @Test func closeFromAnotherTerminalIsUnauthorized() throws {
        var r = registry()
        let t = UUID(), p = UUID()
        let c = try #require(shown(&r, by: t, in: p))
        #expect(failure(r.close(id: c.id, by: UUID())) == .unauthorized(AgentCards.notYours))
        #expect(r.cards(of: t).count == 1)
        #expect(r.closeAll(terminal: t).map(\.id) == [c.id] && r.cards(of: nil).isEmpty)
    }

    // MARK: wire

    @Test func wireRoundTripsTheExamplesAndEveryNodeType() throws {
        for s in [release, devServer, allNodes] {
            let spec = try AgentCardSpec.parse(Data(s.utf8)).get()
            #expect(AgentCardSpec.parse(spec.wire()) == .success(spec), "\(String(decoding: spec.wire(), as: UTF8.self))")
        }
        let every = try AgentCardSpec.parse(Data(allNodes.utf8)).get()
        #expect(every.nodes.count == 10)
    }

    @Test func wireCarriesTheCleanedTitle() throws {
        // the raw title holds the real scalars (bidi override, isolate, zero-width space) and a JSON-escaped bell
        let title = "a\u{202E}b\u{2066}c\u{200B}d" + #"\u0007"# + "e"
        #expect(title.unicodeScalars.contains { $0.value == 0x202E } && title.unicodeScalars.contains { $0.value == 0x2066 }
                && title.unicodeScalars.contains { $0.value == 0x200B })
        let raw = #"{"v":1,"kind":"card","title":"\#(title)","nodes":[{"id":"t","type":"text","text":"x\#u{2066}y"}]}"#
        let spec = try AgentCardSpec.parse(Data(raw.utf8)).get()
        let wire = String(decoding: spec.wire(), as: UTF8.self)
        let bad: [UInt32] = [0x202E, 0x2066, 0x200B, 0x07]
        #expect(spec.title == "abcde")
        #expect(!spec.title.unicodeScalars.contains { bad.contains($0.value) }, "\(spec.title.unicodeScalars.map(\.value))")
        #expect(!wire.unicodeScalars.contains { bad.contains($0.value) }, "\(wire)")
        for esc in ["\\u202e", "\\u2066", "\\u200b", "\\u0007"] { #expect(!wire.lowercased().contains(esc), "\(wire)") }
        #expect(try AgentCardSpec.parse(spec.wire()).get().title == "abcde")
    }

    // MARK: frames

    @Test func framesRoundTripAndAnUnknownOneDoesNotBreakTheOthers() throws {
        let f = AgentCardFrame(id: UUID(), createdBy: UUID(), creatorName: "build\u{202E}er\nx", paddock: UUID(),
                               createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
                               spec: String(decoding: try AgentCardSpec.parse(Data(release.utf8)).get().wire(), as: UTF8.self))
        #expect(f.creatorName == "builderx")
        let events: [WorkspaceEvent] = [.agentCard(f), .agentCardRemoved(f.id)]
        for e in events {
            #expect(try JSONDecoder().decode(WorkspaceEvent.self, from: JSONEncoder().encode(e)) == e)
        }
        let a = String(decoding: try JSONEncoder().encode(events[0]), as: UTF8.self)
        let b = String(decoding: try JSONEncoder().encode(events[1]), as: UTF8.self)
        let mixed = "[\(a),{\"t\":\"fromTheFuture\",\"id\":\"x\"},\(b)]"
        let got = try JSONDecoder().decode([Lossy<WorkspaceEvent>].self, from: Data(mixed.utf8)).compactMap(\.value)
        #expect(got == events)
    }

    // MARK: CLI

    @Test func cliRewritesOnlyTheCardWords() {
        #expect(AgentCardFile.cliArgv(["ui", "show", "--spec", "x"]) == ["card", "show", "--spec", "x"])
        #expect(AgentCardFile.cliArgv(["ui", "update", "id", "--data", "-"]) == ["card", "update", "id", "--data", "-"])
        #expect(AgentCardFile.cliArgv(["ui", "close", "id"]) == ["card", "close", "id"])
        #expect(AgentCardFile.cliArgv(["ui", "list"]) == ["card", "list"])
        #expect(AgentCardFile.cliArgv(["ui", "attach", "abc"]) == ["ui", "attach", "abc"])
        #expect(AgentCardFile.cliArgv(["ui", "snapshot"]) == ["ui", "snapshot"])
        #expect(AgentCardFile.cliArgv(["paddock", "show"]) == ["paddock", "show"])
        let parsed = try? ArgvParser.parse(AgentCardFile.cliArgv(["ui", "show", "--spec", "x"]))
        #expect(parsed?.command == "card.show" && parsed?.args == ["spec": .string("x")])
    }

    @Test func cliFileReaderRefusesSymlinkAndFIFOAndCutsAtTheLimit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cards-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let big = dir.appendingPathComponent("big.json")
        try Data(repeating: 0x61, count: 100_000).write(to: big)
        #expect(try AgentCardFile.read("big.json", max: AgentCardSpec.maxBytes, cwd: dir.path).count == AgentCardSpec.maxBytes + 1)
        #expect(try AgentCardFile.read(big.path, max: AgentCardSpec.maxUpdateBytes, cwd: "/").count == AgentCardSpec.maxUpdateBytes + 1)
        let small = dir.appendingPathComponent("small.json")
        try Data(textCard().utf8).write(to: small)
        #expect(try AgentCardFile.read("small.json", max: AgentCardSpec.maxBytes, cwd: dir.path) == Data(textCard().utf8))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link.json"), withDestinationURL: small)
        #expect(throws: ProtocolError.self) { try AgentCardFile.read("link.json", max: AgentCardSpec.maxBytes, cwd: dir.path) }
        let fifo = dir.appendingPathComponent("pipe")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        #expect(throws: ProtocolError.self) { try AgentCardFile.read("pipe", max: AgentCardSpec.maxBytes, cwd: dir.path) }
    }

    // MARK: end to end

    @Test func showThenListByAdminAndByAnotherTerminal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cards-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            #expect(try await admin(d, p, "paddock.create", ["name": .string("k"), "folder": .string(dir.path)]).ok)
            var terms: [Term] = []
            for n in ["A", "B"] {
                let s = try await admin(d, p, "admin.spawn", ["name": .string(n), "preset": .string("shell"), "paddock": .string("k")])
                guard case .object(let so)? = s.result, case .string(let id)? = so["id"] else { Issue.record("\(s)"); return }
                terms.append(Term(id: id, token: try await tokenOf(d, id)))
            }
            let shown = try await call(p, terms[0], "card.show", ["spec": .string(release)])
            guard case .object(let so)? = shown.result, case .string(let cid)? = so["id"] else { Issue.record("\(shown)"); return }
            let bad = try await call(p, terms[0], "card.show", ["spec": .string(#"{"v":2}"#)])
            #expect(bad.error?.code == .invalidArgs && bad.error?.message.hasPrefix("card.bad_version: ") == true, "\(bad)")

            guard case .array(let all)? = try await admin(d, p, "card.list").result, case .object(let row)? = all.first else {
                Issue.record("admin list"); return
            }
            #expect(all.count == 1 && row["id"] == .string(cid) && row["createdBy"] == .string(terms[0].id.lowercased()))
            #expect(row["creatorName"] == .string("A") && row["title"] == .string("Antes do v1.0.0") && row["kind"] == .string("card"))
            #expect(try await call(p, terms[1], "card.list").result == .array([]))
            #expect(try await call(p, terms[0], "card.list").result.map { if case .array(let a) = $0 { a.count } else { 0 } } == 1)
            #expect(try await call(p, terms[1], "card.close", ["id": .string(cid)]).error?.code == .unauthorized)
            #expect(try await call(p, terms[0], "card.close", ["id": .string(cid)]).ok)
            #expect(try await admin(d, p, "card.list").result == .array([]))
        }
    }
}
