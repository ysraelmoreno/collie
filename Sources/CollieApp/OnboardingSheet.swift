import SwiftUI
import CollieClient
import CollieCore
import CollieProtocol
import CollieTheme

/// ob-4 (docs/superpowers/specs/onboarding/ob-4.md): the onboarding screen's pure pieces (tested by OnboardingFlowTests).
enum OnboardingFlow {
    enum Presentation: Equatable { case show, markDoneSilently, none }

    /// `OnboardingGate.shows` → show; else `OnboardingGate.markDoneSilently` → markDoneSilently; else none.
    static func presentation(done: Bool, connected: Bool, terminals: [TerminalRecord], hasNewPreset: Bool) -> Presentation {
        if OnboardingGate.shows(done: done, connected: connected, terminals: terminals, hasNewPreset: hasNewPreset) { return .show }
        if connected, OnboardingGate.markDoneSilently(done: done, terminals: terminals, hasNewPreset: hasNewPreset) { return .markDoneSilently }
        return .none
    }

    /// The terminal "Fazer login" creates: "login <bin>", preset .custom, the catalog's login command. nil outside the catalog.
    static func loginSpawn(for id: String) -> (name: String, preset: Preset, command: String)? {
        guard let e = AgentCatalog.entry(id) else { return nil }
        return ("login \(e.bin)", .custom, e.login)
    }

    static func title(english: Bool) -> String {
        english ? "Which AIs do you want to work with?" : "Com quais IAs você quer trabalhar?"
    }

    /// "Abrir <name>" / "Open <name>": the catalog's name; for "custom" the command's first word; nothing → "terminal".
    static func finishLabel(defaultId: String, customCommand: String, english: Bool) -> String {
        let name: String
        if let e = AgentCatalog.entry(defaultId) {
            name = e.name
        } else if defaultId == Preset.custom.rawValue,
                  let first = customCommand.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).first {
            name = String(first)
        } else {
            name = "terminal"
        }
        return english ? "Open \(name)" : "Abrir \(name)"
    }

    /// The ids the cards show, in order.
    static let ids = AgentCatalog.all.map(\.id) + [Preset.custom.rawValue]
}

/// The first-use assistant: Choose (install/select) → Connect (login, default) → Ready. `close(openNewTerminal)` is
/// called after `model.skip()` (false) or `model.finish()` (true); the presenter closes the sheet.
struct OnboardingSheet: View {
    let client: DaemonClient
    let close: (_ openNewTerminal: Bool) -> Void
    @State private var model: OnboardingModel
    @State private var loggingIn: Set<String> = []
    @State private var customText = ""

    init(client: DaemonClient, close: @escaping (_ openNewTerminal: Bool) -> Void) {
        self.client = client
        self.close = close
        _model = State(initialValue: OnboardingModel(client: client))
    }

