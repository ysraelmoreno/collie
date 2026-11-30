import AppKit
import SwiftUI
import os
import CollieCanvas
import CollieClient
import CollieCore
import ColliePlugins
import CollieTheme

enum Log { static let canvas = Logger(subsystem: "dev.collie.app", category: "canvas") }

struct CanvasView: NSViewRepresentable {
    let client: DaemonClient
    let canvas: CanvasState
    let root: URL
    let store: PanelViewStore
    /// w2-3: the paddock's tab (what the canvas shows) and each tab's view.
    var tabs = TabViewport()
    /// w2-5: the Todos boards' bay buttons (the same `BayActions` as the bar).
    var bay: BayActions?
    var onNewTerminal: (CGPoint) -> Void = { _ in }
    var onOpenPanel: (CGPoint) -> Void = { _ in }
    var onEdit: (UUID) -> Void = { _ in }
    var onApplyHerd: (CGPoint) -> Void = { _ in }
    var onSaveHerd: () -> Void = {}
    /// L5: the floating loop's "Histórico" (the Laços modal, `ctx.onOpenLoops`).
    var onOpenLoops: (LoopsTab) -> Void = { _ in }
    /// false while Preferências covers the canvas (Esc is theirs then).
    var active = true
    func makeNSView(context: Context) -> CanvasViewport {
        let v = CanvasViewport(client: client, canvas: canvas, root: root, store: store, tabs: tabs)
        updateNSView(v, context: context)
        return v
    }
    func updateNSView(_ v: CanvasViewport, context: Context) {
        v.onNewTerminal = onNewTerminal; v.onOpenPanel = onOpenPanel; v.onEdit = onEdit
        v.onApplyHerd = onApplyHerd; v.onSaveHerd = onSaveHerd; v.onOpenLoops = onOpenLoops; v.active = active
        v.bayActions = bay
    }
    static func dismantleNSView(_ v: CanvasViewport, coordinator: ()) { v.teardown() }
}

/// The infinite canvas. Owns one NodeController per daemon terminal; only nodes in `visibleNodes(margin: 200)`
/// have a view, and only those (at zoom ≥ 0.5) have a mounted terminal and an open stream.
@MainActor final class CanvasViewport: NSView {
    static let interactiveZoom: CGFloat = 0.5

    private let client: DaemonClient
    private let canvas: CanvasState
    private let root: URL
    private let store: PanelViewStore
    private let tabs: TabViewport
    private var panelViews: [UUID: PanelNodeView] = [:]
    private var nodes: [UUID: NodeController] = [:]
    private var views: [UUID: TerminalNodeView] = [:]
    var onNewTerminal: (CGPoint) -> Void = { _ in }
    var onOpenPanel: (CGPoint) -> Void = { _ in }
    var onEdit: (UUID) -> Void = { _ in }
    var onApplyHerd: (CGPoint) -> Void = { _ in }
    var onSaveHerd: () -> Void = {}
    var onOpenLoops: (LoopsTab) -> Void = { _ in }
    var active = true
    var bayActions: BayActions?
    /// w2-5: Todos' boards: a header host each (above the leashes, below the nodes); the outlines are drawn in `draw`.
    private var boardHosts: [ContextTab: NSHostingView<BoardHeaderView>] = [:]
    private var boardOutlines: [(rect: CGRect, dashed: Bool)] = []
    /// L5: one float per running loop, pinned beside its owner node (above the nodes, below the fullscreen bar).
    private var loopFloats: [UUID: LoopFloatHost] = [:]
    /// cd3-2: one host per agent card, stacked under the loop's float of the same terminal; the user's open/collapse
    /// choices live in this window's memory only (ephemeral, like the cards).
    private var agentCardHosts: [UUID: AgentCardHost] = [:]
    private var agentCardItems: [AgentCardFloat.Item] = []
    private var agentCardLoops: [LoopFloat.Item] = []
    private var agentCardsExpanded: Set<UUID> = []
    private var agentCardsCollapsed: Set<UUID> = []
    private let minimap: Minimap
    private let leashes: LeashLayer
    private var spaceDown = false
    private var scrollMonitor: Any?
    private var lastVisible: Set<UUID> = []
    private var lastGrid: (CGPoint, CGFloat) = (.zero, 0)
    // tela cheia: the bar on top, the node's grid before entering (for "era c×r"), the node last seen in fullscreen
    private let fsInfo = FullscreenInfo()
    private let fsBar: NSHostingView<FullscreenBar>
    private var fsBefore: (Int, Int)?, lastFullscreen: UUID?
    private var escMonitor: Any?
    // selection: the rectangle being dragged on empty canvas, and the middle-button pan
    private let marquee = MarqueeView()
    private var marqueeStart: CGPoint?, marqueeBase: SelectionState?, marqueeMoved = false, panningWithSpace = false
    private var middle: (travel: CGFloat, panning: Bool)?
    private var middleMonitor: Any?
    private var reattachObserver: NSObjectProtocol?
    /// The floating bar's minimap switch (`CanvasBar.minimapKey`) lives in UserDefaults: re-show or hide on every change.
    private var defaultsObserver: NSObjectProtocol?

