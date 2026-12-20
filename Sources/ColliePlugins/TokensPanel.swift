import AppKit
import Foundation
import CollieCore
import CollieProtocol
import CollieTheme
import SwiftUI

/// The Tokens plug-in (token cost visualizer): docked in the main window, over `tokens.*`. No agent commands (agents use
/// `collie tokens` and the `token_usage` tool). Counts only, never money; measured values solid, estimated hatched.
@MainActor public final class TokensPanel: PluginPanelView {
    let model: TokensModel
    public let view: NSView
    public init(panel: Panel, host: PanelHostContext) {
        model = TokensModel(call: host.call)
        view = NSHostingView(rootView: TokensPanelView(model: model))
    }
    public func handle(_ command: String, _ args: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        throw ProtocolError(code: .notFound, message: "tokens has no commands")
    }
    public func close() { model.setVisible(false) }
}

private extension Color {
    static var tkInput: Color { .collieSecondary }
    static var tkOutput: Color { .collieAttention }
    static var tkCacheRead: Color { .collieMuted.opacity(0.55) }
    static var tkCacheWrite: Color { .collieDanger.opacity(0.62) }
}

struct TokensPanelView: View {
    @ObservedObject var model: TokensModel
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    sessionColumn.frame(width: 262)
                    Rectangle().fill(Color.collieBorder).frame(width: 1)
                    main
                }
                .frame(minWidth: 820)
                VStack(spacing: 0) {
                    picker.padding(.horizontal, 14).padding(.top, 12)
                    main
                }
            }
            footer
        }
        .background(Color.collieSurface)
        .onAppear { model.setVisible(true) }
        .onDisappear { model.setVisible(false) }
        .confirmationDialog(tr("Apagar as contagens de todas as sessões? As transcrições do agente não são tocadas.", "Delete the counts of every session? The agent's transcripts are not touched."),
                            isPresented: $confirmClear) {
            Button(tr("Apagar", "Delete"), role: .destructive) { Task { await model.clearHistory() } }
            Button(tr("Cancelar", "Cancel"), role: .cancel) {}
        }
    }

    // MARK: sessions

    private var sessionColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text(tr("Sessões", "Sessions")).font(.collieUI(11)).foregroundStyle(Color.collieMuted).padding(.horizontal, 6).padding(.bottom, 4)
                ForEach(model.sessions) { s in sessionRow(s) }
            }
            .padding(.horizontal, 8).padding(.vertical, 10)
        }
        .background(Color.collieSidebar)
    }

    private func sessionRow(_ s: TokensModel.Summary) -> some View {
        let on = s.session == model.selectedSession
        return Button { Task { await model.select(s.session) } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: Self.title(s.agent, s.model)).font(.collieUI(13, .semibold)).foregroundStyle(Color.collieText).lineLimit(1)
                    Text(verbatim: Self.subtitle(s)).font(.collieMono(10.5)).foregroundStyle(Color.collieMuted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if s.usage == "real" {
                    Text(verbatim: TokensModel.tokens(Int(s.relativeIndex.rounded()))).font(.collieMono(12)).monospacedDigit().foregroundStyle(Color.collieText)
                } else {
                    Text(tr("só Collie", "Collie only")).font(.collieMono(10.5)).foregroundStyle(Color.collieMuted)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(on ? Color.collieRaised : .clear, in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(on ? Color.collieAccent.opacity(0.45) : .clear))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var picker: some View {
        Picker(tr("Sessão", "Session"), selection: Binding(get: { model.selectedSession ?? "" }, set: { s in Task { await model.select(s) } })) {
            ForEach(model.sessions) { s in Text(verbatim: Self.title(s.agent, s.model) + " · " + Self.subtitle(s)).tag(s.session) }
        }
        .labelsHidden()
        .disabled(model.sessions.isEmpty)
    }

    static func title(_ agent: String, _ model: String?) -> String { model.map { m in agent + " · " + m } ?? agent }
    static func subtitle(_ s: TokensModel.Summary) -> String {
        let f = RelativeDateTimeFormatter(); f.locale = MemoryPanelModel.ptBR; f.unitsStyle = .short
        return "#" + s.session + " · " + f.localizedString(for: Date(timeIntervalSince1970: s.last), relativeTo: Date()) + " · " + tr("\(s.turns) turnos", "\(s.turns) turns")
    }

    // MARK: main column

    private var main: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let e = model.error { Text(verbatim: e).font(.collieUI(12)).foregroundStyle(Color.collieDanger) }
                if model.paused {
                    Text(tr("Captura pausada: nenhuma contagem nova é gravada até retomar.", "Capture paused: no new counts are written until you resume."))
                        .font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                        .padding(.horizontal, 10).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.collieAttentionTint, in: .rect(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.collieAttention.opacity(0.4)))
                }
                switch model.display {
                case .loading: ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                case .empty: empty
                case .report(let r): report(r)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.collieSurface)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.bar").font(.system(size: 26)).foregroundStyle(Color.collieMuted)
            Text(TokensModel.emptyTitle).font(.collieUI(15, .semibold)).foregroundStyle(Color.collieText)
            Text(TokensModel.emptyDetail).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary).multilineTextAlignment(.center)
        }
        .padding(.vertical, 34).padding(.horizontal, 20).frame(maxWidth: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.collieBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    @ViewBuilder private func report(_ r: TokensModel.Report) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: Self.title(r.agent, r.model)).font(.collieUI(16, .semibold)).foregroundStyle(Color.collieText)
            Text(verbatim: "#" + r.session + " · " + tr("\(r.turns) turnos", "\(r.turns) turns")).font(.collieMono(11.5)).foregroundStyle(Color.collieMuted)
        }
        if let n = TokensModel.usageNote(r) { missing(n) }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
            spentCard(r); windowCard(r); balanceCard(r)
        }
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) { weighed(r); compared(r) }.frame(minWidth: 640)
            VStack(alignment: .leading, spacing: 14) { weighed(r); compared(r) }
        }
    }

    private func missing(_ n: TokensModel.Missing) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(n.title).font(.collieUI(12, .semibold)).foregroundStyle(Color.collieTextSecondary)
            Text(n.detail).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
        }
        .padding(.horizontal, 10).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.collieBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    // MARK: cards

    private func card<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.collieUI(11, .semibold)).foregroundStyle(Color.collieMuted).textCase(.uppercase)
            content()
        }
        .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.collieSunken, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.collieBorderSoft))
    }

    private func big(_ value: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: value).font(.collieMono(22)).monospacedDigit().foregroundStyle(Color.collieText)
            Text(unit).font(.collieUI(11.5)).foregroundStyle(Color.collieMuted)
        }
    }

    private func spentCard(_ r: TokensModel.Report) -> some View {
        card(tr("Gasto", "Spent")) {
            if r.usage != "real" {
                Text(tr("sem dados de uso do agente", "no usage data from the agent")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
            } else {
                let t = r.totals
                let parts: [(String, Int, Color)] = [(tr("entrada nova", "new input"), t.input, .tkInput), (tr("saída", "output"), t.output, .tkOutput),
                                                     (tr("cache lido", "cache read"), t.cacheRead, .tkCacheRead), (tr("cache escrito", "cache write"), t.cacheWrite, .tkCacheWrite)]
                big(TokensModel.tokens(t.sum), tr("tokens", "tokens"))
                StackBar(parts: parts.map { ($0.1, $0.2) })
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(parts.indices, id: \.self) { i in
                        let p = parts[i]
                        HStack(spacing: 7) {
                            RoundedRectangle(cornerRadius: 2).fill(p.2).frame(width: 9, height: 9)
                            Text(p.0).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                            Spacer(minLength: 4)
                            Text(verbatim: TokensModel.tokens(p.1)).font(.collieMono(12)).monospacedDigit().foregroundStyle(Color.collieText)
                        }
                    }
                }
                Divider()
                HStack(spacing: 6) {
                    Text(tr("índice de custo relativo", "relative cost index")).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                    TagChip(text: tr("aproximação", "approximation"), estimated: true)
                        .help(tr("Pesos sobre a entrada nova: cache lido 0,1×, cache escrito 1,25×, saída 5×. Serve só para comparar sessões entre si.",
                                 "Weights against new input: cache read 0.1×, cache write 1.25×, output 5×. Only for comparing sessions with each other."))
                    Spacer(minLength: 4)
                    Text(verbatim: TokensModel.tokens(Int(r.relativeIndex.rounded()))).font(.collieMono(13)).monospacedDigit().foregroundStyle(Color.collieText)
                }
            }
        }
    }

    private func windowCard(_ r: TokensModel.Report) -> some View {
        card(tr("Janela", "Window")) {
            if r.usage != "real" {
                Text(tr("tamanho da janela indisponível sem o uso do agente", "window size unavailable without the agent's usage")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
            } else {
                big(TokensModel.tokens(r.window), r.windowLimit.map { l in "/ " + TokensModel.tokens(l) } ?? tr("tokens", "tokens"))
                if let f = r.windowFraction {
                    let tint: Color = f > 0.85 ? .collieDanger : f > 0.6 ? .collieAttention : .collieSecondary
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.collieBorder)
                            Capsule().fill(tint).frame(width: g.size.width * min(max(f, 0), 1))
                        }
                    }
                    .frame(height: 10)
                    Text(tr("\(TokensModel.percent(f)) do limite do modelo", "\(TokensModel.percent(f)) of the model limit")).font(.collieUI(11.5)).foregroundStyle(Color.collieTextSecondary)
                } else {
                    Text(tr("limite do modelo desconhecido", "model limit unknown")).font(.collieUI(11.5)).foregroundStyle(Color.collieMuted)
                }
                Text(tr("a janela é o que a última chamada levou de contexto", "the window is the context the last call carried")).font(.collieUI(11)).foregroundStyle(Color.collieMuted)
            }
        }
    }

    private func balanceCard(_ r: TokensModel.Report) -> some View {
        let f = TokensModel.balanceFigures(r), note = TokensModel.balanceNote(r)
        return card(tr("Saldo do Collie", "Collie balance")) {
            if !f.rows.isEmpty {
                VStack(alignment: .leading, spacing: 5) { ForEach(f.rows, id: \.label) { x in figureRow(x, signed: false) } }
                Divider()
                VStack(alignment: .leading, spacing: 5) { ForEach(f.totals, id: \.label) { x in figureRow(x, signed: true) } }
                if let b = r.balance, b.rotations > 0 {   // some of it is an estimate: say how
                    Text(tr("Estimativa: (janela antes − janela depois da rotação) × as chamadas da sessão seguinte.",
                            "Estimate: (window before − window after the rotation) × the calls of the next session."))
                        .font(.collieUI(11)).foregroundStyle(Color.collieMuted)
                }
            }
            Text(note.text).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 8)
                .overlay(alignment: .leading) { Rectangle().fill(note.negative ? Color.collieDanger : Color.collieAccent).frame(width: 2) }
            HStack(spacing: 12) {
                TagChip(text: tr("medido", "measured"), estimated: false)
                TagChip(text: tr("estimado", "estimated"), estimated: true)
            }
        }
    }

    private func figureRow(_ x: TokensModel.Figure, signed: Bool) -> some View {
        // split out: one expression timed out the type checker
        let labelColor: Color = signed ? .collieText : .collieTextSecondary
        let valueColor: Color = !signed ? .collieText : x.value < 0 ? .collieDanger : x.value > 0 ? .collieAccent : .collieText
        let value: String = signed ? TokensModel.signed(x.value) : TokensModel.tokens(x.value)
        let spoken: String = "\(x.label): \(TokensModel.signed(x.value)), \(x.tag)"
        let labelSize: CGFloat = signed ? 12.5 : 12
        let valueSize: CGFloat = signed ? 14 : 12.5
        return HStack(spacing: 6) {
            Text(x.label).font(.collieUI(labelSize)).foregroundStyle(labelColor)
            if x.estimated { TagChip(text: x.tag, estimated: true) }
            Spacer(minLength: 4)
            Text(verbatim: value)
                .font(.collieMono(valueSize)).monospacedDigit()
                .foregroundStyle(valueColor)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background { FigureFill(estimated: x.estimated) }
                .accessibilityLabel(spoken)
        }
    }

    // MARK: lower sections

    private func weighed(_ r: TokensModel.Report) -> some View {
        let items = TokensModel.weighed(r)
        return VStack(alignment: .leading, spacing: 6) {
            Text(tr("O que pesou", "What weighed most")).font(.collieUI(12, .semibold)).foregroundStyle(Color.collieText)
            if r.usage != "real" {
                Text(tr("Precisa do uso do agente.", "Needs the agent's usage.")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
            } else if items.isEmpty {
                Text(tr("nada fora do comum nesta sessão", "nothing out of the ordinary in this session")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
            }
            ForEach(items) { w in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "#\(w.call + 1)").font(.collieMono(11.5)).foregroundStyle(Color.collieText).frame(width: 44, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(w.kind).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                        Text(w.detail).font(.collieUI(11)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    if let v = w.value { Text(verbatim: v).font(.collieMono(12)).monospacedDigit().foregroundStyle(Color.collieText) }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func compared(_ r: TokensModel.Report) -> some View {
        let line = TokensModel.comparisonLine(r), c = r.comparison
        return VStack(alignment: .leading, spacing: 6) {
            Text(tr("Comparada às suas últimas sessões", "Compared to your last sessions")).font(.collieUI(12, .semibold)).foregroundStyle(Color.collieText)
            if r.usage != "real" {
                Text(tr("Precisa do uso do agente.", "Needs the agent's usage.")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
            } else if c.state == "ok", let ratio = c.ratio {
                Text(line.headline).font(.collieUI(12.5)).foregroundStyle(Color.collieText)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.collieBorder)
                        Capsule().fill(ratio > 1.1 ? Color.collieAttention : Color.collieAccent).frame(width: g.size.width * min(ratio / 2, 1))
                        Rectangle().fill(Color.collieText).frame(width: 2, height: 16).offset(x: g.size.width / 2 - 1)   // the median: 1×
                    }
                }
                .frame(height: 8).padding(.vertical, 4)
                Text(line.detail).font(.collieMono(10.5)).foregroundStyle(Color.collieMuted)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(line.headline).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                    HStack(spacing: 4) {
                        ForEach(0..<5, id: \.self) { i in Capsule().fill(i < c.baseSessions ? Color.collieSecondary : Color.collieBorder).frame(height: 6) }
                    }
                    Text(line.detail).font(.collieUI(11.5)).foregroundStyle(Color.collieMuted)
                }
                .padding(12)
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.collieBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: footer

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.collieBorder).frame(height: 1)
            HStack(spacing: 10) {
                Image(systemName: "lock").font(.system(size: 11)).foregroundStyle(Color.collieMuted).accessibilityHidden(true)
                Text(tr("Tudo fica nesta máquina. Só contagens, nunca texto.", "Everything stays on this machine. Counts only, never text."))
                    .font(.collieUI(11.5)).foregroundStyle(Color.collieMuted).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 6)
                Menu(tr("Privacidade", "Privacy")) {
                    Button(tr("Apagar histórico de tokens", "Delete token history"), role: .destructive) { confirmClear = true }
                    Button(model.paused ? tr("Retomar a captura", "Resume capture") : tr("Pausar a captura", "Pause capture")) {
                        Task { await model.setPaused(!model.paused) }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize().font(.collieUI(11.5))
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
        }
        .background(Color.collieSurface)
    }
}

/// The four kinds of the session's tokens in one bar.
private struct StackBar: View {
    let parts: [(Int, Color)]
    var body: some View {
        let total = max(parts.reduce(0) { $0 + $1.0 }, 1)
        GeometryReader { g in
            HStack(spacing: 0) {
                ForEach(parts.indices, id: \.self) { i in parts[i].1.frame(width: g.size.width * CGFloat(parts[i].0) / CGFloat(total)) }
            }
        }
        .frame(height: 8).clipShape(Capsule()).background(Capsule().fill(Color.collieBorder))
        .accessibilityHidden(true)
    }
}

/// Measured: a solid fill and border. Estimated: hatched with a dashed border (the preview's `.meas` / `.est`).
private struct FigureFill: View {
    let estimated: Bool
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        if estimated {
            Hatch().stroke(Color.collieSecondary.opacity(0.3), lineWidth: 1.5).clipShape(shape)
                .overlay(shape.strokeBorder(Color.collieSecondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
        } else {
            shape.fill(Color.collieText.opacity(0.07)).overlay(shape.strokeBorder(Color.collieText.opacity(0.22)))
        }
    }
}

private struct TagChip: View {
    let text: String, estimated: Bool
    var body: some View {
        Text(text).font(.collieMono(10)).foregroundStyle(estimated ? Color.collieSecondary : Color.collieMuted)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background { FigureFill(estimated: estimated) }
    }
}

/// Diagonal lines 5 pt apart, for the hatched (estimated) fill.
private struct Hatch: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(), x = r.minX - r.height
        while x < r.maxX { p.move(to: CGPoint(x: x, y: r.maxY)); p.addLine(to: CGPoint(x: x + r.height, y: r.minY)); x += 5 }
        return p
    }
}
