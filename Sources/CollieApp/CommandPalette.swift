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

    var body: some View {
        let query = ask.bar.text
        let matches = ask.active ? [] : Self.filter(commands, query)
        VStack(spacing: 0) {
            TextField(tr("Comando", "Command"), text: Binding(get: { ask.bar.text }, set: { ask.edit($0) }),
                      prompt: Text(tr("Comando, ou @ para pedir ao Collie…", "Command, or @ to ask Collie…")), axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.plain).font(.collieUI(16)).foregroundStyle(Color.collieText)
                .padding(16)
                .focused($focused)
                // asking, the arrows move the caret in the multi-line request
                .onKeyPress(.upArrow) { if ask.active { return .ignored }; selected = max(selected - 1, 0); return .handled }
                .onKeyPress(.downArrow) { if ask.active { return .ignored }; selected = min(selected + 1, max(matches.count - 1, 0)); return .handled }
                .onSubmit {
                    if ask.active { ask.submit() } else if matches.indices.contains(selected) { pick(matches[selected]) }
                }
                .onExitCommand { if ask.active { ask.escape() } else { pick(nil) } }
            Rectangle().fill(Color.collieBorder).frame(height: 1)
            if ask.active { AskView(model: ask) } else { list(matches) }
        }
        .frame(width: 560)
        .background(Color.collieSurface)
        .onChange(of: query) { selected = 0 }
        .onAppear {
            if case .typing = ask.bar.phase { ask.edit("") }   // a command typed last time is not kept
            ask.open = true
            focused = true
        }
        .onDisappear { ask.open = false }
    }

    private func list(_ matches: [PaletteCommand]) -> some View {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if matches.isEmpty {
                            Text(tr("Nenhum comando", "No commands")).font(.collieUI(13)).foregroundStyle(Color.collieMuted).padding(12)
                        }
                        ForEach(Array(matches.enumerated()), id: \.element.id) { i, c in
                            Button { pick(c) } label: {
                                Text(c.title).font(.collieUI(14)).foregroundStyle(Color.collieText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(i == selected ? Color.collieRaised : .clear, in: .rect(cornerRadius: 8))
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain).id(c.id)
                            .accessibilityAddTraits(i == selected ? .isSelected : [])
                        }
                    }
                    .padding(8)
                }
                .onChange(of: selected) { _, i in if matches.indices.contains(i) { proxy.scrollTo(matches[i].id) } }
            }
            .frame(height: 320)
    }
}

/// L6: the palette's way to what left the screen (the context panel's sections, the rail's icons, the status bar). Each
/// entry reaches what already exists; `ContentView` says what (the switch over every case is exhaustive).
enum PaletteEntry: String, CaseIterable {
    case herds, lots, factory, fabs, memory, loops, work, tour, diagnostics

    var title: String {
        switch self {
        case .herds: tr("Rebanhos…", "Herds…")
        case .lots: tr("Lotes…", "Lots…")
        case .factory: tr("Fábrica…", "Factory…")
        case .fabs: tr("Fábrica de software…", "Software factory…")
        case .memory: tr("Memória", "Memory")
        case .loops: tr("Laços…", "Loops…")
        case .work: tr("Trabalho", "Work")
        case .tour: tr("Tour das funções", "Feature tour")
        case .diagnostics: tr("Diagnóstico", "Diagnostics")
        }
    }

    /// One command per entry in `entries`, running `action(entry)`.
    static func commands(_ entries: [PaletteEntry] = allCases, action: (PaletteEntry) -> () -> Void) -> [PaletteCommand] {
        entries.map { PaletteCommand(id: "entry.\($0.rawValue)", title: $0.title, run: action($0)) }
    }
}
