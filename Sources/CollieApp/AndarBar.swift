import SwiftUI
import CollieClient
import CollieCore
import CollieTheme

/// w2-4: what the user can do to an andar. The one source of the andar bar, the sidebar's ⋯, the Todos board header
/// and ⌘K. Only `andar.new` / `andar.drop` exist in the daemon: landing is wave 4, so `land` and `openPR` show but never run.
enum AndarAction: String, CaseIterable, Identifiable {
    case newAgent, land, openPR, discard

    var id: String { "andar.\(rawValue)" }

    var title: String {
        switch self {
        case .newAgent: tr("Novo agente neste andar", "New agent in this andar")
        case .land: tr("Aterrissar…", "Land…")
        case .openPR: tr("Abrir PR", "Open PR")
        case .discard: tr("Descartar andar", "Discard andar")
        }
    }

    /// Why `land` / `openPR` are off. One text: wave 4 changes the rule here, in one place.
    static var nextWave: String { tr("chega na próxima onda", "arrives in the next wave") }

    func enabled(state: Andar.State) -> Bool {
        switch self {
        case .land, .openPR: false   // ponytail: wave 4 (landing) turns these on per state
        case .newAgent, .discard: state != .descartado
        }
    }

    func hint(state: Andar.State) -> String? {
        switch self {
        case .land, .openPR: Self.nextWave
        case .newAgent, .discard: nil
        }
    }

    var destructive: Bool { self == .discard }
}

/// The bar under the context tabs (the prototype's `.abar`). Pure.
enum AndarBar {
    struct Bar: Equatable {
        var name: String
        /// The full branch (mono, the `help` shows it whole); nil on `.todos`.
        var branch: String?
        var state: Andar.State?
        /// The state's chip (w2-2's `Andar.State.chip`); nil outside an andar tab.
        var chip: ChipKind?
        var facts: [String] = []
        var actions: [AndarAction] = []
        var waiting = false
        /// `.todos` / `.base`: the prototype's line of what that tab is.
        var tip: String?
    }

    /// The prototype's order (`andarBtns`): land, PR, a new agent, discard.
    static let order: [AndarAction] = [.land, .openPR, .newAgent, .discard]

    static func model(andar: Andar, info: AndarInfo?, terminals: [TerminalRecord], badges: [UUID: StatusBadge],
                      pending: [UUID: Int]) -> Bar {
        let mine = terminals.filter { $0.andarId == andar.id }
        var facts: [String] = []
        if let c = info?.commits { facts.append(c == 1 ? tr("1 commit à frente", "1 commit ahead") : tr("\(c) commits à frente", "\(c) commits ahead")) }
        facts.append(mine.count == 1 ? tr("1 agente", "1 agent") : tr("\(mine.count) agentes", "\(mine.count) agents"))
        if info?.missing == true { facts.append(tr("worktree ausente", "worktree missing")) }
        if let w = andar.card.warning { facts.append(w) }   // l4-16: a final andar's repair warning, on its bar
        return Bar(name: andar.name, branch: andar.branch, state: andar.state, chip: andar.card.chip, facts: facts, actions: order,
                   waiting: AndarNeeds.waiting(andar: andar, terminals: mine, badges: badges, pending: pending))
    }

    /// The bar of `.todos` and `.base`: a title and the prototype's tip, never an andar action. nil for an andar tab.
    static func model(tab: ContextTab, paddock: Paddock) -> Bar? {
        switch tab {
        case .todos:
            Bar(name: tr("Todos os contextos", "All contexts"),
                tip: tr("Cada quadro é o canvas do andar. Para ficar só em um, abra a aba dele.",
                        "Each board is an andar's canvas. To stay in one, open its tab."))
        case .base:
            Bar(name: tr("Cercado · base", "Paddock · base"), branch: paddock.branch,
                tip: tr("Pastor e laço do cercado. Os andares ficam nas outras abas.",
                        "The paddock's Pastor and loop. The andares are in the other tabs."))
        case .andar: nil
        }
    }
}

/// The `.abar` under the tabs: the andar shown, its chip, facts and buttons; on Todos / base, the title and the tip.
struct AndarBarView: View {
    let ctx: ShellContext
    let actions: AndarActions
    @State private var info: [AndarInfo] = []
    @State private var notice: String?

    var body: some View {
        let client = ctx.client
        let p = client.paddocks.first { $0.id == client.currentPaddock }
        let tab = ctx.tabs.tab(paddock: p, andares: client.andares)
        if let p, !ContextTabs.andares(client.andares, of: p).isEmpty, ctx.canvas.fullscreen == nil {
            HStack(spacing: 10) {
                if case .andar(let id) = tab, let a = client.andares.first(where: { $0.id == id }) {
                    let pending = AgentTree.pending(accessCards: client.accessCards, leashRequests: client.leashRequests, appCards: client.appCards)
                    bar(AndarBar.model(andar: a, info: info.first { $0.name == a.name }, terminals: client.terminals,
                                       badges: client.badges, pending: pending), andar: a)
                } else if let b = AndarBar.model(tab: tab, paddock: p) {
                    bar(b, andar: nil)
                }
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(Color.collieSurface.opacity(0.92), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.collieBorder))
            .task(id: p.id) { info = (try? await client.andarInfo(paddock: p.id)) ?? [] }
            .onChange(of: client.andares) { _, all in actions.sync(all) }
            .onChange(of: tab) { notice = nil }
        }
    }

    @ViewBuilder private func bar(_ b: AndarBar.Bar, andar: Andar?) -> some View {
        Image(systemName: andar == nil ? (b.branch == nil ? "map" : "arrow.triangle.branch") : "square.stack.3d.up")
            .font(.system(size: 12)).foregroundStyle(Color.collieSecondary).accessibilityHidden(true)
        Text(b.name).font(.collieUI(14, .semibold)).lineLimit(1)
        if let chip = b.chip, let s = b.state {
            Text(s.label).font(.collieUI(10, .medium)).foregroundStyle(chip.color).lineLimit(1)
                .padding(.horizontal, 5).padding(.vertical, 1).overlay(Capsule().strokeBorder(chip.color.opacity(0.5)))
        }
        if b.waiting { Circle().fill(Color.collieAttention).frame(width: 7, height: 7).help(tr("espera você", "waiting for you")) }
        if let br = b.branch {
            Text(br).font(.collieMono(11)).foregroundStyle(Color.collieMuted).lineLimit(1).truncationMode(.middle).help(br)
        }
        ForEach(b.facts, id: \.self) { Text($0).font(.collieUI(12)).foregroundStyle(Color.collieMuted).lineLimit(1) }
        if let tip = b.tip { Text(tip).font(.collieUI(12)).foregroundStyle(Color.collieMuted).lineLimit(1) }
        Spacer(minLength: 0)
        if let n = notice { Text(n).font(.collieUI(11)).foregroundStyle(Color.collieAttention).lineLimit(1) }
        if let a = andar {
            ForEach(b.actions) { act in
                let armed = act == .discard && actions.armed == a.id
                Button(armed ? tr("Confirmar descarte", "Confirm discard") : act.title, role: act.destructive ? .destructive : nil) {
                    notice = actions.perform(act, on: a)
                }
                .controlSize(.small).disabled(!act.enabled(state: a.state)).help(act.hint(state: a.state) ?? act.title)
            }
        }
    }
}
