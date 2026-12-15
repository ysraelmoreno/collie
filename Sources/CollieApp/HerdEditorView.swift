import AppKit
import SwiftUI
import CollieCore
import ColliePlugins
import CollieTheme

/// "Novo rebanho": the list, the map and the chosen item's fields, with the file beside them, editable. All state is
/// `HerdEditorModel`'s; `onClose` says whether it was saved.
struct HerdEditorView: View {
    @ObservedObject var model: HerdEditorModel
    let onClose: (_ saved: Bool) -> Void

    /// The file as typed here; the model gets it, and gives it back when the form rewrites it.
    @State private var file = ""
    /// The name field, which holds a refused name until it is fixed.
    @State private var name = ""
    /// "Editar pelo formulário" on a file with comments.
    @State private var dropComments = false
    /// The file as the editor opened with it: closing over a change asks first.
    @State private var initial: String?
    @State private var discarding = false

    private var dirty: Bool { initial.map { model.text != $0 || file != $0 } ?? false }

    private var formDisabled: Bool { model.formLocked || model.saving || (model.losesComments && !dropComments) }
    private var terminal: HerdDocTerminal? { model.doc.terminals.first { $0.key == model.selected } }
    private var panel: HerdPanel? { model.doc.panels.first { $0.key == model.selected } }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(tr("Editar rebanho", "Edit herd"), subtitle: tr("formulário e arquivo mexem no mesmo rebanho", "the form and the file edit the same herd"))
            HStack(spacing: 0) {
                list.frame(width: 210).background(Color.collieSidebar)
                    .overlay(alignment: .trailing) { Rectangle().fill(Color.collieBorder).frame(width: 1) }
                VStack(alignment: .leading, spacing: 12) {
                    HerdMapView(herd: model.doc.mapHerd, selected: model.selected) { model.selected = $0 }.frame(height: 200)
                    HStack(alignment: .top, spacing: 14) {
                        ScrollView { fields.padding(.trailing, 6) }.frame(maxWidth: .infinity)
                        fileColumn.frame(maxWidth: .infinity)
                    }
                }
                .padding(16)
            }
            footer
        }
        .frame(width: 960, height: 660).background(Color.collieSurface)
        .onAppear { if initial == nil { initial = model.text }; file = model.text; name = model.selected ?? "" }
        .interactiveDismissDisabled(dirty || model.saving)
        .confirmationDialog(tr("Descartar o que foi editado?", "Discard what was edited?"), isPresented: $discarding) {
            Button(tr("Descartar", "Discard"), role: .destructive) { onClose(false) }
            Button(tr("Continuar editando", "Keep editing"), role: .cancel) {}
        }
        .onChange(of: model.text) { _, new in if new != file { file = new } }
        // the task reads `file` when it runs, so an older keystroke can never overwrite a newer one
        .onChange(of: file) { _, _ in Task { await model.textChanged(file) } }
        .onChange(of: model.losesComments) { _, loses in if !loses { dropComments = false } }
        .onChange(of: model.selected) { old, new in
            // first: the field leaves `old`, so no longer shows a name refused for it (even one equal to `new`)
            if let old { model.rename(old, to: old) }
            guard new != name else { return }
            name = new ?? ""
        }
    }

    // MARK: list

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                caption(tr("Rebanho", "Herd"))
                TextField(tr("Nome do rebanho", "Herd name"), text: Binding(get: { model.doc.name }, set: { v in model.edit { $0.name = v } }))
                    .collieField().disabled(formDisabled)
                TextField(tr("Descrição", "Description"), text: Binding(get: { model.doc.summary }, set: { v in model.edit { $0.summary = v } }))
                    .collieField().disabled(formDisabled)
                Toggle(tr("Pede cercado", "Asks for paddock"), isOn: Binding(get: { model.doc.wantsPaddock }, set: { v in model.edit { $0.wantsPaddock = v } }))
                    .toggleStyle(.checkbox).font(.collieUI(13)).foregroundStyle(Color.collieText).disabled(formDisabled)
                caption(tr("Terminais", "Terminals"))
                ForEach(model.doc.terminals, id: \.key) { t in
                    row(t.key, t.isShepherd ? "\(t.preset.rawValue) · \(tr("Pastor", "Shepherd"))" : t.preset.rawValue)
                }
                Button(tr("+ Terminal", "+ Terminal")) { model.addTerminal() }.disabled(formDisabled)
                caption(tr("Painéis", "Panels"))
                ForEach(model.doc.panels, id: \.key) { row($0.key, $0.pluginId) }
                Menu(tr("+ Painel", "+ Panel")) {
                    ForEach(HerdFormat.allowedState.keys.sorted(), id: \.self) { id in Button(id) { model.addPanel(id) } }
                }
                .disabled(formDisabled)
            }
            .buttonStyle(CollieButtonStyle(.secondary))
            .padding(12)
        }
    }

    private func row(_ key: String, _ detail: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button { model.selected = key } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: key).font(.collieMono(12, .medium)).foregroundStyle(Color.collieText)
                Text(verbatim: detail).font(.collieMono(11)).foregroundStyle(Color.collieMuted)
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 6)
            .background(shape.fill(model.selected == key ? Color.collieRaised : .clear))
            .overlay(shape.strokeBorder(model.selected == key ? Color.collieAccent : .clear, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    // MARK: fields

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.losesComments && !dropComments && !model.formLocked {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("O arquivo tem comentários. Mudar pelo formulário reescreve o arquivo e os perde.",
                            "The file has comments. Changing it in the form rewrites the file and drops them."))
                        .font(.collieUI(12)).foregroundStyle(Color.collieAttention).fixedSize(horizontal: false, vertical: true)
                    Button(tr("Editar pelo formulário", "Edit in the form")) { dropComments = true }.buttonStyle(CollieButtonStyle(.secondary))
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).collieCard(highlight: .collieAttention)
            }
            Group {
                if let key = model.selected, terminal != nil || panel != nil {
                    caption(tr("Nome", "Name"))
                    TextField(tr("a-z, 0-9 e hífen", "a-z, 0-9 and hyphen"), text: $name).collieField(mono: true)
                        .onChange(of: name) { _, new in if let k = model.selected { model.rename(k, to: new) } }
                    if let t = terminal { terminalFields(t) }
                    if let p = panel { CollieTag(p.pluginId, tone: .neutral) }
                    leashChips(key)
                    Button(tr("Remover", "Remove")) { model.remove(key) }.buttonStyle(CollieButtonStyle(.secondary))
                }
                HerdTextsEditor(title: tr("Contexto de todos os terminais", "Context for every terminal"), items: model.doc.context) { v in
                    model.edit { $0.context = v }
                }
            }
            .disabled(formDisabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func terminalFields(_ t: HerdDocTerminal) -> some View {
        caption(tr("Agente", "Agent"))
        Picker(tr("Agente", "Agent"), selection: Binding(get: { t.preset }, set: { v in
            editTerminal(t.key) { $0.preset = v; if v != .custom { $0.command = nil } }
        })) {
            ForEach(Preset.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
        }
        .labelsHidden()
        if t.preset == .custom {
            caption(tr("Comando", "Command"))
            HerdCodeText(text: Binding(get: { t.command ?? "" }, set: { v in
                editTerminal(t.key) { $0.command = v.replacingOccurrences(of: "\n", with: " ") }
            }), label: tr("Comando", "Command"), field: true, singleLine: true)
                .boxed(height: 30).id("command-\(t.key)")
        }
        Toggle(tr("É Pastor (delega aos terminais ligados a ele)", "Is a Shepherd (delegates to the terminals leashed to it)"),
               isOn: Binding(get: { t.isShepherd }, set: { model.setShepherd(t.key, $0) }))
            .toggleStyle(.checkbox).font(.collieUI(13)).foregroundStyle(Color.collieText)
        HerdTextsEditor(title: tr("Regras (como age)", "Rules (how it acts)"), items: t.rules) { v in editTerminal(t.key) { $0.rules = v } }
            .id("rules-\(t.key)")
        HerdTextsEditor(title: tr("Contexto (no que trabalha)", "Context (what it works on)"), items: t.context) { v in editTerminal(t.key) { $0.context = v } }
            .id("context-\(t.key)")
        caption(tr("Prompt inicial (opcional)", "Initial prompt (optional)"))
        HerdCodeText(text: Binding(get: { t.prompt ?? "" }, set: { v in editTerminal(t.key) { $0.prompt = v.isEmpty ? nil : v } }),
                     label: tr("Prompt inicial", "Initial prompt"), field: true)
            .boxed(height: 72).id("prompt-\(t.key)")
        Text(tr("Sem prompt, o terminal abre parado.", "Without a prompt, the terminal opens idle."))
            .font(.collieUI(12)).foregroundStyle(Color.collieMuted)
    }

    /// Terminals leash to anything; a panel only to terminals.
    @ViewBuilder private func leashChips(_ key: String) -> some View {
        let others = model.doc.terminals.map(\.key).filter { $0 != key }
            + (terminal == nil ? [] : model.doc.panels.map(\.key))
        caption(tr("Guias: ligado a", "Leashes: connected to"))
        if others.isEmpty {
            Text(tr("adicione outro terminal", "add another terminal")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(others, id: \.self) { other in
                let on = model.doc.leashes.contains { Set($0) == [key, other] }
                Toggle(isOn: Binding(get: { on }, set: { _ in model.toggleLeash(key, other) })) {
                    Text(verbatim: other).font(.collieMono(11)).lineLimit(1)
                }
                .toggleStyle(.button)
            }
        }
    }

    private func editTerminal(_ key: String, _ change: (inout HerdDocTerminal) -> Void) {
        model.edit { doc in
            if let i = doc.terminals.firstIndex(where: { $0.key == key }) { change(&doc.terminals[i]) }
        }
    }

    // MARK: file and footer

    private var fileColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            caption(tr("Arquivo (edite aqui também)", "File (edit here too)"))
            HerdCodeText(text: $file, label: tr("Arquivo do rebanho", "Herd file"))
                .boxed().disabled(model.saving)
            if let error = model.error {
                Text(verbatim: error).font(.collieUI(12)).foregroundStyle(Color.collieDanger).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if model.formLocked {
                    Button(tr("Conferir de novo", "Check again")) { Task { await model.textChanged(file) } }
                        .buttonStyle(CollieButtonStyle(.secondary))
                }
            }
            ForEach(model.draftWarnings + model.warnings, id: \.self) {
                Text(verbatim: $0).font(.collieUI(12)).foregroundStyle(Color.collieAttention).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.collieBorder).frame(height: 1)
            HStack(spacing: 8) {
                Spacer()
                Button(tr("Cancelar", "Cancel")) { if dirty { discarding = true } else { onClose(false) } }.keyboardShortcut(.cancelAction).disabled(model.saving)
                if model.idTaken {
                    Button(tr("Substituir", "Replace")) { save(replace: true) }.disabled(model.saving || model.formLocked)
                }
                // not the default action: Enter in a field never saves
                Button(model.saving ? tr("Salvando…", "Saving…") : tr("Salvar rebanho", "Save herd")) { save(replace: false) }
                    .buttonStyle(CollieButtonStyle(.primary)).disabled(model.saving || model.formLocked)
            }
            .buttonStyle(CollieButtonStyle(.secondary)).padding(.horizontal, 20).padding(.vertical, 12)
        }
    }

    private func save(replace: Bool) {
        Task { if await model.save(replace: replace) { onClose(true) } }
    }

    private func caption(_ title: String) -> some View {
        Text(title.uppercased()).font(.collieMono(11)).kerning(1.2).foregroundStyle(Color.collieMuted).accessibilityAddTraits(.isHeader)
    }
}

