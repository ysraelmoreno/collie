import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CollieCanvas
import CollieClient
import CollieCore
import ColliePlugins
import CollieTheme

// Orq's and Collie's earlier files still open
private let legacyHerdTypes = ["orqpartitura", "colliepartitura"].map { UTType(filenameExtension: $0) ?? .json }
private let herdType = UTType(filenameExtension: "collieherd") ?? .json   // ponytail: not declared in Info.plist; filters by extension

/// List by origin (repo, saved, factory), the selected one's map and full preview, and Aplicar; Novo rebanho (the editor),
/// Colar, Abrir arquivo…, Exportar…, Remover. A pasted or opened text first shows the trust screen; nothing is saved
/// until "Importar".
struct HerdsSheet: View {
    @ObservedObject var model: HerdsModel
    let client: DaemonClient
    let canvas: CanvasState
    /// Canvas point the herd's corner lands on.
    let anchor: CGPoint
    var initial: String?
    /// "Salvar canvas como rebanho": opens straight into the editor, filled from the canvas.
    var fromCanvas = false
    @Environment(\.dismiss) private var dismiss
    /// `HerdListItem.id`.
    @State private var selected: String?
    @State private var name = ""
    @State private var paddock = false
    @State private var cwd = ""
    @State private var error: String?
    /// The preview (token) scrolled to its end: confirming is possible only once all it creates has been on screen.
    @State private var rendered: UUID?
    @State private var editor: HerdEditorModel?
    @State private var pasting = false
    @State private var pasted = ""
    @State private var query = ""

    static let cwdKey = "herd.cwd"

    private var paddockPath: String? { client.paddocks.first { $0.id == client.currentPaddock }?.path }
    /// Where the repo's herds are listed, read and applied: the paddock on screen; in the pasture, the form's folder.
    private var repoCwd: String { paddockPath ?? cwd }
    private func folder(_ source: String) -> String { source == "repo" ? repoCwd : cwd }
    private var selectedItem: HerdListItem? { model.items.first { $0.id == selected } }

    var body: some View {
        ZStack {   // not a Group: `.task` would then run again for each screen swapped in
            if let editor {
                HerdEditorView(model: editor) { saved in close(editor, saved: saved) }.id(ObjectIdentifier(editor))
            } else {
                list
            }
        }
        .task {
            model.cancelImport()   // one left by a sheet that was closed
            cwd = Self.defaultCwd(client: client, canvas: canvas)
            await model.refresh(cwd: repoCwd)
            if fromCanvas { await startFromCanvas(); return }
            if let first = model.opening(initial) { await pick(first) }
        }
        // another folder, another preview: a herd's `{file}` are read from it
        .onChange(of: cwd) { old, _ in
            guard !old.isEmpty else { return }
            // in the pasture the repo listed is the folder's
            Task { await reload(repick: paddockPath == nil || selectedItem?.source != "repo") }
        }
        .onChange(of: client.currentPaddock) { Task { await reload(repick: true) } }
    }

    /// The list again, and the selected herd's preview; never one being checked or pasted, which would change unseen.
    private func reload(repick: Bool) async {
        await model.refresh(cwd: repoCwd)
        guard repick, !pasting, model.preview?.imported != true, selected != nil else { return }
        if let item = selectedItem { await pick(item) } else { selected = nil }   // that folder has no such repo herd
    }

    private var list: some View {
        VStack(spacing: 0) {
            PanelHeader(tr("Rebanhos", "Herds"), subtitle: tr("times prontos: terminais, painéis, guias e cercado", "ready-made teams: terminals, panels, leashes and paddock")) {
                if model.preview?.imported != true && !pasting { actions }
            }
            if let pv = model.preview, pv.imported { trust(pv) } else if pasting { pasteBox } else { main }
            PanelFooter(model.error ?? error ?? tr("\(model.items.count) rebanhos", "\(model.items.count) herds"), trailing: model.busy ? tr("aguarde…", "wait…") : nil)
        }
        .frame(width: 960, height: 660).background(Color.collieSurface)
    }

