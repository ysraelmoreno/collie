import SwiftUI
import CollieClient
import CollieCore
import CollieProtocol
import CollieTheme

/// "Precisa de você": every request waiting for the user, one per card, with the terminal that asked. Same source as
/// the cards inside the terminals (the client), so answering in one place clears the other.
enum NeedsYou {
    struct Item: Equatable, Identifiable {
        /// The terminal that asked; nil: an app card the user raised (no node shows it).
        let terminal: UUID?
        let agent: String?
        let phrase: String
        let request: NodeRequest
        /// w2-6: "· bay x" / "· cercado base" (`BayNeeds.label`); nil while the paddock has no bay.
        var context: String? = nil
        var at: Date { request.at }
        var id: String { request.key + "|" + (terminal?.uuidString ?? "user") }
    }

    /// Oldest first. Every card the client holds, also an app card with no terminal (`by == nil`, the user's own).
    /// A card Collie refused on purpose is `.refused`: only **Dispensar**, as in the node's strip.
    static func items(accessCards: [SandboxDenial], leashRequests: [LeashRequest], appCards: [AppCard],
                      terminals: [TerminalRecord], bays: [Bay] = []) -> [Item] {
        func name(_ id: UUID) -> String { terminals.first { $0.id == id }?.name ?? "?" }
        let access = accessCards.map { c in
            Item(terminal: c.terminal, agent: name(c.terminal),
                 phrase: c.refusal != nil ? tr("teve um acesso bloqueado de propósito", "had an access blocked on purpose")
                                          : tr("quer \(AccessCopy.verb(c.op)) fora do projeto", "wants to \(AccessCopy.verb(c.op)) outside the project"),
                 request: c.refusal != nil ? .refused([c]) : .access(c))
        }
        let leash = leashRequests.map { r in
            Item(terminal: r.from, agent: name(r.from),
                 phrase: tr("quer uma coleira para \(name(r.to))", "wants a leash to \(name(r.to))"), request: .leash(r))
        }
        let apps = appCards.map { c in
            Item(terminal: c.by, agent: c.by.map(name),
                 phrase: c.kind == .confirm ? tr("app \(c.name) pede: \(AccessCopy.shown(c.call ?? ""))", "app \(c.name) asks: \(AccessCopy.shown(c.call ?? ""))")
                                            : tr("app \(c.name) pede aprovação", "app \(c.name) asks for approval"),
                 request: .app(c))
        }
        return (access + leash + apps).map { i in
            var i = i
            i.context = i.terminal.flatMap { id in terminals.first { $0.id == id } }.flatMap { BayNeeds.label(of: $0, bays: bays) }
            return i
        }.sorted { $0.at < $1.at }
    }

    /// The highest window of any provider, for "Uso n%"; nil when none has a number.
    static func topUsage(_ reports: [UsageReport]) -> Double? {
        reports.flatMap { $0.windows.compactMap(\.usedPercent) }.max()
    }
}

/// The sidebar's foot: disconnection warning (only while it lasts), "Precisa de você" with its count (only with n > 0),
/// "Tokens ⌘⇧T", "Uso" with n% and "Preferências ⌘,". Collapsed: icons with their numbers.
struct SidebarFooter: View {
    let ctx: ShellContext
    let collapsed: Bool
    @State private var needsOpen = false

    var body: some View {
        let client = ctx.client
        let items = NeedsYou.items(accessCards: client.accessCards, leashRequests: client.leashRequests,
                                   appCards: client.appCards, terminals: client.terminals, bays: client.bays)
        VStack(alignment: collapsed ? .center : .leading, spacing: CollieSpace.xxs) {
            if case .disconnected(let reason) = client.state { disconnected(reason) }
            if !items.isEmpty { needs(items) }
            tokens
            usage
            preferences
        }
        .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
        .padding(.top, CollieSpace.s)
        .overlay(alignment: .top) { Rectangle().fill(CollieRole.border).frame(height: CollieStroke.hairline) }
    }

