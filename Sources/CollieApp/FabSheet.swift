import SwiftUI
import CollieCanvas
import CollieClient
import CollieCore
import CollieProtocol
import ColliePlugins
import CollieTheme

struct FabSheet: View {
    let client: DaemonClient
    let canvas: CanvasState
    @StateObject private var model: FabModel
    @Environment(\.dismiss) private var dismiss
    @State private var cwd = ""
    @State private var selected: String?
    @State private var showFile = false
    @State private var editor: FabEditorModel?
    @State private var wizard = false

    init(client: DaemonClient, canvas: CanvasState) {
        self.client = client; self.canvas = canvas
        _model = StateObject(wrappedValue: FabModel(call: { cmd, args throws(ProtocolError) in
            try await client.adminCall(cmd, args, timeout: cmd == "paddock.create" ? 300 : nil)
        }))
    }

    private var paddockPath: String? { client.paddocks.first { $0.id == client.currentPaddock }?.path }

    var body: some View {
        if wizard {
            FabWizardView(cwd: cwd, existing: model.items.map(\.id),
                          call: { cmd, args throws(ProtocolError) in try await client.adminCall(cmd, args) }) { saved in
                wizard = false
                if let saved { Task { await model.reload(cwd: cwd); await pick(saved) } }
            }
        } else {
            main
        }
    }

    private var main: some View {
        VStack(spacing: 0) {
            PanelHeader(tr("Fábrica de software", "Software factory"),
                        subtitle: tr("fluxos de agentes em .collie/factories", "agent flows in .collie/factories")) {
                Button(tr("Nova fábrica", "New factory")) { wizard = true }.buttonStyle(CollieButtonStyle(.secondary))
                Button(tr("Fechar", "Close")) { dismiss() }.buttonStyle(CollieButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: 0) {
                list
                detail
            }
            PanelFooter(model.error.map { FabText.shown($0) } ?? tr("\(model.items.count) fábricas", "\(model.items.count) factories"),
                        trailing: model.busy ? tr("aguarde…", "wait…") : nil)
        }
        .disabled(editor != nil)
        .overlay {
            if let editor {
                FabEditorView(model: editor) { saved in closeEditor(saved: saved) }
                    .background(Color.collieSurface)
            }
        }
        .frame(width: 1040, height: 680).background(Color.collieSurface)
        .task { await start() }
        .task(id: selected) { model.clearRun(); await refreshRun() }
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in Task { await refreshRun() } }
        .onChange(of: client.currentPaddock) { Task { selected = nil; await start() } }
        .onChange(of: client.paddocks) { refreshPlaces() }
        .onChange(of: client.terminals) { refreshPlaces() }
    }

    private func start() async {
        cwd = paddockPath ?? HerdsSheet.defaultCwd(client: client, canvas: canvas)
        refreshPlaces()
        await model.reload(cwd: cwd)
        if selected == nil, let first = model.items.first { await pick(first.id) }
    }

    private func refreshPlaces() {
        let current = client.paddocks.first { $0.id == client.currentPaddock }
        model.setPlaces(FabPlace.options(paddocks: client.paddocks, terminals: client.terminals, projectRoot: projectRoot),
                        current: current?.name)
    }

    private var projectRoot: String { client.paddocks.first { $0.id == client.currentPaddock }?.repoRoot ?? cwd }

    private func startEditing(_ d: FabDetail) {
        let client = self.client
        editor = FabEditorModel(id: d.id, doc: d.doc, original: d.text, cwd: cwd,
                                call: { cmd, args throws(ProtocolError) in try await client.adminCall(cmd, args) })
    }

    private func closeEditor(saved: Bool) {
        let id = editor?.id
        editor = nil
        guard saved, let id else { return }
        Task {
            await model.reload(cwd: cwd)
            await pick(id)
        }
    }

    private func refreshRun() async {
        guard let id = selected, !cwd.isEmpty else { return }
        await model.refreshRun(id, cwd: cwd)
    }