    // layout.json: nothing is placed or saved until it has been read (once, after the first connect).
    private var layoutLoaded = false, loadingLayout = false
    private var layoutURL: URL?
    private var lastSaved: LayoutFile?
    private var saveTask: Task<Void, Never>?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(client: DaemonClient, canvas: CanvasState, root: URL, store: PanelViewStore, tabs: TabViewport = TabViewport()) {
        self.client = client; self.canvas = canvas; self.root = root; self.store = store; self.tabs = tabs
        minimap = Minimap(canvas: canvas)
        leashes = LeashLayer(client: client, canvas: canvas)
        fsBar = NSHostingView(rootView: FullscreenBar(client: client, canvas: canvas, info: fsInfo))
        super.init(frame: .zero)
        wantsLayer = true   // background and grid are drawn in draw(_:), so the dynamic tokens follow the theme
        addSubview(leashes)   // below the nodes (they are inserted under the minimap, above this)
        addSubview(minimap)
        addSubview(fsBar)   // above everything, nodes included
        fsBar.isHidden = true
        addSubview(marquee)
        marquee.isHidden = true
        observe()
        // key monitors: ignore BrowserInput.sentinel events — see BrowserInput.sentinel
        // The terminal's scrollWheel is not overridable: route scrolls here unless the terminal under the cursor has focus.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            MainActor.assumeIsolated { self?.interceptScroll(e) ?? false } ? nil : e
        }
        // A monitor, not keyDown: a focused page would keep the Esc. BrowserInput's sentinel keys go to its own
        // host windows, never this one, so the window check already ignores them.
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.escape(e) ?? false } ? nil : e
        }
        // Middle button: the press goes on to whoever is under it (a click does nothing new); once it drags, the canvas pans.
        middleMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseDragged, .otherMouseUp]) { [weak self] e in
            MainActor.assumeIsolated { self?.middleButton(e) ?? false } ? nil : e
        }
        reattachObserver = NotificationCenter.default.addObserver(forName: .collieReattachTerminal, object: nil, queue: .main) { [weak self] n in
            let id = n.object as? UUID   // read here: a Notification can't cross into the actor
            MainActor.assumeIsolated {
                if let id, let node = self?.nodes[id], node.streamOpen { node.setVisible(false); node.setVisible(true) }
            }
        }
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncMinimap() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// After this nothing re-syncs: the observation chain is invalidated and an in-flight layout load is ignored.
    func teardown() {
        tornDown = true
        generation += 1
        saveTask?.cancel(); saveTask = nil
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = nil
        if let middleMonitor { NSEvent.removeMonitor(middleMonitor) }
        middleMonitor = nil
        if let reattachObserver { NotificationCenter.default.removeObserver(reattachObserver) }
        reattachObserver = nil
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
        for v in views.values { v.unmount(); v.removeFromSuperview() }   // drops their defaults observers
        views = [:]
        for n in nodes.values { n.close() }
        nodes = [:]
        for v in panelViews.values { v.unmount(); v.removeFromSuperview() }   // detach only: the store owns the instances
        panelViews = [:]
    }

    /// Re-runs `sync` whenever anything it read (terminals, state, frames, offset, zoom) changes.
    /// Calling it again replaces the previous tracking (`generation`), so there is only ever one chain.
    private var generation = 0
    private var tornDown = false
    private func observe() {
        guard !tornDown else { return }
        generation += 1
        let gen = generation
        withObservationTracking { sync() } onChange: { [weak self] in
            Task { @MainActor in if let self, self.generation == gen { self.observe() } }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        leashes.frame = CGRect(origin: .zero, size: newSize)
        marquee.frame = CGRect(origin: .zero, size: newSize)
        minimap.frame = CGRect(x: newSize.width - 180 - 12, y: newSize.height - 120 - 12, width: 180, height: 120)
        fsBar.frame = CGRect(x: 0, y: 0, width: newSize.width, height: Self.fullscreenBarHeight)
        sync()
    }

    private var keyObserver: NSObjectProtocol?
    override func viewDidMoveToWindow() {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        guard let window else { return }
        window.makeFirstResponder(self)
        // a Space keyUp delivered elsewhere must not leave the canvas stuck in pan mode
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.spaceDown = false }
        }
    }

    override func resignFirstResponder() -> Bool { spaceDown = false; return super.resignFirstResponder() }

    private func sync() {
        guard !tornDown else { return }
        guard layoutLoaded else { loadLayoutOnce(); return }
        let size = bounds.size
        // this paddock's tab only (w2-3): the base, one bay, or all of it
        let current = client.currentPaddock
        let tab = tabs.tab(paddock: client.paddocks.first { $0.id == current }, bays: client.bays)
        let shown = CanvasScope.shownIds(tab: tab, paddock: current, terminals: client.terminals, panels: client.panels)
        let ids = client.terminals.map(\.id).filter(shown.contains)
        let panelIds = client.panels.map(\.id).filter(shown.contains)
        if client.state == .connected {
            // frames of other paddocks (and of docked panels, kept for when they return to the canvas) stay
            let live = Set(client.terminals.map(\.id)).union(client.panels.map(\.id))
            for id in canvas.frames.keys where !live.contains(id) { canvas.frames[id] = nil }
        }
        if canvas.shown != shown { canvas.shown = shown }
        if size.width > 0 { tabs.enter(.init(paddock: current, tab: tab), canvas: canvas, viewport: size) }
        for id in ids + panelIds where canvas.frames[id] == nil {
            // beside whoever it is leashed to (summon leashes the new terminal to its creator) that already has a frame
            let creator = client.connections.lazy.compactMap { $0.a == id ? $0.b : $0.b == id ? $0.a : nil }
                .compactMap { self.canvas.frames[$0] }.first
            canvas.place(id, viewport: size, near: creator)
        }
        syncBoards(tab: tab, paddock: client.paddocks.first { $0.id == current }, width: size.width)
        if let f = canvas.fullscreen, !shown.contains(f), client.state == .connected { canvas.fullscreen = nil }   // closed, another paddock or tab

        // Tela cheia: only that node, at the viewport's size (so a terminal's PTY follows); the rest is left as it was.
        let fs = canvas.fullscreen, full = Self.fullscreenFrame(viewport: size)
        if fs != lastFullscreen {
            fsBefore = fs.flatMap { views[$0]?.term }.map { ($0.terminalDimensions.cols, $0.terminalDimensions.rows) }
        }
        let zoom = canvas.zoom, interactive = fs != nil || zoom >= Self.interactiveZoom
        let inView = fs.map { Set([$0]) } ?? (size.width > 0 ? canvas.visibleNodes(viewport: size, margin: 200) : [])
        let visible = inView.intersection(ids)
        if visible != lastVisible {
            Log.canvas.debug("visible \(visible.count) of \(ids.count) zoom \(zoom)")
            lastVisible = visible
        }
        NodeController.sync(&nodes, terminals: ids, visible: interactive ? visible : [], client: client)
        for (id, v) in views where !visible.contains(id) {
            v.unmount(); v.removeFromSuperview(); views[id] = nil
        }
        for id in visible {
            guard let node = nodes[id], let f = canvas.displayed(id) else { continue }
            let v = views[id] ?? {
                let v = TerminalNodeView(id: id, client: client, canvas: canvas, node: node)
                addSubview(v, positioned: .below, relativeTo: minimap)
                v.onLeashDrag = { [weak self] id, p, done in self?.leashDrag(id, p, done) }
                v.onEdit = { [weak self] id in self?.onEdit(id) }
                views[id] = v
                return v
            }()
            if id == fs { v.place(full, canvasSize: full.size) }
            else { v.place(CGRect(origin: canvas.toScreen(f.origin), size: CGSize(width: f.width * zoom, height: f.height * zoom)), canvasSize: f.size) }
            v.setInteractive(interactive)
        }
        // Panel nodes: culled ones are detached, never released (a webview lives as long as its panel).
        let shownPanels = inView.intersection(panelIds)
        for (id, v) in panelViews where !shownPanels.contains(id) { v.unmount(); v.removeFromSuperview(); panelViews[id] = nil }
        for id in shownPanels {
            guard let f = canvas.displayed(id) else { continue }
            let v = panelViews[id] ?? {
                let v = PanelNodeView(id: id, client: client, canvas: canvas, store: store)
                addSubview(v, positioned: .below, relativeTo: minimap)
                v.onLeashDrag = { [weak self] id, p, done in self?.leashDrag(id, p, done) }
                v.onEdit = { [weak self] id in self?.onEdit(id) }
                panelViews[id] = v
                return v
            }()
            v.frame = id == fs ? full : CGRect(origin: canvas.toScreen(f.origin), size: CGSize(width: f.width * zoom, height: f.height * zoom))
            v.setInteractive(interactive)
        }
        // lf-2: only this tab's loops (the base, one bay, or all), never another context's
        let shownTerminals = client.terminals.filter { shown.contains($0.id) }
        let loops = fs == nil ? LoopFloat.make(works: client.workFeed.running, terminals: shownTerminals, context: tab) : []
        syncLoopFloats(loops)
        // cd3-2: the cards go under the loop floats of their terminal (the loops stay on top)
        syncAgentCards(fs == nil ? agentCardItems(paddock: current, terminals: shownTerminals) : [], loops: loops)
        syncFullscreenChrome(fs)
        if (canvas.offset, zoom) != lastGrid { lastGrid = (canvas.offset, zoom); needsDisplay = true }
        minimap.viewport = size
        minimap.needsDisplay = true
        leashes.update()
        scheduleSave()
    }

    // MARK: laço flutuante (L5)

    /// Places each float beside its owner's screen frame (it follows the node's moves and zoom); none in fullscreen.
    /// lf-2: a tab's floats are placed together (`LoopFloat.frames`), so they stack without overlapping.
    private func syncLoopFloats(_ items: [LoopFloat.Item]) {
        let keep = Set(items.map(\.id))
        for (id, h) in loopFloats where !keep.contains(id) { h.removeFromSuperview(); loopFloats[id] = nil }
        var placed: [(node: CGRect?, side: LoopFloat.Side, id: UUID)] = []
        for item in items {
            let node = item.anchor.flatMap { canvas.displayed($0) }.map {
                CGRect(origin: canvas.toScreen($0.origin), size: CGSize(width: $0.width * canvas.zoom, height: $0.height * canvas.zoom))
            }
            let side = LoopFloat.side(node: node, viewport: bounds.size)
            let view = LoopFloatView(item: item, side: side, client: client, onHistory: { [weak self] in self?.onOpenLoops(.history) })
            let h = loopFloats[item.id] ?? {
                let h = LoopFloatHost(rootView: view)
                h.sizingOptions = [.intrinsicContentSize]
                addSubview(h, positioned: .above, relativeTo: minimap)
                loopFloats[item.id] = h
                return h
            }()
            if h.rootView.item != item || h.rootView.side != side { h.rootView = view }
            placed.append((node, side, item.id))
        }
        let place = { [weak self] in
            guard let self else { return }
            let hosts = placed.compactMap { self.loopFloats[$0.id] }
            guard hosts.count == placed.count else { return }   // a float left: the next sync places the rest
            let fs = LoopFloat.frames(nodes: placed.map(\.node), sides: placed.map(\.side),
                                      sizes: hosts.map(\.intrinsicContentSize), viewport: self.bounds.size)
            for (h, f) in zip(hosts, fs) where h.frame != f { h.frame = f }
            self.placeAgentCards()   // cd3-2: the cards follow the loops' real frames
        }
        for p in placed { loopFloats[p.id]?.onResize = place }
        place()
    }

    // MARK: cards dos agentes (cd3-2)

    /// This paddock's cards, with the window's open/collapse choices (ids of closed cards are forgotten).
    private func agentCardItems(paddock: UUID?, terminals: [TerminalRecord]) -> [AgentCardFloat.Item] {
        let frames = client.agentCards.filter { $0.paddock == paddock }
        let live = Set(client.agentCards.map(\.id))
        agentCardsExpanded.formIntersection(live); agentCardsCollapsed.formIntersection(live)
        return AgentCardCanvas.items(frames: frames, terminals: terminals, expanded: agentCardsExpanded, collapsed: agentCardsCollapsed)
    }

    /// Hosts each card beside its creator, under the loop's float of the same terminal (`AgentCardCanvas.place`, with
    /// the float's real size); none in fullscreen.
    private func syncAgentCards(_ items: [AgentCardFloat.Item], loops: [LoopFloat.Item]) {
        agentCardItems = items; agentCardLoops = loops
        let keep = Set(items.map(\.id))
        for (id, h) in agentCardHosts where !keep.contains(id) { h.removeFromSuperview(); agentCardHosts[id] = nil }
        for item in items {
            let side = LoopFloat.side(node: item.anchor.flatMap(screenFrame), viewport: bounds.size)
            let view = agentCardView(item, side: side)
            let h = agentCardHosts[item.id] ?? {
                let h = AgentCardHost(rootView: view)
                h.sizingOptions = [.intrinsicContentSize]
                addSubview(h, positioned: .above, relativeTo: minimap)
                agentCardHosts[item.id] = h
                return h
            }()
            if h.rootView.item != item || h.rootView.side != side { h.rootView = view }
            h.onResize = { [weak self] in self?.placeAgentCards() }
        }
        placeAgentCards()
    }

    private func placeAgentCards() {
        guard !agentCardItems.isEmpty else { return }
        // lf-2: a terminal may have several loop floats stacked (one per running loop of the tab): the cards start under
        // all of them, so each anchor's loop extent adds up its floats with the spacing `LoopFloat.frames` stacks them by.
        // Floats without a node on screen (no anchor, or its terminal not displayed) all go to the corner: one extent there.
        var loops: [UUID?: CGSize] = [:]
        for l in agentCardLoops {
            guard let h = loopFloats[l.id] else { continue }
            let s = h.intrinsicContentSize
            let key: UUID? = l.anchor.flatMap { screenFrame($0) == nil ? nil : $0 }
            if let prev = loops[key] { loops[key] = CGSize(width: max(prev.width, s.width), height: prev.height + LoopFloat.spacing + s.height) }
            else { loops[key] = s }
        }
        var sizes: [UUID: CGSize] = [:]
        for (id, h) in agentCardHosts { sizes[id] = h.intrinsicContentSize }
        let placed = AgentCardCanvas.place(items: agentCardItems, sizes: sizes, loops: loops, node: screenFrame, viewport: bounds.size)
        for (id, p) in placed { if let h = agentCardHosts[id], h.frame != p.frame { h.frame = p.frame } }
    }

    private func screenFrame(_ id: UUID) -> CGRect? {
        canvas.displayed(id).map {
            CGRect(origin: canvas.toScreen($0.origin), size: CGSize(width: $0.width * canvas.zoom, height: $0.height * canvas.zoom))
        }
    }

    private func agentCardView(_ item: AgentCardFloat.Item, side: LoopFloat.Side) -> AgentCardView {
        let client = client, id = item.id
        return AgentCardView(
            item: item, side: side,
            onToggle: { [weak self] in self?.toggleAgentCard(id, open: item.collapsed) },
            send: { r in try await client.actCard(id: r.id, node: r.node, action: r.action, button: r.button, values: r.values) },
            dismiss: { try await client.dismissCard(id: id) })
    }

    private func toggleAgentCard(_ id: UUID, open: Bool) {
        if open { agentCardsExpanded.insert(id); agentCardsCollapsed.remove(id) }
        else { agentCardsCollapsed.insert(id); agentCardsExpanded.remove(id) }
        sync()
    }

    // MARK: tela cheia

    static let fullscreenBarHeight: CGFloat = 36

    /// Screen frame of the fullscreen node: the whole viewport, its own title bar tucked under the fullscreen bar.
    static func fullscreenFrame(viewport: CGSize) -> CGRect {
        let y = fullscreenBarHeight - TerminalNodeView.titleHeight
        return CGRect(x: 0, y: y, width: viewport.width, height: max(viewport.height - y, 0))
    }

    /// Esc belongs to a focused terminal (Claude Code interrupts with it); anywhere else it leaves fullscreen.
    static func escExitsFullscreen(_ responder: NSResponder?) -> Bool {
        guard let v = responder as? NSView else { return true }
        return !sequence(first: v, next: { $0.superview }).contains { $0 is NodeTerminal }
    }

    /// The canvas node around `responder` (⌘⏎ acts on it).
    static func node(of responder: NSResponder?) -> UUID? {
        guard let v = responder as? NSView else { return nil }
        for s in sequence(first: v, next: { $0.superview }) {
            if let t = s as? TerminalNodeView { return t.id }
            if let p = s as? PanelNodeView { return p.id }
        }
        return nil
    }

    /// Off by default; never over a fullscreen terminal.
    private func syncMinimap() {
        minimap.isHidden = canvas.fullscreen != nil || !UserDefaults.standard.bool(forKey: CanvasBar.minimapKey)
    }

    private func syncFullscreenChrome(_ fs: UUID?) {
        syncMinimap()   // fs is canvas.fullscreen
        if fs != nil { marquee.isHidden = true }
        leashes.isHidden = fs != nil
        fsBar.isHidden = fs == nil
        if let fs, let v = views[fs], let t = v.term {
            v.layoutSubtreeIfNeeded()   // the grid for the new frame, before reading it
            let d = t.terminalDimensions
            fsInfo.dims = "\(d.cols)×\(d.rows)" + (fsBefore.map { tr(" · era \($0.0)×\($0.1)", " · was \($0.0)×\($0.1)") } ?? "")
            if fs != lastFullscreen { window?.makeFirstResponder(t) }   // type straight away
        } else { fsInfo.dims = nil }
        lastFullscreen = fs
    }

    /// ⌘⏎ target: the fullscreen node, else the focused one, else a single selected one.
    private var fullscreenTarget: UUID? {
        canvas.fullscreen ?? Self.node(of: window?.firstResponder) ?? (canvas.selection.count == 1 ? canvas.selection.first : nil)
    }

    /// Esc leaves fullscreen; otherwise it clears the selection. Both only where the key is not a terminal's or a page's own.
    private func escape(_ e: NSEvent) -> Bool {
        guard e.keyCode == 53, e.window === window, window?.attachedSheet == nil,
              Self.escExitsFullscreen(window?.firstResponder) else { return false }
        if canvas.fullscreen != nil { canvas.fullscreen = nil; return true }
        guard active, !canvas.selection.isEmpty, !(window?.firstResponder is NSText), !Self.focusIsInPanel(window?.firstResponder)
        else { return false }
        canvas.selectionState = SelectionState()
        return true
    }

    // MARK: background

    static let gridStep: CGFloat = 24   // canvas pt

    /// Background plus a 1 pt dot every 24 canvas pt, only over the dirty rect; no dots below zoom 0.5.
    override func draw(_ dirtyRect: NSRect) {
        CollieColor.background.setFill()
        dirtyRect.fill()
        defer { drawBoards() }
        let zoom = canvas.zoom
        guard zoom >= 0.5, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let step = Self.gridStep, a = canvas.toCanvas(dirtyRect.origin)
        let b = canvas.toCanvas(CGPoint(x: dirtyRect.maxX, y: dirtyRect.maxY))
        let px = window?.backingScaleFactor ?? 2   // snap dots to backing pixels so they stay crisp
        var dots: [CGRect] = []
        dots.reserveCapacity(Int((b.x - a.x) / step + 2) * Int((b.y - a.y) / step + 2))
        var y = (a.y / step).rounded(.down) * step
        while y <= b.y {
            var x = (a.x / step).rounded(.down) * step
            while x <= b.x {
                let p = canvas.toScreen(CGPoint(x: x, y: y))
                dots.append(CGRect(x: ((p.x - 0.5) * px).rounded() / px, y: ((p.y - 0.5) * px).rounded() / px, width: 1, height: 1))
                x += step
            }
            y += step
        }
        CollieColor.grid.setFill()
        ctx.fill(dots)   // one call for the whole grid
    }

    /// The Todos boards (the prototype's `.aframe`): dashed for a bay, solid for the base; behind the nodes.
    private func drawBoards() {
        for b in boardOutlines {
            let o = canvas.toScreen(b.rect.origin)
            let r = CGRect(x: o.x, y: o.y, width: b.rect.width * canvas.zoom, height: b.rect.height * canvas.zoom)
            let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 12 * canvas.zoom, yRadius: 12 * canvas.zoom)
            CollieColor.sidebar.withAlphaComponent(0.35).setFill()
            path.fill()
            path.lineWidth = 1
            if b.dashed { path.setLineDash([6, 4], count: 2, phase: 0) }
            CollieColor.muted.withAlphaComponent(0.6).setStroke()
            path.stroke()
        }
    }

    /// Todos: the projection (`TodosBoards`) goes to `canvas.displayShift`/`boardRects`, each board gets its header.
    /// Any other tab clears them, so every node is drawn at its own frame again. Recomputed on every sync (a frame,
    /// the nodes or the bays changed); set only when different, so the observation settles.
    private func syncBoards(tab: ContextTab, paddock: Paddock?, width: CGFloat) {
        var proj = TodosBoards.Projection()
        var headers: [(BoardLayout.Board, TodosBoards.Header)] = []
        if tab == .todos, let p = paddock, !ContextTabs.bays(client.bays, of: p).isEmpty {
            let ctxs = TodosBoards.contexts(paddock: p, bays: client.bays, terminals: client.terminals, panels: client.panels)
            proj = TodosBoards.projection(contexts: ctxs, frames: canvas.frames, width: max(width, 600))
            let pending = AgentTree.pending(accessCards: client.accessCards, leashRequests: client.leashRequests, appCards: client.appCards)
            let waiting = BayNeeds.waitingTabs(bays: ContextTabs.bays(client.bays, of: p),
                                                 terminals: client.terminals.filter { $0.paddockId == p.id }, badges: client.badges, pending: pending)
            headers = proj.boards.compactMap { b in
                (b.id.base as? ContextTab).flatMap { TodosBoards.header(for: $0, paddock: p, bays: client.bays, terminals: client.terminals) }
                    .map { h in var h = h; h.waiting = waiting.contains(h.open); return (b, h) }
            }
        }
        if canvas.displayShift != proj.shift { canvas.displayShift = proj.shift }
        let rects = proj.boards.map(\.rect)
        if canvas.boardRects != rects { canvas.boardRects = rects }
        let outlines = headers.map { (rect: $0.0.rect, dashed: $0.1.dashed) }
        if !outlines.elementsEqual(boardOutlines, by: { $0.rect == $1.rect && $0.dashed == $1.dashed }) {
            boardOutlines = outlines; needsDisplay = true
        }
        let keep = Set(headers.map(\.1.open))
        for (t, h) in boardHosts where !keep.contains(t) { h.removeFromSuperview(); boardHosts[t] = nil }
        let zoom = canvas.zoom
        for (b, header) in headers {
            let bay: Bay? = if case .bay(let id) = header.open { client.bays.first { $0.id == id } } else { nil }
            let tabs = tabs, pid = paddock?.id
            let height = header.empty == nil ? 48 : b.rect.height
            let size = CGSize(width: b.rect.width, height: height)
            let view = BoardHeaderView(header: header, bay: bay, actions: bayActions, size: size, zoom: zoom) {
                tabs.pick(header.open, paddock: pid)
            }
            let h = boardHosts[header.open] ?? {
                let h = NSHostingView(rootView: view)
                addSubview(h, positioned: .above, relativeTo: leashes)
                boardHosts[header.open] = h
                return h
            }()
            let r = h.rootView
            if r.header != header || r.bay != bay || r.size != size || r.zoom != zoom { h.rootView = view }
            let o = canvas.toScreen(b.rect.origin)
            let f = CGRect(x: o.x, y: o.y, width: b.rect.width * zoom, height: height * zoom)
            if h.frame != f { h.frame = f }
        }
    }

    // MARK: leashes

    /// Dragging from node `id`'s handle: a dashed line follows the mouse; releasing over another node connects them.
    private func leashDrag(_ id: UUID, _ windowPoint: CGPoint, _ done: Bool) {
        let p = convert(windowPoint, from: nil)
        guard let f = canvas.displayed(id) else { return }
        let o = canvas.toScreen(f.origin)
        leashes.pending = done ? nil : (CGPoint(x: o.x + f.width * canvas.zoom, y: o.y + f.height * canvas.zoom / 2), p)
        let frames = views.mapValues(\.frame).merging(panelViews.mapValues(\.frame)) { a, _ in a }
        guard done, let other = frames.first(where: { $0.key != id && $0.value.contains(p) })?.key,
              let a = client.nodeName(id), let b = client.nodeName(other) else { return }
        Task { do { try await client.leash(a, b) } catch { Log.canvas.error("leash \(a)-\(b): \(error)") } }
    }

    // MARK: layout.json

    private func loadLayoutOnce() {
        guard client.state == .connected, !loadingLayout else { return }   // the daemon has written default-workspace
        loadingLayout = true
        let root = root
        Task {
            let (url, file) = await Task.detached { () -> (URL?, LayoutFile?) in
                let f = root.appendingPathComponent("default-workspace")
                guard let s = try? String(contentsOf: f, encoding: .utf8),
                      let ws = UUID(uuidString: s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return (nil, nil) }
                let url = Paths(root: root).workspaceDir(ws).appendingPathComponent("layout.json")
                return (url, LayoutStore.load(url))
            }.value
            guard !tornDown else { return }
            if let file { apply(file) }
            Log.canvas.debug("layout \(url?.path ?? "none", privacy: .public) loaded=\(file != nil)")
            layoutURL = url
            lastSaved = file
            layoutLoaded = true
            observe()   // the tracking so far only covered `client.state`
        }
    }

    private func apply(_ f: LayoutFile) {
        if f.zoom.isFinite { canvas.zoom = min(max(f.zoom, CanvasState.zoomRange.lowerBound), CanvasState.zoomRange.upperBound) }
        if f.offset.x.isFinite, f.offset.y.isFinite { canvas.offset = f.offset }
        canvas.frames = f.frames.filter { _, r in
            [r.origin.x, r.origin.y, r.width, r.height].allSatisfy(\.isFinite) && r.width > 0 && r.height > 0
        }
    }

    /// Debounced 500 ms; the write happens off main.
    private func scheduleSave() {
        guard let url = layoutURL else { return }
        let f = LayoutFile(offset: canvas.offset, zoom: canvas.zoom, frames: canvas.frames)
        guard f != lastSaved else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.lastSaved = f
            let err = await Task.detached { () -> String? in
                do { try LayoutStore.save(f, to: url); return nil } catch { return "\(error)" }
            }.value
            if let err { Log.canvas.error("layout save: \(err, privacy: .public)") }
        }
    }

    // MARK: input

    private var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    /// true = handled here (canvas pan/zoom); the event goes on to the terminal only when it has focus.
    private func interceptScroll(_ e: NSEvent) -> Bool {
        guard e.window === window, bounds.contains(point(e)),
              let hit = window?.contentView?.hitTest(e.locationInWindow), hit.isDescendant(of: self) else { return false }
        // the hit may be a SwiftTerm subview (e.g. its scroller): find the enclosing terminal
        let chain = sequence(first: hit, next: { $0.superview })
        let term = chain.first { $0 is NodeTerminal }
        let focused = term != nil && window?.firstResponder === term
        guard Self.scrollsCanvas(hit: hit, terminalFocused: focused, command: e.modifierFlags.contains(.command)) else { return false }
        scrollWheel(with: e)
        return true
    }

    /// Whether a scroll over `hit` pans (⌘: zooms) the canvas. A page (`PanelBody`) and an agent card (`AgentCardHost`:
    /// its own `ScrollView`, a tall `code`, a wide `table`) scroll themselves, with or without ⌘; a focused terminal
    /// scrolls itself unless ⌘ is held; the rest is the canvas's.
    static func scrollsCanvas(hit: NSView?, terminalFocused: Bool, command: Bool) -> Bool {
        if sequence(first: hit, next: { $0?.superview }).contains(where: { $0 is PanelBody || $0 is AgentCardHost }) { return false }
        return command || !terminalFocused
    }

    override func scrollWheel(with e: NSEvent) {
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 10
        if e.modifierFlags.contains(.command) {
            canvas.zoom(by: exp(e.scrollingDeltaY * k * 0.01), around: point(e))
        } else {
            canvas.pan(by: CGSize(width: e.scrollingDeltaX * k, height: e.scrollingDeltaY * k))
        }
    }

    /// Zoom over a panel's content belongs to the panel. WebKit hands a pinch to the page as gesture events (figcraft
    /// zooms on them); one it passes up here must not zoom the canvas under the pointer. Title bars, terminals and
    /// empty canvas zoom the canvas.
    static func zoomsCanvas(hit: NSView?) -> Bool {
        !sequence(first: hit, next: { $0?.superview }).contains { $0 is PanelBody }
    }

    /// The keyboard focus is inside a panel (e.g. FigCraft): ⌘= / ⌘- / ⌘0 are its own then.
    static func focusIsInPanel(_ responder: NSResponder?) -> Bool {
        guard let v = responder as? NSView else { return false }
        return sequence(first: v, next: { $0.superview }).contains { $0 is PanelBody }
    }

    override func magnify(with e: NSEvent) {
        guard Self.zoomsCanvas(hit: window?.contentView?.hitTest(e.locationInWindow)) else { return }
        canvas.zoom(by: 1 + e.magnification, around: point(e))
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        // Caps Lock / keypad / fn flags are ignored; ⌘⇧= arrives as "+" (or "=" on some layouts)
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if mods == .command, e.keyCode == 36 || e.keyCode == 76, let id = fullscreenTarget {   // ⌘⏎ (return or keypad enter)
            canvas.toggleFullscreen(id); return true
        }
        if mods == [.command, .option], canvas.fullscreen != nil, e.keyCode == 123 || e.keyCode == 124 {   // ⌘⌥← ⌘⌥→
            canvas.stepFullscreen(e.keyCode == 123 ? -1 : 1); return true
        }
        guard mods == .command || mods == [.command, .shift], !Self.focusIsInPanel(window?.firstResponder)
        else { return super.performKeyEquivalent(with: e) }
        switch (e.charactersIgnoringModifiers, mods == .command) {
        case ("=", _), ("+", _): canvas.zoom(by: 1.25, around: center)
        case ("-", true): canvas.zoom(by: 0.8, around: center)
        case ("0", true): canvas.zoom(by: 1 / canvas.zoom, around: center)
        default: return super.performKeyEquivalent(with: e)
        }
        return true
    }

    // Space+drag pans over nodes too; it needs the canvas (not a terminal) focused — click empty canvas first.
    override func keyDown(with e: NSEvent) { if e.keyCode == 49 { spaceDown = true } else { super.keyDown(with: e) } }
    override func keyUp(with e: NSEvent) { if e.keyCode == 49 { spaceDown = false } else { super.keyUp(with: e) } }

    override func hitTest(_ p: NSPoint) -> NSView? {
        if spaceDown, frame.contains(p) { return self }
        return super.hitTest(p)
    }

    // MARK: selection and pan with the mouse

    /// Empty canvas: a drag draws a selection rectangle (⌘/⇧ keep what is selected), a plain click clears the selection.
    /// With Space held it pans instead.
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        // Space held, or a press a node left unhandled (it bubbled up): the old drag, a pan
        let onEmpty = superview.map { hitTest($0.convert(e.locationInWindow, from: nil)) === self } ?? false
        panningWithSpace = spaceDown || !onEmpty
        guard !panningWithSpace else { return }
        marqueeStart = point(e); marqueeMoved = false
        marqueeBase = e.modifierFlags.intersection([.command, .shift]).isEmpty ? nil : canvas.selectionState
    }

    override func mouseDragged(with e: NSEvent) {
        if panningWithSpace || marqueeStart == nil { canvas.pan(by: CGSize(width: e.deltaX, height: e.deltaY)); return }
        guard let a = marqueeStart else { return }
        let b = point(e)
        if !marqueeMoved, hypot(b.x - a.x, b.y - a.y) < 3 { return }   // a click that wobbled is still a click
        marqueeMoved = true
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        marquee.rect = r
        marquee.isHidden = false
        let p0 = canvas.toCanvas(r.origin), p1 = canvas.toCanvas(CGPoint(x: r.maxX, y: r.maxY))
        canvas.selectionState = Selecting.marquee(CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y),
                                                  frames: canvas.displayedFrames, shown: canvas.shown, base: marqueeBase)
    }

    override func mouseUp(with e: NSEvent) {
        if marqueeStart != nil, !marqueeMoved, marqueeBase == nil { canvas.selectionState = SelectionState() }
        marqueeStart = nil; marqueeBase = nil; marqueeMoved = false; panningWithSpace = false
        marquee.isHidden = true; marquee.rect = .zero
    }

    /// Middle button (the wheel pressed) held and dragged pans the canvas, over nodes too. Down and up pass through
    /// untouched until a drag of a few points starts: a plain middle click stays whatever it was.
    private func middleButton(_ e: NSEvent) -> Bool {
        guard e.buttonNumber == 2 else { return false }
        switch e.type {
        case .otherMouseDown:
            middle = nil
            guard e.window === window, canvas.fullscreen == nil, bounds.contains(point(e)),
                  let hit = window?.contentView?.hitTest(e.locationInWindow), hit.isDescendant(of: self) else { return false }
            middle = (0, false)
            return false
        case .otherMouseDragged:
            guard var m = middle else { return false }
            m.travel += abs(e.deltaX) + abs(e.deltaY)
            if m.travel >= 3 { m.panning = true }
            middle = m
            guard m.panning else { return false }
            canvas.pan(by: CGSize(width: e.deltaX, height: e.deltaY))
            return true
        case .otherMouseUp:
            defer { middle = nil }
            return middle?.panning == true
        default: return false
        }
    }

    /// Only reached by clicks that land on empty canvas (nodes and the minimap answer their own right-clicks).
    override func menu(for e: NSEvent) -> NSMenu? {
        guard let sv = superview, hitTest(sv.convert(e.locationInWindow, from: nil)) === self else { return nil }   // hitTest takes superview coords
        let at = canvas.toCanvas(point(e))
        let m = NSMenu()
        m.addItem(ActionItem(tr("Novo terminal aqui…", "New terminal here…")) { [weak self] in self?.onNewTerminal(at) })
        m.addItem(ActionItem(tr("Abrir painel aqui…", "Open panel here…")) { [weak self] in self?.onOpenPanel(at) })
        m.addItem(ActionItem(tr("Aplicar rebanho aqui…", "Apply herd here…")) { [weak self] in self?.onApplyHerd(at) })
        m.addItem(ActionItem(canvas.selection.isEmpty ? tr("Salvar canvas como rebanho…", "Save canvas as herd…") : tr("Salvar seleção como rebanho…", "Save selection as herd…")) { [weak self] in
            self?.onSaveHerd()
        })
        m.addItem(ActionItem(tr("Reiniciar todos os terminais…", "Restart all terminals…")) { [weak self] in self?.confirmRestartAll() })
        m.addItem(.separator())
        m.addItem(ActionItem(tr("Ajustar à tela", "Fit to screen")) { [weak self] in
            guard let self else { return }
            canvas.fitAll(viewport: bounds.size)
        })
        m.addItem(ActionItem("Zoom 100%") { [weak self] in
            guard let self else { return }
            canvas.zoom(by: 1 / canvas.zoom, around: CGPoint(x: bounds.midX, y: bounds.midY))
        })
        return m
    }
    /// Restarts this paddock's terminals (not the Shepherds, see `restartAll`) after a confirmation, then shows what happened.
    private func confirmRestartAll() {
        guard let window else { return }
        let paddock = client.currentPaddock
        let shown = visibleTerminals(client.terminals, paddock: paddock)
        let shepherds = shown.filter(\.isShepherd).map(\.name)
        let a = NSAlert()
        a.messageText = tr("Reiniciar \(shown.count - shepherds.count) terminais deste canvas?", "Restart \(shown.count - shepherds.count) terminals on this canvas?")
        a.informativeText = tr("Os processos em andamento serão encerrados e iniciados de novo.", "Running processes will be stopped and started again.")
            + (shepherds.isEmpty ? "" : tr("\nO Pastor não é reiniciado: \(shepherds.joined(separator: ", ")).", "\nThe Shepherd isn't restarted: \(shepherds.joined(separator: ", ")).")) 
        a.addButton(withTitle: tr("Reiniciar todos", "Restart all"))
        a.addButton(withTitle: tr("Cancelar", "Cancel"))
        a.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn, let self else { return }
            Task { @MainActor in await self.restartAll(paddock: paddock, in: window) }
        }
    }

    private func restartAll(paddock: UUID?, in window: NSWindow) async {
        let client = client
        // admin.update with restart relaunches a running terminal too (admin.restart refuses those)
        let r = await CollieClient.restartAll(client.terminals, paddock: paddock) { try await client.update($0, restart: true) }
        for t in client.terminals where r.restarted.contains(t.name) {   // fresh replay, as the node's own Reiniciar
            if let n = nodes[t.id], n.streamOpen { n.setVisible(false); n.setVisible(true) }
        }
        for f in r.failed { Log.canvas.error("restart all \(f.name): \(f.error)") }
        let a = NSAlert()
        a.messageText = r.failed.isEmpty ? tr("\(r.restarted.count) terminais reiniciados", "\(r.restarted.count) terminals restarted")
                                         : tr("\(r.restarted.count) reiniciados, \(r.failed.count) com falha", "\(r.restarted.count) restarted, \(r.failed.count) failed")
        a.informativeText = (r.failed.map { "\($0.name): \($0.error)" }
                             + (r.skipped.isEmpty ? [] : [tr("Pastor mantido: \(r.skipped.joined(separator: ", "))", "Shepherd kept: \(r.skipped.joined(separator: ", "))")]))
            .joined(separator: "\n")
        a.beginSheetModal(for: window) { _ in }
    }
}

