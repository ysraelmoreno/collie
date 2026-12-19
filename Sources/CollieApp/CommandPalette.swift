import SwiftUI
import CollieTheme
import CollieCore

struct PaletteCommand: Identifiable {
    let id: String
    let title: String
    let run: () -> Void
}

/// ⌘K / ⌘P sheet: a field over the filtered commands; ↑/↓ choose, ↩ runs, Esc closes. `pick` gets the chosen command;
/// the caller runs it once the sheet is gone (a sheet presented while this one closes would be dropped). Text that
/// starts with `@` is a request to Collie: `AskView` takes the list's place and ↩ / Esc go to `ask`.
struct CommandPalette: View {
    let commands: [PaletteCommand]
    let ask: AskModel
    let pick: (PaletteCommand?) -> Void
    @State private var selected = 0
    @FocusState private var focused: Bool

    static func filter(_ commands: [PaletteCommand], _ query: String) -> [PaletteCommand] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? commands : commands.filter { $0.title.localizedStandardContains(q) }
    }

    static func grouped(_ commands: [PaletteCommand]) -> [PaletteCommand] {
        PaletteCommand.Group.allCases.flatMap { g in commands.filter { $0.group == g } }
    }

    var body: some View {
        let query = ask.bar.text
        let matches = ask.active ? [] : Self.grouped(Self.filter(commands, query))
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: CollieSpace.m) {
                Image(systemName: CollieIcon.search.symbol).foregroundStyle(CollieRole.muted).accessibilityHidden(true)
                TextField(tr("Comando", "Command"), text: Binding(get: { ask.bar.text }, set: { ask.edit($0) }),
                          prompt: Text(tr("Comando, ou @ para pedir ao Collie…", "Command, or @ to ask Collie…")), axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.plain).font(CollieTextStyle.title.font.weight(.regular)).foregroundStyle(CollieRole.text)
                    .focused($focused)
                    // asking, the arrows move the caret in the multi-line request
                    .onKeyPress(.upArrow) { if ask.active { return .ignored }; selected = max(selected - 1, 0); return .handled }
                    .onKeyPress(.downArrow) { if ask.active { return .ignored }; selected = min(selected + 1, max(matches.count - 1, 0)); return .handled }
                    .onSubmit {
                        if ask.active { ask.submit() } else if matches.indices.contains(selected) { pick(matches[selected]) }
                    }
                    .onExitCommand { if ask.active { ask.escape() } else { pick(nil) } }
                CollieChip("esc", help: tr("Fechar", "Close"))
            }
            .padding(CollieSpace.xl)
            Rectangle().fill(CollieRole.border).frame(height: CollieStroke.hairline)
            if ask.active { AskView(model: ask) } else { list(matches) }
        }
        .frame(width: 560)
        .background(CollieRole.surface)
        .onChange(of: query) { selected = 0 }
        .onAppear {
            if case .typing = ask.bar.phase { ask.edit("") }   // a command typed last time is not kept
            ask.open = true
            focused = true
        }
        .onDisappear { ask.open = false }
    }

    private func list(_ matches: [PaletteCommand]) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: CollieSpace.l) {
                        if matches.isEmpty {
                            CollieEmptyState(symbol: CollieIcon.search.symbol, tr("Nenhum comando", "No commands"))
                        }
                        ForEach(PaletteCommand.Group.allCases, id: \.self) { g in
                            let rows = Array(matches.enumerated()).filter { $0.element.group == g }
                            if !rows.isEmpty {
                                CollieSection(g.title) {
                                    LazyVStack(spacing: CollieSpace.xxs) {
                                        ForEach(rows, id: \.element.id) { i, c in row(c, selected: i == selected) }
                                    }
                                }
                            }
                        }
                    }
                    .padding(CollieSpace.m)
                }
                .onChange(of: selected) { _, i in if matches.indices.contains(i) { proxy.scrollTo(matches[i].id) } }
            }
            .frame(height: 320)
            Rectangle().fill(CollieRole.border).frame(height: CollieStroke.hairline)
            HStack(spacing: CollieSpace.m) {
                Text(tr("↑↓ escolher · ↩ abrir", "↑↓ choose · ↩ open"))
                Spacer(minLength: 0)
                Text(tr("@ pedir ao Collie", "@ ask Collie"))
            }
            .collieText(.mono).foregroundStyle(CollieRole.muted)
            .padding(.horizontal, CollieSpace.l).padding(.vertical, CollieSpace.m)
        }
    }

    private func row(_ c: PaletteCommand, selected: Bool) -> some View {
        let tint = c.danger ? CollieTier.danger.color : CollieRole.text
        return Button { pick(c) } label: {
            HStack(spacing: CollieSpace.m) {
                Image(systemName: c.symbol).foregroundStyle(c.danger ? tint : CollieRole.muted).frame(width: CollieSpace.xl)
                    .accessibilityHidden(true)
                Text(c.title).collieText(.body).foregroundStyle(tint).lineLimit(1)
                Spacer(minLength: 0)
                if let k = c.shortcut { CollieChip(k, help: tr("Atalho", "Shortcut")) }
                if selected { Text("↩").collieText(.mono).foregroundStyle(CollieRole.muted).accessibilityHidden(true) }
            }
        }
        .collieRowButton(selected: selected)
        .id(c.id)
    }
}

