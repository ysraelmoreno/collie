import SwiftUI
import CollieClient
import CollieCore
import CollieProtocol
import CollieTheme

/// The tone of a small state chip (the prototype's `.chip.*`): its color only; the chip always says the state in words.
enum ChipKind: Equatable { case ok, info, warn, danger, muted }

extension Andar.State {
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

    /// l4-16: the card of an andar in this state with `blocked` (`Andar.blockedReason`). A final andar (`aterrissado`,
    /// `descartado`) carrying one has a repair warning (l4-15): it shows as a block, needing its owner, with the reason.
    func card(blocked: AndarBlock?) -> AndarCard {
        if let blocked, self == .aterrissado || self == .descartado { return AndarCard(chip: .danger, needsOwner: true, warning: blocked.message) }
        return AndarCard(chip: chip, needsOwner: needsOwner, warning: nil)
    }
}

/// l4-16: how an andar's card looks: its chip, the "espera você" dot, and a final andar's repair warning.
struct AndarCard: Equatable {
    var chip: ChipKind, needsOwner: Bool, warning: String?
}

extension Andar {
    var card: AndarCard { state.card(blocked: blockedReason) }
}

/// l4-18: the look of a gone andar's landing warning (not an andar, no state): it always waits for its owner; a kept
/// marker (the next start may still reset the base) is a danger, a repair already ended (undone, left) a warn.
extension AndarOrphanWarning {
    // ponytail: the style only; a Quadro row and a dismiss button when the app lists these (today: snapshot + event)
    var card: AndarCard { AndarCard(chip: markerKept ? .danger : .warn, needsOwner: true, warning: message) }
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
}

/// The "Novo andar" sheet's state: a free name, its slug (the daemon's rule, `LaneWorktree.validate(andar:)`), and why
/// it cannot be created yet. `taken`: the names of the repository's andares (one worktree folder per name).
struct NewAndarForm: Equatable {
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
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return tr("Dê um nome ao andar.", "Name the andar.") }
        if s.isEmpty { return tr("Use letras ou números no nome.", "Use letters or digits in the name.") }
        if s.count > 40 { return tr("Nome longo demais: até 40 caracteres.", "Name too long: up to 40 characters.") }
        if taken.contains(s) { return tr("Já existe um andar \"\(s)\" neste repositório.", "This repository already has an andar \"\(s)\".") }
        if s.range(of: "^[a-z0-9][a-z0-9-]{0,39}$", options: .regularExpression) == nil {
            return tr("Nome de andar inválido.", "Invalid andar name.")
        }
        return nil
    }
    var canSubmit: Bool { error == nil }

    static let explanation = tr(
        "Um andar é uma segunda worktree dentro deste cercado, para um contexto de trabalho que dura (uma feature, um bug): o agente comum usa a worktree do cercado, o field é a worktree curta de um terminal.",
        "An andar is a second worktree inside this paddock, for work that lasts (a feature, a bug): a plain agent uses the paddock's worktree, a field is one terminal's short worktree.")
}

/// The "Novo andar" sheet: name, the slug it becomes, the three ways to work side by side, Criar.
struct NewAndarSheet: View {
    let actions: AndarActions
    let paddock: Paddock
    let close: () -> Void
    @State private var form: NewAndarForm
    @State private var running = false

