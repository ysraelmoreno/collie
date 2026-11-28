import CollieCore
import AppKit
import Foundation
import CollieNetwork
import CollieTheme
import SwiftUI

/// Bar (emulator, Interceptar/Parar, status, Limpar, filter), notices, then the live list beside the selected flow.
struct NetworkView: View {
    @ObservedObject var model: NetworkPanelModel
    @State private var tab = PanelTab.flows
    enum PanelTab: Hashable { case flows, rules }

    var body: some View {
        VStack(spacing: 0) {
            if let h = model.host { hostBanner(h) }
            bar
            if !model.targets.isEmpty { TargetChips(model: model) }
            if let step = model.targets.first(where: { $0.id == model.serial })?.step, !model.allTargets {
                notice(step, tone: .collieAttention, icon: "info.circle")
            }
            if let e = model.error ?? model.pollError { notice(e, tone: .collieDanger, icon: "exclamationmark.triangle") }
            if !model.restartSuggested.isEmpty {
                notice(tr("Reinicie \(model.restartSuggested.joined(separator: ", ")) no emulador para que leia a CA do Collie.", "Restart \(model.restartSuggested.joined(separator: ", ")) on the emulator so it reads Collie's CA."),
                       tone: .collieAttention, icon: "arrow.clockwise")
            }
            if let n = model.offNotice { notice(n, tone: .collieAttention, icon: "power") }
            Rectangle().fill(Color.collieBorder).frame(height: 1)
            if tab == .rules { RulesList(model: model) } else {
                HSplitView {
                    FlowList(model: model).frame(minWidth: 320)
                    FlowDetailView(model: model).frame(minWidth: 300)
                }
            }
        }
        .background(Color.collieSurface)
        .task { await model.loadRules(); await model.pollLoop() }   // on screen only: cancelled when the view leaves its window
    }

    static func hostLine(_ h: NetworkPanelModel.HostBanner) -> String {
        let hosts: String = (h.hosts ?? []).joined(separator: ", ")
        let flows: String = tr("\(h.flows ?? 0) fluxos", "\(h.flows ?? 0) flows")
        let yes: String = (h.caTrusted ?? false) ? tr("sim", "yes") : tr("não", "no")
        let ca: String = tr("CA do Collie confiada: ", "Collie's CA trusted: ") + yes
        let warn: String = (h.caWarnings ?? []).map { " · " + $0 }.joined()
        guard h.attached else { return (h.caWarnings ?? []).joined(separator: " · ") }   // n10: off, a CA still trusted
        return tr("Hosts permitidos: ", "Allowed hosts: ") + hosts + " · " + flows + " · " + ca + warn
    }

    /// n5: while the whole Mac goes through Collie's proxy: what is opened, how much was kept, and the way out.
    private func hostBanner(_ h: NetworkPanelModel.HostBanner) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield").foregroundStyle(Color.collieDanger)
            VStack(alignment: .leading, spacing: 2) {
                Text(h.attached ? tr("Interceptando o Mac inteiro", "Intercepting the whole Mac") : tr("Modo host desligado", "Host mode off")).font(.collieUI(13, .semibold)).foregroundStyle(Color.collieText)
                Text(Self.hostLine(h))
                    .font(.collieUI(12)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(h.attached ? tr("Desligar", "Turn off") : tr("Remover CA", "Remove CA")) { Task { await model.detachHost() } }
                .buttonStyle(CollieButtonStyle(.primary))
            if h.attached {
                Button(tr("Desligar e manter CA", "Turn off, keep CA")) { Task { await model.detachHost(keepCA: true) } }
                    .buttonStyle(CollieButtonStyle(.quiet))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.collieDanger.opacity(0.14))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tr("Modo host ligado: o Mac inteiro passa pelo proxy do Collie", "Host mode on: the whole Mac goes through Collie's proxy"))
    }

