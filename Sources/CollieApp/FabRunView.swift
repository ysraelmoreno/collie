import SwiftUI
import CollieCore
import ColliePlugins
import CollieTheme

struct FabRunView: View {
    @ObservedObject var model: FabModel
    let detail: FabDetail
    let cwd: String
    let repo: String
    @State private var open: String?
    @State private var newName: String?

    private var mode: FabRunMode { model.run?.mode ?? .off }

    var body: some View {
        CollieCard {
            CollieSection(tr("Execução", "Run"), trailing: {
                CollieChip(label(mode), tier: tier(mode))
                if let run = model.run, mode != .off {
                    Text(verbatim: tr("hoje: \(run.daily)", "today: \(run.daily)")).collieText(.caption).foregroundStyle(CollieRole.muted)
                }
                Spacer()
                controls
            }) {
                if mode == .off { place }
                if mode == .awaitingAllow {
                    CollieBanner(.attention, tr("Aprove o cartão fab-run no app para a fábrica começar.",
                                                "Approve the fab-run card in the app so the factory can start."))
                }
                if let e = model.run?.sourceError, !e.isEmpty {
                    CollieBanner(.danger, tr("Erro da fonte", "Source error"), message: FabText.shown(e))
                }
                if model.needsPlace {
                    CollieBanner(.attention, tr("Não há um Pastor deste projeto num cercado. Abra um Pastor num cercado do projeto e ligue de novo.",
                                                "There is no Shepherd of this project in a paddock. Open a Shepherd in a project paddock and turn it on again."))
                }
                if let e = model.runError {
                    CollieBanner(.danger, FabText.shown(e))
                }
                if let run = model.run, !run.items.isEmpty { items(run) }
            }
        }
    }

