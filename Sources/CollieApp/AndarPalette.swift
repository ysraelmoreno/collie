import Foundation
import CollieClient
import CollieCore

/// w2-6: the "espera você" of a context (base or andar). One source for the tab's dot (`ContextTabs.waiting`), the Todos
/// board's, the sidebar group's chip and the andar bar. Pure.
enum AndarNeeds {
    /// Open requests (`AgentTree.pending`) of the terminals in `andar` (nil: the base), plus one per terminal in
    /// `.attention` with no request counted. `terminals`: the paddock's own (the base is "no andar" of that paddock).
    static func count(andar: UUID?, terminals: [TerminalRecord], badges: [UUID: StatusBadge], pending: [UUID: Int]) -> Int {
        terminals.filter { $0.andarId == andar }.reduce(0) { n, t in
            let p = pending[t.id] ?? 0
            return n + (p > 0 ? p : badges[t.id] == .attention ? 1 : 0)
        }
    }

    /// Something there waits: a request or an attention, or the andar itself waits for its owner (`needsOwner`).
    static func waiting(andar: Andar?, terminals: [TerminalRecord], badges: [UUID: StatusBadge], pending: [UUID: Int]) -> Bool {
        count(andar: andar?.id, terminals: terminals, badges: badges, pending: pending) > 0 || andar?.state.needsOwner == true
    }

    /// The tabs with the dot: each context that waits, and `.todos` when any does. `andares`: the paddock's
    /// (`ContextTabs.andares`); `terminals`: the paddock's.
    static func waitingTabs(andares: [Andar], terminals: [TerminalRecord], badges: [UUID: StatusBadge], pending: [UUID: Int]) -> Set<ContextTab> {
        var out = Set<ContextTab>()
        if waiting(andar: nil, terminals: terminals, badges: badges, pending: pending) { out.insert(.base) }
        for a in andares where waiting(andar: a, terminals: terminals, badges: badges, pending: pending) { out.insert(.andar(a.id)) }
        if !out.isEmpty { out.insert(.todos) }
        return out
    }

    /// The tab the terminal is in: its andar's, or the base (no `andarId`, an old record, or an andar that is gone).
    static func context(of terminal: TerminalRecord, andares: [Andar]) -> ContextTab {
        guard let id = terminal.andarId, andares.contains(where: { $0.id == id }) else { return .base }
        return .andar(id)
    }

    /// The "Precisa de você" card's context: "· andar x" / "· cercado base"; nil while the terminal's paddock has no
    /// andar (nothing to tell apart).
    static func label(of terminal: TerminalRecord, andares: [Andar]) -> String? {
        let mine = andares.filter { $0.paddockId == terminal.paddockId }
        guard terminal.paddockId != nil, !mine.isEmpty else { return nil }
        if case .andar(let id) = context(of: terminal, andares: mine), let a = mine.first(where: { $0.id == id }) {
            return tr("· andar \(a.name)", "· andar \(a.name)")
        }
        return tr("· cercado base", "· paddock base")
    }
}

/// w2-6: ⌘K's andar commands for the current paddock. Pure: the actions are injected (as `PaletteEntry.commands`).
enum AndarPalette {
    /// One "Ir para o andar x" per andar of `paddock`, "Ir para Todos" and "Ir para o cercado base" when there is one,
    /// "Novo andar…" in any git paddock; nothing in the Pasto (`paddock == nil`) nor a folder. `selected`: the andar of the
    /// tab shown, whose enabled `AndarAction`s (`perform`) join; a disabled one (land, PR) never enters the palette.
    static func commands(andares: [Andar], paddock: Paddock?, select: @escaping (ContextTab) -> Void, newAndar: @escaping () -> Void,
                         selected: Andar? = nil, perform: @escaping (AndarAction, Andar) -> Void = { _, _ in }) -> [PaletteCommand] {
        guard let p = paddock, !p.isFolder else { return [] }
        let mine = ContextTabs.andares(andares, of: p)
        var out = mine.map { a in
            PaletteCommand(id: "andar.\(a.id.uuidString)", title: tr("Ir para o andar \(a.name)", "Go to andar \(a.name)"),
                           run: { select(.andar(a.id)) })
        }
        if !mine.isEmpty {
            out += [PaletteCommand(id: "andar.todos", title: tr("Ir para Todos", "Go to All"), run: { select(.todos) }),
                    PaletteCommand(id: "andar.base", title: tr("Ir para o cercado base", "Go to the paddock base"), run: { select(.base) })]
        }
        out.append(PaletteCommand(id: "andar.new", title: tr("Novo andar…", "New andar…"), run: newAndar))
        if let a = selected, mine.contains(where: { $0.id == a.id }) {
            out += AndarBar.order.filter { $0.enabled(state: a.state) }.map { act in
                PaletteCommand(id: "\(act.id).\(a.id.uuidString)", title: "\(act.title) · \(a.name)", run: { perform(act, a) })
            }
        }
        return out
    }
}