    private var bar: some View {
        HStack(spacing: 8) {
            if model.targets.isEmpty { emulatorPicker }   // an older daemon without network.targets
            if model.serial == "host", !model.attached {
                TextField(tr("hosts permitidos (api.ex.com,*.ex.dev)", "allowed hosts (api.ex.com,*.ex.dev)"), text: $model.hostOnly)
                    .collieField().frame(width: 220).accessibilityLabel(tr("Hosts permitidos do modo host", "Host mode allowed hosts"))
            }
            Button { Task { await model.refresh(); await model.loadTargets() } } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(CollieButtonStyle(.quiet)).disabled(model.busy)
                .accessibilityLabel(tr("Recarregar alvos", "Reload targets"))
            Button(model.attached ? tr("Parar", "Stop") : tr("Interceptar", "Intercept")) { Task { await model.toggle() } }
                .buttonStyle(CollieButtonStyle(model.attached ? .secondary : .primary))
                .disabled(model.serial == nil || model.busy || model.allTargets
                          || (model.serial == "host" && !model.attached && model.hostOnly.trimmingCharacters(in: .whitespaces).isEmpty))
                .accessibilityLabel(model.attached ? tr("Parar a interceptação", "Stop intercepting") : tr("Interceptar o tráfego do alvo", "Intercept the target's traffic"))
            status
            if model.pendingDetach { CollieTag(tr("restaurando emulador", "restoring emulator"), tone: .attention) }
            if model.dropped > 0 { CollieTag(tr("\(model.dropped) perdidas", "\(model.dropped) dropped"), tone: .attention) }
            if let on = model.onLabel { CollieTag(on, tone: .attention) }
            Spacer(minLength: 8)
            tabs
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var emulatorPicker: some View {
        Group {
            Picker(tr("Emulador", "Emulator"), selection: Binding(get: { model.serial ?? "" }, set: { s in Task { await model.select(serial: s) } })) {
                if model.emulators.isEmpty { Text(tr("Nenhum emulador", "No emulator")).tag("") }
                ForEach(model.emulators, id: \.self) { Text($0).tag($0) }
                if let s = model.serial, !model.emulators.contains(s) { Text(s).tag(s) }
            }
            .labelsHidden().frame(width: 160).disabled(model.busy || model.attached)
            .accessibilityLabel(tr("Emulador", "Emulator"))
        }
    }

    private var tabs: some View {
        HStack(spacing: 8) {
            Picker("", selection: $tab) {
                Text(tr("Fluxos", "Flows")).tag(PanelTab.flows)
                Text(tr("Regras (\(model.rules.count))", "Rules (\(model.rules.count))")).tag(PanelTab.rules)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 170).accessibilityLabel(tr("Fluxos ou regras de map local", "Flows or map-local rules"))
            .onChange(of: tab) { _, t in if t == .rules { Task { await model.loadRules() } } }
            TextField(tr("Filtrar host, caminho, método, status", "Filter host, path, method, status"), text: $model.filter)
                .collieField().frame(maxWidth: 280).accessibilityLabel(tr("Filtrar requisições", "Filter requests"))
            Button(tr("Limpar", "Clear")) { Task { await model.clear() } }
                .buttonStyle(CollieButtonStyle(.quiet)).disabled(!model.attached)
                .accessibilityLabel(tr("Limpar requisições capturadas", "Clear captured requests"))
        }
    }

    private var status: some View {
        Group {
            if model.busy { ProgressView().controlSize(.small) }
            else if model.attached { CollieTag(model.port.map { "proxy :\($0)" } ?? tr("interceptando", "intercepting"), tone: .accent) }
            else { CollieTag(tr("parado", "stopped"), tone: .neutral) }
        }
        .accessibilityLabel(model.attached ? tr("Interceptando\(model.port.map { ", porta \($0)" } ?? "")", "Intercepting\(model.port.map { ", port \($0)" } ?? "")") : tr("Parado", "Stopped"))
    }

    private func notice(_ text: String, tone: Color, icon: String) -> some View {
        Label(text, systemImage: icon).font(.collieUI(12)).foregroundStyle(tone).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6)
            .background(tone.opacity(0.08))
    }
}

/// n6: one chip per `network.targets` row, plus "Todos"; the state is a word and an icon, not only a color.
private struct TargetChips: View {
    @ObservedObject var model: NetworkPanelModel
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip(tr("Todos", "All"), detail: nil, icon: "square.stack", on: model.allTargets) { model.selectAll() }
                ForEach(model.targets) { t in
                    chip(t.label, detail: "\(t.kindText) · \(t.stateText)", icon: t.attached ? "dot.radiowaves.left.and.right" : t.state == "unavailable" ? "nosign" : "circle",
                         on: !model.allTargets && model.serial == t.id) { Task { await model.select(serial: t.id) } }
                        .help(t.step ?? t.stateText)
                        .disabled(model.busy)   // switching keeps every session: each chip reads its own status
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
    }