    /// The selected terminal's folder, else the paddock's worktree, else the last one used, else home.
    static func defaultCwd(client: DaemonClient, canvas: CanvasState) -> String {
        if let t = client.terminals.first(where: { canvas.selection.contains($0.id) }) { return t.cwd }
        if let f = client.paddocks.first(where: { $0.id == client.currentPaddock }) { return f.path }
        let d = UserDefaults.standard
        return d.string(forKey: cwdKey) ?? d.string(forKey: "new.cwd") ?? NSHomeDirectory()
    }

    private func pick(_ item: HerdListItem) async {
        selected = item.id; rendered = nil
        await model.select(item.herdID, source: item.source, cwd: folder(item.source))
        if let pv = model.preview, pv.itemID == item.id {
            paddock = pv.herd.wantsPaddock
            if name.isEmpty { name = pv.herd.name }
        }
    }

    // MARK: editor

    private var actions: some View {
        HStack(spacing: 8) {
            Menu(tr("Novo rebanho", "New herd")) {
                Button(tr("Começar vazio", "Start empty")) { open(nil) }
                Button(tr("Começar do canvas atual", "Start from the current canvas")) { Task { await startFromCanvas() } }
                Menu(tr("Começar de um rebanho", "Start from a herd")) {
                    ForEach(model.items.filter { $0.source != "repo" }) { item in
                        Button(item.name) { Task { if let d = await model.draft(from: item, cwd: cwd) { open(d) } } }
                    }
                }
            }
            .fixedSize()
            Button(tr("Colar YAML/JSON", "Paste YAML/JSON")) { error = nil; pasted = ""; pasting = true }.buttonStyle(CollieButtonStyle(.secondary))
            Button(tr("Abrir arquivo…", "Open file…"), action: pickFile).buttonStyle(CollieButtonStyle(.secondary))
        }
    }

    private func open(_ draft: HerdDraft?) {
        error = nil
        editor = model.editor(draft, cwd: cwd)
    }

    /// The selection on this paddock's canvas, else everything on it.
    private func startFromCanvas() async {
        let terminals = visibleTerminals(client.terminals, paddock: client.currentPaddock).map(\.id)
        let panels = visiblePanels(client.panels, paddock: client.currentPaddock).filter { $0.placement == .canvas }.map(\.id)
        let chosen = canvas.selection.intersection(terminals + panels)
        let t = chosen.isEmpty ? terminals : terminals.filter(chosen.contains)
        let p = chosen.isEmpty ? panels : panels.filter(chosen.contains)
        guard !t.isEmpty else { error = tr("não há terminais no canvas", "there are no terminals on the canvas"); return }
        let title = client.paddocks.first { $0.id == client.currentPaddock }?.name ?? tr("Novo rebanho", "New herd")
        if let d = await model.draft(name: title, terminals: t, panels: p, frames: canvas.frames) { open(d) }
    }

    private func close(_ closing: HerdEditorModel, saved: Bool) {
        let id = "saved/\(HerdFormat.slug(closing.doc.name))"
        editor = nil
        if !saved {
            if fromCanvas { dismiss() }
            return
        }
        Task {
            await model.refresh()
            if let item = model.items.first(where: { $0.id == id }) { name = ""; await pick(item) }
        }
    }

    // MARK: list + preview + form

