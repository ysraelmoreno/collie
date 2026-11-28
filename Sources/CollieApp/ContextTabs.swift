import CoreGraphics
import Foundation
import Observation
import CollieCanvas
import CollieClient
import CollieCore

/// The canvas tab of a paddock: every context, the base (Pastor, the paddock's loop) or one bay. View state: never
/// sent to the daemon (like `currentPaddock`); saved per paddock as a string ("todos", "base", the bay's uuid).
enum ContextTab: Hashable, Codable {
    case todos, base, bay(UUID)

    var string: String {
        switch self { case .todos: "todos"; case .base: "base"; case .bay(let id): id.uuidString }
    }

    init?(string: String) {
        switch string {
        case "todos": self = .todos
        case "base": self = .base
        default: guard let id = UUID(uuidString: string) else { return nil }; self = .bay(id)
        }
    }

    init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let t = ContextTab(string: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown tab \(s)"))
        }
        self = t
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(string)
    }

    /// The bay a terminal or panel of this tab belongs to: `.todos` takes any.
    func holds(_ bay: UUID?) -> Bool {
        switch self { case .todos: true; case .base: bay == nil; case .bay(let a): bay == a }
    }
}

/// The floating tab bar's items: `Todos`, `Cercado · base`, one per bay. Pure.
enum ContextTabs {
    struct TabItem: Equatable, Identifiable {
        var tab: ContextTab
        var title: String
        /// "2 agentes"; a bay that is not `ativo` says its state instead (as the prototype).
        var meta: String
        /// The dot: something there waits for the user.
        var waiting: Bool
        var isSelected: Bool
        var id: ContextTab { tab }
    }

    /// The bays of `paddock`, by creation; none for the Pasto nor a folder paddock (as `SidebarModel.bayGroups`).
    static func bays(_ bays: [Bay], of paddock: Paddock?) -> [Bay] {
        guard let p = paddock, !p.isFolder else { return [] }
        return bays.filter { $0.paddockId == p.id }.sorted { $0.createdAt < $1.createdAt }
    }

    /// No bay: no tabs at all (the canvas is today's, without a bar). `waiting`: the tabs with the dot (w2-6 brings
    /// `BayNeeds`; the view passes the scopes whose agents wait).
    static func tabs(paddock: Paddock?, bays all: [Bay], terminals: [TerminalRecord], selected: ContextTab,
                     waiting: Set<ContextTab> = []) -> [TabItem] {
        let mine = bays(all, of: paddock)
        guard let p = paddock, !mine.isEmpty else { return [] }
        let here = terminals.filter { $0.paddockId == p.id }
        func agents(_ n: Int) -> String { n == 1 ? tr("1 agente", "1 agent") : tr("\(n) agentes", "\(n) agents") }
        func item(_ t: ContextTab, _ title: String, _ meta: String) -> TabItem {
            TabItem(tab: t, title: title, meta: meta, waiting: waiting.contains(t), isSelected: t == selected)
        }
        return [item(.todos, tr("Todos", "All"), tr("\(1 + mine.count) contextos", "\(1 + mine.count) contexts")),
                item(.base, tr("Cercado · base", "Paddock · base"), agents(here.count { $0.bayId == nil }))]
            + mine.map { a in
                item(.bay(a.id), a.name, a.state == .ativo ? agents(here.count { $0.bayId == a.id }) : a.state.label)
            }
    }

    /// The tab shown: a paddock without bay is `.base`; nothing saved, or a saved bay that is gone, is `.todos`.
    /// `bays`: the paddock's own.
    static func selection(stored: ContextTab?, bays: [Bay]) -> ContextTab {
        if bays.isEmpty { return .base }
        switch stored {
        case .bay(let id): return bays.contains { $0.id == id } ? .bay(id) : .todos
        case .base: return .base
        case .todos, nil: return .todos
        }
    }

    static func key(_ paddock: UUID) -> String { "collie.contextTab.\(paddock.uuidString)" }
}

/// What a tab puts on the canvas. Frames stay one map per node (`CanvasState.frames`): a tab only changes `shown`.
enum CanvasScope {
    /// `.base`: the paddock's terminals outside any bay and the canvas panels without a bay owner
    /// (`SidebarModel.contextOf`); `.bay(a)`: that bay's; `.todos`: all of the paddock. Docked panels are in the
    /// dock on every tab, never on a tab's canvas. The Pasto (`paddock == nil`) has no bay: today's canvas.
    static func shownIds(tab: ContextTab, paddock: UUID?, terminals: [TerminalRecord], panels: [Panel]) -> Set<UUID> {
        let ts = visibleTerminals(terminals, paddock: paddock).filter { tab.holds($0.bayId) }.map(\.id)
        let ps = visiblePanels(panels, paddock: paddock)
            .filter { $0.placement == .canvas && tab.holds(SidebarModel.contextOf(panel: $0, terminals: terminals)) }.map(\.id)
        return Set(ts + ps)
    }
}

