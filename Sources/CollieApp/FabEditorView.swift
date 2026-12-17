import SwiftUI
import CollieCore
import ColliePlugins
import CollieTheme

struct FabEditorView: View {
    @ObservedObject var model: FabEditorModel
    let onClose: (_ saved: Bool) -> Void
    @State private var selected: String?
    @State private var discarding = false

    private var current: FabStep? { model.doc.steps.first { $0.id == selected } }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(tr("Editar fábrica", "Edit factory"),
                        subtitle: FabText.shown(model.id, max: 60)) { toolbar }
            if model.needsCommentConfirmation { commentBanner }
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 8) {
                    FabGraphView(doc: model.doc, issues: model.issues, interaction: interaction)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .focusable().focusEffectDisabled()
                        .onDeleteCommand { if let id = selected { remove(id) } }
                    issueList
                }
                .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
                inspector
            }
            PanelFooter(model.error.map { FabText.shown($0) } ?? summary,
                        trailing: model.saving ? tr("salvando…", "saving…") : nil)
        }
        .background(Color.collieSurface)
        .confirmationDialog(tr("Descartar o que foi editado?", "Discard what was edited?"), isPresented: $discarding) {
            Button(tr("Descartar", "Discard"), role: .destructive) { onClose(false) }
        }
        .onChange(of: model.doc) { _, doc in
            if let s = selected, !doc.steps.contains(where: { $0.id == s }) { selected = nil }
        }
    }

    private var interaction: FabGraphInteraction {
        FabGraphInteraction(selected: selected,
                            onSelect: { selected = $0 },
                            onMove: { model.move(step: $0, toLane: $1) },
                            onLink: { model.connect(from: $0, to: $1) })
    }

    private var summary: String {
        let errors = model.issues.filter { $0.level == .error }.count
        return FabSheetCopy.editorSummary(steps: model.doc.steps.count, errors: errors, warnings: model.issues.count - errors)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            CollieIconButton(.undo, help: tr("Desfazer (⌘Z)", "Undo (⌘Z)")) { model.undo() }
                .keyboardShortcut("z", modifiers: .command).disabled(!model.canUndo || model.saving)
            CollieIconButton(.redo, help: tr("Refazer (⇧⌘Z)", "Redo (⇧⌘Z)")) { model.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo || model.saving)
            Menu(tr("Adicionar ação", "Add action")) {
                ForEach(FabKindName.allCases, id: \.self) { kind in
                    Button(Self.label(kind)) { add(kind) }
                }
            }
            .disabled(model.doc.lanes.isEmpty || model.saving)
            CollieButton(tr("Nova etapa", "New lane"), icon: .new) { model.addLane() }.disabled(model.saving)
            Button(tr("Cancelar", "Cancel")) { if model.isDirty { discarding = true } else { onClose(false) } }
                .keyboardShortcut(.cancelAction).disabled(model.saving)
            Button(model.saving ? tr("Salvando…", "Saving…") : tr("Salvar", "Save")) { save() }
                .buttonStyle(CollieButtonStyle(.primary))
                .disabled(model.saving || model.hasErrors || model.needsCommentConfirmation || !model.isDirty)
        }
        .buttonStyle(CollieButtonStyle(.secondary))
    }

    private var commentBanner: some View {
        CollieBanner(.attention, tr("O arquivo tem comentários. Salvar pelo editor reescreve o arquivo e os perde.",
                                    "The file has comments. Saving from the editor rewrites the file and drops them.")) {
            Button(tr("Reescrever sem comentários", "Rewrite without comments")) { model.confirmComments() }
                .buttonStyle(CollieButtonStyle(.secondary))
        }
        .padding(.horizontal, CollieSpace.xl).padding(.top, CollieSpace.m)
    }

    private func save() {
        Task { if await model.save(replace: true) { onClose(true) } }
    }

    private func add(_ kind: FabKindName) {
        let lane = current.flatMap { model.laneId(of: $0.id) } ?? model.doc.lanes.last?.id ?? ""
        if let id = model.add(kind, after: selected, in: lane) { selected = id }
    }

    private func remove(_ id: String) {
        model.remove(step: id)
        if !model.doc.steps.contains(where: { $0.id == id }) { selected = nil }
    }

    static func label(_ kind: FabKindName) -> String {
        switch kind {
        case .source: tr("Fonte", "Source")
        case .task: tr("Fazer", "Do")
        case .expand: tr("Dividir", "Split")
        case .decide: tr("Conferir", "Verify")
        case .review: tr("Revisar", "Review")
        case .human: tr("Sua aprovação", "Your approval")
        case .land: tr("Entregar", "Deliver")
        }
    }

    private var issueList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                if model.issues.isEmpty { Text(tr("✔ nenhum problema", "✔ no problems")).foregroundStyle(Color.collieMuted) }
                ForEach(Array(model.issues.enumerated()), id: \.offset) { _, issue in
                    let color = issue.level == .error ? Color.collieDanger : Color.collieAttention
                    Button { if let s = issue.step, model.doc.steps.contains(where: { $0.id == s }) { selected = s } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: issue.level == .error ? "✖" : "▲").foregroundStyle(color)
                            Text(verbatim: FabText.shown(issue.message)).foregroundStyle(color).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.collieMono(11)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 96)
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let step = current { stepPanel(step).id(step.id) } else { docPanel }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(width: 320)
        .overlay(alignment: .leading) { Rectangle().fill(Color.collieBorder).frame(width: 1) }
    }

    private func caption(_ s: String) -> some View {
        Text(verbatim: s).font(.collieMono(10)).kerning(1.1).foregroundStyle(Color.collieMuted).accessibilityAddTraits(.isHeader)
    }

    private var docPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            caption(tr("FÁBRICA", "FACTORY"))
            CommitField(label: tr("Nome", "Name"), value: model.doc.name, mono: false) { model.setName($0) }
            caption(tr("ETAPAS", "LANES"))
            ForEach(model.doc.lanes, id: \.id) { lane in
                VStack(alignment: .leading, spacing: 6) {
                    CommitField(label: tr("Etapa", "Lane"), value: lane.id) { model.rename(lane: lane.id, to: $0) }
                    CommitField(label: tr("Time (herd)", "Team (herd)"), value: lane.herd) { v in
                        model.update(lane: lane.id) { $0.herd = v.trimmingCharacters(in: .whitespaces) }
                    }
                    Stepper(value: Binding(get: { lane.wip }, set: { model.setWip($0, of: lane.id) }), in: 1...99) {
                        Text(verbatim: tr("\(lane.wip) por vez", "\(lane.wip) at a time")).font(.collieMono(11))
                    }
                    Button(tr("Remover etapa", "Remove lane")) { model.remove(lane: lane.id) }.buttonStyle(CollieButtonStyle(.secondary))
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).collieCard()
            }
            Text(tr("Clique num passo para editar. Arraste um passo para outra etapa; arraste da bolinha da direita até outro passo para ligar.",
                    "Click a step to edit it. Drag a step to another lane; drag from the right dot to another step to link."))
                .font(.collieUI(11)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stepPanel(_ step: FabStep) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                caption(FabGraphLayout.face(step).label.uppercased())
                Spacer()
                Button(tr("Remover", "Remove")) { remove(step.id) }.buttonStyle(CollieButtonStyle(.secondary))
            }
            CommitField(label: tr("Nome", "Name"), value: step.id) { new in
                model.rename(step: step.id, to: new)
                if model.doc.steps.contains(where: { $0.id == new }) { selected = new }
            }
            if !model.doc.lanes.isEmpty {
                Picker(tr("Etapa", "Lane"), selection: Binding(get: { model.laneId(of: step.id) ?? "" },
                                                             set: { if !$0.isEmpty { model.move(step: step.id, toLane: $0) } })) {
                    if model.laneId(of: step.id) == nil { Text(tr("sem etapa", "no lane")).tag("") }
                    ForEach(model.doc.lanes, id: \.id) { Text(verbatim: FabText.shown($0.id, max: 40)).tag($0.id) }
                }
            }
            ForEach(FabEditorModel.fields(of: step), id: \.self) { field in
                CommitField(label: Self.label(field), value: FabEditorModel.value(field, of: step)) { model.set(field, of: step.id, to: $0) }
            }
            if let mode = FabEditorModel.landMode(of: step) {
                FabLandModePicker(mode: mode) { model.setLandMode($0, of: step.id) }
            }
            if case .source = step.kind {
                Toggle(tr("Aceitar sem filtro de autores", "Accept without an author filter"),
                       isOn: Binding(get: { FabEditorModel.unverified(step) }, set: { model.setUnverified($0, of: step.id) }))
                    .font(.collieUI(12))
            }
            needsSection(step)
            failSection(step)
        }
    }

    private static func label(_ f: FabField) -> String {
        switch f {
        case .provider: tr("Provedor", "Provider")
        case .server: tr("Servidor MCP", "MCP server")
        case .discover: tr("Comando discover", "Discover command")
        case .query: tr("Consulta", "Query")
        case .authors: tr("Autores aceitos (vírgula)", "Accepted authors (comma)")
        case .agent: tr("Agente", "Agent")
        case .spec: tr("Instrução (spec)", "Instruction (spec)")
        case .scope: tr("Escopo (vírgula)", "Scope (comma)")
        case .check: tr("Conferência (comando)", "Check (command)")
        case .produces: tr("Produz (arquivo)", "Produces (file)")
        case .from: tr("Plano de origem", "Plan file")
        case .max: tr("Máximo de tarefas (vazio = sem limite)", "Max tasks (empty = no limit)")
        case .criterion: tr("Critério do juiz", "Judge criterion")
        case .judge: tr("Juiz", "Judge")
        case .persona: tr("Revisor", "Reviewer")
        case .rounds: tr("Rodadas", "Rounds")
        case .until: tr("Até", "Until")
        case .claimAdd: tr("Ao pegar: pôr rótulos (vírgula)", "On claim: add labels (comma)")
        case .claimRemove: tr("Ao pegar: tirar rótulos (vírgula)", "On claim: remove labels (comma)")
        case .triageAgent: tr("Triagem: agente", "Triage: agent")
        case .triageSpec: tr("Triagem: instrução (spec)", "Triage: instruction (spec)")
        case .mayLabels: tr("Triagem pode usar rótulos (vírgula)", "Triage may use labels (comma)")
        case .mayLanes: tr("Triagem pode mandar para etapas (vírgula)", "Triage may route to lanes (comma)")
        }
    }

    @ViewBuilder private func needsSection(_ step: FabStep) -> some View {
        if case .source = step.kind {
            EmptyView()
        } else {
            let candidates = model.doc.steps.filter { other in
                if other.id == step.id || step.needs.contains(other.id) { return false }
                if case .land = other.kind { return false }
                return true
            }
            caption(tr("DEPENDE DE", "NEEDS"))
            if step.needs.isEmpty { Text(tr("nada: este passo é entrada", "nothing: this step is an entry")).font(.collieUI(11)).foregroundStyle(Color.collieMuted) }
            ForEach(step.needs, id: \.self) { need in
                HStack {
                    Text(verbatim: FabText.shown(need, max: 40)).font(.collieMono(11)).foregroundStyle(Color.collieText)
                    Spacer()
                    Button(tr("Desligar", "Unlink")) { model.disconnect(from: need, to: step.id) }.buttonStyle(CollieButtonStyle(.secondary))
                }
            }
            if !candidates.isEmpty {
                Menu(tr("Ligar a partir de…", "Link from…")) {
                    ForEach(candidates, id: \.id) { other in
                        Button(FabText.shown(other.id, max: 40)) { model.connect(from: other.id, to: step.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func failSection(_ step: FabStep) -> some View {
        let ancestors = model.ancestors(of: step.id)
        caption(tr("SE NÃO PASSAR", "IF IT DOES NOT PASS"))
        if let f = step.onFail {
            Picker(tr("Voltar para", "Go back to"), selection: Binding(get: { f.goto }, set: { v in
                var n = f
                n.goto = v
                model.setFail(step.id, n)
            })) {
                ForEach(ancestors.contains(f.goto) ? ancestors : ancestors + [f.goto], id: \.self) {
                    Text(verbatim: FabText.shown($0, max: 40)).tag($0)
                }
            }
            CommitField(label: tr("Máximo de voltas (vazio = sem limite)", "Max loops (empty = no limit)"),
                        value: FabEditorModel.limitText(f.max)) { text in
                guard let limit = FabEditorModel.parseLimit(text) else { return }
                var n = f
                n.max = limit
                model.setFail(step.id, n)
            }
            Picker(tr("Depois do máximo", "After the max"), selection: Binding(get: { f.then }, set: { v in
                var n = f
                n.then = v
                model.setFail(step.id, n)
            })) {
                Text(tr("Chamar o dono", "Ask the owner")).tag(FabThen.human)
                Text(tr("Deixar para depois", "Defer")).tag(FabThen.defer)
                Text(tr("Parar o item", "Stop the item")).tag(FabThen.stop)
            }
            Toggle(tr("Recomeçar do zero ao voltar", "Start over when going back"), isOn: Binding(get: { f.reset }, set: { v in
                var n = f
                n.reset = v
                model.setFail(step.id, n)
            }))
            .font(.collieUI(12))
            Button(tr("Não voltar", "Do not go back")) { model.setFail(step.id, nil) }.buttonStyle(CollieButtonStyle(.secondary))
        } else if let first = ancestors.first {
            Text(tr("Sem volta: o dono é chamado.", "No loop: the owner is called."))
                .font(.collieUI(11)).foregroundStyle(Color.collieMuted)
            Button(tr("Voltar se falhar", "Go back if it fails")) { model.setFail(step.id, FabFail(goto: first)) }
                .buttonStyle(CollieButtonStyle(.secondary))
        } else {
            Text(tr("Sem passo anterior para voltar.", "No earlier step to go back to."))
                .font(.collieUI(11)).foregroundStyle(Color.collieMuted)
        }
    }
}

private struct CommitField: View {
    let label: String
    let value: String
    var mono = true
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var shown: String { FabText.shown(value, max: 4096) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: label).font(.collieMono(10)).foregroundStyle(Color.collieMuted)
            TextField(label, text: $draft).collieField(mono: mono).focused($focused)
                .onSubmit { flush() }
                .onChange(of: focused) { _, now in if !now { flush() } }
        }
        .onAppear { draft = shown }
        .onChange(of: value) { draft = shown }
    }

    private func flush() {
        if draft != shown { commit(draft) }
    }
}

struct FabLandModePicker: View {
    let mode: FabLandMode
    let set: (FabLandMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(tr("Entrega", "Delivery"), selection: Binding(get: { mode }, set: { set($0) })) {
                ForEach(FabLandMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(mode.hint)
                .font(.collieUI(11))
                .foregroundStyle(mode == .pr ? Color.collieDanger : Color.collieMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