    private func chip(_ label: String, detail: String?, icon: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(label).font(.collieUI(12, on ? .semibold : .regular))
                if let detail { Text(detail).font(.collieUI(11)).foregroundStyle(Color.collieMuted) }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(on ? Color.collieRaised : Color.clear, in: Capsule())
            .overlay(Capsule().stroke(on ? Color.collieAccent : Color.collieBorder, lineWidth: on ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel([label, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension FlowTone {
    var color: Color {
        switch self {
        case .success: .collieAccent
        case .redirect: .collieSecondary
        case .clientError: .collieAttention
        case .serverError, .failed: .collieDanger
        case .pending, .tunneled: .collieMuted
        }
    }
}

/// The live list: method, status, host, path, size, duration.
private struct FlowList: View {
    @ObservedObject var model: NetworkPanelModel

    var body: some View {
        let rows = model.visible, column = model.showsTargetColumn
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if column { Text(tr("Alvo", "Target")).frame(width: 90, alignment: .leading) }
                Text(tr("Método", "Method")).frame(width: 56, alignment: .leading)
                Text("Status").frame(width: 44, alignment: .leading)
                Text(tr("Host / caminho", "Host / path")).frame(maxWidth: .infinity, alignment: .leading)
                Text(tr("Tamanho", "Size")).frame(width: 64, alignment: .trailing)
                Text(tr("Tempo", "Time")).frame(width: 60, alignment: .trailing)
            }
            .font(.collieMono(11, .medium)).foregroundStyle(Color.collieMuted)
            .padding(.horizontal, 12).padding(.vertical, 6)
            Rectangle().fill(Color.collieBorderSoft).frame(height: 1)
            if rows.isEmpty {
                Text(model.attached || model.allTargets ? tr("Aguardando requisições…", "Waiting for requests…") : tr("Escolha um alvo e clique em Interceptar.", "Pick a target and click Intercept."))
                    .font(.collieUI(13)).foregroundStyle(Color.collieMuted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { r in
                                FlowRowView(row: r, selected: model.selected == r.id, badge: model.mappedBadge(r.summary),
                                            target: column ? model.targetLabel(r.serial) : nil) { Task { await model.select(flow: r.id) } }
                            }
                        }
                    }
                    .onChange(of: rows.last?.id) { _, id in if model.selected == nil, let id { proxy.scrollTo(id, anchor: .bottom) } }
                }
            }
        }
        .background(Color.collieSunken)
    }
}

private struct FlowRowView: View {
    let row: FlowRow, selected: Bool, badge: String?, target: String?, action: () -> Void
    var body: some View {
        let s = row.summary, tone = NetworkPanelModel.tone(s), lead = NetworkPanelModel.emphasizesHost(row.serial)
        Button(action: action) {
            HStack(spacing: 8) {
                if let target { Text(target).lineLimit(1).truncationMode(.middle).frame(width: 90, alignment: .leading) }
                Text(s.method).font(.collieMono(12, .medium)).foregroundStyle(Color.collieText).frame(width: 56, alignment: .leading)
                Text(NetworkPanelModel.statusText(s)).font(.collieMono(12, .medium)).foregroundStyle(tone.color).frame(width: 44, alignment: .leading)
                HStack(spacing: 6) {
                    // n6: host and simulator mix every app: the destination host leads, in bold
                    (Text(s.host).foregroundStyle(lead ? Color.collieText : Color.collieTextSecondary).fontWeight(lead ? .semibold : nil)
                        + Text(s.path).foregroundStyle(lead ? Color.collieTextSecondary : Color.collieText))
                        .font(.collieMono(12)).lineLimit(1).truncationMode(.middle)
                    if let badge { CollieTag(badge, tone: .attention).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(NetworkPanelModel.size(s.size)).frame(width: 64, alignment: .trailing)
                Text(NetworkPanelModel.duration(s.durationMs)).frame(width: 60, alignment: .trailing)
            }
            .font(.collieMono(12)).foregroundStyle(Color.collieMuted)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(selected ? Color.collieRaised : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(target.map { $0 + ", " } ?? "")\(s.method) \(s.host)\(s.path), \(NetworkPanelModel.statusText(s))\(badge.map { ", \($0)" } ?? "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The selected flow: request line, status, timings, copy buttons, then Request/Response headers and body.
private struct FlowDetailView: View {
    @ObservedObject var model: NetworkPanelModel
    @State private var tab = Tab.response
    @State private var form: MapForm?
    enum Tab: String, CaseIterable { case request = "Request", response = "Response" }

    var body: some View {
        if let d = model.detail { content(d.flow, d) } else {
            Text(model.selected == nil ? tr("Selecione uma requisição.", "Select a request.") : tr("Carregando…", "Loading…"))
                .font(.collieUI(13)).foregroundStyle(Color.collieMuted).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func content(_ f: Flow, _ d: FlowDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(f.method).font(.collieMono(13, .semibold)).foregroundStyle(Color.collieText)
                Text(f.url).font(.collieMono(12)).foregroundStyle(Color.collieText).lineLimit(3).textSelection(.enabled)
            }
            HStack(spacing: 8) {
                let tone = NetworkPanelModel.tone(f.summary)
                CollieTag([NetworkPanelModel.statusText(f.summary), f.reason].compactMap { $0 }.joined(separator: " "),
                          tone: tone == .success ? .accent : tone == .clientError ? .attention : tone == .redirect ? .secondary
                              : tone == .serverError || tone == .failed ? .danger : .neutral)
                CollieTag(f.httpVersion, tone: .neutral)
                Text(Self.timing(f)).font(.collieMono(11)).foregroundStyle(Color.collieMuted).lineLimit(1)
            }
            HStack(spacing: 8) {
                // short labels: the detail column is narrow and "Copiar…" truncated both to the same text
                Button("URL") { model.copyURL() }.buttonStyle(CollieButtonStyle(.quiet)).accessibilityLabel(tr("Copiar URL", "Copy URL"))
                    .help(tr("Copiar URL", "Copy URL"))
                Button("cURL") { Task { await model.copyCurl() } }.buttonStyle(CollieButtonStyle(.secondary))
                    .accessibilityLabel(tr("Copiar como cURL", "Copy as cURL")).help(tr("Copiar como cURL", "Copy as cURL"))
                if f.status != nil {
                    Button(tr("Mapear", "Map")) { form = MapForm(d) }.buttonStyle(CollieButtonStyle(.quiet))
                        .accessibilityLabel(tr("Mapear esta resposta", "Map this response")).help(tr("Mapear esta resposta: responder no lugar do servidor", "Map this response: answer in the server's place"))
                }
                Spacer()
                Picker("", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 200).accessibilityLabel(tr("Request ou Response", "Request or Response"))
            }
            if let notice = model.mappedNotice(f.mappedBy) {
                HStack(spacing: 8) {
                    CollieTag("mapeado", tone: .attention)
                    Text(notice).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                }
            }
            if case .failed(let m) = f.state { Text(m).font(.collieMono(12)).foregroundStyle(Color.collieDanger).textSelection(.enabled) }
            let (headers, body, text, preview) = tab == .request ? (f.reqHeaders, f.reqBody, d.reqText, d.reqPreview) : (f.resHeaders, f.resBody, d.resText, d.resPreview)
            // ponytail: ~21 pt per header line; a value that wraps scrolls inside the cap
            ScrollView { HeadersTable(headers: headers).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(height: min(max(CGFloat(headers.count), 1) * 21, 160))
            BodyPane(captured: body, preview: preview) { if let s = NetworkPanelModel.fullBody(body, text: text) { NetworkPanelModel.copy(s) } }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: Binding(get: { form != nil }, set: { if !$0 { form = nil } })) {
            if let f = form {
                MapFormView(form: f, cancel: { form = nil }, save: { edited in form = nil; Task { await model.saveMap(edited) } })
            }
        }
    }

    /// "início 14:02:11 · TTFB 120 ms · total 340 ms".
    static func timing(_ f: Flow) -> String {
        let t = f.timing
        let ms = { (d: Date?) in d.map { NetworkPanelModel.duration(Int(($0.timeIntervalSince(t.start) * 1000).rounded())) } }
        return [tr("início ", "start ") + t.start.formatted(date: .omitted, time: .standard), ms(t.ttfb).map { "TTFB \($0)" }, ms(t.end).map { "total \($0)" }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private struct HeadersTable: View {
    let headers: [Header]
    var body: some View {
        if headers.isEmpty { Text(tr("Sem headers", "No headers")).font(.collieUI(12)).foregroundStyle(Color.collieMuted) } else {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(headers.indices, id: \.self) { i in
                    GridRow {
                        Text(headers[i].name).foregroundStyle(Color.collieTextSecondary)
                        Text(headers[i].value).foregroundStyle(Color.collieText)
                    }
                }
            }
            .font(.collieMono(12)).textSelection(.enabled)
        }
    }
}

private struct BodyPane: View {
    let captured: Body?, preview: BodyPreview, copy: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let b = captured, b.truncated {
                Label(tr("Corpo truncado: \(NetworkPanelModel.size(b.data.count)) de \(NetworkPanelModel.size(b.size)) capturados.", "Body truncated: \(NetworkPanelModel.size(b.data.count)) of \(NetworkPanelModel.size(b.size)) captured."),
                      systemImage: "scissors").font(.collieUI(12)).foregroundStyle(Color.collieAttention)
            }
            if preview.view != .empty {
                HStack(spacing: 8) {
                    if preview.isPartial {
                        Text(tr("Mostrando \(NetworkPanelModel.size(preview.shown)) de \(NetworkPanelModel.size(preview.total))", "Showing \(NetworkPanelModel.size(preview.shown)) of \(NetworkPanelModel.size(preview.total))"))
                            .font(.collieUI(12)).foregroundStyle(Color.collieAttention)
                    }
                    Spacer()
                    Button(tr("Copiar body", "Copy body"), action: copy).buttonStyle(CollieButtonStyle(.quiet)).accessibilityLabel(tr("Copiar body inteiro", "Copy the whole body"))
                }
            }
            switch preview.view {
            case .empty: Text(tr("Sem corpo", "No body")).font(.collieUI(12)).foregroundStyle(Color.collieMuted).frame(maxHeight: .infinity, alignment: .top)
            case .text(let s): BodyText(text: s, wraps: true, label: tr("Corpo", "Body"))
            case .hex(let s): BodyText(text: s, wraps: false, label: tr("Corpo em hexadecimal", "Body in hexadecimal"))
            }
        }
    }
}

/// `NSTextView`, not `Text`: SwiftUI lays out the whole string on the main thread (64 KB of hex took ~100 s in a debug
/// build); this one lays out what is on screen.
private struct BodyText: NSViewRepresentable {
    let text: String, wraps: Bool, label: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let t = scroll.documentView as? NSTextView else { return scroll }   // scrollableTextView() always holds one
        t.isEditable = false; t.isSelectable = true; t.isRichText = false
        t.font = CollieFont.mono(12); t.textColor = CollieColor.text; t.backgroundColor = CollieColor.sunken
        t.textContainerInset = NSSize(width: 6, height: 8)
        scroll.drawsBackground = false; scroll.hasHorizontalScroller = !wraps
        if !wraps {
            t.isHorizontallyResizable = true; t.autoresizingMask = [.height]
            t.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            t.textContainer?.widthTracksTextView = false
            t.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let t = scroll.documentView as? NSTextView else { return }
        t.setAccessibilityLabel(label)
        if t.string != text { t.string = text; t.scroll(.zero) }
    }
}

/// The map rules, in order (the first enabled match wins): on/off, what it answers, Remover.
private struct RulesList: View {
    @ObservedObject var model: NetworkPanelModel
    var body: some View {
        VStack(spacing: 0) {
            if model.rules.isEmpty {
                Text(tr("Nenhuma regra. Use Mapear no detalhe de um fluxo, ou collie network rule-add.", "No rules. Use Map in a flow's details, or collie network rule-add."))
                    .font(.collieUI(13)).foregroundStyle(Color.collieMuted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.rules) { r in
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(get: { r.enabled }, set: { on in Task { await model.setRule(r.id, enabled: on) } }))
                                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                                    .accessibilityLabel(tr("\(r.enabled ? "Desligar" : "Ligar") a regra \(r.name ?? r.id)", "\(r.enabled ? "Turn off" : "Turn on") rule \(r.name ?? r.id)"))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.name ?? r.id).font(.collieUI(13, .medium)).foregroundStyle(Color.collieText)
                                    Text(r.summary).font(.collieMono(12)).foregroundStyle(Color.collieTextSecondary).lineLimit(1).truncationMode(.middle)
                                    Text(model.ruleMeta(r)).font(.collieUI(11)).foregroundStyle(Color.collieMuted).lineLimit(1).truncationMode(.tail)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if r.empty { CollieTag(tr("toda requisição", "every request"), tone: .attention) }
                                Button(tr("Remover", "Remove")) { Task { await model.removeRule(r.id) } }.buttonStyle(CollieButtonStyle(.quiet))
                                    .accessibilityLabel(tr("Remover a regra \(r.name ?? r.id)", "Remove rule \(r.name ?? r.id)"))
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            Rectangle().fill(Color.collieBorderSoft).frame(height: 1)
                        }
                    }
                }
                HStack {
                    Text(tr("A primeira regra ligada que casa vence. Todas voltam desligadas quando o Collie abre.", "The first enabled rule that matches wins. All come back off when Collie opens."))
                        .font(.collieUI(12)).foregroundStyle(Color.collieMuted)
                    Spacer()
                    Button(tr("Remover todas", "Remove all")) { Task { await model.clearRules() } }.buttonStyle(CollieButtonStyle(.quiet))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
        .background(Color.collieSunken)
    }
}

/// "Mapear esta resposta", prefilled from the flow; Salvar sends `network.rule-add --from` with the edits.
private struct MapFormView: View {
    @State var form: MapForm
    let cancel: () -> Void, save: (MapForm) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Mapear esta resposta", "Map this response")).font(.collieUI(15, .semibold))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                row(tr("Nome", "Name")) { TextField(tr("PDP com desconto", "PDP with discount"), text: $form.name).collieField() }
                row(tr("Método", "Method")) { TextField(tr("qualquer", "any"), text: $form.method).collieField().frame(width: 100) }
                row("Host") { TextField(tr("qualquer (aceita *)", "any (accepts *)"), text: $form.host).collieField() }
                row(tr("Caminho", "Path")) { TextField(tr("qualquer (aceita *)", "any (accepts *)"), text: $form.path).collieField() }
                row("Query") { TextField(tr("k=v&k2=v2 (todas precisam estar)", "k=v&k2=v2 (all must be present)"), text: $form.query).collieField() }
                row(tr("Alvo", "Target")) {
                    TextField(tr("qualquer sessão", "any session"), text: Binding(get: { form.target ?? "" }, set: { form.target = $0.isEmpty ? nil : $0 }))
                        .collieField()
                }
                row(tr("Mapa remoto", "Map remote")) {
                    TextField(tr("vazio, ou https://localhost:3000 (vai como está)", "empty, or https://localhost:3000 (goes as is)"), text: $form.remote).collieField()
                }
                if form.remote.trimmingCharacters(in: .whitespaces).isEmpty { row(tr("Ação", "Action")) {
                    Picker("", selection: $form.drop) { Text(tr("Responder com…", "Respond with…")).tag(false); Text(tr("Cortar a conexão", "Drop the connection")).tag(true) }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 260)
                } }
                if !form.drop, form.remote.trimmingCharacters(in: .whitespaces).isEmpty { row("Status") { TextField("200", value: $form.status, format: .number).collieField().frame(width: 80) } }
                row(tr("Atraso (ms)", "Delay (ms)")) { TextField("0", value: $form.delayMs, format: .number).collieField().frame(width: 80) }
            }
            if !form.drop, form.remote.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(tr("Cabeçalhos (um por linha)", "Headers (one per line)")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
                TextEditor(text: $form.headers).font(.collieMono(12)).frame(height: 54).accessibilityLabel(tr("Cabeçalhos", "Headers"))
                Text(tr("Corpo (até 5 MiB, sem compressão)", "Body (up to 5 MiB, uncompressed)")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
                HStack(spacing: 8) {
                    Button(tr("Escolher arquivo…", "Choose file…")) {
                        let p = NSOpenPanel(); p.canChooseDirectories = false; p.allowsMultipleSelection = false
                        if p.runModal() == .OK, let u = p.url { form.bodyFile = u.path }
                    }
                    .buttonStyle(CollieButtonStyle(.quiet))
                    if let f = form.bodyFile {
                        Text(URL(fileURLWithPath: f).lastPathComponent).font(.collieMono(12)).foregroundStyle(Color.collieText)
                        Button(tr("Usar o corpo abaixo", "Use the body below")) { form.bodyFile = nil }.buttonStyle(CollieButtonStyle(.quiet))
                    }
                }
                if form.bodyFile != nil {
                    Text(tr("O arquivo vai como corpo, lido ao salvar.", "The file goes as the body, read on save.")).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                } else if form.body != nil {
                    TextEditor(text: Binding(get: { form.body ?? "" }, set: { form.body = $0 })).font(.collieMono(12)).frame(minHeight: 120)
                        .accessibilityLabel(tr("Corpo", "Body"))
                } else {
                    Text(tr("O corpo capturado (binário ou grande) vai como está.", "The captured body (binary or large) goes as is.")).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                }
            }
            if let w = form.warning { Label(w, systemImage: "exclamationmark.triangle").font(.collieUI(12)).foregroundStyle(Color.collieAttention) }
            HStack {
                Toggle(tr("Ligar agora", "Turn on now"), isOn: $form.enabled)
                Spacer()
                Button(tr("Cancelar", "Cancel"), action: cancel).buttonStyle(CollieButtonStyle(.quiet)).keyboardShortcut(.cancelAction)
                Button(tr("Salvar regra", "Save rule")) { save(form) }.buttonStyle(CollieButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 520)
    }

    private func row(_ label: String, @ViewBuilder _ field: () -> some View) -> some View {
        GridRow {
            Text(label).font(.collieUI(12)).foregroundStyle(Color.collieMuted).gridColumnAlignment(.trailing)
            field()
        }
    }
}