/// Where "＋ Novo agente" creates the terminal: the bay of a bay tab; the base on `.todos` and `.base`.
enum NewAgentTarget {
    static func bay(for tab: ContextTab) -> UUID? {
        if case .bay(let id) = tab { id } else { nil }
    }
}

/// The tab chosen per paddock (UserDefaults, `ContextTabs.key`) and each tab's own view (offset, zoom; memory only).
/// The canvas reads `tab(…)` in its sync, so a pick re-syncs it; `enter` swaps the view when the scope shown changes.
@MainActor @Observable final class TabViewport {
    struct View: Equatable { var offset: CGPoint; var zoom: CGFloat }
    struct Scope: Hashable { var paddock: UUID?; var tab: ContextTab }

    @ObservationIgnored private let defaults: UserDefaults
    /// Picks of this run (observed); the defaults hold them across launches.
    private var picked: [UUID: ContextTab] = [:]
    @ObservationIgnored private var views: [Scope: View] = [:]
    @ObservationIgnored private(set) var entered: Scope?
    /// w2-4: told of every pick (a tab change disarms the bay's discard, `BayActions.armed`).
    @ObservationIgnored var onPick: (() -> Void)?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func stored(_ paddock: UUID?) -> ContextTab? {
        guard let p = paddock else { return nil }
        return picked[p] ?? defaults.string(forKey: ContextTabs.key(p)).flatMap(ContextTab.init(string:))
    }

    func pick(_ tab: ContextTab, paddock: UUID?) {
        guard let p = paddock else { return }
        onPick?()
        picked[p] = tab
        defaults.set(tab.string, forKey: ContextTabs.key(p))
    }

    /// The current tab of `paddock` (read again whenever the paddock or `client.bays` change).
    func tab(paddock: Paddock?, bays: [Bay]) -> ContextTab {
        ContextTabs.selection(stored: stored(paddock?.id), bays: ContextTabs.bays(bays, of: paddock))
    }

    /// w2-7: the node `id` (a terminal, or a panel by its opener's bay, `SidebarModel.contextOf`) is focused: its
    /// tab is picked, shown and entered, so the centering that follows lands on a shown frame. Nothing for a node of a
    /// paddock without bays (no tabs) or not found.
    func reveal(_ id: UUID, client: DaemonClient, canvas: CanvasState, viewport: CGSize) {
        let bayId: UUID?, pid: UUID?
        if let t = client.terminals.first(where: { $0.id == id }) { bayId = t.bayId; pid = t.paddockId }
        else if let p = client.panels.first(where: { $0.id == id }) {
            bayId = SidebarModel.contextOf(panel: p, terminals: client.terminals); pid = p.paddockId
        } else { return }
        guard let pid, let p = client.paddocks.first(where: { $0.id == pid }) else { return }
        let mine = ContextTabs.bays(client.bays, of: p)
        guard !mine.isEmpty else { return }
        let tab: ContextTab = bayId.flatMap { a in mine.contains { $0.id == a } ? .bay(a) : nil } ?? .base
        pick(tab, paddock: pid)
        canvas.shown = CanvasScope.shownIds(tab: tab, paddock: pid, terminals: client.terminals, panels: client.panels)
        enter(.init(paddock: pid, tab: tab), canvas: canvas, viewport: viewport)
    }

    /// The canvas now shows `scope` (`canvas.shown` already set to it): the outgoing scope keeps its view; the incoming
    /// one gets its own back, or, on a first visit to a bay tab, the fit of its content. The first scope (launch,
    /// the view read from layout.json) and frames are never touched.
    func enter(_ scope: Scope, canvas: CanvasState, viewport: CGSize) {
        guard scope != entered else { return }
        defer { entered = scope }
        guard let previous = entered else { return }
        views[previous] = View(offset: canvas.offset, zoom: canvas.zoom)
        // w2-7: Todos' boards (shift, rects) are gone outside Todos before the fit, not after (`syncBoards` runs later)
        if scope.tab != .todos { canvas.displayShift = [:]; canvas.boardRects = [] }
        if let v = views[scope] { canvas.offset = v.offset; canvas.zoom = v.zoom }
        else if case .bay = scope.tab { canvas.fitAll(viewport: viewport) }
    }
}
