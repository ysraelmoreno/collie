import SwiftUI
import CollieClient
import CollieCore
import CollieTheme

/// w2-4: what the user can do to a bay. The one source of the bay bar, the sidebar's ⋯, the Todos board header
/// and ⌘K. Only `bay.new` / `bay.drop` exist in the daemon: landing is wave 4, so `land` and `openPR` show but never run.
enum BayAction: String, CaseIterable, Identifiable {
    case newAgent, land, openPR, discard

    var id: String { "bay.\(rawValue)" }

    var title: String {
        switch self {
        case .newAgent: tr("Novo agente nesta baia", "New agent in this bay")
        case .land: tr("Aterrissar…", "Land…")
        case .openPR: tr("Abrir PR", "Open PR")
        case .discard: tr("Descartar baia", "Discard bay")
        }
    }

    /// Why `land` / `openPR` are off. One text: wave 4 changes the rule here, in one place.
    static var nextWave: String { tr("chega na próxima onda", "arrives in the next wave") }

    func enabled(state: Bay.State) -> Bool {
        switch self {
        case .land, .openPR: false   // ponytail: wave 4 (landing) turns these on per state
        case .newAgent, .discard: state != .descartado
        }
    }

    func hint(state: Bay.State) -> String? {
        switch self {
        case .land, .openPR: Self.nextWave
        case .newAgent, .discard: nil
        }
    }

    var destructive: Bool { self == .discard }
}

/// The bar under the context tabs (the prototype's `.abar`). Pure.
enum BayBar {
    struct Bar: Equatable {
        var name: String
        /// The full branch (mono, the `help` shows it whole); nil on `.todos`.
        var branch: String?
        var state: Bay.State?
        /// bl-4: the chip's text in place of the state's label ("já está na base"); nil: the state's.
        var label: String?
        /// The state's chip (w2-2's `Bay.State.chip`); nil outside a bay tab.
        var chip: ChipKind?
        var facts: [String] = []
        var actions: [BayAction] = []
        var waiting = false
        /// bl-2: why `land` is off, from the daemon (`BayInfo.landBlock`): `short` under the button, `help` its tooltip.
        var landReason: String?
        var landHelp: String?
        /// `.todos` / `.base`: the prototype's line of what that tab is.
        var tip: String?
    }

    /// The prototype's order (`bayBtns`): land, PR, a new agent, discard.
    static let order: [BayAction] = [.land, .openPR, .newAgent, .discard]

    static func model(bay: Bay, info: BayInfo?, terminals: [TerminalRecord], badges: [UUID: StatusBadge],
                      pending: [UUID: Int]) -> Bar {
        let mine = terminals.filter { $0.bayId == bay.id }
        var facts: [String] = []
        if let c = info?.commits { facts.append(c == 1 ? tr("1 commit à frente", "1 commit ahead") : tr("\(c) commits à frente", "\(c) commits ahead")) }
        facts.append(mine.count == 1 ? tr("1 agente", "1 agent") : tr("\(mine.count) agentes", "\(mine.count) agents"))
        if info?.missing == true { facts.append(tr("worktree ausente", "worktree missing")) }
        if let w = bay.card.warning { facts.append(w) }   // l4-16: a final bay's repair warning, on its bar
        // bl-4: already in the base: no land, the discard (with its own confirmation) is the way out
        let contained = info?.contained == true
        if contained { facts.append(BayInfo.containedHint) }
        return Bar(name: bay.name, branch: bay.branch, state: bay.state, label: contained ? BayInfo.containedLabel : nil,
                   chip: contained ? .ok : bay.card.chip, facts: facts, actions: contained ? order.filter { $0 != .land } : order,
                   waiting: BayNeeds.waiting(bay: bay, terminals: mine, badges: badges, pending: pending),
                   landReason: info?.landBlock?.short, landHelp: info?.landBlock?.message)
    }

    /// The bar of `.todos` and `.base`: a title and the prototype's tip, never a bay action. nil for a bay tab.
    static func model(tab: ContextTab, paddock: Paddock) -> Bar? {
        switch tab {
        case .todos:
            Bar(name: tr("Todos os contextos", "All contexts"),
                tip: tr("Cada quadro é o canvas da baia. Para ficar só em um, abra a aba dele.",
                        "Each board is a bay's canvas. To stay in one, open its tab."))
        case .base:
            Bar(name: tr("Cercado · base", "Paddock · base"), branch: paddock.branch,
                tip: tr("Pastor e laço do cercado. As baias ficam nas outras abas.",
                        "The paddock's Pastor and loop. The bays are in the other tabs."))
        case .bay: nil
        }
    }
}

/// The `.abar` under the tabs: the bay shown, its chip, facts and buttons; on Todos / base, the title and the tip.
struct BayBarView: View {
    let ctx: ShellContext
    let actions: BayActions
    @State private var info: [BayInfo] = []
    @State private var notice: String?

    var body: some View {
        let client = ctx.client
        let p = client.paddocks.first { $0.id == client.currentPaddock }
        let tab = ctx.tabs.tab(paddock: p, bays: client.bays)
        if let p, !ContextTabs.bays(client.bays, of: p).isEmpty, ctx.canvas.fullscreen == nil {
            HStack(spacing: 10) {
                if case .bay(let id) = tab, let a = client.bays.first(where: { $0.id == id }) {
                    let pending = AgentTree.pending(accessCards: client.accessCards, leashRequests: client.leashRequests, appCards: client.appCards)
                    bar(BayBar.model(bay: a, info: info.first { $0.name == a.name }, terminals: client.terminals,
                                       badges: client.badges, pending: pending), bay: a)
                } else if let b = BayBar.model(tab: tab, paddock: p) {
                    bar(b, bay: nil)
                }
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(Color.collieSurface.opacity(0.92), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.collieBorder))
            .task(id: p.id) { info = (try? await client.bayInfo(paddock: p.id)) ?? [] }
            .onChange(of: client.bays) { _, all in actions.sync(all) }
            .onChange(of: tab) { notice = nil }
        }
    }

    @ViewBuilder private func bar(_ b: BayBar.Bar, bay: Bay?) -> some View {
        Image(systemName: bay == nil ? (b.branch == nil ? "map" : "arrow.triangle.branch") : "square.stack.3d.up")
            .font(.system(size: 12)).foregroundStyle(Color.collieSecondary).accessibilityHidden(true)
        Text(b.name).font(.collieUI(14, .semibold)).lineLimit(1)
        if let chip = b.chip, let s = b.state {
            Text(b.label ?? s.label).font(.collieUI(10, .medium)).foregroundStyle(chip.color).lineLimit(1)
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
        if let a = bay {
            ForEach(b.actions) { act in
                let armed = act == .discard && actions.armed == a.id
                // bl-2: the land's reason from the daemon, short under the button and whole in its help
                let reason = act == .land ? b.landReason : nil
                VStack(spacing: 0) {
                    Button(armed ? tr("Confirmar descarte", "Confirm discard") : act.title, role: act.destructive ? .destructive : nil) {
                        notice = actions.perform(act, on: a)
                    }
                    .controlSize(.small).disabled(!act.enabled(state: a.state))
                    .help((act == .land ? b.landHelp : nil) ?? act.hint(state: a.state) ?? act.title)
                    if let reason {
                        Text(reason).font(.collieUI(9)).foregroundStyle(Color.collieMuted).lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: 220)
                    }
                }
            }
        }
    }
}
