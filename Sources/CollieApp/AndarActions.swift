import SwiftUI
import CollieClient
import CollieCore
import CollieTheme

/// The tone of a small state chip (the prototype's `.chip.*`): its color only; the chip always says the state in words.
enum ChipKind: Equatable { case ok, info, warn, danger, muted }

extension Andar.State {
    var label: String {
        switch self {
        case .ativo: tr("ativo", "active")
        case .pronto: tr("pronto", "ready")
        case .verificando: tr("verificando", "checking")
        case .bloqueado: tr("bloqueado", "blocked")
        case .aguardandoPR: tr("aguardando PR", "awaiting PR")
        case .aterrissado: tr("aterrissado", "landed")
        case .descartado: tr("descartado", "discarded")
        }
    }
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
    let client: DaemonClient
    let paddock: Paddock
    let close: () -> Void
    @State private var form: NewAndarForm
    @State private var failure: String?
    @State private var running = false

    init(client: DaemonClient, paddock: Paddock, close: @escaping () -> Void) {
        self.client = client; self.paddock = paddock; self.close = close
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
            if let e = failure ?? (form.name.isEmpty ? nil : form.error) {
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
        running = true; failure = nil
        let slug = form.slug
        Task {
            do { _ = try await client.newAndar(paddock: paddock.id, name: slug); close() }
            catch { failure = error.localizedDescription }
            running = false
        }
    }
}

/// The andar's ⋯ until w2-4's `AndarAction`: a new agent in it, and discard it (after a confirmation).
struct AndarMenu: View {
    let client: DaemonClient
    let paddock: UUID
    let group: SidebarModel.AndarGroup
    @State private var confirmDrop = false
    @State private var failure: String?

    var body: some View {
        Menu {
            Button(tr("Novo agente neste andar", "New agent in this andar"), action: newAgent)
            Divider()
            Button(tr("Descartar andar…", "Discard andar…"), role: .destructive) { confirmDrop = true }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(tr("Menu do andar", "Andar menu")).accessibilityLabel(tr("Menu do andar \(group.name)", "\(group.name) andar menu"))
            .confirmationDialog(tr("Descartar o andar \(group.name)?", "Discard the andar \(group.name)?"), isPresented: $confirmDrop) {
                Button(tr("Descartar", "Discard"), role: .destructive) { run { try await client.dropAndar(paddock: paddock, name: group.name) } }
            } message: {
                Text(tr("Os terminais dele fecham; o trabalho fica guardado como patch.", "Its terminals close; its work is kept as a patch."))
            }
            .alert(failure ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {}
    }

    /// A Claude agent in the andar's worktree (the daemon sets its cwd, paddock and sandbox), named after the andar.
    private func newAgent() {
        let name = "\(group.name)-\(group.agents.count { if case .agent = $0.kind { true } else { false } } + 1)"
        run { _ = try await client.spawn(name: name, preset: .claude, command: nil, cwd: "", shepherd: false, andar: group.name) }
    }

    private func run(_ op: @escaping () async throws -> Void) {
        Task { do { try await op() } catch { failure = error.localizedDescription } }
    }
}