/// The selection rectangle: above the nodes, never hit.
final class MarqueeView: NSView {
    var rect: CGRect = .zero { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard rect.width > 0 || rect.height > 0 else { return }
        CollieColor.accent.withAlphaComponent(0.12).setFill()
        rect.fill()
        CollieColor.accent.setStroke()
        let b = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)); b.lineWidth = 1; b.stroke()
    }
}

/// A menu item with a closure action (NSMenuItem holds its target weakly, so the item is its own target).
final class ActionItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

/// Bottom-right overview: every node frame and the viewport, scaled to their union. Click/drag centres the viewport.
@MainActor final class Minimap: NSView {
    private let canvas: CanvasState
    var viewport: CGSize = .zero
    override var isFlipped: Bool { true }

    init(canvas: CanvasState) { self.canvas = canvas; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    private var visibleRect_: CGRect {
        CGRect(origin: canvas.offset, size: CGSize(width: viewport.width / canvas.zoom, height: viewport.height / canvas.zoom))
    }

    /// Canvas-space rect shown, and the canvas→minimap scale.
    private var mapping: (CGRect, CGFloat) {
        let u = canvas.shownDisplayedFrames.reduce(visibleRect_) { $0.union($1) }.insetBy(dx: -40, dy: -40)
        return (u, min(bounds.width / max(u.width, 1), bounds.height / max(u.height, 1)))
    }

    override func draw(_ dirtyRect: NSRect) {
        CollieColor.sidebar.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        let (u, s) = mapping
        func map(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX - u.minX) * s, y: (r.minY - u.minY) * s, width: r.width * s, height: r.height * s)
        }
        CollieColor.muted.setFill()
        for (id, r) in canvas.displayedFrames where canvas.shown?.contains(id) ?? true { map(r).fill() }
        CollieColor.accent.setStroke()
        let v = NSBezierPath(rect: map(visibleRect_)); v.lineWidth = 1.5; v.stroke()
    }

    override func mouseDown(with e: NSEvent) { centre(e) }
    override func mouseDragged(with e: NSEvent) { centre(e) }

    private func centre(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let (u, s) = mapping
        let c = CGPoint(x: u.minX + p.x / s, y: u.minY + p.y / s)
        canvas.offset = CGPoint(x: c.x - viewport.width / canvas.zoom / 2, y: c.y - viewport.height / canvas.zoom / 2)
    }
}

