import SwiftUI
import CollieCore
import ColliePlugins
import CollieTheme

/// "Descrever em texto": the owner writes what the factory should do, the assistant answers with a checked draft of the flow
/// (`fab.draft`) that fills the wizard; every next message revises it. It never saves nor starts anything.
struct FabDraftPanel: View {
    @ObservedObject var model: FabWizardModel
    /// Opens the team editor for a herd the draft names and the project lacks.
    let onCreateHerd: (_ herd: String) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("DESCREVER EM TEXTO", "DESCRIBE IN WORDS")).font(.collieMono(11)).kerning(1.2).foregroundStyle(Color.collieMuted)
                .accessibilityAddTraits(.isHeader)
            if model.turns.isEmpty {
                Text(tr("Conte o que a fábrica deve fazer: de onde vêm as tarefas, as etapas e quem revisa. O assistente monta o fluxo; você confere, ajusta e salva.",
                        "Say what the factory should do: where tasks come from, the stages and who reviews. The assistant builds the flow; you check, adjust and save."))
                    .font(.collieUI(12)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.turns) { turn in self.turn(turn) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)
            }
            if let diff = model.pending { pendingBar(diff) }
            if !model.missing.isEmpty { missingSection }
            if let notice = model.notice {
                Text(verbatim: notice).font(.collieUI(12)).foregroundStyle(Color.collieSecondary).fixedSize(horizontal: false, vertical: true)
            }
            composer
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).collieCard()
    }

    private func turn(_ t: FabDraftTurn) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: t.mine).font(.collieUI(12)).foregroundStyle(Color.collieText).textSelection(.enabled)
                .padding(8).frame(maxWidth: .infinity, alignment: .trailing)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.collieRaised))
            if !t.reply.isEmpty {
                Text(verbatim: t.reply).font(.collieUI(12)).foregroundStyle(t.question ? Color.collieAttention : Color.collieTextSecondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let diff = t.diff, !diff.isEmpty { tags(diff) }
        }
        .accessibilityElement(children: .combine)
    }

    /// Added in the accent of "done", removed in red, changed neutral: the words say it too, never only the color.
    private func tags(_ d: FabDraftDiff) -> some View {
        HStack(spacing: 4) {
            ForEach(d.added, id: \.self) { CollieTag("+ " + FabText.shown($0, max: 24), tone: .secondary) }
            ForEach(d.removed, id: \.self) { CollieTag("− " + FabText.shown($0, max: 24), tone: .danger) }
            ForEach(d.changed, id: \.self) { CollieTag("~ " + FabText.shown($0, max: 24), tone: .neutral) }
        }
        .lineLimit(1)
    }

    private func pendingBar(_ d: FabDraftDiff) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let gone = d.removed.map { FabText.shown($0, max: 24) }.joined(separator: ", ")
            Text(verbatim: tr("O rascunho tira: \(gone). Aplicar?", "The draft removes: \(gone). Apply?"))
                .font(.collieUI(12)).foregroundStyle(Color.collieDanger).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button(tr("Aplicar", "Apply")) { model.adoptPending() }.buttonStyle(CollieButtonStyle(.primary))
                Button(tr("Manter o atual", "Keep the current")) { model.declinePending() }.buttonStyle(CollieButtonStyle(.secondary))
            }
            .controlSize(.small)
        }
    }

    private var missingSection: some View {
        let m = model.missing
        return VStack(alignment: .leading, spacing: 6) {
            Text(tr("FALTA", "MISSING")).font(.collieMono(11)).kerning(1.2).foregroundStyle(Color.collieMuted).accessibilityAddTraits(.isHeader)
            ForEach(m.herds, id: \.self) { h in
                missingRow(tr("time \(FabText.shown(h, max: 30))", "team \(FabText.shown(h, max: 30))"), button: tr("Criar time", "Create team")) { onCreateHerd(h) }
            }
            ForEach(m.specs, id: \.self) { s in
                missingRow(tr("spec \(FabText.shown(s, max: 40))", "spec \(FabText.shown(s, max: 40))"), button: tr("Escrever rascunho", "Write a draft"),
                           busy: model.creating.contains(s)) { Task { await model.createSpec(s) } }
            }
            ForEach(m.personas, id: \.self) { p in
                missingRow(tr("persona \(FabText.shown(p, max: 30)) (crie em docs/fabrica/personas/)", "persona \(FabText.shown(p, max: 30)) (create it in docs/fabrica/personas/)"), button: nil) {}
            }
            if !m.labels.isEmpty {
                let names = m.labels.map { FabText.shown($0, max: 24) }.joined(separator: ", ")
                missingRow(tr("rótulos \(names)", "labels \(names)"), button: model.source.provider == "github" ? tr("Criar no GitHub", "Create on GitHub") : nil,
                           busy: model.creating.contains("labels")) { Task { await model.createLabels(m.labels) } }
            }
        }
    }

    private func missingRow(_ label: String, button: String?, busy: Bool = false, action: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: label).font(.collieMono(11)).foregroundStyle(Color.collieAttention).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let button {
                Button(busy ? tr("Criando…", "Creating…") : button, action: action).buttonStyle(CollieButtonStyle(.secondary)).controlSize(.small).disabled(busy)
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(model.turns.isEmpty ? tr("ex.: issues com ready-for-dev, plano, build com testes, revisão de segurança, PR",
                                               "e.g. issues labeled ready-for-dev, plan, build with tests, security review, PR")
                                          : tr("Peça um ajuste", "Ask for a change"),
                      text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...6).focused($focused).disabled(model.drafting)
            HStack(spacing: 6) {
                if model.drafting {
                    ProgressView().controlSize(.small)
                    Text(tr("montando o rascunho…", "drafting…")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
                }
                Spacer(minLength: 0)
                if model.drafting {
                    Button(tr("Parar", "Stop")) { Task { await model.cancelDraft() } }.buttonStyle(CollieButtonStyle(.secondary))
                } else {
                    Button(tr("Enviar", "Send")) { send() }.buttonStyle(CollieButtonStyle(.primary))
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .controlSize(.small)
        }
    }

    private func send() {
        let request = text
        Task {
            await model.describe(request)
            if model.error == nil, text == request { text = "" }   // a failed send keeps what the owner wrote
        }
    }
}
