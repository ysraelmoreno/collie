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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(tr("EXECUÇÃO", "RUN")).font(.collieMono(11)).kerning(1.2).foregroundStyle(Color.collieMuted)
                    .accessibilityAddTraits(.isHeader)
                CollieTag(label(mode), tone: tone(mode))
                if detail.hasNoLimit { CollieTag(tr("sem limite", "no limit"), tone: .danger) }
                if let run = model.run, mode != .off {
                    Text(verbatim: tr("hoje: \(run.daily)", "today: \(run.daily)")).font(.collieMono(11)).foregroundStyle(Color.collieMuted)
                }
                Spacer()
                controls
            }
            Text(tr("O fluxo é do projeto; os itens rodam em baias do cercado escolhido.", "The flow belongs to the project; the items run in bays of the chosen paddock."))
                .font(.collieUI(12)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
            if mode == .off { place }
            if mode == .awaitingAllow {
                Text(tr("Aprove o cartão fab-run no app para a fábrica começar.", "Approve the fab-run card in the app so the factory can start."))
                    .font(.collieUI(12)).foregroundStyle(Color.collieAttention)
            }
            if let e = model.run?.sourceError, !e.isEmpty {
                Text(verbatim: tr("Erro da fonte: ", "Source error: ") + FabText.shown(e)).font(.collieMono(11)).foregroundStyle(Color.collieDanger)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if model.needsPlace {
                Text(tr("Não há um Pastor deste projeto num cercado. Abra um Pastor num cercado do projeto e ligue de novo.",
                        "There is no Shepherd of this project in a paddock. Open a Shepherd in a project paddock and turn it on again."))
                    .font(.collieUI(12)).foregroundStyle(Color.collieAttention).fixedSize(horizontal: false, vertical: true)
            }
            if let e = model.runError {
                Text(verbatim: FabText.shown(e)).font(.collieMono(11)).foregroundStyle(Color.collieDanger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let run = model.run, !run.items.isEmpty { items(run) }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.collieBorder, lineWidth: 1))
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
            }
            Spacer(minLength: 0)
            Button(tr("Criar cercado para a fábrica", "Create paddock for the factory")) {
                model.clearCreateError()
                newName = FabModel.defaultPlaceName(for: detail.id)
            }
            .buttonStyle(CollieButtonStyle(.secondary)).disabled(model.creating || newName != nil)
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
            Button(tr("Ligar", "Turn on")) { Task { await model.startRun(detail.id, cwd: cwd) } }
                .buttonStyle(CollieButtonStyle(.primary)).disabled(model.runBusy)
        case .awaitingAllow:
            Button(tr("Cancelar", "Cancel")) { Task { await model.stopRun(detail.id, cwd: cwd) } }
                .buttonStyle(CollieButtonStyle(.secondary)).disabled(model.runBusy)
        case .running:
            Button(tr("Pausar", "Pause")) { Task { await model.pauseRun(detail.id, cwd: cwd) } }
                .buttonStyle(CollieButtonStyle(.secondary)).disabled(model.runBusy)
            stop
        case .paused:
            Button(tr("Retomar", "Resume")) { Task { await model.resumeRun(detail.id, cwd: cwd) } }
                .buttonStyle(CollieButtonStyle(.secondary)).disabled(model.runBusy)
            stop
        }
    }

    private var stop: some View {
        Button(tr("Parar", "Stop")) { Task { await model.stopRun(detail.id, cwd: cwd) } }
            .buttonStyle(CollieButtonStyle(.secondary)).disabled(model.runBusy)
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
                    CollieTag(phase(it.phase), tone: phaseTone(it.phase))
                    Text(verbatim: FabText.shown(it.id, max: 60)).font(.collieMono(11)).foregroundStyle(Color.collieText).lineLimit(1)
                    if let n = it.note, !n.isEmpty {
                        Text(verbatim: FabText.shown(n, max: 120)).font(.collieMono(11)).foregroundStyle(Color.collieMuted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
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

    private func tone(_ m: FabRunMode) -> CollieTag.Tone {
        switch m {
        case .off: .neutral
        case .awaitingAllow: .attention
        case .running: .accent
        case .paused: .secondary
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

    private func phaseTone(_ p: FabRunPhase) -> CollieTag.Tone {
        switch p {
        case .running: .accent
        case .failed: .danger
        case .blocked, .human: .attention
        case .waiting, .passed, .done: .neutral
        }
    }
}