    private var shownGroups: [(source: String, items: [HerdListItem])] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return model.groups }
        return model.groups.compactMap { g in
            let hit = g.items.filter { "\($0.name) \($0.herdID) \($0.summary)".localizedCaseInsensitiveContains(q) }
            return hit.isEmpty ? nil : (g.source, hit)
        }
    }

    private func title(of source: String) -> String {
        switch source {
        case "repo": tr("Do repo", "From the repo")
        case "saved": tr("Salvos", "Saved")
        default: tr("De fábrica", "Built-in")
        }
    }

    private var main: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                TextField(tr("Buscar", "Search"), text: $query).collieField().padding([.horizontal, .top], 14)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(shownGroups, id: \.source) { g in
                            Text(title(of: g.source).uppercased()).font(.collieMono(11)).kerning(1.2).foregroundStyle(Color.collieMuted)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(g.items) { it in card(it) }
                        }
                        if shownGroups.isEmpty { Text(tr("Nenhum rebanho", "No herds")).font(.collieUI(13)).foregroundStyle(Color.collieMuted) }
                        if !model.listWarnings.isEmpty {
                            Text(tr("ARQUIVOS DO REPO DE FORA", "REPO FILES LEFT OUT")).font(.collieMono(11)).kerning(1.2).foregroundStyle(Color.collieAttention)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(model.listWarnings, id: \.self) {
                                Text(verbatim: $0).font(.collieMono(11)).foregroundStyle(Color.collieAttention).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }.padding(14)
                }
            }
            .frame(width: 260)
            .overlay(alignment: .trailing) { Rectangle().fill(Color.collieBorder).frame(width: 1) }
            VStack(alignment: .leading, spacing: 12) {
                if let pv = model.preview, pv.itemID == selected {
                    HStack(spacing: 8) {
                        Text(verbatim: pv.herd.name).font(.collieUI(16, .semibold)).foregroundStyle(Color.collieText)
                        if pv.source != "saved" { CollieTag(pv.source == "repo" ? tr("do repo", "from the repo") : tr("de fábrica", "built-in"), tone: .secondary) }
                    }
                    if pv.source == "repo" {
                        outside(tr("Rebanho do repo: confira cada comando, cada prompt, cada regra e todo o contexto. Nada é criado até você aplicar.",
                                   "A herd from the repo: check every command, every prompt, every rule and all the context. Nothing is created until you apply it."))
                    }
                    HerdPreviewScroll(preview: pv) { rendered = pv.token }
                    form(pv)
                } else {
                    Spacer()
                    Text(selected == nil ? tr("Escolha um rebanho", "Pick a herd") : tr("carregando…", "loading…")).font(.collieUI(13)).foregroundStyle(Color.collieMuted)
                    Spacer()
                }
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func card(_ it: HerdListItem) -> some View {
        ChoiceCard(it.name, subtitle: tr("\(it.terminals) terminais · \(it.panels) painéis\(it.wantsPaddock ? " · cria cercado" : "")", "\(it.terminals) terminals · \(it.panels) panels\(it.wantsPaddock ? " · creates a paddock" : "")"),
                   selected: selected == it.id, action: { Task { await pick(it) } }) {
            if it.source != "saved" { HStack { CollieTag(it.builtIn ? tr("de fábrica", "built-in") : tr("do repo", "from the repo"), tone: .secondary); Spacer() } }
        }
    }

    private func form(_ pv: HerdPreview) -> some View {
        let ready = rendered == pv.token && !name.trimmingCharacters(in: .whitespaces).isEmpty && !folder(pv.source).isEmpty && !model.busy
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField(tr("Nome (obrigatório)", "Name (required)"), text: $name).collieField()
                Toggle(tr("Criar cercado", "Create paddock"), isOn: $paddock).toggleStyle(.checkbox).font(.collieUI(13)).foregroundStyle(Color.collieText)
            }
            if pv.source == "repo", let path = paddockPath {
                Text(verbatim: tr("Pasta do cercado na tela: \(path)", "The paddock on screen: \(path)"))
                    .font(.collieMono(11)).foregroundStyle(Color.collieTextSecondary).lineLimit(1).truncationMode(.middle)
            } else {
                HStack(spacing: 8) {
                    TextField(tr("Pasta", "Folder"), text: $cwd).collieField(mono: true)
                    Button(tr("Escolher…", "Choose…"), action: pickFolder)
                }
            }
            if let error { Text(error).font(.collieUI(12)).foregroundStyle(Color.collieDanger).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                // a repo herd is already a file of the project; the daemon exports and removes only the others
                if pv.source != "repo" { Button(tr("Exportar…", "Export…")) { export(pv.id) } }
                if pv.source == "saved" {
                    Button(tr("Remover", "Remove")) { Task { await model.remove(id: pv.id); selected = nil } }
                        .help(tr("Sai da lista; fica guardado em herds/.removed", "Leaves the list; kept in herds/.removed"))
                }
                Spacer()
                if rendered != pv.token { Text(tr("role até o fim da prévia", "scroll to the end of the preview")).font(.collieUI(12)).foregroundStyle(Color.collieMuted) }
                Button(tr("Cancelar", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.busy)
                // not the default action: Enter never applies
                Button(model.busy ? tr("Aplicando…", "Applying…") : tr("Aplicar", "Apply")) { apply(pv) }
                    .buttonStyle(CollieButtonStyle(.primary)).disabled(!ready)
            }
        }
        .buttonStyle(CollieButtonStyle(.secondary))
    }

    private func apply(_ pv: HerdPreview) {
        error = nil
        let n = name.trimmingCharacters(in: .whitespaces), dir = folder(pv.source)
        let on = client.paddocks.first { $0.id == client.currentPaddock }?.name
        Task {
            if let e = await model.apply(id: pv.id, name: n, paddock: paddock, cwd: dir, onPaddock: on, at: anchor) { error = e; return }
            if pv.source != "repo" { UserDefaults.standard.set(dir, forKey: Self.cwdKey) }
            dismiss()
        }
    }

    private func pickFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        p.directoryURL = URL(fileURLWithPath: cwd)
        if p.runModal() == .OK, let u = p.url { cwd = u.path }
    }

    private func export(_ id: String) {
        let p = NSSavePanel()
        p.allowedContentTypes = [.yaml, .json]
        p.nameFieldStringValue = "\(id).yaml"
        guard p.runModal() == .OK, let url = p.url else { return }
        Task { await model.export(id: id, to: url) }
    }

    // MARK: paste and open

    private func pickFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.yaml, .json, herdType] + legacyHerdTypes; p.allowsMultipleSelection = false; p.canChooseDirectories = false
        guard p.runModal() == .OK, let url = p.url else { return }
        rendered = nil
        Task { _ = await model.importFile(url, cwd: cwd) }
    }

    private var pasteBox: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Cole o YAML ou JSON do rebanho. Conferir só lê: mostra tudo o que ele criaria.",
                    "Paste the herd's YAML or JSON. Checking only reads it: it shows everything it would create."))
                .font(.collieUI(13)).foregroundStyle(Color.collieTextSecondary)
            HerdCodeText(text: $pasted, label: tr("Rebanho colado", "Pasted herd")).boxed()
            HStack(spacing: 8) {
                Text(verbatim: tr("{file} é lido de \(cwd)", "{file} is read from \(cwd)"))
                    .font(.collieMono(11)).foregroundStyle(Color.collieMuted).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(tr("Cancelar", "Cancel")) { pasting = false }.keyboardShortcut(.cancelAction).buttonStyle(CollieButtonStyle(.secondary))
                Button(tr("Conferir", "Check")) {
                    rendered = nil
                    Task { if await model.paste(pasted, cwd: cwd) != nil { pasting = false } }
                }
                .buttonStyle(CollieButtonStyle(.primary)).disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: trust screen (pasted or opened text)

    private func confirm(replace: Bool) {
        Task {
            await model.confirmImport(replace: replace)
            if let pv = model.preview, !pv.imported { selected = pv.itemID; paddock = pv.herd.wantsPaddock; name = pv.herd.name }
        }
    }

    /// The attention notice over a text that others wrote.
    private func outside(_ notice: String) -> some View {
        Text(notice).font(.collieUI(13, .medium)).foregroundStyle(Color.collieAttention).fixedSize(horizontal: false, vertical: true)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).collieCard(highlight: .collieAttention)
    }

    private func trust(_ pv: HerdPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            outside(tr("Rebanho de fora: confira cada comando, cada prompt, cada regra e todo o contexto. Importar só guarda o rebanho; nada é criado até você aplicar.", "A herd from outside: check every command, every prompt, every rule and all the context. Importing only saves the herd; nothing is created until you apply it."))
            HStack(spacing: 8) {
                Text(verbatim: pv.herd.name).font(.collieUI(16, .semibold)).foregroundStyle(Color.collieText)
                CollieTag(pv.id, tone: .neutral)
            }
            Text(tr("Este rebanho vai criar:", "This herd will create:")).font(.collieUI(14, .semibold)).foregroundStyle(Color.collieText)
            HerdPreviewScroll(preview: pv) { rendered = pv.token }
            HStack {
                Spacer()
                if rendered != pv.token { Text(tr("role até o fim da prévia", "scroll to the end of the preview")).font(.collieUI(12)).foregroundStyle(Color.collieMuted) }
                Button(tr("Cancelar", "Cancel")) {
                    model.cancelImport()
                    if let item = selectedItem { Task { await pick(item) } }
                }
                .keyboardShortcut(.cancelAction).buttonStyle(CollieButtonStyle(.secondary)).disabled(model.busy)
                // a saved one with this id: importing says it exists; replacing is offered (never over a factory one)
                if model.items.contains(where: { $0.source == "saved" && $0.herdID == pv.id }) {
                    Button(tr("Substituir", "Replace")) { confirm(replace: true) }
                        .buttonStyle(CollieButtonStyle(.secondary)).disabled(rendered != pv.token || model.busy)
                }
                Button(tr("Importar", "Import")) { confirm(replace: false) }
                    .buttonStyle(CollieButtonStyle(.primary)).disabled(rendered != pv.token || model.busy)
            }
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The map (a click leads to the node's row), then the preview in a scroll view with visible indicators; `atEnd` runs once
/// its end has come on screen (lazy row).
struct HerdPreviewScroll: View {
    let preview: HerdPreview
    let atEnd: () -> Void
    @State private var focused: String?

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 10) {
                HerdMapView(herd: preview.herd, selected: focused) { key in
                    focused = key
                    proxy.scrollTo("node-\(key)", anchor: .top)
                }
                .frame(height: 150)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        HerdPreviewList(preview: preview).padding(.trailing, 6)
                        Color.clear.frame(height: 1).onAppear(perform: atEnd)
                    }
                }
                .scrollIndicators(.visible)
            }
        }
        .id(preview.token)
    }
}

