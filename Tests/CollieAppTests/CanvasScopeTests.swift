import Foundation
import Testing
import CollieCanvas
import CollieClient
import CollieCore
import CollieProtocol
@testable import CollieApp

private func term(_ name: String, paddock: UUID?, bay: UUID? = nil) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: name, preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: paddock)
    t.bayId = bay
    return t
}

private func panel(_ name: String, paddock: UUID?, by: UUID? = nil, placement: PanelPlacement = .canvas) -> Panel {
    Panel(id: UUID(), name: name, pluginId: "preview", placement: placement, paddockId: paddock, createdBy: by)
}

/// A paddock with a Pastor at the base, a worker in bay a (with a panel it opened), one in bay b, and an app panel.
private struct World {
    let p = UUID(), q = UUID(), a = UUID(), b = UUID()
    let main: TerminalRecord, x: TerminalRecord, y: TerminalRecord, other: TerminalRecord
    let xPanel: Panel, appPanel: Panel, docked: Panel, otherPanel: Panel
    init() {
        main = term("Main", paddock: p); x = term("x", paddock: p, bay: a); y = term("y", paddock: p, bay: b)
        other = term("o", paddock: q)
        xPanel = panel("x.html", paddock: p, by: x.id); appPanel = panel("app.html", paddock: p)
        docked = panel("dock", paddock: nil, by: x.id, placement: .dockRight); otherPanel = panel("o.html", paddock: q)
    }
    var terminals: [TerminalRecord] { [main, x, y, other] }
    var panels: [Panel] { [xPanel, appPanel, docked, otherPanel] }
    func shown(_ tab: ContextTab) -> Set<UUID> { CanvasScope.shownIds(tab: tab, paddock: p, terminals: terminals, panels: panels) }
}

@MainActor @Suite(.appPT) struct CanvasScopeTests {
    let vp = CGSize(width: 1000, height: 800)

    @Test func baseLeavesOutBayTerminalsAndTheirPanels() {
        let w = World()
        #expect(w.shown(.base) == [w.main.id, w.appPanel.id])
    }

    @Test func bayShowsOnlyItsOwn() {
        let w = World()
        #expect(w.shown(.bay(w.a)) == [w.x.id, w.xPanel.id])
        #expect(w.shown(.bay(w.b)) == [w.y.id])
    }

    @Test func todosShowsThePaddockAndNothingOfAnother() {
        let w = World()
        #expect(w.shown(.todos) == [w.main.id, w.x.id, w.y.id, w.xPanel.id, w.appPanel.id])
        #expect(!w.shown(.todos).contains(w.other.id) && !w.shown(.todos).contains(w.otherPanel.id))
    }

    @Test func dockedPanelIsTheSameOnEveryTab() {
        // docks are drawn beside the canvas on every tab, whoever opened them: never one tab's canvas node
        let w = World()
        for t in [ContextTab.todos, .base, .bay(w.a), .bay(w.b)] { #expect(!w.shown(t).contains(w.docked.id)) }
    }

    @Test func ownerlessPanelBelongsToTheBase() {
        let w = World()
        let orphan = panel("gone.html", paddock: w.p, by: UUID())   // its opener is gone
        let s = CanvasScope.shownIds(tab: .base, paddock: w.p, terminals: w.terminals, panels: [orphan])
        #expect(s == [w.main.id, orphan.id])
        #expect(!CanvasScope.shownIds(tab: .bay(w.a), paddock: w.p, terminals: w.terminals, panels: [orphan]).contains(orphan.id))
    }

    @Test func pastoIsTodaysCanvas() {
        let loose = term("solto", paddock: nil), w = World()
        #expect(CanvasScope.shownIds(tab: .base, paddock: nil, terminals: w.terminals + [loose], panels: w.panels) == [loose.id])
    }

    @Test func newTerminalOfAnBayIgnoresFramesOfAnotherTab() {
        let w = World(), s = CanvasState()
        s.shown = w.shown(.base)
        s.place(w.main.id, viewport: vp)
        s.shown = w.shown(.bay(w.a))
        s.place(w.x.id, viewport: vp)
        #expect(s.frames[w.x.id] == s.frames[w.main.id])   // the base's Pastor does not block the bay's first cell
        s.shown = w.shown(.bay(w.a)).union([w.y.id])
        s.place(w.y.id, viewport: vp)
        #expect(s.frames[w.y.id] != s.frames[w.x.id])   // within the tab shown, frames still block
    }

    @Test func tabViewportRestoresEachTabAndFitsOnFirstAndarVisit() {
        let w = World(), s = CanvasState(), tabs = TabViewport(defaults: UserDefaults(suiteName: "CanvasScopeTests.\(UUID())")!)
        s.frames[w.x.id] = CGRect(x: 5000, y: 5000, width: 640, height: 400)
        s.offset = CGPoint(x: 10, y: 20); s.zoom = 1.5
        s.shown = w.shown(.base)
        tabs.enter(.init(paddock: w.p, tab: .base), canvas: s, viewport: vp)   // launch: the view stays
        #expect(s.offset == CGPoint(x: 10, y: 20) && s.zoom == 1.5)
        s.shown = w.shown(.bay(w.a))
        tabs.enter(.init(paddock: w.p, tab: .bay(w.a)), canvas: s, viewport: vp)   // first visit: fit
        let fit = CanvasState(); fit.frames = s.frames; fit.shown = s.shown; fit.fitAll(viewport: vp)
        #expect(s.offset == fit.offset && s.zoom == fit.zoom)
        s.pan(by: CGSize(width: 50, height: 0))
        let bayView = (s.offset, s.zoom)
        s.shown = w.shown(.base)
        tabs.enter(.init(paddock: w.p, tab: .base), canvas: s, viewport: vp)
        #expect(s.offset == CGPoint(x: 10, y: 20) && s.zoom == 1.5)
        tabs.enter(.init(paddock: w.p, tab: .bay(w.a)), canvas: s, viewport: vp)
        #expect(s.offset == bayView.0 && s.zoom == bayView.1)
    }

    @Test func switchingTabsNeverTouchesFrames() {
        let w = World(), s = CanvasState(), tabs = TabViewport(defaults: UserDefaults(suiteName: "CanvasScopeTests.\(UUID())")!)
        for (i, t) in w.terminals.enumerated() { s.frames[t.id] = CGRect(x: i * 700, y: 0, width: 640, height: 400) }
        let before = s.frames
        for t in [ContextTab.base, .bay(w.a), .todos, .bay(w.b), .base] {
            s.shown = w.shown(t)
            tabs.enter(.init(paddock: w.p, tab: t), canvas: s, viewport: vp)
        }
        #expect(s.frames == before)
    }
}
