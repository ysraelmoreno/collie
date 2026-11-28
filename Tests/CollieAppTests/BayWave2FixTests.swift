import CoreGraphics
import Foundation
import Testing
import CollieCanvas
import CollieCore
import CollieProtocol
@testable import CollieClient
@testable import CollieApp

private let p = Paddock(id: UUID(), name: "p", repoRoot: "/r", path: "/r/p", branch: "collie/p", baseBranch: "main")

private func bay(_ name: String, in pid: UUID = p.id) -> Bay {
    Bay(name: name, paddockId: pid, branch: "collie/bay/\(name)", base: "abc", path: "/r/bay-\(name)",
          createdAt: Date(timeIntervalSince1970: 0))
}

private func term(_ name: String, bay: UUID? = nil) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: name, preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: p.id)
    t.bayId = bay
    return t
}

private func defaults() -> UserDefaults { UserDefaults(suiteName: "BayWave2FixTests.\(UUID().uuidString)")! }

/// w2-7 (app side): the spawn request carries the bay's paddock, the alert hangs on the message alone, Todos'
/// boards are gone before a bay's first fit, a panel of a bay's agent reveals that bay's tab.
@MainActor @Suite(.appPT) struct BayWave2FixTests {
    @Test func spawnArgsCarryTheBaysPaddockNotTheCwd() {
        let a = bay("api")
        let args = DaemonClient.spawnArgs(name: "w", preset: .claude, command: nil, cwd: "/elsewhere", shepherd: false,
                                          paddock: "outro", sandbox: .sandboxed, bay: a)
        #expect(args["bay"] == .string("api"))
        #expect(args["paddock"] == .string(a.paddockId.uuidString), "always the bay's own paddock")
        #expect(args["cwd"] == nil)
    }

    @Test func spawnArgsWithoutBayKeepCwdAndPaddock() {
        let args = DaemonClient.spawnArgs(name: "w", preset: .shell, command: nil, cwd: "/x", shepherd: true,
                                          paddock: "p", sandbox: .free, bay: nil)
        #expect(args["cwd"] == .string("/x") && args["paddock"] == .string("p") && args["bay"] == nil)
    }

    private func actions(dropFails: Bool = false) -> (BayActions, DaemonClient) {
        let client = DaemonClient()
        let a = BayActions(client: client, tabs: TabViewport(defaults: defaults()))
        a.dropOp = { _, n in
            if dropFails { throw ProtocolError(code: .internal, message: "o patch falhou") }
            return ["/r/.collie/patches/\(n).patch"]
        }
        a.createOp = { _, _ in throw ProtocolError(code: .invalidArgs, message: "nome inválido") }
        return (a, client)
    }

    @Test func lastAndarDroppedInFullscreenStillAlertsThePatch() async {
        let (a, client) = actions()
        let x = bay("x")
        client.apply(.bay(x))
        let canvas = CanvasState(); canvas.fullscreen = UUID()
        #expect(a.perform(.discard, on: x) != nil)
        #expect(a.perform(.discard, on: x) == nil)
        client.apply(.bayRemoved(x.id))   // the paddock has no bay left: the bar draws nothing
        await a.last?.value
        #expect(client.bays.isEmpty && canvas.fullscreen != nil)
        #expect(a.alertShown && a.message?.contains("/r/.collie/patches/x.patch") == true, "\(a.message ?? "nil")")
        a.alertShown = false
        #expect(a.message == nil && !a.alertShown)
    }

    @Test func firstAndarRefusedWithNoBayIsAnAlert() async {
        let (a, client) = actions()
        await a.create(NewBayForm(name: "x"), paddock: p)?.value
        #expect(client.bays.isEmpty)
        #expect(a.alertShown && a.message == "nome inválido")
    }