/// Everything a herd creates: the daemon's notes, the context for every terminal, then a card per terminal (command,
/// prompt, rules, context, verbatim, with the files they came from), panels with their full state, leashes, the paddock.
struct HerdPreviewList: View {
    let preview: HerdPreview

    var body: some View {
        let p = preview.herd
        VStack(alignment: .leading, spacing: 14) {
            if !p.summary.isEmpty { Text(verbatim: p.summary).font(.collieUI(13)).foregroundStyle(Color.collieTextSecondary).fixedSize(horizontal: false, vertical: true) }
            if !preview.warnings.isEmpty { warnings }
            if let context = p.context {
                group(tr("Contexto de todos os terminais", "Context for every terminal")) {
                    verbatim(context, from: preview.files(contextOf: nil), tone: .collieAttention)
                }
            }
            group(tr("Terminais (\(p.terminals.count))", "Terminals (\(p.terminals.count))")) {
                ForEach(p.terminals, id: \.key) { t in card(t).id("node-\(t.key)") }
            }
            group(tr("Painéis (\(p.panels.count))", "Panels (\(p.panels.count))")) {
                ForEach(p.panels, id: \.key) { a in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(a.key).font(.collieMono(12, .medium)).foregroundStyle(Color.collieText)
                            CollieTag(a.pluginId, tone: .neutral)
                        }
                        ForEach(a.state.keys.sorted(), id: \.self) { k in   // in full: a url's host must never be cut off
                            if case .string(let v)? = a.state[k] {
                                Text(verbatim: "\(k): \(v)").font(.collieMono(11)).foregroundStyle(Color.collieTextSecondary)
                                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }
                    }
                    .id("node-\(a.key)")
                }
            }
            group(tr("Guias (\(p.leashes.count))", "Leashes (\(p.leashes.count))")) {
                ForEach(Array(p.leashes.enumerated()), id: \.offset) { _, c in
                    Text(c.joined(separator: " — ")).font(.collieMono(12)).foregroundStyle(Color.collieTextSecondary)
                }
            }
            paddock(p)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.collieMono(11)).kerning(1.2).foregroundStyle(Color.collieMuted).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private var warnings: some View {
        group(tr("Avisos", "Warnings")) {
            ForEach(preview.warnings, id: \.self) {
                Text(verbatim: $0).font(.collieUI(12)).foregroundStyle(Color.collieAttention).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// All one terminal gets: what runs, what is sent and what goes into its system prompt.
    private func card(_ t: HerdTerminal) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(t.key).font(.collieMono(12, .medium)).foregroundStyle(Color.collieText)
                CollieTag(t.preset.rawValue, tone: t.preset == .custom ? .attention : .neutral)
                if t.isShepherd { CollieTag(tr("Pastor", "Shepherd"), tone: .accent) }
            }
            if let command = t.command { verbatim(command, title: tr("Comando que será executado", "Command that will run"), tone: .collieAttention) }
            if let prompt = t.role { verbatim(prompt, title: tr("Prompt que será enviado", "Prompt that will be sent"), tone: .collieBorder) }
            if let rules = t.rules { verbatim(rules, title: tr("Regras", "Rules"), from: preview.files(rulesOf: t.key), tone: .collieAttention) }
            if let context = t.context { verbatim(context, title: tr("Contexto", "Context"), from: preview.files(contextOf: t.key), tone: .collieAttention) }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).collieCard()
    }

