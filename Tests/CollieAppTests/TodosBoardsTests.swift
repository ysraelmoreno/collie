import CoreGraphics
import Foundation
import Testing
import CollieCanvas
import CollieClient
import CollieCore
import CollieProtocol
@testable import CollieApp

private let paddock = Paddock(id: UUID(), name: "p", repoRoot: "/r", path: "/r/p", branch: "collie/p", baseBranch: "main")

private func andar(_ name: String, _ t: Double, _ state: Andar.State = .ativo) -> Andar {
    Andar(name: name, paddockId: paddock.id, branch: "collie/andar/\(name)", base: "abc", path: "/r/andar-\(name)",
          createdAt: Date(timeIntervalSince1970: t), state: state)
}

private func term(_ andar: UUID?) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: "t\(UUID().uuidString.prefix(4))", preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: paddock.id)
    t.andarId = andar
    return t
}

/// The base's Pastor, one worker in `a` (created first) and one in `b`; every frame at the same origin of its own canvas.
private struct World {
    let a = andar("pagamentos", 1), b = andar("bug-login", 2)
    let main: TerminalRecord, x: TerminalRecord, y: TerminalRecord
    var frames: [UUID: CGRect]
    init() {
        main = term(nil); x = term(a.id); y = term(b.id)
        let f = CGRect(x: 100, y: 100, width: 640, height: 400)
        frames = [main.id: f, x.id: f, y.id: f]
    }
    var terminals: [TerminalRecord] { [main, x, y] }
    var contexts: [TodosBoards.Context] { TodosBoards.contexts(paddock: paddock, andares: [b, a], terminals: terminals, panels: []) }
    var projection: TodosBoards.Projection { TodosBoards.projection(contexts: contexts, frames: frames) }
}

@MainActor @Suite(.appPT) struct TodosBoardsTests {
    @Test func contextsAreBaseThenAndaresByCreation() {
        let w = World()
        #expect(w.contexts.map(\.tab) == [.base, .andar(w.a.id), .andar(w.b.id)])
        #expect(w.contexts.map(\.nodes) == [[w.main.id], [w.x.id], [w.y.id]])
        #expect(w.projection.boards.map(\.id) == [AnyHashable(ContextTab.base), AnyHashable(ContextTab.andar(w.a.id)), AnyHashable(ContextTab.andar(w.b.id))])
    }