    @Test func armedNoticeAndErrorsAlertInFullscreen() async {
        let (a, _) = actions(dropFails: true)
        let x = bay("x")
        if let n = a.perform(.discard, on: x) { a.message = n }   // the sidebar's ⋯ and ⌘K: the notice goes to the alert
        #expect(a.alertShown && a.message == BayActions.armedNotice)
        a.alertShown = false
        _ = a.perform(.discard, on: x)
        await a.last?.value
        #expect(a.alertShown && a.message == "o patch falhou")
    }

    @Test func todosToBayFirstVisitFitsOnlyTheBayWithoutShift() {
        let x = bay("x"), base = term("Main"), w = term("w", bay: x.id)
        let canvas = CanvasState()
        canvas.frames = [base.id: CGRect(x: 0, y: 0, width: 400, height: 300), w.id: CGRect(x: 2000, y: 1500, width: 400, height: 300)]
        let tabs = TabViewport(defaults: defaults()), size = CGSize(width: 1000, height: 800)
        canvas.shown = [base.id, w.id]
        tabs.enter(.init(paddock: p.id, tab: .todos), canvas: canvas, viewport: size)
        canvas.displayShift = [w.id: CGSize(width: -1900, height: 600)]   // Todos' boards, still set from the last sync
        canvas.boardRects = [CGRect(x: -100, y: -100, width: 3000, height: 3000)]
        canvas.shown = [w.id]
        tabs.enter(.init(paddock: p.id, tab: .bay(x.id)), canvas: canvas, viewport: size)
        #expect(canvas.displayShift.isEmpty && canvas.boardRects.isEmpty)
        let alone = CanvasState()
        alone.frames = [w.id: canvas.frames[w.id]!]
        alone.fitAll(viewport: size)
        #expect(canvas.offset == alone.offset && canvas.zoom == alone.zoom, "the bay's canvas only")
    }

    private func client(_ x: Bay, _ ts: [TerminalRecord], _ panels: [Panel]) -> DaemonClient {
        let c = DaemonClient()
        c.apply(.paddock(p)); c.apply(.bay(x))
        for t in ts { c.apply(.spawned(t)) }
        for q in panels { c.apply(.panel(q)) }
        return c
    }

    @Test func panelOfAnBayAgentFromTheBaseTabRevealsTheBay() {
        let x = bay("x"), w = term("w", bay: x.id)
        let panel = Panel(id: UUID(), name: "doc", pluginId: "web", placement: .canvas, paddockId: p.id, createdBy: w.id)
        let c = client(x, [term("Main"), w], [panel])
        let tabs = TabViewport(defaults: defaults()), canvas = CanvasState()
        canvas.frames[panel.id] = CGRect(x: 0, y: 0, width: 300, height: 200)
        tabs.pick(.base, paddock: p.id)
        canvas.shown = CanvasScope.shownIds(tab: .base, paddock: p.id, terminals: c.terminals, panels: c.panels)
        #expect(canvas.shown?.contains(panel.id) == false)
        tabs.reveal(panel.id, client: c, canvas: canvas, viewport: CGSize(width: 1000, height: 800))
        #expect(tabs.stored(p.id) == .bay(x.id))
        #expect(canvas.shown?.contains(panel.id) == true && canvas.shown?.contains(w.id) == true)
    }

    @Test func ownerlessPanelRevealsTheBaseAndTerminalItsBay() {
        let x = bay("x"), w = term("w", bay: x.id)
        let panel = Panel(id: UUID(), name: "doc", pluginId: "web", placement: .canvas, paddockId: p.id)
        let c = client(x, [term("Main"), w], [panel])
        let tabs = TabViewport(defaults: defaults()), canvas = CanvasState(), size = CGSize(width: 1000, height: 800)
        tabs.pick(.bay(x.id), paddock: p.id)
        tabs.reveal(panel.id, client: c, canvas: canvas, viewport: size)
        #expect(tabs.stored(p.id) == .base && canvas.shown?.contains(panel.id) == true)
        tabs.reveal(w.id, client: c, canvas: canvas, viewport: size)
        #expect(tabs.stored(p.id) == .bay(x.id) && canvas.shown?.contains(w.id) == true)
    }
}