    private func disconnected(_ reason: String) -> some View {
        HStack(spacing: CollieSpace.s) {
            Image(systemName: CollieTier.danger.symbol).collieText(.small).accessibilityHidden(true)
            if !collapsed { Text(tr("Desconectado", "Disconnected")).collieText(.small).lineLimit(1) }
        }
        .foregroundStyle(CollieTier.danger.color)
        .padding(.horizontal, collapsed ? 0 : CollieSpace.m).padding(.vertical, CollieSpace.xs)
        .help(tr("Sem contato com o daemon: \(reason). Tentando de novo.", "No contact with the daemon: \(reason). Trying again."))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tr("Desconectado: \(reason)", "Disconnected: \(reason)"))
    }

    private func needs(_ items: [NeedsYou.Item]) -> some View {
        row(help: tr("Pedidos esperando você", "Requests waiting for you"), action: { needsOpen.toggle() }) {
            Image(systemName: CollieTier.attention.symbol).collieText(.small).foregroundStyle(CollieTier.attention.color)
                .accessibilityHidden(true)
            if !collapsed {
                Text(tr("Precisa de você", "Needs you")).collieText(.small).foregroundStyle(CollieRole.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            CollieChip("\(items.count)", tier: .attention, help: CollieNoun.request.number(items.count))
        }
        .accessibilityLabel(tr("Precisa de você: \(items.count)", "Needs you: \(items.count)"))
        .popover(isPresented: $needsOpen, arrowEdge: .trailing) {
            NeedsYouList(items: items, client: ctx.client) { id in needsOpen = false; ctx.focus(id) }
        }
    }

    private var usage: some View {
        let text = NeedsYou.topUsage(ctx.usage.reports).map { "\(Int($0.rounded()))%" }
        return row(help: tr("Uso dos agentes", "Agent usage"), action: { ctx.usageOpen.wrappedValue.toggle() }) {
            Image(systemName: "gauge.with.dots.needle.33percent").collieText(.small).accessibilityHidden(true)
            if collapsed {
                if let text { Text(verbatim: text).collieText(.micro).monospacedDigit() }
            } else {
                Text(tr("Uso", "Usage")).collieText(.small).lineLimit(1)
                Spacer(minLength: 0)
                if let text { Text(verbatim: text).collieText(.mono).monospacedDigit() }
            }
        }
        .accessibilityValue(text ?? tr("sem dados", "no data"))
        .popover(isPresented: ctx.usageOpen, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 0) {
                Text(tr("Quanto da cota do plano os agentes já gastaram na janela atual; o número da lateral é o maior.",
                        "How much of the plan's quota the agents have spent in the current window; the sidebar shows the highest."))
                    .collieText(.footnote).foregroundStyle(CollieRole.muted).fixedSize(horizontal: false, vertical: true)
                    .padding([.horizontal, .top], CollieSpace.l)
                UsagePopover(client: ctx.client, feed: ctx.usage)
            }
            .frame(width: 280)
        }
    }

    /// The Tokens panel (token cost visualizer), docked in the main window.
    private var tokens: some View {
        row(help: tr("Tokens das sessões e o saldo do Collie (⌘⇧T)", "Session tokens and Collie's balance (⌘⇧T)"), action: ctx.openTokens) {
            Image(systemName: "chart.bar.xaxis").collieText(.small).accessibilityHidden(true)
            if !collapsed {
                Text(verbatim: "Tokens").collieText(.small).lineLimit(1)
                Spacer(minLength: 0)
                Text(verbatim: "⌘⇧T").collieText(.caption).foregroundStyle(CollieRole.muted)
            }
        }
    }

    private var preferences: some View {
        row(help: tr("Preferências (⌘,)", "Preferences (⌘,)"), action: ctx.openPreferences) {
            Image(systemName: CollieIcon.settings.symbol).collieText(.small).accessibilityHidden(true)
            if !collapsed {
                Text(tr("Preferências", "Preferences")).collieText(.small).lineLimit(1)
                Spacer(minLength: 0)
                Text(verbatim: "⌘,").collieText(.caption).foregroundStyle(CollieRole.muted)
            }
        }
    }

    /// One foot row: icon + words (collapsed: icon + number), the whole row clickable.
    private func row<L: View>(help: String, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            HStack(spacing: CollieSpace.s) { label() }
                .foregroundStyle(CollieRole.textSecondary)
                .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
                .padding(.horizontal, collapsed ? 0 : CollieSpace.m).padding(.vertical, CollieSpace.xs)
        }
        .collieRowButton(padded: false)
        .help(help).accessibilityLabel(help)
    }
}

/// The "Precisa de você" popover: each request with the node strip's answers and "Ver no canvas".
private struct NeedsYouList: View {
    let items: [NeedsYou.Item]
    let client: DaemonClient
    let reveal: (UUID) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CollieSpace.l) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: CollieSpace.s) {
                        HStack(alignment: .firstTextBaseline, spacing: CollieSpace.s) {
                            Group {
                                if let agent = item.agent { Text("\(Text(verbatim: agent).bold()) \(item.phrase)") }
                                else { Text(verbatim: item.phrase) }
                            }
                            .collieText(.small).foregroundStyle(CollieRole.text).lineLimit(2)
                            if let c = item.context { Text(c).collieText(.footnote).foregroundStyle(CollieRole.muted).lineLimit(1) }
                            Spacer(minLength: CollieSpace.xs)
                            if let t = item.terminal {
                                Button(tr("Ver no canvas", "Show on canvas")) { reveal(t) }
                                    .buttonStyle(CollieButtonStyle(.quiet)).collieDensity(.compact)
                            }
                        }
                        row(item.request)
                            .frame(height: AccessStrip.height)
                            .clipShape(.rect(cornerRadius: CollieRadius.row))
                            .id(item.id)
                    }
                }
            }
            .padding(CollieSpace.l)
        }
        .frame(width: 420).frame(maxHeight: 520)
    }

    /// The same rows (and answers) as the node's strip.
    @ViewBuilder private func row(_ r: NodeRequest) -> some View {
        switch r {
        case .leash(let r): LeashRequestRow(req: r, client: client, more: 0)
        case .access(let c): AccessRequestRow(card: c, client: client, more: 0)
        case .app(let c): AppRequestRow(card: c, client: client, more: 0)
        case .refused(let cs):
            RequestLayout(more: 0, pending: false) {
                Text(AccessStrip.Model(cards: cs).text)
            } actions: {
                Button(tr("Dispensar", "Dismiss")) { Task { do { try await client.denyAll(cs) } catch { Log.canvas.error("dispensar: \(error)") } } }
                    .buttonStyle(CollieButtonStyle(.quiet))
            }
        }
    }
}
