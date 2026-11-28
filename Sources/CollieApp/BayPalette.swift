import Foundation
import CollieClient
import CollieCore

/// w2-6: the "espera você" of a context (base or bay). One source for the tab's dot (`ContextTabs.waiting`), the Todos
/// board's, the sidebar group's chip and the bay bar. Pure.
enum BayNeeds {
    /// Open requests (`AgentTree.pending`) of the terminals in `bay` (nil: the base), plus one per terminal in
    /// `.attention` with no request counted. `terminals`: the paddock's own (the base is "no bay" of that paddock).
    static func count(bay: UUID?, terminals: [TerminalRecord], badges: [UUID: StatusBadge], pending: [UUID: Int]) -> Int {
        terminals.filter { $0.bayId == bay }.reduce(0) { n, t in
            let p = pending[t.id] ?? 0
            return n + (p > 0 ? p : badges[t.id] == .attention ? 1 : 0)
        }
    }

    /// Something there waits: a request or an attention, or the bay itself waits for its owner (`needsOwner`).
    static func waiting(bay: Bay?, terminals: [TerminalRecord], badges: [UUID: StatusBadge], pending: [UUID: Int]) -> Bool {
        count(bay: bay?.id, terminals: terminals, badges: badges, pending: pending) > 0 || bay?.card.needsOwner == true
    }

    /// The tabs with the dot: each context that waits, and `.todos` when any does. `bays`: the paddock's
    /// (`ContextTabs.bays`); `terminals`: the paddock's.
    static func waitingTabs(bays: [Bay], terminals: [TerminalRecord], badges: [UUID: StatusBadge], pending: [UUID: Int]) -> Set<ContextTab> {
        var out = Set<ContextTab>()
        if waiting(bay: nil, terminals: terminals, badges: badges, pending: pending) { out.insert(.base) }
        for a in bays where waiting(bay: a, terminals: terminals, badges: badges, pending: pending) { out.insert(.bay(a.id)) }
        if !out.isEmpty { out.insert(.todos) }
        return out
    }

    /// The tab the terminal is in: its bay's, or the base (no `bayId`, an old record, or a bay that is gone).
    static func context(of terminal: TerminalRecord, bays: [Bay]) -> ContextTab {
        guard let id = terminal.bayId, bays.contains(where: { $0.id == id }) else { return .base }
        return .bay(id)
    }

    /// The "Precisa de você" card's context: "· baia x" / "· cercado base"; nil while the terminal's paddock has no
    /// bay (nothing to tell apart).
    static func label(of terminal: TerminalRecord, bays: [Bay]) -> String? {
        let mine = bays.filter { $0.paddockId == terminal.paddockId }
        guard terminal.paddockId != nil, !mine.isEmpty else { return nil }
        if case .bay(let id) = context(of: terminal, bays: mine), let a = mine.first(where: { $0.id == id }) {
            return tr("· baia \(a.name)", "· bay \(a.name)")
        }
        return tr("· cercado base", "· paddock base")
    }
}

/// w2-6: ⌘K's bay commands for the current paddock. Pure: the actions are injected (as `PaletteEntry.commands`).
enum BayPalette {
    /// One "Ir para a baia x" per bay of `paddock`, "Ir para Todos" and "Ir para o cercado base" when there is one,
    /// "Nova baia…" in any git paddock; nothing in the Pasto (`paddock == nil`) nor a folder. `selected`: the bay of the
    /// tab shown, whose enabled `BayAction`s (`perform`) join; a disabled one (land, PR) never enters the palette.
    static func commands(bays: [Bay], paddock: Paddock?, select: @escaping (ContextTab) -> Void, newBay: @escaping () -> Void,
                         selected: Bay? = nil, perform: @escaping (BayAction, Bay) -> Void = { _, _ in }) -> [PaletteCommand] {
        guard let p = paddock, !p.isFolder else { return [] }
        let mine = ContextTabs.bays(bays, of: p)
        var out = mine.map { a in
            PaletteCommand(id: "bay.\(a.id.uuidString)", title: tr("Ir para a baia \(a.name)", "Go to bay \(a.name)"),
                           run: { select(.bay(a.id)) })
        }
        if !mine.isEmpty {
            out += [PaletteCommand(id: "bay.todos", title: tr("Ir para Todos", "Go to All"), run: { select(.todos) }),
                    PaletteCommand(id: "bay.base", title: tr("Ir para o cercado base", "Go to the paddock base"), run: { select(.base) })]
        }
        out.append(PaletteCommand(id: "bay.new", title: tr("Nova baia…", "New bay…"), run: newBay))
        if let a = selected, mine.contains(where: { $0.id == a.id }) {
            out += BayBar.order.filter { $0.enabled(state: a.state) }.map { act in
                PaletteCommand(id: "\(act.id).\(a.id.uuidString)", title: "\(act.title) · \(a.name)", run: { perform(act, a) })
            }
        }
        return out
    }
}