    private func pick(_ id: String) async {
        selected = id
        await model.open(id, cwd: cwd)
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.items) { card($0) }
                if model.items.isEmpty {
                    Text(tr("Nenhuma fábrica em .collie/factories", "No factory in .collie/factories"))
                        .font(.collieUI(13)).foregroundStyle(Color.collieMuted)
                }
                if !model.listWarnings.isEmpty {
                    Text(tr("ARQUIVOS DE FORA", "FILES LEFT OUT")).font(.collieMono(11)).kerning(1.2).foregroundStyle(Color.collieAttention)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(Array(model.listWarnings.enumerated()), id: \.offset) { _, w in
                        Text(verbatim: FabText.shown(w)).font(.collieMono(11)).foregroundStyle(Color.collieAttention).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(14)
        }
        .frame(width: 260)
        .overlay(alignment: .trailing) { Rectangle().fill(Color.collieBorder).frame(width: 1) }
    }

    private func card(_ it: FabItem) -> some View {
        ChoiceCard(FabText.shown(it.name, max: 60),
                   subtitle: tr("\(it.steps) passos · \(it.lanes) etapas", "\(it.steps) steps · \(it.lanes) lanes"),
                   selected: selected == it.id, action: { Task { await pick(it.id) } }) {
            HStack(spacing: 6) {
                if it.continuous { CollieTag(tr("contínua", "continuous"), tone: .secondary) }
                if it.running || (selected == it.id && (model.run?.mode ?? .off) != .off) { CollieTag(tr("ligada", "running"), tone: .accent) }
                if model.selected?.id == it.id, model.selected?.hasNoLimit == true { CollieTag(tr("sem limite", "no limit"), tone: .danger) }
                if it.errors > 0 { CollieTag(tr("\(it.errors) erros", "\(it.errors) errors"), tone: .danger) }
                if it.warnings > 0 { CollieTag(tr("\(it.warnings) avisos", "\(it.warnings) warnings"), tone: .attention) }
                Spacer()
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let d = model.selected, d.id == selected {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(verbatim: FabText.shown(d.doc.name, max: 80)).font(.collieUI(16, .semibold)).foregroundStyle(Color.collieText).lineLimit(1)
                    if d.doc.isContinuous { CollieTag(tr("contínua", "continuous"), tone: .secondary) }
                    if d.hasNoLimit { CollieTag(tr("sem limite", "no limit"), tone: .danger) }
                    Spacer()
                    Button(tr("Editar", "Edit")) { startEditing(d) }.buttonStyle(CollieButtonStyle(.secondary))
                    Text(verbatim: tr("\(d.doc.steps.count) passos · \(d.doc.lanes.count) etapas", "\(d.doc.steps.count) steps · \(d.doc.lanes.count) lanes"))
                        .font(.collieMono(12)).foregroundStyle(Color.collieMuted)
                }
                FabRunView(model: model, detail: d, cwd: cwd, repo: projectRoot)
                FabGraphView(doc: d.doc, issues: d.issues).frame(maxWidth: .infinity, maxHeight: .infinity)
                terminals(d)
                issueList(d.issues)
                DisclosureGroup(tr("Ver o arquivo", "View the file"), isExpanded: $showFile) {
                    ScrollView {
                        Text(verbatim: FabText.block(d.text)).font(.collieMono(11)).foregroundStyle(Color.collieTextSecondary)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .frame(height: 150)
                }
                .font(.collieUI(12)).foregroundStyle(Color.collieMuted)
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            VStack {
                Spacer()
                Text(selected == nil ? tr("Escolha uma fábrica", "Pick a factory") : tr("carregando…", "loading…"))
                    .font(.collieUI(13)).foregroundStyle(Color.collieMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func terminals(_ d: FabDetail) -> some View {
        let text = d.worstCaseTerminals.map { tr("No pior caso: \($0) terminais ao mesmo tempo", "Worst case: \($0) terminals at the same time") }
            ?? tr("No pior caso: sem teto de terminais", "Worst case: no ceiling on terminals")
        return Text(verbatim: text).font(.collieMono(12))
            .foregroundStyle(d.worstCaseTerminals == nil ? Color.collieDanger : Color.collieTextSecondary)
    }

    private func issueList(_ issues: [FabIssue]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                if issues.isEmpty {
                    Text(tr("✔ nenhum problema", "✔ no problems")).foregroundStyle(Color.collieMuted)
                }
                ForEach(Array(issues.enumerated()), id: \.offset) { _, i in
                    let color = i.level == .error ? Color.collieDanger : Color.collieAttention
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: i.level == .error ? "✖" : "▲").foregroundStyle(color)
                        Text(verbatim: FabText.shown(i.message)).foregroundStyle(color).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.collieMono(11)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 110)
    }
}