/// Rules or context: `{file}` items show their path (read only); inline text is edited in place.
private struct HerdTextsEditor: View {
    let title: String
    let items: [HerdText]
    let set: ([HerdText]) -> Void

    var body: some View {
        let inline = items.indices.filter { if case .inline = items[$0] { true } else { false } }
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.collieMono(11)).kerning(1.2).foregroundStyle(Color.collieMuted)
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                switch item {
                case .file(let path):
                    Text(verbatim: "{file: \(path)}").font(.collieMono(11)).foregroundStyle(Color.collieSecondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                case .inline:
                    if inline.count > 1 { editor(at: i) }
                }
            }
            // one editor, there or not yet, so typing the first character keeps the focus
            if inline.count <= 1 { editor(at: inline.first) }
        }
    }

    private func editor(at index: Int?) -> some View {
        HerdCodeText(text: Binding(
            get: { if let index, index < items.count, case .inline(let s) = items[index] { s } else { "" } },
            set: { v in
                var new = items
                if let index, index < new.count {
                    if v.isEmpty { new.remove(at: index) } else { new[index] = .inline(v) }
                } else if !v.isEmpty { new.append(.inline(v)) }
                set(new)
            }), label: title, field: true)
            .boxed(height: 64)
    }
}

/// Monospaced text view with every automatic substitution off (quotes, dashes, spelling): what is typed is what is
/// saved. `field`: Tab moves the focus (in the file it is typed). `singleLine`: Return does nothing.
// ponytail: the theme editor has its own private copy; share one when either needs more.
struct HerdCodeText: NSViewRepresentable {
    @Binding var text: String
    let label: String
    var field = false
    var singleLine = false