    /// With the herd's folder the paddock is that folder itself: no branch, the person's own checkout.
    @ViewBuilder private func paddock(_ p: Herd) -> some View {
        if let folder = p.folder, !folder.isEmpty {
            Text(verbatim: tr("Cercado de pasta em \(folder) (relativa à pasta onde aplicar): sem branch própria, os agentes mexem direto no seu checkout.\(p.wantsPaddock ? "" : " Só se marcar \"Criar cercado\".")",
                              "Folder paddock on \(folder) (relative to where it is applied): no branch of its own, agents change your checkout directly.\(p.wantsPaddock ? "" : " Only with \"Create paddock\" checked.")"))
                .font(.collieUI(13, .medium)).foregroundStyle(Color.collieAttention).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } else {
            Text(p.wantsPaddock ? tr("Cercado: cria um cercado novo (branch própria; sem git, usa a própria pasta)", "Paddock: creates a new paddock (its own branch; without git, the folder itself)")
                 : tr("Cercado: nenhum (no cercado atual)", "Paddock: none (in the current paddock)"))
                .font(.collieUI(13)).foregroundStyle(Color.collieTextSecondary)
        }
    }

    /// Text shown exactly as delivered, selectable, monospaced; `from`: the `{file}` it was read from.
    private func verbatim(_ text: String, title: String? = nil, from files: [String] = [], tone: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(title).font(.collieMono(11, .medium)).foregroundStyle(Color.collieMuted) }
            if !files.isEmpty {
                Text(verbatim: tr("de ", "from ") + files.joined(separator: ", ")).font(.collieMono(11)).foregroundStyle(Color.collieAccent)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: text).font(.collieMono(12)).foregroundStyle(Color.collieText).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.collieSunken))
        .collieCard(highlight: tone)
    }
}
