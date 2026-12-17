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
            PanelHeader(tr("Fábrica de software", "Software factory")) {
                CollieButton(tr("Nova fábrica", "New factory"), icon: .new) { wizard = true }
                CollieIconButton(.close, help: tr("Fechar (esc)", "Close (esc)")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: 0) {
                list
                detail
            }
            PanelFooter(FabSheetCopy.footer(count: model.items.count, error: model.error),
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
            VStack(alignment: .leading, spacing: CollieSpace.m) {
                ForEach(model.items) { card($0) }
                if model.items.isEmpty, model.error == nil, !model.busy {
                    CollieEmptyState(symbol: "tray", CollieNoun.factory.none, message: ".collie/factories")
                }
                if !model.listWarnings.isEmpty {
                    CollieSection(tr("Arquivos de fora", "Files left out")) {
                        ForEach(Array(model.listWarnings.enumerated()), id: \.offset) { _, w in
                            Text(verbatim: FabText.shown(w)).collieText(.caption).foregroundStyle(CollieTier.attention.color)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(CollieSpace.l)
        }
        .frame(width: 260)
        .overlay(alignment: .trailing) { Rectangle().fill(Color.collieBorder).frame(width: 1) }
    }

    private func card(_ it: FabItem) -> some View {
        ChoiceCard(FabText.shown(it.name, max: 60),
                   subtitle: FabSheetCopy.shape(steps: it.steps, lanes: it.lanes),
                   selected: selected == it.id, action: { Task { await pick(it.id) } }) {
            HStack(spacing: CollieSpace.s) {
                if it.continuous { CollieChip(tr("contínua", "continuous")) }
                if it.running || (selected == it.id && (model.run?.mode ?? .off) != .off) { CollieChip(tr("ligada", "running"), tier: .info) }
                if it.errors > 0 { CollieChip(CollieNoun.error.number(it.errors), tier: .danger) }
                if it.warnings > 0 { CollieChip(CollieNoun.warning.number(it.warnings), tier: .attention) }
                Spacer()
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let d = model.selected, d.id == selected {
            VStack(alignment: .leading, spacing: CollieSpace.m) {
                HStack(spacing: CollieSpace.m) {
                    Text(verbatim: FabText.shown(d.doc.name, max: 80)).collieText(.title).foregroundStyle(CollieRole.text).lineLimit(1)
                    if d.doc.isContinuous { CollieChip(tr("contínua", "continuous")) }
                    if d.hasNoLimit { CollieChip(tr("sem limite", "no limit"), tier: .danger, help: FabSheetCopy.noLimitHelp, symbol: true) }
                    Spacer()
                    CollieIconButton(.edit, help: tr("Editar a fábrica", "Edit the factory"), kind: .secondary) { startEditing(d) }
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
                if selected != nil || !model.items.isEmpty {
                    Text(selected == nil ? tr("Escolha uma fábrica", "Pick a factory") : tr("carregando…", "loading…"))
                        .collieText(.body).foregroundStyle(CollieRole.muted)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func terminals(_ d: FabDetail) -> some View {
        let worst = FabSheetCopy.worstCase(d.worstCaseTerminals)
        return CollieKeyValueRow(tr("Pior caso", "Worst case"), worst.text, tier: worst.tier)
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
