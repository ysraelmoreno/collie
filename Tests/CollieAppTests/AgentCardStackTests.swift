import Testing
import Foundation
import CollieProtocol
@testable import CollieCore
import CollieClient
@testable import CollieApp

private let pad = UUID()
private let alpha = UUID()
private let beta = UUID()
private let t0 = Date(timeIntervalSince1970: 1_000_000)

private func term(_ id: UUID, _ name: String) -> TerminalRecord {
    TerminalRecord(id: id, name: name, preset: .shell, command: nil, cwd: "/tmp", isShepherd: false)
}
private func spec(_ nodes: String, title: String = "T") -> String { #"{"v":1,"kind":"card","title":"\#(title)","nodes":[\#(nodes)]}"# }
private let textNode = #"{"id":"t","type":"text","text":"oi"}"#
private func frame(_ by: UUID, at s: Double, name: String = "agente", spec raw: String = spec(textNode), id: UUID = UUID()) -> AgentCardFrame {
    AgentCardFrame(id: id, createdBy: by, creatorName: name, paddock: pad, createdAt: Date(timeIntervalSince1970: t0.timeIntervalSince1970 + s), spec: raw)
}
private func item(_ raw: String) throws -> AgentCardFloat.Item {
    try #require(AgentCardFloat.make(frames: [frame(alpha, at: 0, spec: raw)], terminals: [term(alpha, "a")], expanded: []).first)
}
private func values(_ o: AgentCardFloat.Outcome) -> JSONValue? {
    guard case .send(let r) = o, let v = r.values else { return nil }
    return try? JSONDecoder().decode(JSONValue.self, from: Data(v.utf8))
}

@MainActor @Suite(.appPT) struct AgentCardStackTests {
    // MARK: make

    @Test func creationOrderPerTerminal() {
        let a = frame(alpha, at: 20), b = frame(alpha, at: 5), c = frame(alpha, at: 10)
        let items = AgentCardFloat.make(frames: [a, b, c], terminals: [term(alpha, "a")], expanded: [])
        #expect(items.map(\.id) == [b.id, c.id, a.id])
        #expect(items.allSatisfy { $0.anchor == alpha })
    }

    @Test func threeCardsTheTwoNewestOpenTheOldestAPill() {
        let fs = [frame(alpha, at: 0), frame(alpha, at: 1), frame(alpha, at: 2)]
        let items = AgentCardFloat.make(frames: fs, terminals: [term(alpha, "a")], expanded: [])
        #expect(items.map(\.collapsed) == [true, false, false])
    }

    @Test func twoCardsBothOpen() {
        let items = AgentCardFloat.make(frames: [frame(alpha, at: 0), frame(alpha, at: 1)], terminals: [term(alpha, "a")], expanded: [])
        #expect(items.map(\.collapsed) == [false, false])
    }

    @Test func expandedOldestOpensAndClosesTheOldestOpen() {
        let fs = (0..<4).map { frame(alpha, at: Double($0)) }
        let items = AgentCardFloat.make(frames: fs, terminals: [term(alpha, "a")], expanded: [fs[0].id])
        #expect(items.map(\.collapsed) == [false, true, true, false])
        #expect(items.filter { !$0.collapsed }.count == 2)
    }

    @Test func offCanvasTerminalHasNoAnchorAndTerminalsDoNotMix() {
        let fs = [frame(alpha, at: 0), frame(alpha, at: 1), frame(beta, at: 2), frame(beta, at: 3), frame(alpha, at: 4)]
        let items = AgentCardFloat.make(frames: fs, terminals: [term(alpha, "a")], expanded: [])
        #expect(items.filter { $0.anchor == nil }.map(\.id) == [fs[2].id, fs[3].id])
        // beta's 2 cards both open; only alpha's oldest of 3 is a pill
        #expect(items.map(\.collapsed) == [true, false, false, false, false])
    }

    @Test func creatorWithBidiAndControlComesOutClean() throws {
        let i = try #require(AgentCardFloat.make(frames: [frame(alpha, at: 0, name: "ev\u{202E}il\u{0007}\nname\u{200B}")],
                                                 terminals: [term(alpha, "a")], expanded: []).first)
        #expect(i.creator == "evilname")
        #expect(i.byline.contains("evilname"))
        #expect(!i.creator.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x202E || $0.value == 0x200B })
    }

    @Test func hostileSpecIsInvalidWithItsCodeAndNoEcho() throws {
        let raw = #"{"v":1,"kind":"<script>alert(1)</script>","title":"PWNED"}"#
        let i = try item(raw)
        #expect(i.spec == nil)
        #expect(i.invalid == "card.unknown_kind")
        for s in [i.title, i.pillText, i.accessibilityLabel] { #expect(!s.contains("script") && !s.contains("PWNED")) }
        let bad = try item("{not json")
        #expect(bad.invalid == "card.bad_json")
    }

    @Test func pillTextIsTitleAndCreatorCutAt48() throws {
        let i = try #require(AgentCardFloat.make(frames: [frame(alpha, at: 0, name: "pastor", spec: spec(textNode, title: String(repeating: "x", count: 80)))],
                                                 terminals: [term(alpha, "a")], expanded: []).first)
        #expect(i.pillText.count == 48 && i.pillText.hasSuffix("…"))
        let short = try item(spec(textNode, title: "CI"))
        #expect(short.pillText == "CI · agente")
        #expect(short.accessibilityLabel.contains("CI") && short.accessibilityLabel.contains("agente"))
    }

    // MARK: stack

    let vp = CGSize(width: 1200, height: 800)
    let node = CGRect(x: 100, y: 100, width: 400, height: 300)

    @Test func withLoopTheFirstCardStartsUnderTheLoopSameSide() throws {
        let loop = CGSize(width: LoopFloat.width + LoopFloat.gap, height: 120)
        let s = AgentCardFloat.stack(node: node, loop: loop, cards: [CGSize(width: 294, height: 90), CGSize(width: 294, height: 60)], viewport: vp)
        let lf = LoopFloat.frame(node: node, side: s.side, size: loop, viewport: vp)
        #expect(s.side == .right && s.side == LoopFloat.side(node: node, viewport: vp))
        #expect(s.frames[0].minY == lf.maxY + LoopFloat.gap)
        #expect(s.frames[0].minX == node.maxX && lf.minX == node.maxX)
        #expect(s.frames[1].minY == s.frames[0].maxY + LoopFloat.gap)
    }

    @Test func withoutLoopTheFirstCardStartsAtTheNodeTop() {
        let s = AgentCardFloat.stack(node: node, loop: nil, cards: [CGSize(width: 294, height: 90)], viewport: vp)
        #expect(s.frames[0].minY == node.minY && s.frames[0].minX == node.maxX)
    }

    @Test func nodeNearTheRightEdgeGoesLeftForLoopAndCards() {
        let n = CGRect(x: 900, y: 100, width: 250, height: 300)
        let loop = CGSize(width: 274, height: 100)
        let s = AgentCardFloat.stack(node: n, loop: loop, cards: [CGSize(width: 294, height: 90)], viewport: vp)
        #expect(s.side == .left)
        #expect(LoopFloat.frame(node: n, side: s.side, size: loop, viewport: vp).maxX == n.minX)
        #expect(s.frames[0].maxX == n.minX)
    }

    @Test func noNodeStacksFromTheLowerLeftAboveTheLoopPill() {
        let pill = CGSize(width: 180, height: 30)
        let s = AgentCardFloat.stack(node: nil, loop: pill, cards: [CGSize(width: 280, height: 90), CGSize(width: 280, height: 60)], viewport: vp)
        let pf = LoopFloat.frame(node: nil, side: .none, size: pill, viewport: vp)
        #expect(s.side == .none)
        #expect(s.frames[0].maxY == pf.minY - LoopFloat.gap && s.frames[0].minX == LoopFloat.margin)
        #expect(s.frames[1].maxY == s.frames[0].minY - LoopFloat.gap)
        let bare = AgentCardFloat.stack(node: nil, loop: nil, cards: [CGSize(width: 280, height: 90)], viewport: vp)
        #expect(bare.frames[0].maxY == vp.height - LoopFloat.margin)
    }

    @Test func noFrameLeavesTheViewportHorizontally() {
        let small = CGSize(width: 700, height: 800)
        for n in [CGRect(x: 10, y: 50, width: 400, height: 300), CGRect(x: 280, y: 50, width: 400, height: 300), CGRect(x: 600, y: 50, width: 90, height: 90)] {
            let s = AgentCardFloat.stack(node: n, loop: CGSize(width: 274, height: 100), cards: [CGSize(width: 294, height: 90), CGSize(width: 294, height: 90)], viewport: small)
            for f in s.frames { #expect(f.minX >= 0 && f.maxX <= small.width, "\(n) → \(f)") }
        }
    }

    // MARK: act

    @Test func notifyAgentButtonSendsItsOwnActionAndButton() throws {
        let i = try item(spec(#"{"id":"b","type":"buttons","actions":[{"id":"ok","label":"Ok","do":"notify-agent"},{"id":"no","label":"Fechar","do":"dismiss"}]}"#))
        #expect(AgentCardFloat.act(item: i, node: "b", touch: .button("ok"))
                == .send(.init(id: i.id, node: "b", action: "notify-agent", button: "ok", values: nil)))
        #expect(AgentCardFloat.act(item: i, node: "b", touch: .button("no"))
                == .send(.init(id: i.id, node: "b", action: "dismiss", button: "no", values: nil)))
        if case .refused = AgentCardFloat.act(item: i, node: "b", touch: .button("ghost")) {} else { Issue.record("unknown button sent") }
    }

    @Test func formSendsTypedValuesOnlyOfItsFields() throws {
        let i = try item(spec(#"{"id":"f","type":"form","fields":[{"id":"name","label":"Nome","kind":"text","required":true},{"id":"n","label":"N","kind":"number"},{"id":"ok","label":"Ok","kind":"bool"}],"submit":{"label":"Enviar"}}"#))
        let o = AgentCardFloat.act(item: i, node: "f", touch: .form(["name": .text("Ana"), "n": .text("3.5"), "ok": .bool(true), "extra": .text("x")]))
        guard case .send(let r) = o else { Issue.record("not sent: \(o)"); return }
        #expect(r.action == "notify-agent" && r.node == "f" && r.button == nil)
        #expect(values(o) == .object(["name": .string("Ana"), "n": .number(3.5), "ok": .bool(true)]))
    }

    @Test func formWithAnEmptyRequiredFieldSendsNothing() throws {
        let i = try item(spec(#"{"id":"f","type":"form","fields":[{"id":"name","label":"Nome","kind":"text","required":true}],"submit":{"label":"Enviar"}}"#))
        guard case .refused(let why) = AgentCardFloat.act(item: i, node: "f", touch: .form(["name": .text("  ")])) else {
            Issue.record("sent with an empty required field"); return
        }
        #expect(why.contains("Nome"))
        if case .refused = AgentCardFloat.act(item: i, node: "f", touch: .form([:])) {} else { Issue.record("sent with no values") }
    }

    @Test func checklistSendsCheckedIds() throws {
        let i = try item(spec(#"{"id":"c","type":"checklist","items":[{"id":"a","label":"A"},{"id":"b","label":"B"}]}"#))
        let o = AgentCardFloat.act(item: i, node: "c", touch: .checklist(["b", "zz", "a", "b"]))
        #expect(values(o) == .object(["checked": .array([.string("b"), .string("a")])]))
    }

    @Test func copyAndOpenURLStayLocal() throws {
        let i = try item(spec(#"{"id":"b","type":"buttons","actions":[{"id":"cp","label":"Copiar","do":"copy","text":"npm test"},{"id":"op","label":"Abrir","do":"open-url","url":"http://127.0.0.1:3000/"}]}"#))
        #expect(AgentCardFloat.act(item: i, node: "b", touch: .button("cp")) == .local(.copy("npm test")))
        #expect(AgentCardFloat.act(item: i, node: "b", touch: .button("op")) == .local(.open(URL(string: "http://127.0.0.1:3000/")!)))
    }

    @Test func forgedOpenURLIsRefusedAgainAtClick() throws {
        var i = try item(spec(textNode))
        let evil = try #require(URL(string: "http://127.0.0.1@evil.com"))
        i.spec = AgentCardSpec(kind: .card, title: "T", nodes: [
            AgentCardNode(id: "b", body: .buttons([.init(id: "op", label: "Abrir", action: .openURL(evil))]), raw: [:])], process: nil)
        guard case .refused = AgentCardFloat.act(item: i, node: "b", touch: .button("op")) else { Issue.record("forged URL opened"); return }
    }

    @Test func processActionsAreSliceFour() throws {
        #expect(AgentCardFloat.disabledReason(.processStart) != nil)
        #expect(AgentCardFloat.disabledReason(.notifyAgent) == nil)
        let i = try item(#"{"v":1,"kind":"process","title":"App","app":"web","actions":["process.start","dismiss"]}"#)
        guard case .refused = AgentCardFloat.act(item: i, node: "actions", touch: .process("process.start")) else { Issue.record("process.start sent"); return }
        #expect(AgentCardFloat.act(item: i, node: "actions", touch: .process("dismiss"))
                == .send(.init(id: i.id, node: "actions", action: "dismiss", button: nil, values: nil)))
    }
}