    @Test func displayedIsFramePlusShiftAndNoTwoOverlap() {
        let w = World(), p = w.projection
        for (id, board) in zip([w.main.id, w.x.id, w.y.id], p.boards) {
            let f = w.frames[id]!
            #expect(p.displayed(id) == f.offsetBy(dx: board.shift.width, dy: board.shift.height))
            #expect(board.rect.contains(p.displayed(id)!))
        }
        let shown = [w.main.id, w.x.id, w.y.id].compactMap(p.displayed)
        for i in shown.indices { for j in shown.indices where i < j { #expect(!shown[i].intersects(shown[j])) } }
    }

    @Test func originalIsTheExactInverse() {
        let w = World(), p = w.projection
        for id in [w.main.id, w.x.id, w.y.id] {
            #expect(p.original(fromDisplayed: p.displayed(id)!, id: id) == w.frames[id])
            let moved = p.displayed(id)!.offsetBy(dx: 37, dy: -12)
            #expect(p.original(fromDisplayed: moved, id: id) == w.frames[id]!.offsetBy(dx: 37, dy: -12))
        }
    }

    @Test func dragInTodosWritesTheDeltaToItsOwnFrameOnly() {
        let w = World(), s = CanvasState()
        s.frames = w.frames
        s.shown = Set(w.frames.keys)
        s.displayShift = w.projection.shift
        let before = s.frames
        s.move([w.x.id], by: CGSize(width: 50, height: 20))
        #expect(s.frames[w.x.id] == before[w.x.id]!.offsetBy(dx: 50, dy: 20))
        #expect(s.frames[w.y.id] == before[w.y.id] && s.frames[w.main.id] == before[w.main.id])
        #expect(s.displayed(w.x.id) == s.frames[w.x.id]!.offsetBy(dx: w.projection.shift[w.x.id]!.width, dy: w.projection.shift[w.x.id]!.height))
    }

    @Test func beingInTodosChangesNoFrame() {
        let w = World(), s = CanvasState()
        s.frames = w.frames
        s.displayShift = w.projection.shift
        #expect(s.frames == w.frames)
        #expect(s.displayed(w.y.id) == w.projection.displayed(w.y.id))
        s.displayShift = [:]
        #expect(s.displayed(w.y.id) == w.frames[w.y.id])
    }

    @Test func growingAndarMovesOnlyTheBoardsBelow() {
        var w = World()
        let before = w.projection
        let extra = term(w.a.id)
        w.frames[extra.id] = CGRect(x: 100, y: 600, width: 640, height: 400)
        let ctxs = TodosBoards.contexts(paddock: paddock, andares: [w.a, w.b], terminals: w.terminals + [extra], panels: [])
        let after = TodosBoards.projection(contexts: ctxs, frames: w.frames)
        #expect(after.displayed(w.main.id) == before.displayed(w.main.id))
        #expect(after.displayed(w.x.id) == before.displayed(w.x.id))
        #expect(after.boards[0] == before.boards[0])
        #expect(after.displayed(w.y.id)!.minY - before.displayed(w.y.id)!.minY == 500)
    }

    @Test func activeAndarHeaderHasLandAndPROffAndDiscard() {
        let w = World()
        let h = TodosBoards.header(for: .andar(w.a.id), paddock: paddock, andares: [w.a, w.b], terminals: w.terminals)!
        #expect(h.title == "pagamentos" && h.branch == "collie/andar/pagamentos" && h.chip == .ok && h.state == .ativo)
        #expect(h.actions.contains(.land) && h.actions.contains(.openPR) && h.actions.contains(.discard))
        #expect(!AndarAction.land.enabled(state: .ativo) && !AndarAction.openPR.enabled(state: .ativo))
        #expect(AndarAction.discard.enabled(state: .ativo))
        #expect(h.dashed && h.empty == nil)
    }

    @Test func baseHeaderHasNoAndarButtons() {
        let w = World()
        let h = TodosBoards.header(for: .base, paddock: paddock, andares: [w.a], terminals: w.terminals)!
        #expect(h.actions.isEmpty)
        #expect(h.title == "Cercado · base" && h.subtitle == "Pastor e laço do cercado" && h.branch == "collie/p")
        #expect(h.icon == "arrow.triangle.branch" && !h.dashed)
        #expect(TodosBoards.header(for: .todos, paddock: paddock, andares: [w.a], terminals: w.terminals) == nil)
    }

    @Test func openTabResolvesToTheBoardsTab() {
        let w = World()
        #expect(TodosBoards.header(for: .base, paddock: paddock, andares: [w.a], terminals: [])?.open == .base)
        #expect(TodosBoards.header(for: .andar(w.a.id), paddock: paddock, andares: [w.a], terminals: [])?.open == .andar(w.a.id))
        #expect(TodosBoards.header(for: .andar(UUID()), paddock: paddock, andares: [w.a], terminals: []) == nil)
    }

    @Test func andarWithoutAgentsShowsTheEmptyText() {
        let w = World(), c = andar("vazio", 3)
        let h = TodosBoards.header(for: .andar(c.id), paddock: paddock, andares: [w.a, c], terminals: w.terminals)!
        #expect(h.empty == "Nenhum agente neste andar. “＋ Novo agente” coloca o agente aqui quando este andar está selecionado.")
        let ctxs = TodosBoards.contexts(paddock: paddock, andares: [w.a, c], terminals: w.terminals, panels: [])
        let p = TodosBoards.projection(contexts: ctxs, frames: w.frames)
        #expect(p.boards[2].rect.height == 200 && p.boards[2].shift == .zero)
    }

    @Test func boardsWidenToTheWidestContent() {
        var w = World()
        w.frames[w.x.id] = CGRect(x: 0, y: 0, width: 3000, height: 400)
        let p = w.projection
        #expect(p.boards.allSatisfy { $0.rect.width == 3000 + 32 })
        #expect(p.boards[1].rect.contains(p.displayed(w.x.id)!))
    }
}