/// Read by the fullscreen bar, written by the canvas on every sync.
@MainActor @Observable final class FullscreenInfo { var dims: String? }

/// Top of the canvas area in fullscreen: back to the canvas, the node picker, previous/next, the PTY size and exit.
struct FullscreenBar: View {
    let client: DaemonClient
    let canvas: CanvasState
    let info: FullscreenInfo

    var body: some View {
        HStack(spacing: 8) {
            Button { canvas.fullscreen = nil } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                    Text("Canvas").font(.collieUI(12.5, .medium))
                    Text("esc").font(.collieMono(10)).foregroundStyle(Color.collieMuted)
                }
            }
            .buttonStyle(CollieButtonStyle(.secondary)).controlSize(.small).help(tr("Voltar ao canvas (Esc)", "Back to canvas (Esc)"))
            if let f = canvas.fullscreen {
                Menu {
                    ForEach(canvas.fullscreenOrder, id: \.self) { id in
                        Button("\(client.nodeName(id) ?? "") · \(kind(id))") { canvas.fullscreen = id }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(client.nodeName(f) ?? "").font(.collieUI(13, .semibold)).foregroundStyle(Color.collieText)
                        Text(kind(f)).foregroundStyle(Color.collieMuted)
                    }
                }
                .menuStyle(.borderlessButton).fixedSize().help(tr("Outra janela do cercado", "Another window in the paddock")).accessibilityLabel(tr("Janela em tela cheia", "Fullscreen window"))
            }
            Button { canvas.stepFullscreen(-1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.plain).help(tr("Anterior ⌘⌥←", "Previous ⌘⌥←")).accessibilityLabel(tr("Janela anterior", "Previous window"))
            Button { canvas.stepFullscreen(1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.plain).help(tr("Próxima ⌘⌥→", "Next ⌘⌥→")).accessibilityLabel(tr("Próxima janela", "Next window"))
            Spacer(minLength: 0)
            if let d = info.dims { Text(d).foregroundStyle(Color.collieMuted).accessibilityLabel(tr("Tamanho do terminal", "Terminal size")) }
            Button { canvas.fullscreen = nil } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                .buttonStyle(.plain).help(tr("Sair da tela cheia ⌘⏎", "Exit fullscreen ⌘⏎")).accessibilityLabel(tr("Sair da tela cheia", "Exit fullscreen"))
        }
        .font(.collieMono(11)).foregroundStyle(Color.collieTextSecondary)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.collieSidebar)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.collieBorder).frame(height: 1) }
    }

    private func kind(_ id: UUID) -> String {
        client.terminals.first { $0.id == id }?.preset.rawValue ?? client.panels.first { $0.id == id }?.pluginId ?? ""
    }
}
