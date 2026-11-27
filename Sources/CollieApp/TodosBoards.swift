import CoreGraphics
import Foundation
import SwiftUI
import CollieCanvas
import CollieClient
import CollieCore
import CollieTheme

/// w2-5: the Todos tab, one board per context (base, then the paddock's andares in the sidebar's order), stacked by
/// `BoardLayout`. Pure: the projection only says where each node is drawn; `CanvasState.frames` never change by being
/// in Todos, and a drag there adds its delta to the node's own frame (`CanvasState.move`), the shift being display only.
enum TodosBoards {
    struct Context: Equatable {
        var tab: ContextTab
        var nodes: Set<UUID>
    }

    /// The contexts of `paddock`, each with the nodes its own tab shows (`CanvasScope`, the w2-2 context of a node).
    static func contexts(paddock: Paddock, andares: [Andar], terminals: [TerminalRecord], panels: [Panel]) -> [Context] {
        ([ContextTab.base] + ContextTabs.andares(andares, of: paddock).map { .andar($0.id) }).map {
            Context(tab: $0, nodes: CanvasScope.shownIds(tab: $0, paddock: paddock.id, terminals: terminals, panels: panels))
        }
    }

    struct Projection: Equatable {
        var boards: [BoardLayout.Board] = []
        var shift: [UUID: CGSize] = [:]
        var frames: [UUID: CGRect] = [:]

        /// The node's frame plus its board's shift.
        func displayed(_ id: UUID) -> CGRect? {
            let s = shift[id] ?? .zero
            return frames[id]?.offsetBy(dx: s.width, dy: s.height)
        }

        /// The inverse: what to write in `canvas.frames[id]` for a node shown at `rect`.
        func original(fromDisplayed rect: CGRect, id: UUID) -> CGRect {
            let s = shift[id] ?? .zero
            return rect.offsetBy(dx: -s.width, dy: -s.height)
        }
    }

    static let pad: CGFloat = 16

    /// `width`: the canvas's; widened to the widest content so no node overflows its board.
    static func projection(contexts: [Context], frames: [UUID: CGRect], width: CGFloat = 1200) -> Projection {
        let content = contexts.map { c in
            c.nodes.compactMap { frames[$0] }.reduce(nil as CGRect?) { acc, f in acc.map { $0.union(f) } ?? f }
        }
        let w = max(width, (content.compactMap { $0?.width }.max() ?? 0) + 2 * pad)
        let boards = BoardLayout.stack(zip(contexts, content).map { BoardLayout.Context(id: $0.tab, content: $1) },
                                       width: w, pad: pad)
        var shift: [UUID: CGSize] = [:]
        for (c, b) in zip(contexts, boards) { for id in c.nodes where frames[id] != nil { shift[id] = b.shift } }
        return Projection(boards: boards, shift: shift, frames: frames)
    }

    /// A board's header (the prototype's `.ahead`). `open`: the tab "Abrir aba" selects.
    struct Header: Equatable {
        var open: ContextTab
        var icon: String
        var title: String
        var state: Andar.State?
        var chip: ChipKind?
        var branch: String?
        var subtitle: String?
        /// The andar bar's (`AndarBar.order`, the same `AndarActions`); none on the base.
        var actions: [AndarAction] = []
        var empty: String?
        /// w2-6: the context waits (`AndarNeeds.waitingTabs`).
        var waiting = false
        var dashed: Bool { open != .base }
    }

    static var emptyAndar: String {
        tr("Nenhum agente neste andar. “＋ Novo agente” coloca o agente aqui quando este andar está selecionado.",
           "No agent in this andar. “＋ New agent” puts the agent here when this andar is selected.")
    }

    static func header(for tab: ContextTab, paddock: Paddock, andares: [Andar], terminals: [TerminalRecord]) -> Header? {
        switch tab {
        case .todos: return nil
        case .base:
            return Header(open: .base, icon: "arrow.triangle.branch", title: tr("Cercado · base", "Paddock · base"),
                          branch: paddock.branch, subtitle: tr("Pastor e laço do cercado", "The paddock's Pastor and loop"))
        case .andar(let id):
            guard let a = andares.first(where: { $0.id == id }) else { return nil }
            let agents = terminals.contains { $0.paddockId == paddock.id && $0.andarId == id }
            return Header(open: .andar(id), icon: "square.stack.3d.up", title: a.name, state: a.state, chip: a.state.chip,
                          branch: a.branch, actions: AndarBar.order, empty: agents ? nil : emptyAndar)
        }
    }
}

/// A board's header on the canvas, in canvas points (the host scales it by the zoom).
struct BoardHeaderView: View {
    let header: TodosBoards.Header
    let andar: Andar?
    let actions: AndarActions?
    /// Laid out in canvas points, scaled by the canvas zoom (the host is `size * zoom`).
    let size: CGSize
    let zoom: CGFloat
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: header.icon).font(.system(size: 12)).foregroundStyle(Color.collieSecondary).accessibilityHidden(true)
                Text(header.title).font(.collieUI(14, .semibold)).lineLimit(1)
                if header.waiting { Circle().fill(Color.collieAttention).frame(width: 7, height: 7).help(tr("espera você", "waiting for you")) }
                if let chip = header.chip, let s = header.state {
                    Text(s.label).font(.collieUI(10, .medium)).foregroundStyle(chip.color).lineLimit(1)
                        .padding(.horizontal, 5).padding(.vertical, 1).overlay(Capsule().strokeBorder(chip.color.opacity(0.5)))
                }
                if let br = header.branch {
                    Text(br).font(.collieMono(11)).foregroundStyle(Color.collieMuted).lineLimit(1).truncationMode(.middle).help(br)
                }
                if let s = header.subtitle { Text(s).font(.collieUI(12)).foregroundStyle(Color.collieMuted).lineLimit(1) }
                Spacer(minLength: 0)
                Button(tr("Abrir aba", "Open tab"), action: open).controlSize(.small)
                if let a = andar, let actions {
                    ForEach(header.actions) { act in
                        let armed = act == .discard && actions.armed == a.id
                        Button(armed ? tr("Confirmar descarte", "Confirm discard") : act.title, role: act.destructive ? .destructive : nil) {
                            if let n = actions.perform(act, on: a) { actions.message = n }
                        }
                        .controlSize(.small).disabled(!act.enabled(state: a.state)).help(act.hint(state: a.state) ?? act.title)
                    }
                }
            }
            .padding(.horizontal, 12).frame(height: 48)
            if let e = header.empty {
                Text(e).font(.collieUI(12)).foregroundStyle(Color.collieMuted).padding(.horizontal, 16)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .scaleEffect(zoom, anchor: .topLeading)
        .frame(width: size.width * zoom, height: size.height * zoom, alignment: .topLeading)
    }
}
