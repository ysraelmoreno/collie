import Testing
import Foundation
import AppKit
import SwiftUI
import CollieProtocol
@testable import CollieCore
import CollieClient
@testable import CollieApp

private let pad = UUID()
private let t0 = Date(timeIntervalSince1970: 2_000_000)

private func term(_ id: UUID, _ name: String) -> TerminalRecord {
    TerminalRecord(id: id, name: name, preset: .shell, command: nil, cwd: "/tmp", isShepherd: false)
}
private func frame(_ by: UUID, at s: Double) -> AgentCardFrame {
    AgentCardFrame(id: UUID(), createdBy: by, creatorName: "agente", paddock: pad, createdAt: Date(timeIntervalSince1970: t0.timeIntervalSince1970 + s),
                   spec: #"{"v":1,"kind":"card","title":"T","nodes":[{"id":"t","type":"text","text":"oi"}]}"#)
}
private func field(_ id: String, _ kind: AgentCardNode.FormField.Kind, required: Bool = false) -> AgentCardNode.FormField {
    AgentCardNode.FormField(id: id, label: id, kind: kind, required: required, options: kind == .choice ? ["a", "b"] : [])
}

/// cd3-3: the fixes of slice 3's independent review (scroll over a card, side, vertical stack, form update, big code).
@MainActor @Suite(.appPT) struct AgentCardFixUITests {
    // MARK: 1. rolagem

    @Test func scrollOverACardIsTheCardsWithAndWithoutCommand() {
        let canvas = NSView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let host = AgentCardHost(rootView: AgentCardView(
            item: AgentCardFloat.make(frames: [frame(UUID(), at: 0)], terminals: [], expanded: [])[0],
            side: .none, onToggle: {}, send: { _ in nil }, dismiss: {}))
        host.frame = CGRect(x: 100, y: 100, width: 280, height: 200)
        let inner = NSView(frame: CGRect(x: 10, y: 10, width: 50, height: 50))   // e.g. the card's scroll view
        host.addSubview(inner); canvas.addSubview(host)
        for command in [false, true] {
            #expect(!CanvasViewport.scrollsCanvas(hit: inner, terminalFocused: false, command: command))
            #expect(!CanvasViewport.scrollsCanvas(hit: host, terminalFocused: false, command: command))
        }
    }

    @Test func scrollOutsideACardStaysTheCanvas() {
        let canvas = NSView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let body = PanelBody(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        canvas.addSubview(body)
        #expect(CanvasViewport.scrollsCanvas(hit: canvas, terminalFocused: false, command: false))
        #expect(CanvasViewport.scrollsCanvas(hit: canvas, terminalFocused: false, command: true))
        #expect(CanvasViewport.scrollsCanvas(hit: nil, terminalFocused: false, command: false))
        // a focused terminal scrolls itself; with ⌘ the canvas zooms
        #expect(!CanvasViewport.scrollsCanvas(hit: canvas, terminalFocused: true, command: false))
        #expect(CanvasViewport.scrollsCanvas(hit: canvas, terminalFocused: true, command: true))
        // a page still scrolls itself
        #expect(!CanvasViewport.scrollsCanvas(hit: body, terminalFocused: false, command: true))
    }

    // MARK: 2. lado

    @Test func sideUsesTheCardWidthNearTheEdge() {
        let vp = CGSize(width: 1200, height: 800)
        // room for the loop (260 + 14) but not for a card (280 + 14)
        let n = CGRect(x: 600, y: 100, width: 320, height: 300)
        #expect(LoopFloat.side(node: n, viewport: vp) == .right)
        let s = AgentCardFloat.stack(node: n, loop: CGSize(width: 274, height: 100), cards: [CGSize(width: 294, height: 90)], viewport: vp)
        #expect(s.side == .left)
        #expect(LoopFloat.frame(node: n, side: s.side, size: CGSize(width: 274, height: 100), viewport: vp).maxX == n.minX)
        #expect(s.frames.allSatisfy { !$0.intersects(n) })
        #expect(AgentCardFloat.side(node: n, loop: true, cards: false, viewport: vp) == LoopFloat.side(node: n, viewport: vp))
    }

    // MARK: 3. pilha

    @Test func threeOffCanvasTerminalsKeepTwoOpenAndStayInsideVertically() {
        let creators = [UUID(), UUID(), UUID()]
        let fs = creators.enumerated().flatMap { k, c in [frame(c, at: Double(2 * k)), frame(c, at: Double(2 * k + 1))] }
        let items = AgentCardCanvas.items(frames: fs, terminals: [], expanded: [], collapsed: [])
        #expect(items.allSatisfy { $0.anchor == nil })
        #expect(items.filter { !$0.collapsed }.count == 2)
        let vp = CGSize(width: 1000, height: 500)
        var sizes: [UUID: CGSize] = [:]
        for i in items { sizes[i.id] = i.collapsed ? CGSize(width: 160, height: 30) : CGSize(width: 280, height: 260) }
        let placed = AgentCardCanvas.place(items: items, sizes: sizes, loop: (anchor: nil, size: CGSize(width: 150, height: 30)),
                                           node: { _ in nil }, viewport: vp)
        #expect(placed.count == 6)
        #expect(placed.values.allSatisfy { $0.frame.minY >= 0 && $0.frame.maxY <= vp.height })
        // the open one that does not fit becomes a pill
        #expect(placed.values.contains { $0.collapsed })
    }

    @Test func tallAnchoredStackIsCutAtTheBottom() {
        let vp = CGSize(width: 1200, height: 600)
        let n = CGRect(x: 100, y: 100, width: 400, height: 300)
        let cards = [CGSize(width: 294, height: 200), CGSize(width: 294, height: 200)]
        let s = AgentCardFloat.stack(node: n, loop: CGSize(width: 274, height: 120), cards: cards, viewport: vp)
        #expect(s.frames.allSatisfy { $0.minY >= 0 && $0.maxY <= vp.height })
        #expect(s.collapsed == [1])
        #expect(s.frames[1].height == AgentCardFloat.pillSize.height)
        #expect(s.frames[0].height == 200)
        // with room, nothing is cut
        #expect(AgentCardFloat.stack(node: n, loop: nil, cards: cards, viewport: CGSize(width: 1200, height: 1000)).collapsed.isEmpty)
    }

    // MARK: 4. form

    @Test func formStateIsRebuiltOnAnUpdate() {
        let old = [field("name", .text), field("n", .number)]
        var st = AgentCardFormState(fields: old)
        st.values["name"] = .text("Ana")
        st.values["n"] = .text("3")
        let new = [field("name", .text), field("n", .bool), field("ok", .bool, required: true)]
        let next = st.updated(from: old, to: new)
        #expect(next.text("name") == "Ana")          // same id and kind: kept
        #expect(next.values["n"] == .bool(false))     // same id, other kind: default
        #expect(next.values["ok"] == .bool(false))    // new required bool: a value, never nil
        #expect(Set(next.values.keys) == ["name", "n", "ok"])
    }

    // MARK: 5. code grande

    @Test func bigCodeGoesToAPlainTextViewWithoutLinks() throws {
        let big = String(repeating: "let url = \"https://example.com\" // x\n", count: 280)   // ~10 KiB
        #expect(big.utf8.count >= 10_000)
        #expect(AgentCardCodeNode.usesTextView(big))
        #expect(!AgentCardCodeNode.usesTextView(String(repeating: "a", count: 100)))
        let scroll = AgentCardCodeTextView.makeScrollView(big)
        let tv = try #require(scroll.documentView as? NSTextView)
        #expect(!tv.isEditable && !tv.isRichText && !tv.isAutomaticLinkDetectionEnabled && !tv.isAutomaticDataDetectionEnabled)
        #expect(tv.string == big)
        let storage = try #require(tv.textStorage)
        var linked = false
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { v, _, _ in if v != nil { linked = true } }
        #expect(!linked)
    }

    // MARK: 6. chart

    @Test func repeatedChartLabelsDoNotMergeCategories() {
        let series = [AgentCardNode.Series(name: "s", points: [1, 2, 3, 4])]
        let pts = AgentCardChartNode.points(series: series, labels: ["a", "a", "3"])
        #expect(Set(pts.map(\.x)).count == 4)
        #expect(pts.map(\.label) == ["a", "a", "3", "4"])   // the 4th falls back to "4"; the 3rd's label "3" is text only
        #expect(Set(pts.map(\.id)).count == 4)
    }
}
