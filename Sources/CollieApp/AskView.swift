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
                VStack(alignment: .leading, spacing: 10) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxHeight: 420)
            Rectangle().fill(Color.collieBorder).frame(height: 1)
            Text(keys).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 8)
        }
        .frame(maxHeight: 480)
    }

    @ViewBuilder private var content: some View {
        switch model.bar.phase {
        case .typing:
            line(tr("↩ pedir ao Collie", "↩ ask Collie"), Color.collieMuted)
        case .planning:
            HStack(spacing: 8) { ProgressView().controlSize(.small); line(tr("planejando…", "planning…"), Color.collieMuted) }
        case .question(let q):
            line(q, Color.collieText)
        case .failed(let m):
            line(m, Color.red)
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
        Text(s).font(.collieUI(14)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    /// One card per group (paddock), in the plan's order.
    private func cards(_ steps: [AskStep], states: [AskStepState]?) -> some View {
        let rows = Array(steps.enumerated()).compactMap { i, s in
            AskCatalog.actions.first { $0.id == s.action }.map { (i, $0.preview(s)) }
        }
        var groups: [String] = []
        for (_, p) in rows where !groups.contains(p.group) { groups.append(p.group) }
        return ForEach(groups, id: \.self) { g in
            VStack(alignment: .leading, spacing: 6) {
                Text(g).font(.collieUI(13).weight(.semibold)).foregroundStyle(Color.collieText)
                ForEach(rows.filter { $0.1.group == g }, id: \.0) { i, p in
                    row(p, state: states.flatMap { $0.indices.contains(i) ? $0[i] : nil })
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.collieRaised, in: .rect(cornerRadius: 8))
        }
    }

    private func row(_ p: AskPreview, state: AskStepState?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if let state { Text(Self.mark(state)).font(.collieUI(13)) }
                Text(p.title).font(.collieUI(13)).foregroundStyle(Color.collieText)
                if let d = p.detail { Text(Self.homeRelative(d)).font(.collieUI(12)).foregroundStyle(Color.collieMuted) }
            }
            if let b = p.body {
                Text(b).font(.collieUI(13)).foregroundStyle(Color.collieText).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            switch state {
            case .failed(let m)?: Text(m).font(.collieUI(12)).foregroundStyle(Color.red)
            case .undelivered(let m)?:
                Text(tr("tarefa não entregue: \(m)", "task not delivered: \(m)")).font(.collieUI(12)).foregroundStyle(Color.orange)
                if let b = p.body {
                    Button(tr("Copiar tarefa", "Copy task")) {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(b, forType: .string)
                    }
                    .font(.collieUI(12))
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