    private var english: Bool { L10n.current == .en }
    private var custom: String { Preset.custom.rawValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 14)
            Divider()
            ScrollView {
                Group {
                    switch model.step {
                    case 1: chooseStep
                    case 2: connectStep
                    default: readyStep
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let e = model.error {
                Text(verbatim: e).font(.collieUI(12)).foregroundStyle(Color.collieDanger).padding(.horizontal, 24).padding(.bottom, 6)
            }
            Divider()
            footer.padding(.horizontal, 24).padding(.vertical, 14)
        }
        .buttonStyle(CollieButtonStyle(.secondary))
        .frame(width: 720).frame(minHeight: 420, maxHeight: 640)
        .background(Color.collieSurface)
        .task { await model.run() }
    }

    // MARK: top

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
            Text(tr("Bem-vindo ao Collie", "Welcome to Collie")).font(.collieUI(14, .semibold)).foregroundStyle(Color.collieText)
            Spacer()
            HStack(spacing: 6) {
                ForEach(Array(["Choose", "Connect", "Ready"].enumerated()), id: \.offset) { i, label in
                    stepPill(i + 1, label)
                    if i < 2 { Rectangle().fill(Color.collieBorder).frame(width: 14, height: 1) }
                }
            }
        }
    }

    private func stepPill(_ n: Int, _ label: String) -> some View {
        let on = model.step >= n
        return HStack(spacing: 5) {
            Text(verbatim: model.step > n ? "✓" : "\(n)").font(.collieUI(10, .bold))
                .frame(width: 16, height: 16)
                .background(on ? Color.collieAccent : Color.collieSunken, in: .circle)
                .foregroundStyle(on ? Color.collieOnAccent : Color.collieMuted)
            Text(verbatim: label).font(.collieUI(11, .medium)).foregroundStyle(on ? Color.collieText : Color.collieMuted)
        }
    }

    // MARK: step 1

    private func item(_ id: String) -> AgentsStatusDTO.Item? { model.status?.items.first { $0.id == id } }

    private func isReady(_ id: String) -> Bool {
        id == custom ? model.customWhich?.found == true : item(id)?.state == "ok"
    }

    /// The selected ones that are ready, in card order.
    private var ready: [String] { OnboardingFlow.ids.filter { model.selected.contains($0) && isReady($0) } }

    private var installing: Bool { model.status?.job?.phase == "running" }

    private var chooseStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: OnboardingFlow.title(english: english)).font(.collieUI(22, .semibold)).foregroundStyle(Color.collieText)
                .accessibilityAddTraits(.isHeader)
            Text(tr("Escolha um ou mais. O Collie verifica o que já está no seu PATH e instala o que faltar com um clique.",
                    "Pick one or more. Collie checks what is already on your PATH and installs what's missing in one click."))
                .font(.collieUI(13)).foregroundStyle(Color.collieTextSecondary).fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(AgentCatalog.all, id: \.id) { catalogCard($0) }
                customCard
            }
            jobLog
            if let s = model.status {
                Text(s.brew ? tr("Homebrew detectado: as instalações usam brew. O comando exato aparece no log.",
                                 "Homebrew detected: installs use brew. The exact command shows in the log.")
                            : tr("Sem Homebrew: usa o instalador oficial de cada CLI, no escopo do usuário (sem sudo). O comando exato aparece no log.",
                                 "No Homebrew: each CLI's official installer, in your user scope (no sudo). The exact command shows in the log."))
                    .font(.collieUI(12)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static func describe(_ id: String) -> String {
        switch id {
        case "claude": tr("Agente de código no terminal. Melhor integração com memória e hooks do Collie.",
                          "Coding agent in the terminal. Best integration with Collie's memory and hooks.")
        case "codex": tr("CLI da OpenAI. Roda com sandbox próprio; Collie ajusta as flags.",
                         "OpenAI's CLI. Runs with its own sandbox; Collie sets the flags.")
        case "cursor": tr("cursor-agent no terminal, com modelos da sua conta Cursor.",
                          "cursor-agent in the terminal, with your Cursor account's models.")
        default: tr("Qualquer CLI de agente no seu PATH: gemini, opencode, aider…",
                    "Any agent CLI on your PATH: gemini, opencode, aider…")
        }
    }

    private func catalogCard(_ e: AgentCatalogEntry) -> some View {
        let it = item(e.id)
        let selected = model.selected.contains(e.id)
        return VStack(alignment: .leading, spacing: 8) {
            cardTop(mark: String(e.name.prefix(1)), name: e.name, sub: "\(e.vendor) · \(e.bin)", selected: selected)
            Text(verbatim: Self.describe(e.id)).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            catalogStatus(e, it)
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(Color.collieRaised, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Color.collieAccent : Color.collieBorder, lineWidth: selected ? 2 : 1))
        .contentShape(.rect(cornerRadius: 12))
        .onTapGesture { tap(e.id, it) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func tap(_ id: String, _ it: AgentsStatusDTO.Item?) {
        switch it?.state {
        case "ok": toggle(id)
        case "missing" where !installing: model.install(id)
        default: break
        }
    }

    private func toggle(_ id: String) {
        if model.selected.contains(id) { model.selected.remove(id) } else { model.selected.insert(id) }
    }

    @ViewBuilder private func catalogStatus(_ e: AgentCatalogEntry, _ it: AgentsStatusDTO.Item?) -> some View {
        if let job = model.status?.job, job.id == e.id, job.phase == "running" {
            VStack(alignment: .leading, spacing: 4) {
                Text(tr("Instalando…", "Installing…")).font(.collieUI(11)).foregroundStyle(Color.collieAccent)
                ProgressView().progressViewStyle(.linear)
            }
        } else if let it {
            switch it.state {
            case "ok":
                statusLine("checkmark.circle.fill", tr("Instalado", "Installed") + (it.version.map { " · v\($0)" } ?? ""), Color.collieSecondary)
            case "missing":
                HStack {
                    statusLine("circle", tr("Não instalado", "Not installed"), Color.collieMuted)
                    Spacer()
                    Button(tr("Instalar", "Install")) { model.install(e.id) }
                        .buttonStyle(CollieButtonStyle(.primary)).disabled(installing).help(it.command)
                }
            default:
                statusLine("exclamationmark.triangle.fill", it.command.isEmpty ? tr("Bloqueado", "Blocked") : it.command, Color.collieAttention)
            }
        } else {
            statusLine("magnifyingglass", tr("Procurando no PATH…", "Looking on PATH…"), Color.collieMuted)
        }
    }

    private func statusLine(_ symbol: String, _ text: String, _ color: Color) -> some View {
        Label { Text(verbatim: text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol) }
            .font(.collieUI(11)).foregroundStyle(color)
    }

    private func cardTop(mark: String, name: String, sub: String, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: mark).font(.collieUI(15, .bold)).foregroundStyle(Color.collieOnAccent)
                .frame(width: 32, height: 32).background(Color.collieAccent.opacity(0.85), in: .rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name).font(.collieUI(14, .semibold)).foregroundStyle(Color.collieText)
                Text(verbatim: sub).font(.collieMono(11)).foregroundStyle(Color.collieMuted).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? Color.collieAccent : Color.collieBorder)
        }
    }

    private var customCard: some View {
        let selected = model.selected.contains(custom)
        return VStack(alignment: .leading, spacing: 8) {
            cardTop(mark: "›_", name: tr("Outro", "Other"), sub: tr("Comando custom", "Custom command"), selected: selected)
            Text(verbatim: Self.describe(custom)).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField(tr("ex.: gemini", "e.g. gemini"), text: $customText)
                .textFieldStyle(.roundedBorder).font(.collieMono(12))
                .onChange(of: customText) { _, v in
                    model.check(custom: v)
                    if v.trimmingCharacters(in: .whitespaces).isEmpty { model.selected.remove(custom) }
                }
            customStatus
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(Color.collieRaised, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(selected ? Color.collieAccent : Color.collieBorder, style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: [5, 4])))
        .contentShape(.rect(cornerRadius: 12))
        .onTapGesture { if model.customWhich?.found == true { toggle(custom) } }
    }

    @ViewBuilder private var customStatus: some View {
        let bin = model.customCommand.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        if bin.isEmpty {
            statusLine("keyboard", tr("Digite o comando para verificar", "Type the command to check"), Color.collieMuted)
        } else if model.checking {
            statusLine("magnifyingglass", tr("Procurando no PATH…", "Looking on PATH…"), Color.collieMuted)
        } else if let w = model.customWhich, w.found {
            statusLine("checkmark.circle.fill", tr("Encontrado", "Found") + (w.version.map { " · v\($0)" } ?? ""), Color.collieSecondary)
        } else {
            statusLine("xmark.circle", tr("\(bin) não está no PATH", "\(bin) is not on PATH"), Color.collieAttention)
        }
    }

    @ViewBuilder private var jobLog: some View {
        if let job = model.status?.job, !job.lines.isEmpty || job.error != nil {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(job.lines.suffix(8).enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line).font(.collieMono(11)).foregroundStyle(Color.collieTextSecondary).lineLimit(1).truncationMode(.middle)
                }
                if let e = job.error { Text(verbatim: e).font(.collieMono(11)).foregroundStyle(Color.collieDanger) }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.collieSunken, in: .rect(cornerRadius: 8))
            .textSelection(.enabled)
        }
    }

    // MARK: step 2

    private func displayName(_ id: String) -> String {
        if let e = AgentCatalog.entry(id) { return e.name }
        let first = model.customCommand.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init)
        return first ?? tr("Outro", "Other")
    }

    private var connectStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect your accounts").font(.collieUI(22, .semibold)).foregroundStyle(Color.collieText)
                .accessibilityAddTraits(.isHeader)
            Text(tr("Cada CLI usa a própria conta. Faça login e escolha qual abre por padrão no ⌘T.",
                    "Each CLI uses its own account. Sign in and pick which one opens by default on ⌘T."))
                .font(.collieUI(13)).foregroundStyle(Color.collieTextSecondary)
            VStack(spacing: 8) { ForEach(ready, id: \.self) { connectRow($0) } }
        }
    }

    private func connectRow(_ id: String) -> some View {
        let isDefault = model.defaultId == id
        return HStack(spacing: 12) {
            Button { model.defaultId = id } label: {
                Image(systemName: isDefault ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isDefault ? Color.collieAccent : Color.collieMuted)
            }
            .buttonStyle(.plain).help(tr("Abrir por padrão", "Open by default"))
            .accessibilityLabel(tr("Padrão: \(displayName(id))", "Default: \(displayName(id))"))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: displayName(id)).font(.collieUI(14, .semibold)).foregroundStyle(Color.collieText)
                Text(verbatim: AgentCatalog.entry(id)?.login ?? model.customCommand.trimmingCharacters(in: .whitespaces))
                    .font(.collieMono(11)).foregroundStyle(Color.collieMuted)
            }
            Spacer()
            if id == custom {
                statusLine("terminal", tr("Login pelo próprio CLI", "Sign in through the CLI itself"), Color.collieMuted)
            } else if loggingIn.contains(id) {
                statusLine("hourglass", tr("Aguardando…", "Waiting…"), Color.collieAccent)
            } else {
                Button(tr("Fazer login", "Sign in")) { login(id) }
            }
        }
        .padding(12)
        .background(Color.collieRaised, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(isDefault ? Color.collieAccent : Color.collieBorder))
    }

    private func login(_ id: String) {
        guard let s = OnboardingFlow.loginSpawn(for: id) else { return }
        loggingIn.insert(id)
        Task {
            do {
                _ = try await client.spawn(name: s.name, preset: s.preset, command: s.command, cwd: NSHomeDirectory(), shepherd: false)
            } catch {
                loggingIn.remove(id)
                model.error = (error as? ProtocolError)?.message ?? "\(error)"
            }
        }
    }

    // MARK: step 3

    private var readyStep: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(Color.collieAccent)
            Text("You're all set").font(.collieUI(22, .semibold)).foregroundStyle(Color.collieText).accessibilityAddTraits(.isHeader)
            Text(tr("Seus agentes estão prontos. Abra um terminal ou monte um rebanho no canvas.",
                    "Your agents are ready. Open a terminal or set up a herd on the canvas."))
                .font(.collieUI(13)).foregroundStyle(Color.collieTextSecondary).multilineTextAlignment(.center)
            HStack(spacing: 8) {
                ForEach(ready, id: \.self) { id in
                    let d = model.defaultId == id
                    Text(verbatim: displayName(id) + (d ? tr(" · padrão", " · default") : ""))
                        .font(.collieUI(12, d ? .semibold : .regular))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .foregroundStyle(d ? Color.collieOnAccent : Color.collieText)
                        .background(d ? Color.collieAccent : Color.collieSunken, in: .capsule)
                }
            }
            Text(tr("Este assistente só aparece no primeiro uso. Agentes podem ser trocados depois nas Preferências.",
                    "This assistant only shows on first use. Agents can be changed later in Preferences."))
                .font(.collieUI(11)).foregroundStyle(Color.collieMuted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: footer

    @ViewBuilder private var footer: some View {
        HStack(spacing: 10) {
            switch model.step {
            case 1:
                Text(tr("\(ready.count) pronto(s)", "\(ready.count) ready")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
                Spacer()
                Button(tr("Pular", "Skip")) { model.skip(); close(false) }.buttonStyle(CollieButtonStyle(.quiet))
                Button(tr("Continuar", "Continue")) { toConnect() }
                    .buttonStyle(CollieButtonStyle(.primary)).disabled(!model.canContinue).keyboardShortcut(.defaultAction)
            case 2:
                Button(tr("Voltar", "Back")) { model.step = 1 }
                Spacer()
                Button(tr("Continuar", "Continue")) { model.step = 3 }.buttonStyle(CollieButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            default:
                Button(tr("Voltar", "Back")) { model.step = 2 }
                Spacer()
                Button(OnboardingFlow.finishLabel(defaultId: model.defaultId, customCommand: model.customCommand, english: english)) {
                    model.finish(); close(true)
                }
                .buttonStyle(CollieButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }
    }

    /// The default must be one of the ready selected ones (the first, when the current one is not).
    private func toConnect() {
        if !ready.contains(model.defaultId), let first = ready.first { model.defaultId = first }
        model.step = 2
    }
}