    @ViewBuilder private var place: some View {
        HStack(spacing: 10) {
            if model.places.isEmpty {
                Text(tr("A fábrica roda num cercado com um Pastor do projeto.", "The factory runs in a paddock with a Shepherd of the project."))
                    .font(.collieUI(12)).foregroundStyle(Color.collieAttention).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker(tr("Roda em:", "Runs in:"), selection: Binding(get: { model.place(for: detail.id)?.paddock ?? "" },
                                                                     set: { model.choose($0, for: detail.id) })) {
                    ForEach(model.places) { p in
                        Text(verbatim: FabText.shown(p.paddock, max: 40) + " · " + FabText.shown(p.shepherd, max: 40)).tag(p.paddock)
                    }
                }
                .font(.collieUI(12)).fixedSize()
                .help(tr("O fluxo é do projeto; os itens rodam em baias do cercado escolhido.",
                         "The flow belongs to the project; the items run in bays of the chosen paddock."))
            }
            Spacer(minLength: 0)
            CollieButton(tr("Criar cercado", "Create paddock"), icon: .new) {
                model.clearCreateError()
                newName = FabModel.defaultPlaceName(for: detail.id)
            }
            .help(tr("Criar um cercado para a fábrica", "Create a paddock for the factory"))
            .disabled(model.creating || newName != nil)
        }
        if newName != nil {
            HStack(spacing: 8) {
                TextField(tr("Nome do cercado", "Paddock name"), text: Binding(get: { newName ?? "" }, set: { newName = $0 }))
                    .textFieldStyle(.roundedBorder).font(.collieMono(12)).frame(maxWidth: 260)
                Button(tr("Criar", "Create")) { createPlace() }
                    .buttonStyle(CollieButtonStyle(.primary)).disabled(model.creating)
                Button(tr("Cancelar", "Cancel")) { newName = nil; model.clearCreateError() }
                    .buttonStyle(CollieButtonStyle(.secondary)).disabled(model.creating)
                if model.creating { Text(tr("criando…", "creating…")).font(.collieUI(12)).foregroundStyle(Color.collieMuted) }
            }
        }
        if let e = model.createError {
            Text(verbatim: FabText.shown(e, max: 300)).font(.collieMono(11)).foregroundStyle(Color.collieDanger)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func createPlace() {
        guard let name = newName else { return }
        Task { if await model.createPlace(for: detail.id, name: name, repo: repo) { newName = nil } }
    }

    @ViewBuilder private var controls: some View {
        switch mode {
        case .off:
            CollieButton(tr("Ligar", "Turn on"), icon: .turnOn, kind: .primary) { Task { await model.startRun(detail.id, cwd: cwd) } }
                .disabled(model.runBusy)
        case .awaitingAllow:
            CollieButton(tr("Cancelar", "Cancel"), icon: .close) { Task { await model.stopRun(detail.id, cwd: cwd) } }
                .help(tr("Cancelar o pedido de Allow", "Cancel the Allow request"))
                .disabled(model.runBusy)
        case .running:
            CollieIconButton(.pause, help: tr("Pausar a fábrica", "Pause the factory"), kind: .secondary) {
                Task { await model.pauseRun(detail.id, cwd: cwd) }
            }
            .disabled(model.runBusy)
            stop
        case .paused:
            CollieIconButton(.resume, help: tr("Retomar a fábrica", "Resume the factory"), kind: .secondary) {
                Task { await model.resumeRun(detail.id, cwd: cwd) }
            }
            .disabled(model.runBusy)
            stop
        }
    }

    private var stop: some View {
        CollieIconButton(.stop, help: tr("Parar a fábrica", "Stop the factory"), kind: .secondary) {
            Task { await model.stopRun(detail.id, cwd: cwd) }
        }
        .disabled(model.runBusy)
    }

    private func items(_ run: FabRunStatus) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(run.byStep, id: \.step) { group in
                    Text(verbatim: FabText.shown(group.step, max: 60)).font(.collieMono(11, .medium)).foregroundStyle(Color.collieTextSecondary)
                    ForEach(group.items) { row($0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 130)
    }

    private func row(_ it: FabRunItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button { open = open == it.id ? nil : it.id } label: {
                HStack(spacing: 6) {
                    CollieChip(phase(it.phase), tier: phaseTier(it.phase))
                    Text(verbatim: FabText.shown(it.id, max: 60)).font(.collieMono(11)).foregroundStyle(Color.collieText).lineLimit(1)
                    if let n = it.note, !n.isEmpty {
                        Text(verbatim: FabText.shown(n, max: 120)).font(.collieMono(11)).foregroundStyle(Color.collieMuted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
            if it.phase == .blocked || it.phase == .failed {
                Button(tr("Tentar de novo", "Retry")) { Task { await model.retry(item: it.id, flow: detail.id, cwd: cwd) } }
                    .buttonStyle(CollieButtonStyle(.secondary)).disabled(model.runBusy)
            }
            if open == it.id {
                let lines = it.log.suffix(8).map { FabText.shown($0, max: 200) }
                Text(verbatim: lines.isEmpty ? tr("sem log ainda", "no log yet") : lines.joined(separator: "\n"))
                    .font(.collieMono(10)).foregroundStyle(Color.collieTextSecondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
            }
        }
    }

    private func label(_ m: FabRunMode) -> String {
        switch m {
        case .off: tr("desligada", "off")
        case .awaitingAllow: tr("esperando Allow", "awaiting Allow")
        case .running: tr("rodando", "running")
        case .paused: tr("pausada", "paused")
        }
    }

    private func tier(_ m: FabRunMode) -> CollieTier {
        switch m {
        case .off, .paused: .neutral
        case .awaitingAllow: .attention
        case .running: .info
        }
    }

    private func phase(_ p: FabRunPhase) -> String {
        switch p {
        case .waiting: tr("espera", "waiting")
        case .running: tr("rodando", "running")
        case .passed: tr("passou", "passed")
        case .failed: tr("falhou", "failed")
        case .blocked: tr("bloqueado", "blocked")
        case .human: tr("humano", "human")
        case .done: tr("feito", "done")
        }
    }

    private func phaseTier(_ p: FabRunPhase) -> CollieTier {
        switch p {
        case .running: .info
        case .failed: .danger
        case .blocked, .human: .attention
        case .waiting, .passed, .done: .neutral
        }
    }
}
