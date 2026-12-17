import SwiftUI
import CollieClient
import CollieCore
import CollieProtocol
import CollieTheme

/// The tone of a small state chip (the prototype's `.chip.*`): its color only; the chip always says the state in words.
enum ChipKind: Equatable { case ok, info, warn, danger, muted }

extension Bay.State {
    var chip: ChipKind {
        switch self {
        case .ativo: .ok
        case .verificando, .aguardandoPR: .info
        case .pronto: .warn
        case .bloqueado: .danger
        case .aterrissado, .descartado: .muted
        }
    }
    /// The owner is the next step (land it, unblock it): the "espera você" dot.
    var needsOwner: Bool { self == .pronto || self == .bloqueado }

    /// l4-16: the card of a bay in this state with `blocked` (`Bay.blockedReason`). A final bay (`aterrissado`,
    /// `descartado`) carrying one has a repair warning (l4-15): it shows as a block, needing its owner, with the reason.
    func card(blocked: BayBlock?) -> BayCard {
        if let blocked, self == .aterrissado || self == .descartado { return BayCard(chip: .danger, needsOwner: true, warning: blocked.message) }
        return BayCard(chip: chip, needsOwner: needsOwner, warning: nil)
    }
}

/// l4-16: how a bay's card looks: its chip, the "espera você" dot, and a final bay's repair warning.
struct BayCard: Equatable {
    var chip: ChipKind, needsOwner: Bool, warning: String?
}

extension Bay {
    var card: BayCard { state.card(blocked: blockedReason) }
}

/// l4-18: the look of a gone bay's landing warning (not a bay, no state): it always waits for its owner; a kept
/// marker (the next start may still reset the base) is a danger, a repair already ended (undone, left) a warn.
extension BayOrphanWarning {
    // ponytail: the style only; a Quadro row and a dismiss button when the app lists these (today: snapshot + event)
    var card: BayCard { BayCard(chip: markerKept ? .danger : .warn, needsOwner: true, warning: message) }
}

extension ChipKind {
    var color: Color {
        switch self {
        case .ok: .collieAccent
        case .info: .collieSecondary
        case .warn: .collieAttention
        case .danger: .collieDanger
        case .muted: .collieMuted
        }
    }

    var tier: CollieTier {
        switch self {
        case .ok: .accent
        case .info: .info
        case .warn: .attention
        case .danger: .danger
        case .muted: .neutral
        }
    }
}

/// The "Nova baia" sheet's state: a free name, its slug (the daemon's rule, `LaneWorktree.validate(bay:)`), and why
/// it cannot be created yet. `taken`: the names of the repository's bays (one worktree folder per name).
struct NewBayForm: Equatable {
    var name = ""
    var taken: Set<String> = []

    /// Lowercase, accents folded, every run of other characters one `-`, none at the ends. Not cut at 40: a longer
    /// name is an error, not a silently different one.
    var slug: String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        var out = ""
        for u in folded.unicodeScalars {
            if ("a"..."z").contains(u) || ("0"..."9").contains(u) { out.unicodeScalars.append(u) }
            else if !out.isEmpty, !out.hasSuffix("-") { out.append("-") }
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    var error: String? {
        let s = slug
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return tr("Dê um nome à baia.", "Name the bay.") }
        if s.isEmpty { return tr("Use letras ou números no nome.", "Use letters or digits in the name.") }
        if s.count > 40 { return tr("Nome longo demais: até 40 caracteres.", "Name too long: up to 40 characters.") }
        if taken.contains(s) { return tr("Já existe uma baia \"\(s)\" neste repositório.", "This repository already has a bay \"\(s)\".") }
        if s.range(of: "^[a-z0-9][a-z0-9-]{0,39}$", options: .regularExpression) == nil {
            return tr("Nome de baia inválido.", "Invalid bay name.")
        }
        return nil
    }
    var canSubmit: Bool { error == nil }

    static var explanation: String { tr(
        "Uma baia é uma segunda worktree dentro deste cercado, para um contexto de trabalho que dura (uma feature, um bug): o agente comum usa a worktree do cercado, o field é a worktree curta de um terminal.",
        "A bay is a second worktree inside this paddock, for work that lasts (a feature, a bug): a plain agent uses the paddock's worktree, a field is one terminal's short worktree.") }
}