    init(actions: AndarActions, paddock: Paddock, close: @escaping () -> Void) {
        self.actions = actions; self.paddock = paddock; self.close = close
        let client = actions.client
        let repo = Set(client.paddocks.filter { $0.repoRoot == paddock.repoRoot }.map(\.id))
        _form = State(initialValue: NewAndarForm(taken: Set(client.andares.filter { repo.contains($0.paddockId) }.map(\.name))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Novo andar", "New andar")).font(.collieUI(15, .semibold)).accessibilityAddTraits(.isHeader)
            Text(NewAndarForm.explanation).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 8) {
                column(tr("Agente comum", "Plain agent"), tr("Mesma worktree do cercado. Coisa rápida.", "The paddock's worktree. Quick things."))
                column("Field", tr("Worktree curta de um terminal. Trabalho interno.", "One terminal's short worktree. Internal work."))
                column(tr("Andar", "Andar"), tr("Worktree longa, com laço e landing próprios.", "A long worktree, its own loop and landing."), here: true)
            }
            TextField(tr("Nome", "Name"), text: $form.name, prompt: Text(tr("ex.: relatorio-mensal", "e.g. monthly-report")))
                .textFieldStyle(.roundedBorder).onSubmit(submit)
            if !form.slug.isEmpty {
                Text("collie/andar/\(form.slug)").font(.collieMono(11)).foregroundStyle(Color.collieMuted).lineLimit(1)
            }
            if !form.name.isEmpty, let e = form.error {
                Text(e).font(.collieUI(12)).foregroundStyle(Color.collieDanger).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if running { ProgressView().controlSize(.small) }
                Spacer()
                Button(tr("Cancelar", "Cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(tr("Criar andar", "Create andar"), action: submit).keyboardShortcut(.defaultAction)
                    .disabled(!form.canSubmit || running)
            }
        }
        .padding(18).frame(width: 440)
    }

    private func column(_ title: String, _ text: String, here: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.collieUI(12, .semibold)).foregroundStyle(here ? Color.collieAccent : .collieText)
            Text(text).font(.collieUI(11)).foregroundStyle(Color.collieTextSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .topLeading)
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(here ? Color.collieAccent : .collieBorder))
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

/// w2-4: the andar actions (`AndarAction`), shared by the bar, the sidebar's ⋯ and ⌘K; mirrors `PaddockActions`.
/// The daemon calls are injectable ops (tests swap them). Discard takes two clicks on the same andar, no timer:
/// the first arms it (`armed`); a tab change, another action, another andar or the andar leaving the mirror disarm it.
@MainActor @Observable final class AndarActions {
    let client: DaemonClient
    let tabs: TabViewport
    /// Alert text (daemon errors, the discard's result).
    var message: String?
    /// w2-7: the alert shows on the message alone (no andar left in the paddock, fullscreen: still shown; it hangs on
    /// `CanvasChrome`, which always draws); dismissing it clears the message.
    var alertShown: Bool {
        get { message != nil }
        set { if !newValue { message = nil } }
    }
    /// The andar whose discard waits for its second click.
    private(set) var armed: UUID?
    @ObservationIgnored var createOp: @MainActor (_ paddock: UUID, _ name: String) async throws -> Andar
    /// The patches kept (`wip`, `patch` of `andar.drop`).
    @ObservationIgnored var dropOp: @MainActor (_ paddock: UUID, _ name: String) async throws -> [String]
    /// Opens the new-terminal sheet aimed at this andar (w2-3's `NewAgentTarget` reads the tab picked first).
    @ObservationIgnored var spawnOp: @MainActor (Andar) -> Void = { _ in }
    /// The last daemon call, so a caller (a test) can await it.
    @ObservationIgnored private(set) var last: Task<Void, Never>?

    static var armedNotice: String {
        tr("Clique de novo para descartar. Um patch das mudanças fica guardado.", "Click again to discard. A patch of the changes is kept.")
    }

    init(client: DaemonClient, tabs: TabViewport) {
        self.client = client; self.tabs = tabs
        createOp = { [client] p, n in try await client.newAndar(paddock: p, name: n) }
        dropOp = { [client] p, n in try await client.dropAndar(paddock: p, name: n) }
        tabs.onPick = { [weak self] in self?.armed = nil }
    }

    /// Creates the andar; once the daemon answers, its tab is picked (a first visit fits the canvas to it,
    /// `TabViewport.enter`). A refusal is `message`: no andar is made up.
    @discardableResult
    func create(_ form: NewAndarForm, paddock: Paddock) -> Task<Void, Never>? {
        guard form.canSubmit else { return nil }
        armed = nil
        let name = form.slug
        let t = Task { [self] in
            do { let a = try await createOp(paddock.id, name); tabs.pick(.andar(a.id), paddock: paddock.id) }
            catch { message = Self.text(error) }
        }
        last = t
        return t
    }

    /// Runs `action` on `andar`; returns the notice to show (the first click of a discard). A disabled action (land,
    /// PR in this wave) does nothing, even clicked by force.
    @discardableResult
    func perform(_ action: AndarAction, on andar: Andar) -> String? {
        if action != .discard || armed != andar.id { armed = nil }
        guard action.enabled(state: andar.state) else { return nil }
        switch action {
        case .land, .openPR: return nil
        case .newAgent:
            tabs.pick(.andar(andar.id), paddock: andar.paddockId)
            spawnOp(andar)
            return nil
        case .discard:
            guard armed == andar.id else { armed = andar.id; return Self.armedNotice }
            armed = nil
            last = Task { [self] in
                do {
                    let kept = try await dropOp(andar.paddockId, andar.name)
                    message = kept.isEmpty
                        ? tr("Andar \(andar.name) descartado. Nada a guardar.", "Andar \(andar.name) discarded. Nothing to keep.")
                        : tr("Andar \(andar.name) descartado. Patch guardado em \(kept.joined(separator: ", ")).",
                             "Andar \(andar.name) discarded. Patch kept at \(kept.joined(separator: ", ")).")
                    tabs.pick(.todos, paddock: andar.paddockId)
                } catch { message = Self.text(error) }
            }
            return nil
        }
    }

    /// The mirror changed: an armed andar that is gone is disarmed.
    func sync(_ andares: [Andar]) {
        if let a = armed, !andares.contains(where: { $0.id == a }) { armed = nil }
    }

    private static func text(_ e: Error) -> String { (e as? ProtocolError)?.message ?? e.localizedDescription }
}

/// The andar's ⋯ in the sidebar: the same `AndarAction`s as the bar (land and PR shown off, with why).
struct AndarMenu: View {
    let andar: Andar
    let actions: AndarActions

    var body: some View {
        Menu {
            ForEach(AndarBar.order) { act in
                let armed = act == .discard && actions.armed == andar.id
                Button(armed ? tr("Confirmar descarte", "Confirm discard") : act.title, role: act.destructive ? .destructive : nil) {
                    if let n = actions.perform(act, on: andar) { actions.message = n }   // the menu closes: the notice goes to the alert
                }
                .disabled(!act.enabled(state: andar.state)).help(act.hint(state: andar.state) ?? act.title)
            }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(tr("Menu do andar", "Andar menu")).accessibilityLabel(tr("Menu do andar \(andar.name)", "\(andar.name) andar menu"))
    }
}
