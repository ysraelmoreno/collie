import SwiftUI
import AppKit
import CollieCanvas
import CollieClient
import CollieCore
import CollieTheme

/// The single sidebar (240 pt; collapsed 56 pt, ⌘\): "Novo agente", the paddock list by name with its state in
/// words, the current paddock expanded (header, ⋯ menu, agent tree with each agent's panels), and `footer` at the foot
/// (`SidebarFooter` unless one is passed). Rows come from `SidebarModel`.
struct Sidebar: View {
    let ctx: ShellContext
    @Binding var collapsed: Bool
    var footer: AnyView? = nil
    /// Shepherds whose workers are hidden. Local: a relaunch expands everything again.
    @State private var folded: Set<UUID> = []
    @State private var showLots = false
    @State private var showFactory = false
    /// Non-nil: the "Nova baia" sheet is open for that paddock.
    @State private var newBayIn: Paddock?
    /// `admin.bay.list` of the current paddock (which worktrees are missing); reloaded as its bays change.
    @State private var bayInfos: [BayInfo] = []

    static var width: CGFloat { 240 }
    static var collapsedWidth: CGFloat { 56 }

    init(ctx: ShellContext, collapsed: Binding<Bool>, footer: AnyView? = nil) {
        self.ctx = ctx; _collapsed = collapsed; self.footer = footer
    }

    var body: some View {
        let client = ctx.client
        let pending = AgentTree.pending(accessCards: client.accessCards, leashRequests: client.leashRequests, appCards: client.appCards)
        let rows = SidebarModel.paddockRows(paddocks: client.paddocks, terminals: client.terminals, badges: client.badges,
                                            pending: pending, current: client.currentPaddock, panels: client.panels)
        VStack(alignment: .leading, spacing: CollieSpace.ml) {
            toggle
            if collapsed { collapsedList(rows) } else { expanded(rows, pending: pending) }
            footer ?? AnyView(SidebarFooter(ctx: ctx, collapsed: collapsed))
        }
        .collieDensity(.compact)
        .padding(collapsed ? CollieSpace.m : CollieSpace.l)
        .padding(.top, CanvasChrome<EmptyView>.lightsInset)   // below the traffic lights (hidden title bar)
        .frame(width: collapsed ? Self.collapsedWidth : Self.width, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.collieSidebar)
        .overlay(alignment: .trailing) { Rectangle().fill(CollieRole.border).frame(width: CollieStroke.hairline) }
    }