    /// The border around it; `height` nil: whatever is left.
    func boxed(height: CGFloat? = nil) -> some View {
        frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.collieBorder, lineWidth: 1))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let tv = scroll.documentView as? NSTextView else { return scroll }
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textColor = CollieColor.text
        tv.insertionPointColor = CollieColor.accent
        tv.backgroundColor = CollieColor.sunken
        tv.drawsBackground = true
        tv.textContainerInset = NSSize(width: 6, height: 7)
        tv.string = text
        scroll.drawsBackground = true
        scroll.backgroundColor = CollieColor.sunken
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.view = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        tv.isEditable = context.environment.isEnabled
        tv.alphaValue = context.environment.isEnabled ? 1 : 0.5
        tv.setAccessibilityLabel(label)
        guard tv.string != text else { return }
        let at = min(tv.selectedRange().location, (text as NSString).length)
        tv.string = text
        tv.setSelectedRange(NSRange(location: at, length: 0))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var view: HerdCodeText
        init(_ view: HerdCodeText) { self.view = view }
        func textDidChange(_ notification: Notification) {
            if let tv = notification.object as? NSTextView { view.text = tv.string }
        }
        func textView(_ tv: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertTab(_:)) where view.field: tv.window?.selectNextKeyView(tv)
            case #selector(NSResponder.insertBacktab(_:)) where view.field: tv.window?.selectPreviousKeyView(tv)
            case #selector(NSResponder.insertNewline(_:)) where view.singleLine: break
            default: return false
            }
            return true
        }
    }
}