extension PaletteCommand {
    enum Group: CaseIterable {
        case actions, goTo

        var title: String {
            switch self {
            case .actions: tr("Ações", "Actions")
            case .goTo: tr("Ir para", "Go to")
            }
        }
    }

    private var head: String { String(id.prefix { $0 != "." }) }
    private var rest: String { String(id.drop { $0 != "." }.dropFirst()) }
    private var restIsUUID: Bool { UUID(uuidString: rest) != nil }
    private var bayAction: BayAction? { head == "bay" ? BayAction(rawValue: String(rest.prefix { $0 != "." })) : nil }

    var group: Group {
        switch head {
        case "entry", "usage", "settings": .goTo
        case "paddock": rest == "pasture" || restIsUUID ? .goTo : .actions
        case "bay": rest == "todos" || rest == "base" || restIsUUID ? .goTo : .actions
        default: .actions
        }
    }

    var danger: Bool { id == "paddock.delete" || bayAction == .discard }

    var shortcut: String? { id == "settings" ? "⌘," : nil }

    var symbol: String {
        if head == "entry", let e = PaletteEntry(rawValue: rest) { return e.symbol }
        if let a = bayAction {
            switch a {
            case .newAgent: return CollieIcon.new.symbol
            case .land: return "arrow.triangle.merge"
            case .openPR: return CollieIcon.openExternally.symbol
            case .discard: return CollieIcon.delete.symbol
            }
        }
        switch id {
        case "terminal": return "terminal"
        case "panel": return "rectangle.on.rectangle"
        case "herd.save": return "square.and.arrow.down"
        case "paddock.new", "bay.new": return CollieIcon.new.symbol
        case "paddock.pasture": return "square.grid.2x2"
        case "paddock.status": return CollieIcon.info.symbol
        case "paddock.land": return "arrow.triangle.merge"
        case "paddock.delete": return CollieIcon.delete.symbol
        case "bay.todos", "bay.base": return "square.stack"
        case "fit": return "viewfinder"
        case "usage": return "chart.bar"
        case "settings": return CollieIcon.settings.symbol
        default: break
        }
        if head == "paddock", restIsUUID { return "arrow.triangle.branch" }
        if head == "bay", restIsUUID { return "square.stack" }
        return "command"
    }
}

/// L6: the palette's way to what left the screen (the context panel's sections, the rail's icons, the status bar). Each
/// entry reaches what already exists; `ContentView` says what (the switch over every case is exhaustive).
enum PaletteEntry: String, CaseIterable {
    case herds, lots, factory, fabs, memory, loops, work, tour, whatsNew, diagnostics

    var title: String {
        switch self {
        case .herds: tr("Rebanhos…", "Herds…")
        case .lots: tr("Lotes…", "Lots…")
        case .factory: tr("Auto-land do cercado…", "Paddock auto-land…")
        case .fabs: tr("Fábrica de software…", "Software factory…")
        case .memory: tr("Memória", "Memory")
        case .loops: tr("Laços…", "Loops…")
        case .work: tr("Trabalho", "Work")
        case .tour: tr("Tour das funções", "Feature tour")
        case .whatsNew: tr("Novidades do Collie", "What's new in Collie")
        case .diagnostics: tr("Diagnóstico", "Diagnostics")
        }
    }

    var symbol: String {
        switch self {
        case .herds: "square.stack.3d.up"
        case .lots: "shippingbox"
        case .factory: "gearshape.2"
        case .fabs: "hammer"
        case .memory: "brain"
        case .loops: "repeat"
        case .work: "checklist"
        case .tour: "sparkles"
        case .whatsNew: "gift"
        case .diagnostics: "waveform.path.ecg"
        }
    }

    /// One command per entry in `entries`, running `action(entry)`.
    static func commands(_ entries: [PaletteEntry] = allCases, action: (PaletteEntry) -> () -> Void) -> [PaletteCommand] {
        entries.map { PaletteCommand(id: "entry.\($0.rawValue)", title: $0.title, run: action($0)) }
    }
}
