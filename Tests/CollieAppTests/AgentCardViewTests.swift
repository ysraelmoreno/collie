import Testing
import Foundation
import AppKit
import SwiftUI
import CollieProtocol
@testable import CollieCore
import CollieClient
@testable import CollieApp

private let pad = UUID()
private let alpha = UUID()
private let t0 = Date(timeIntervalSince1970: 2_000_000)

private func term(_ id: UUID, _ name: String) -> TerminalRecord {
    TerminalRecord(id: id, name: name, preset: .shell, command: nil, cwd: "/tmp", isShepherd: false)
}
private func spec(_ nodes: String, title: String = "T") -> String { #"{"v":1,"kind":"card","title":"\#(title)","nodes":[\#(nodes)]}"# }
private func frame(at s: Double, spec raw: String = spec(#"{"id":"t","type":"text","text":"oi"}"#), id: UUID = UUID()) -> AgentCardFrame {
    AgentCardFrame(id: id, createdBy: alpha, creatorName: "agente", paddock: pad, createdAt: Date(timeIntervalSince1970: t0.timeIntervalSince1970 + s), spec: raw)
}
private func item(_ raw: String) throws -> AgentCardFloat.Item {
    try #require(AgentCardFloat.make(frames: [frame(at: 0, spec: raw)], terminals: [term(alpha, "a")], expanded: []).first)
}
private func values(_ o: AgentCardFloat.Outcome) -> JSONValue? {
    guard case .send(let r) = o, let v = r.values else { return nil }
    return try? JSONDecoder().decode(JSONValue.self, from: Data(v.utf8))
}
private func source(_ name: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: root.appendingPathComponent("Sources/CollieApp/\(name)"), encoding: .utf8)
}
private func count(_ s: String, _ needle: String) -> Int { s.components(separatedBy: needle).count - 1 }

private let allNodes = [
    #"{"id":"h","type":"text","text":"Título","style":"heading"}"#,
    #"{"id":"cap","type":"text","text":"nota","style":"caption"}"#,
    #"{"id":"s","type":"status","label":"Build","state":"fail","detail":"linha 1"}"#,
    #"{"id":"l","type":"list","items":["um","dois"],"ordered":true}"#,
    #"{"id":"tb","type":"table","columns":["A","B","C"],"rows":[["1","2","3"],["4","5","6"]]}"#,
    #"{"id":"c","type":"code","code":"let a = 1\nprint(a)","language":"swift"}"#,
    #"{"id":"p","type":"progress","label":"Testes","value":3,"total":10}"#,
    #"{"id":"ch","type":"chart","style":"bar","series":[{"name":"CPU","points":[1,2.5,3]},{"name":"RAM","points":[2,1,4]}],"labels":["a","b","c"]}"#,
    #"{"id":"ln","type":"chart","style":"line","series":[{"name":"x","points":[1,3,2]}]}"#,
    #"{"id":"f","type":"form","fields":[{"id":"name","label":"Nome","kind":"text","required":true,"placeholder":"ex.: Ana"},{"id":"n","label":"Idade","kind":"number"},{"id":"ok","label":"Ok?","kind":"bool"},{"id":"pick","label":"Cor","kind":"choice","options":["azul","verde"]},{"id":"m","label":"Nota","kind":"multiline"}],"submit":{"label":"Enviar"}}"#,
    #"{"id":"b","type":"buttons","actions":[{"id":"go","label":"Reler CI","do":"notify-agent"},{"id":"cp","label":"Copiar","do":"copy","text":"oi"}]}"#,
    #"{"id":"ck","type":"checklist","items":[{"id":"a","label":"Testes","checked":true},{"id":"b","label":"Docs"}]}"#,
].joined(separator: ",")

@MainActor private func render(_ item: AgentCardFloat.Item, side: LoopFloat.Side = .right) -> CGSize {
    let host = NSHostingView(rootView: AgentCardView(item: item, side: side, onToggle: {}, send: { _ in nil }, dismiss: {}))
    let size = host.fittingSize
    host.frame = CGRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    host.display()
    return size
}

@MainActor @Suite(.appPT) struct AgentCardViewTests {
    // MARK: forma

    @Test func viewSourceHasNoMarkdownLinkOrWebView() throws {
        let s = try source("AgentCardView.swift")
        for bad in ["AttributedString(markdown", "Link(", "WKWebView", "NSAttributedString(html", "LocalizedStringKey("] {
            #expect(!s.contains(bad), "AgentCardView.swift contém \(bad)")
        }
    }

    @Test func everyTextInTheViewIsVerbatim() throws {
        let s = try source("AgentCardView.swift")
        #expect(count(s, "Text(") > 10)
        #expect(count(s, "Text(") == count(s, "Text(verbatim:"))
    }

    /// cd3-3: no `Text(`/`Text.init(` without `verbatim:`, no `Button("`/`Toggle("`/`Label("` interpolating agent
    /// text, no `NSAttributedString(string:` with link attributes.
    @Test func noTextPathCanInterpretAgentText() throws {
        let s = try source("AgentCardView.swift")
        let lines = s.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        let text = try Regex(#"Text\s*(\.init)?\((?!verbatim:)"#)
        let titled = try Regex(#"(Button|Toggle|Label)\("[^"]*\\\("#)
        let linked = try Regex(#"NSAttributedString\(string:.*\.link"#)
        for l in lines {
            #expect(l.firstMatch(of: text) == nil, "Text sem verbatim: \(l)")
            #expect(l.firstMatch(of: titled) == nil, "título interpolado: \(l)")
            #expect(l.firstMatch(of: linked) == nil, "texto com link: \(l)")
        }
    }

    @Test func loopFloatDoesNotKnowTheCards() throws {
        #expect(!(try source("LoopFloat.swift")).contains("AgentCard"))
    }

    // MARK: render

    @Test func rendersACardWithEveryNodeType() throws {
        let i = try item(spec(allNodes, title: "Todos"))
        #expect(i.invalid == nil)
        #expect(i.spec?.nodes.count == 12)
        let size = render(i)
        #expect(size.width > 0 && size.height > 0)
        let left = render(i, side: .left)
        #expect(left.width > 0 && left.height > 0)
    }

    @Test func rendersTheInvalidCardAndThePill() throws {
        let bad = try item(#"{"v":1,"kind":"nope","title":"X"}"#)
        #expect(bad.invalid == "card.unknown_kind")
        let size = render(bad)
        #expect(size.width > 0 && size.height > 0)
        var pill = try item(spec(allNodes))
        pill.collapsed = true
        let p = render(pill, side: .none)
        #expect(p.width > 0 && p.height > 0 && p.height < 60)
    }

    // MARK: estado do form e da checklist

    @Test func fillingAndSubmittingTheFormSendsTheTypedValues() throws {
        let i = try item(spec(allNodes))
        guard case .form(let fields, let submit)? = i.spec?.nodes.first(where: { $0.id == "f" })?.body else {
            Issue.record("no form"); return
        }
        #expect(submit == "Enviar")
        var state = AgentCardFormState(fields: fields)
        #expect(state.text("name") == "" && state.bool("ok") == false)
        state.values["name"] = .text("Ana")
        state.values["n"] = .text("3,5")
        state.values["ok"] = .bool(true)
        state.values["pick"] = .text("verde")
        let out = AgentCardFloat.act(item: i, node: "f", touch: state.touch)
        guard case .send(let r) = out else { Issue.record("not sent: \(out)"); return }
        #expect(r.id == i.id && r.node == "f" && r.action == "notify-agent" && r.button == nil)
        #expect(values(out) == .object(["name": .string("Ana"), "n": .number(3.5), "ok": .bool(true), "pick": .string("verde")]))
    }

    @Test func submittingWithoutTheRequiredFieldIsRefusedOnTheCard() throws {
        let i = try item(spec(allNodes))
        guard case .form(let fields, _)? = i.spec?.nodes.first(where: { $0.id == "f" })?.body else { Issue.record("no form"); return }
        let out = AgentCardFloat.act(item: i, node: "f", touch: AgentCardFormState(fields: fields).touch)
        guard case .refused(let why) = out else { Issue.record("sent: \(out)"); return }
        #expect(why.contains("Nome"))
    }

    @Test func checkingAChecklistItemSendsTheCheckedIds() throws {
        let i = try item(spec(allNodes))
        guard case .checklist(let items)? = i.spec?.nodes.first(where: { $0.id == "ck" })?.body else { Issue.record("no checklist"); return }
        var state = AgentCardChecklistState(items: items)
        #expect(state.checked == ["a"])
        let out = AgentCardFloat.act(item: i, node: "ck", touch: state.toggle("b"))
        #expect(values(out) == .object(["checked": .array([.string("a"), .string("b")])]))
        let off = AgentCardFloat.act(item: i, node: "ck", touch: state.toggle("a"))
        #expect(values(off) == .object(["checked": .array([.string("b")])]))
    }

    // MARK: o canvas

    @Test func loopOnTopThenTwoOpenCardsAndOnePill() {
        let fs = (0..<3).map { frame(at: Double($0)) }
        let items = AgentCardCanvas.items(frames: fs, terminals: [term(alpha, "a")], expanded: [], collapsed: [])
        #expect(items.filter { !$0.collapsed }.count == 2)
        #expect(items.filter(\.collapsed).map(\.id) == [fs[0].id])
        let node = CGRect(x: 100, y: 80, width: 400, height: 300), viewport = CGSize(width: 1400, height: 900)
        let loopSize = CGSize(width: LoopFloat.width + LoopFloat.gap, height: 200)
        var sizes: [UUID: CGSize] = [:]
        for i in items { sizes[i.id] = i.collapsed ? CGSize(width: 160, height: 30) : CGSize(width: 294, height: 120) }
        let placed = AgentCardCanvas.place(items: items, sizes: sizes, loop: (anchor: alpha, size: loopSize),
                                           node: { $0 == alpha ? node : nil }, viewport: viewport)
        let loop = LoopFloat.frame(node: node, side: .right, size: loopSize, viewport: viewport)
        #expect(placed.count == 3)
        let frames = items.compactMap { placed[$0.id]?.frame }
        #expect(frames.count == 3)
        #expect(frames.allSatisfy { $0.minY >= loop.maxY })
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.maxY <= $1.minY })
        #expect(placed.values.allSatisfy { $0.side == .right })
        #expect(frames.allSatisfy { $0.minX == node.maxX })
    }

    @Test func theUsersCollapseAndExpandWin() {
        let fs = (0..<3).map { frame(at: Double($0)) }
        let items = AgentCardCanvas.items(frames: fs, terminals: [term(alpha, "a")], expanded: [fs[0].id], collapsed: [fs[2].id])
        // fs[2] closed by the user frees its slot: fs[0] (opened) and fs[1] open
        #expect(items.map(\.collapsed) == [false, false, true])
        let both = AgentCardCanvas.items(frames: fs, terminals: [term(alpha, "a")], expanded: [fs[1].id], collapsed: [fs[1].id])
        #expect(both[1].collapsed)
    }

    @Test func offCanvasCardsStackAboveTheLoopPillInTheCorner() {
        let fs = (0..<2).map { frame(at: Double($0)) }
        let items = AgentCardCanvas.items(frames: fs, terminals: [], expanded: [], collapsed: [])
        let viewport = CGSize(width: 1000, height: 800), pill = CGSize(width: 150, height: 30)
        let placed = AgentCardCanvas.place(items: items, sizes: [:], loop: (anchor: nil, size: pill), node: { _ in nil }, viewport: viewport)
        let loop = LoopFloat.frame(node: nil, side: .none, size: pill, viewport: viewport)
        #expect(items.compactMap { placed[$0.id]?.frame }.allSatisfy { $0.maxY <= loop.minY && $0.minX == LoopFloat.margin })
    }
}