    /// ⌘\ lives on this visible button, so the shortcut works wherever the sidebar is mounted.
    private var toggle: some View {
        HStack {
            if !collapsed { Spacer(minLength: 0) }
            CollieIconButton(symbol: "sidebar.left",
                             label: collapsed ? tr("Mostrar a lateral", "Show sidebar") : tr("Recolher a lateral", "Collapse sidebar"),
                             help: collapsed ? tr("Mostrar a lateral (⌘\\)", "Show sidebar (⌘\\)") : tr("Recolher a lateral (⌘\\)", "Collapse sidebar (⌘\\)")) {
                collapsed.toggle()
            }
            .keyboardShortcut("\\", modifiers: .command)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: expanded

    private func expanded(_ rows: [SidebarModel.PaddockRow], pending: [UUID: Int]) -> some View {
        VStack(alignment: .leading, spacing: CollieSpace.ml) {
            newAgent
            HStack {
                Text(tr("Cercados", "Paddocks").uppercased()).collieText(.overline).foregroundStyle(CollieRole.muted).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if ctx.paddocks.busy { ProgressView() }
                CollieIconButton(.new, label: tr("Novo cercado…", "New paddock…"), help: tr("Novo cercado…", "New paddock…")) {
                    ctx.paddocks.newPaddock()
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: CollieSpace.xxs) {
                    ForEach(rows) { r in
                        if r.isCurrent { current(r, pending: pending) } else { paddockRow(r) }
                    }
                }
            }
        }
    }

    private var newAgent: some View {
        Menu {
            Button(tr("Terminal simples", "Plain terminal"), action: ctx.newTerminal)
            Button(tr("Painel…", "Panel…"), action: ctx.openPanel)
            Button(tr("A partir de rebanho…", "From a herd…")) { ctx.openHerds(nil) }
        } label: {
            HStack(spacing: CollieSpace.s) {
                Image(systemName: CollieIcon.new.symbol).accessibilityHidden(true)
                Text(tr("Novo agente", "New agent"))
            }
            .frame(maxWidth: .infinity)
        }
        .menuStyle(.button).buttonStyle(CollieButtonStyle(.primary)).menuIndicator(.hidden)
        .collieDensity(.regular)
        .accessibilityLabel(tr("Novo agente", "New agent"))
    }

    private func select(_ id: UUID?) { ctx.paddocks.select(id) }
    private func paddock(_ id: UUID?) -> Paddock? { id.flatMap { id in ctx.client.paddocks.first { $0.id == id } } }

    /// One paddock: dot + name + state in words; a click moves to it.
    private func paddockRow(_ r: SidebarModel.PaddockRow) -> some View {
        Button { select(r.id) } label: {
            HStack(spacing: CollieSpace.m) {
                StateDot(status: r.activity.dot)
                Text(r.name).collieText(.body).foregroundStyle(CollieRole.text).lineLimit(1)
                Spacer(minLength: CollieSpace.xs)
                if r.needs > 0 {
                    CollieChip(r.status, tier: .attention)
                } else {
                    Text(r.status).collieText(.footnote).foregroundStyle(CollieRole.muted).lineLimit(1)
                }
            }
        }
        .collieRowButton()
        .help("\(r.name) · \(r.status)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(r.name), \(r.status)")
        .accessibilityAddTraits(.isButton)
        .contextMenu { if let p = paddock(r.id) { PaddockMenu(paddock: p, actions: ctx.paddocks) } }
    }

    /// The current paddock: header (name, branch in mono, ⋯) and its tree.
    private func current(_ r: SidebarModel.PaddockRow, pending: [UUID: Int]) -> some View {
        let client = ctx.client
        let tree = SidebarModel.tree(terminals: client.terminals, connections: client.connections, badges: client.badges,
                                     pending: pending, panels: client.panels, paddock: r.id, collapsed: folded)
        let order = tree.map(\.id)   // the rows as shown: what a ⇧-click ranges over
        return VStack(alignment: .leading, spacing: CollieSpace.xxs) {
            HStack(alignment: .top, spacing: CollieSpace.s) {
                StateDot(status: r.activity.dot).padding(.top, CollieSpace.xs)
                VStack(alignment: .leading, spacing: 0) {
                    Text(r.name).collieText(.itemTitle).foregroundStyle(CollieRole.text).lineLimit(1)
                    if let b = r.branch {
                        Text(b).collieText(.caption).foregroundStyle(CollieRole.muted).lineLimit(1).truncationMode(.middle).help(b)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(r.name), \(r.status)")
                .accessibilityAddTraits([.isSelected, .isHeader])
                Spacer(minLength: 0)
                if let p = paddock(r.id) { paddockMenu(p) }
            }
            .padding(.horizontal, CollieSpace.m).padding(.vertical, CollieSpace.s)
            ForEach(tree) { row in treeRow(row, order: order) }
            if let p = paddock(r.id), !p.isFolder { bays(p, pending: pending) }
        }
        .padding(.bottom, CollieSpace.xs)
        .background(CollieRole.raised.opacity(CollieOpacity.outline), in: .rect(cornerRadius: CollieRadius.row))
    }

    /// `indent`: extra levels (a bay's tree sits one deeper than its header).
    @ViewBuilder private func treeRow(_ row: SidebarModel.TreeRow, order: [UUID], indent: Int = 0) -> some View {
        switch row.kind {
        case .agent(let a): agentRow(a, role: row.role, order: order, indent: indent)
        case .panel(let p): panelRow(p, depth: row.depth + indent, order: order)
        }
    }

    /// The "Bays" section under the paddock's tree: the label with its ＋, then one group per bay (icon, name, ⋯,
    /// branch in mono with the state chip, its tree indented), or the empty state with its action.
    private func bays(_ p: Paddock, pending: [UUID: Int]) -> some View {
        let client = ctx.client
        let groups = SidebarModel.bayGroups(bays: client.bays, terminals: client.terminals, connections: client.connections,
                                              badges: client.badges, pending: pending, panels: client.panels, paddock: p,
                                              collapsed: folded, selected: NewAgentTarget.bay(for: ctx.tabs.tab(paddock: p, bays: client.bays)),
                                              infos: bayInfos)
        return VStack(alignment: .leading, spacing: CollieSpace.xxs) {
            HStack {
                Text(tr("Baias", "Bays").uppercased()).collieText(.overline).foregroundStyle(CollieRole.muted).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                CollieIconButton(.new, label: tr("Nova baia…", "New bay…"), help: tr("Nova baia…", "New bay…")) { newBayIn = p }
            }
            .padding(.horizontal, CollieSpace.m).padding(.top, CollieSpace.s)
            if groups.isEmpty {
                CollieEmptyState(CollieNoun.bay.none) {
                    CollieButton(tr("Nova baia…", "New bay…"), icon: .new) { newBayIn = p }
                        .help(tr("Uma baia é para outro contexto de trabalho (uma feature, um bug).",
                                 "A bay is for another work context (a feature, a bug)."))
                }
            }
            ForEach(groups) { g in bayGroup(g, paddock: p.id) }
        }
        .task(id: groups.map(\.id)) { bayInfos = (try? await client.bayInfo(paddock: p.id)) ?? [] }
        .sheet(item: $newBayIn) { p in if let a = ctx.bay { NewBaySheet(actions: a, paddock: p) { newBayIn = nil } } }
    }

    private func bayGroup(_ g: SidebarModel.BayGroup, paddock: UUID) -> some View {
        let order = g.agents.map(\.id)
        let chipText = g.missing ? tr("sem worktree", "worktree missing") : g.contained ? BayInfo.containedLabel : g.state.label
        return VStack(alignment: .leading, spacing: CollieSpace.xxs) {
            HStack(alignment: .top, spacing: CollieSpace.s) {
                Button { ctx.tabs.pick(.bay(g.id), paddock: paddock) } label: {
                    HStack(alignment: .top, spacing: CollieSpace.s) {
                        Image(systemName: "square.stack.3d.up").collieText(.micro).foregroundStyle(CollieRole.muted)
                            .padding(.top, CollieSpace.xxs).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: CollieSpace.xxs) {
                            Text(g.name).collieText(.bodyStrong).foregroundStyle(CollieRole.text).lineLimit(1)
                            HStack(spacing: CollieSpace.xs) {
                                Text(g.branch).collieText(.caption).foregroundStyle(CollieRole.muted).lineLimit(1).truncationMode(.middle)
                                CollieChip(chipText, tier: g.chip.sidebarTier)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .collieRowButton(selected: g.isSelected)
                .help("\(g.name) · \(g.branch) · \(chipText) · \(g.activity.text)")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tr("Baia \(g.name), \(chipText), \(g.activity.text)", "Bay \(g.name), \(chipText), \(g.activity.text)"))
                .accessibilityAddTraits(g.isSelected ? [.isButton, .isSelected] : .isButton)
                if let acts = ctx.bay, let a = ctx.client.bays.first(where: { $0.id == g.id }) { BayMenu(bay: a, actions: acts) }
            }
            .padding(.trailing, CollieSpace.m)
            ForEach(g.agents) { row in treeRow(row, order: order, indent: 1) }
        }
    }

    /// Today's paddock menu plus Lotes… and Fábrica… (both moved out of the always-open sections).
    private func paddockMenu(_ p: Paddock) -> some View {
        Menu {
            PaddockMenu(paddock: p, actions: ctx.paddocks)
            Divider()
            Button(tr("Lotes…", "Lots…")) { showLots = true }
            Button(tr("Fábrica…", "Factory…")) { showFactory = true }
        } label: { Image(systemName: CollieIcon.more.symbol) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(tr("Menu do cercado", "Paddock menu")).accessibilityLabel(tr("Menu do cercado", "Paddock menu"))
            .popover(isPresented: $showFactory, arrowEdge: .trailing) { FactoryControls(paddock: p, actions: ctx.paddocks).padding(CollieSpace.l).frame(width: 280) }
            .sheet(isPresented: $showLots) { LotsSheet(client: ctx.client) { showLots = false } }
    }

    /// An agent: caret (a Shepherd with workers), dot, name, state in words, pending count, "Pastor" tag.
    /// A click focuses it on the canvas, a double click opens its edit sheet.
    private func agentRow(_ r: AgentTree.Row, role: String?, order: [UUID], indent: Int = 0) -> some View {
        let status = NodeStatus(badge: r.status, exitCode: nil)
        let state = status.text ?? tr("parado", "idle")
        let selected = ctx.canvas.selection.contains(r.id)
        let fold = r.isCollapsed ? tr("Expandir \(r.name)", "Expand \(r.name)") : tr("Recolher \(r.name)", "Collapse \(r.name)")
        return HStack(spacing: CollieSpace.xs) {
            if r.isParent {
                Button { folded.formSymmetricDifference([r.id]) } label: {
                    Image(systemName: r.isCollapsed ? "chevron.right" : "chevron.down").collieText(.micro)
                        .foregroundStyle(CollieRole.muted).frame(width: 14, height: 22).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(fold)
                .accessibilityLabel(fold)
            } else {
                Color.clear.frame(width: 14, height: 22)
            }
            Button { click(r.id, order: order) } label: {
                HStack(spacing: CollieSpace.s) {
                    StateDot(status: status)
                    Text(r.name).collieText(r.depth == 0 ? .bodyStrong : .body).foregroundStyle(CollieRole.text).lineLimit(1)
                    if let role { CollieChip(role, tier: .accent) }
                    Spacer(minLength: 0)
                    if r.pending > 0 {
                        CollieChip("\(r.pending)", tier: .attention, help: CollieNoun.request.number(r.pending))
                    }
                    if status == .attention {
                        CollieChip(state, tier: .attention)
                    } else {
                        Text(state).collieText(.footnote).foregroundStyle(CollieRole.muted).lineLimit(1)
                    }
                }
            }
            .collieRowButton(padded: false)
            .simultaneousGesture(TapGesture(count: 2).onEnded { ctx.edit(r.id) })
            .help([r.name, r.summonedByName.map { tr("convocado por \($0)", "summoned by \($0)") }, state].compactMap { $0 }.joined(separator: " · "))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([r.name, role, state, r.pending > 0 ? CollieNoun.request.number(r.pending) : nil]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        }
        .padding(.vertical, CollieSpace.xxs).padding(.trailing, CollieSpace.m)
        .padding(.leading, CollieSpace.xs + CGFloat(r.depth + indent) * CollieSpace.l)
        .background(selected ? CollieRole.accent.opacity(CollieOpacity.tint) : .clear, in: .rect(cornerRadius: CollieRadius.row))
        .overlay { RightClickCatcher { e, v in rightClick(r.id, e, v) } }
    }

    /// A panel, under the agent that opened it: icon + name. A click selects its dock tab or centers it on the canvas.
    private func panelRow(_ p: Panel, depth: Int, order: [UUID]) -> some View {
        let selected = ctx.canvas.selection.contains(p.id)
        let place = p.placement == .canvas ? "canvas" : "dock"
        return Button {
            if NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
                NotificationCenter.default.post(name: .collieFocusPanel, object: p.id)
            }
            click(p.id, order: order)
        } label: {
            HStack(spacing: CollieSpace.s) {
                Image(systemName: p.placement == .canvas ? "rectangle.on.rectangle" : "sidebar.right")
                    .collieText(.micro).foregroundStyle(CollieRole.muted).frame(width: 14).accessibilityHidden(true)
                Text(p.name).collieText(.small).foregroundStyle(CollieRole.textSecondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, CollieSpace.xxs)
            .padding(.leading, CollieSpace.xxl + CollieSpace.xxs + CGFloat(depth) * CollieSpace.l).padding(.trailing, CollieSpace.m)
        }
        .collieRowButton(selected: selected, padded: false)
        .help("\(p.name) · \(place)")
        .accessibilityLabel(tr("\(p.name), painel", "\(p.name), panel"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay { RightClickCatcher { e, v in rightClick(p.id, e, v) } }
    }

    /// ⌘-click flips the item in the selection, ⇧-click selects the rows from the anchor to it; a plain click selects it
    /// and centers it on the canvas.
    private func click(_ id: UUID, order: [UUID]) {
        let m = NSEvent.modifierFlags, canvas = ctx.canvas
        if m.contains(.command) { canvas.selectionState = Selecting.toggle(canvas.selectionState, id) }
        else if m.contains(.shift) { canvas.selectionState = Selecting.range(canvas.selectionState, to: id, in: order) }
        else { ctx.focus(id) }
    }

    /// As in the Finder: outside the selection the right-click moves it to the row; the menu acts on the whole selection.
    private func rightClick(_ id: UUID, _ e: NSEvent, _ view: NSView) {
        let canvas = ctx.canvas
        canvas.selectionState = Selecting.contextClick(canvas.selectionState, id)
        if let m = NodeBatch.menu(ids: canvas.selection, client: ctx.client, canvas: canvas, edit: ctx.edit) {
            NSMenu.popUpContextMenu(m, with: e, for: view)
        }
    }

    // MARK: collapsed

    /// Two letters per paddock in a square (the current one filled), the request count on it, the name in the help.
    private func collapsedList(_ rows: [SidebarModel.PaddockRow]) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: CollieSpace.m) {
                ForEach(rows) { r in
                    Button { select(r.id) } label: {
                        Text(SidebarModel.initials(r.name)).collieText(.bodyStrong)
                            .foregroundStyle(r.isCurrent ? CollieRole.onAccent : CollieRole.textSecondary)
                            .frame(width: 38, height: 38)
                            .background(r.isCurrent ? CollieRole.accent : CollieRole.raised, in: .rect(cornerRadius: CollieRadius.field))
                            .overlay(alignment: .topTrailing) {
                                if r.needs > 0 {
                                    CollieChip("\(r.needs)", tier: .attention, help: CollieNoun.request.number(r.needs))
                                        .background(CollieRole.background, in: .rect(cornerRadius: CollieRadius.chip))
                                        .offset(x: CollieSpace.xs, y: -CollieSpace.xs)
                                }
                            }
                    }
                    .collieRowButton(padded: false)
                    .help("\(r.name) · \(r.status)")
                    .accessibilityLabel("\(r.name), \(r.status)")
                    .accessibilityAddTraits(r.isCurrent ? [.isButton, .isSelected] : .isButton)
                    .contextMenu { if let p = paddock(r.id) { PaddockMenu(paddock: p, actions: ctx.paddocks) } }
                }
                CollieIconButton(.new, label: tr("Novo cercado…", "New paddock…"), help: tr("Novo cercado…", "New paddock…")) {
                    ctx.paddocks.newPaddock()
                }
            }
            .padding(.vertical, CollieSpace.xs)   // room for the count that overhangs the square
            .frame(maxWidth: .infinity)
        }
    }
}

/// A state mark: a shape per state plus the color the node title bar uses (decorative: the row says it in words).
/// Waiting for you pulses, unless Reduzir movimento is on.
private struct StateDot: View {
    let status: NodeStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        let pulses = status == .attention && !reduceMotion
        Image(systemName: symbol).collieText(.micro).imageScale(.small).foregroundStyle(tier.color)
            .opacity(pulses && dim ? CollieOpacity.disabled : 1)
            .animation(pulses ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : nil, value: dim)
            .onAppear { dim = true }
            .accessibilityHidden(true)
    }
    private var symbol: String {
        switch status { case .idle: "circle"; case .working: "circle.fill"; case .attention: "exclamationmark.circle.fill"; case .stopped: "xmark.circle.fill" }
    }
    private var tier: CollieTier {
        switch status { case .idle: .neutral; case .working: .info; case .attention: .attention; case .stopped: .danger }
    }
}

/// The ⋯ menu's Lotes… (and ⌘K's): the lots, in a sheet.
struct LotsSheet: View {
    let client: DaemonClient
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: CollieSpace.l) {
            ScrollView { LotsSection(client: client) }
            HStack { Spacer(); Button(tr("Fechar", "Close"), action: close).buttonStyle(CollieButtonStyle(.secondary)).keyboardShortcut(.cancelAction) }
        }
        .padding(CollieSpace.xl).frame(width: 380, height: 420)
    }
}

/// Fábrica: one sentence on what it does, the switch, the daemon's refusal word for word, the doctor's lines while on.
/// The ⋯ menu's Fábrica… popover and ⌘K's Fábrica… sheet.
struct FactoryControls: View {
    let paddock: Paddock
    let actions: PaddockActions

    var body: some View {
        let p = paddock
        let s = FactorySwitch.make(p, busy: actions.busy, refusal: actions.factoryRefusal[p.id], note: actions.factoryNote[p.id])
        VStack(alignment: .leading, spacing: CollieSpace.m) {
            Toggle(tr("Fábrica", "Factory"), isOn: Binding(get: { s.isOn }, set: { actions.setFactory(p, $0) }))
                .toggleStyle(.switch).disabled(!s.enabled).help(s.label)
            Text(tr("Laços com auto-land integram o trabalho sozinhos: gate, revisão e CI limpos, depois merge local, nunca push.",
                    "Loops with auto-land land their own work: clean gate, review and CI, then a local merge, never a push."))
                .collieText(.small).foregroundStyle(CollieRole.textSecondary).fixedSize(horizontal: false, vertical: true)
            if let r = s.refusal { CollieBanner(.danger, r) }
            ForEach(s.note, id: \.self) { Text($0).collieText(.caption).foregroundStyle(CollieRole.textSecondary).lineLimit(1) }
        }
        .task(id: p.factory ? p.id : nil) { if p.factory { await actions.loadFactoryNote(p) } }
    }
}

private extension ChipKind {
    var sidebarTier: CollieTier {
        switch self {
        case .ok: .accent
        case .info: .info
        case .warn: .attention
        case .danger: .danger
        case .muted: .neutral
        }
    }
}