/// The "Nova baia" sheet: name, the slug it becomes, the three ways to work side by side, Criar.
struct NewBaySheet: View {
    let actions: BayActions
    let paddock: Paddock
    let close: () -> Void
    @State private var form: NewBayForm
    @State private var running = false

    init(actions: BayActions, paddock: Paddock, close: @escaping () -> Void) {
        self.actions = actions; self.paddock = paddock; self.close = close
        let client = actions.client
        let repo = Set(client.paddocks.filter { $0.repoRoot == paddock.repoRoot }.map(\.id))
        _form = State(initialValue: NewBayForm(taken: Set(client.bays.filter { repo.contains($0.paddockId) }.map(\.name))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CollieSpace.ml) {
            Text(tr("Nova baia", "New bay")).collieText(.sheetTitle).accessibilityAddTraits(.isHeader)
            Text(NewBayForm.explanation).collieText(.small).foregroundStyle(CollieRole.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: CollieSpace.m) {
                column(tr("Agente comum", "Plain agent"), tr("Mesma worktree do cercado. Coisa rápida.", "The paddock's worktree. Quick things."))
                column("Field", tr("Worktree curta de um terminal. Trabalho interno.", "One terminal's short worktree. Internal work."))
                column(tr("Baia", "Bay"), tr("Worktree longa, com laço e landing próprios.", "A long worktree, its own loop and landing."), here: true)
            }
            TextField(tr("Nome", "Name"), text: $form.name, prompt: Text(tr("ex.: relatorio-mensal", "e.g. monthly-report")))
                .textFieldStyle(.roundedBorder).onSubmit(submit)
            if !form.slug.isEmpty {
                Text("collie/bay/\(form.slug)").collieText(.caption).foregroundStyle(CollieRole.muted).lineLimit(1)
            }
            if !form.name.isEmpty, let e = form.error {
                Text(e).collieText(.small).foregroundStyle(CollieTier.danger.color).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: CollieSpace.m) {
                if running { ProgressView().collieDensity(.compact) }
                Spacer()
                Button(tr("Cancelar", "Cancel"), action: close).keyboardShortcut(.cancelAction).buttonStyle(CollieButtonStyle(.secondary))
                Button(tr("Criar baia", "Create bay"), action: submit).keyboardShortcut(.defaultAction)
                    .disabled(!form.canSubmit || running).buttonStyle(CollieButtonStyle(.primary))
            }
        }
        .padding(CollieSpace.xxl).frame(width: 440)
    }

    private func column(_ title: String, _ text: String, here: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: CollieSpace.xs) {
            Text(title).fontWeight(.semibold).collieText(.small).foregroundStyle(here ? CollieRole.accent : CollieRole.text)
            Text(text).collieText(.footnote).foregroundStyle(CollieRole.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(CollieSpace.m).frame(maxWidth: .infinity, alignment: .topLeading)
        .overlay(RoundedRectangle(cornerRadius: CollieRadius.row)
            .strokeBorder(here ? CollieRole.accent : CollieRole.border, lineWidth: CollieStroke.hairline))
    }

    private func submit() {
        guard form.canSubmit, !running else { return }
        running = true
        let task = actions.create(form, paddock: paddock)
        Task {
            await task?.value
            running = false
            close()   // a refusal is the alert (`actions.message`)
        }
    }
}

/// w2-4: the bay actions (`BayAction`), shared by the bar, the sidebar's ⋯ and ⌘K; mirrors `PaddockActions`.
/// The daemon calls are injectable ops (tests swap them). Discard takes two clicks on the same bay, no timer:
/// the first arms it (`armed`); a tab change, another action, another bay or the bay leaving the mirror disarm it.
@MainActor @Observable final class BayActions {
    let client: DaemonClient
    let tabs: TabViewport
    /// Alert text (daemon errors, the discard's result).
    var message: String?
    /// w2-7: the alert shows on the message alone (no bay left in the paddock, fullscreen: still shown; it hangs on
    /// `CanvasChrome`, which always draws); dismissing it clears the message.
    var alertShown: Bool {
        get { message != nil }
        set { if !newValue { message = nil } }
    }
    /// The bay whose discard waits for its second click.
    private(set) var armed: UUID?
    @ObservationIgnored var createOp: @MainActor (_ paddock: UUID, _ name: String) async throws -> Bay
    /// The patches kept (`wip`, `patch` of `bay.drop`).
    @ObservationIgnored var dropOp: @MainActor (_ paddock: UUID, _ name: String) async throws -> [String]
    /// Opens the new-terminal sheet aimed at this bay (w2-3's `NewAgentTarget` reads the tab picked first).
    @ObservationIgnored var spawnOp: @MainActor (Bay) -> Void = { _ in }
    /// The last daemon call, so a caller (a test) can await it.
    @ObservationIgnored private(set) var last: Task<Void, Never>?

    static var armedNotice: String {
        tr("Clique de novo para descartar. Um patch das mudanças fica guardado.", "Click again to discard. A patch of the changes is kept.")
    }

    init(client: DaemonClient, tabs: TabViewport) {
        self.client = client; self.tabs = tabs
        createOp = { [client] p, n in try await client.newBay(paddock: p, name: n) }
        dropOp = { [client] p, n in try await client.dropBay(paddock: p, name: n) }
        tabs.onPick = { [weak self] in self?.armed = nil }
    }

    /// Creates the bay; once the daemon answers, its tab is picked (a first visit fits the canvas to it,
    /// `TabViewport.enter`). A refusal is `message`: no bay is made up.
    @discardableResult
    func create(_ form: NewBayForm, paddock: Paddock) -> Task<Void, Never>? {
        guard form.canSubmit else { return nil }
        armed = nil
        let name = form.slug
        let t = Task { [self] in
            do { let a = try await createOp(paddock.id, name); tabs.pick(.bay(a.id), paddock: paddock.id) }
            catch { message = Self.text(error) }
        }
        last = t
        return t
    }

    /// Runs `action` on `bay`; returns the notice to show (the first click of a discard). A disabled action (land,
    /// PR in this wave) does nothing, even clicked by force.
    @discardableResult
    func perform(_ action: BayAction, on bay: Bay) -> String? {
        if action != .discard || armed != bay.id { armed = nil }
        guard action.enabled(state: bay.state) else { return nil }
        switch action {
        case .land, .openPR: return nil
        case .newAgent:
            tabs.pick(.bay(bay.id), paddock: bay.paddockId)
            spawnOp(bay)
            return nil
        case .discard:
            guard armed == bay.id else { armed = bay.id; return Self.armedNotice }
            armed = nil
            last = Task { [self] in
                do {
                    let kept = try await dropOp(bay.paddockId, bay.name)
                    message = kept.isEmpty
                        ? tr("Baia \(bay.name) descartada. Nada a guardar.", "Bay \(bay.name) discarded. Nothing to keep.")
                        : tr("Baia \(bay.name) descartada. Patch guardado em \(kept.joined(separator: ", ")).",
                             "Bay \(bay.name) discarded. Patch kept at \(kept.joined(separator: ", ")).")
                    tabs.pick(.todos, paddock: bay.paddockId)
                } catch { message = Self.text(error) }
            }
            return nil
        }
    }

    /// The mirror changed: an armed bay that is gone is disarmed.
    func sync(_ bays: [Bay]) {
        if let a = armed, !bays.contains(where: { $0.id == a }) { armed = nil }
    }

    private static func text(_ e: Error) -> String { (e as? ProtocolError)?.message ?? e.localizedDescription }
}

/// The bay's ⋯ in the sidebar: the same `BayAction`s as the bar (land and PR shown off, with why).
struct BayMenu: View {
    let bay: Bay
    let actions: BayActions

    var body: some View {
        Menu {
            ForEach(BayBar.order) { act in
                let armed = act == .discard && actions.armed == bay.id
                Button(armed ? tr("Confirmar descarte", "Confirm discard") : act.title, role: act.destructive ? .destructive : nil) {
                    if let n = actions.perform(act, on: bay) { actions.message = n }   // the menu closes: the notice goes to the alert
                }
                .disabled(!act.enabled(state: bay.state)).help(act.hint(state: bay.state) ?? act.title)
            }
        } label: { Image(systemName: CollieIcon.more.symbol) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(tr("Menu da baia", "Bay menu")).accessibilityLabel(tr("Menu da baia \(bay.name)", "\(bay.name) bay menu"))
    }
}
