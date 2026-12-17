import SwiftUI
import AppKit
import CollieTheme
import CollieCore

/// The palette's body in `@` mode: the prompt line, "planejando…", the plan (cards grouped by paddock, the whole task),
/// a question or an error, and each step's state while it runs.
struct AskView: View {
    let model: AskModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: CollieSpace.ml) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(CollieSpace.l)
            }
            .frame(maxHeight: 420)
            Rectangle().fill(CollieRole.border).frame(height: CollieStroke.hairline)
            Text(keys).collieText(.mono).foregroundStyle(CollieRole.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, CollieSpace.l).padding(.vertical, CollieSpace.m)
        }
        .frame(maxHeight: 480)
    }

    @ViewBuilder private var content: some View {
        switch model.bar.phase {
        case .typing:
            CollieEmptyState(symbol: CollieTier.accent.symbol, tr("↩ pedir ao Collie", "↩ ask Collie"))
        case .planning:
            HStack(spacing: CollieSpace.m) { ProgressView().collieDensity(.compact); line(tr("planejando…", "planning…"), CollieRole.muted) }
        case .question(let q):
            line(q, CollieRole.text)
        case .failed(let m):
            CollieBanner(.danger, m)
        case .plan(let plan):
            cards(plan.steps, states: nil)
        case .running(let states):
            cards(lastSteps, states: states)
        }
    }

    /// The steps of the run being shown (the plan the bar confirmed).
    private var lastSteps: [AskStep] { model.runSteps }

    private var keys: String {
        switch model.bar.phase {
        case .plan: tr("↩ executar · esc reescrever", "↩ run · esc rewrite")
        case .planning: tr("esc cancelar", "esc cancel")
        case .question, .failed: tr("↩ pedir · esc reescrever", "↩ ask · esc rewrite")
        case .running: model.bar.finished ? tr("esc fechar", "esc close") : tr("esc fechar (continua rodando)", "esc close (keeps running)")
        default: tr("↩ pedir · esc fechar", "↩ ask · esc close")
        }
    }

    private func line(_ s: String, _ color: Color) -> some View {
        Text(s).collieText(.body).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    /// One card per group (paddock), in the plan's order.
    private func cards(_ steps: [AskStep], states: [AskStepState]?) -> some View {
        let rows = Array(steps.enumerated()).compactMap { i, s in
            AskCatalog.actions.first { $0.id == s.action }.map { (i, $0.preview(s)) }
        }
        var groups: [String] = []
        for (_, p) in rows where !groups.contains(p.group) { groups.append(p.group) }
        return ForEach(groups, id: \.self) { g in
            CollieCard {
                VStack(alignment: .leading, spacing: CollieSpace.s) {
                    Text(g).collieText(.bodyStrong).foregroundStyle(CollieRole.text)
                    ForEach(rows.filter { $0.1.group == g }, id: \.0) { i, p in
                        row(p, state: states.flatMap { $0.indices.contains(i) ? $0[i] : nil })
                    }
                }
            }
        }
    }

    private func row(_ p: AskPreview, state: AskStepState?) -> some View {
        VStack(alignment: .leading, spacing: CollieSpace.xs) {
            HStack(spacing: CollieSpace.s) {
                if let state { Text(Self.mark(state)).collieText(.body) }
                Text(p.title).collieText(.body).foregroundStyle(CollieRole.text)
                if let d = p.detail { Text(Self.homeRelative(d)).collieText(.small).foregroundStyle(CollieRole.muted) }
            }
            if let b = p.body {
                Text(b).collieText(.body).foregroundStyle(CollieRole.text).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            switch state {
            case .failed(let m)?: CollieBanner(.danger, m)
            case .undelivered(let m)?:
                CollieBanner(.attention, tr("tarefa não entregue", "task not delivered"), message: m) {
                    if let b = p.body, let copy = CollieIconButton(.copy, label: tr("Copiar tarefa", "Copy task"),
                                                                     help: tr("Copiar tarefa", "Copy task"), action: {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(b, forType: .string)
                    }) { copy }
                }
            default: EmptyView()
            }
        }
    }

    static func mark(_ s: AskStepState) -> String {
        switch s {
        case .pending: "·"
        case .running: "…"
        case .done: "✓"
        case .undelivered: "!"
        case .failed: "✗"
        case .skipped: "–"
        }
    }

    /// `/Users/me/r/api` → `~/r/api`.
    static func homeRelative(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
