import Foundation
import Testing
import CollieClient
import CollieCore
@testable import CollieApp

private func term(_ name: String, shepherd: Bool = false, paddock: UUID? = nil, andar: UUID? = nil) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: name, preset: .claude, command: nil, cwd: "/", isShepherd: shepherd, paddockId: paddock)
    t.andarId = andar
    return t
}

private func paddock(_ name: String) -> Paddock {
    Paddock(id: UUID(), name: name, repoRoot: "/r", path: "/r/\(name)", branch: "collie/\(name)", baseBranch: "main")
}

private func andar(_ name: String, in p: Paddock, at t: TimeInterval = 0, state: Andar.State = .ativo) -> Andar {
    Andar(name: name, paddockId: p.id, branch: "collie/andar/\(name)", base: "abc", path: "/r/.collie/paddocks/andar-\(name)",
          createdAt: Date(timeIntervalSince1970: t), state: state)
}

private func panel(_ name: String, paddock: UUID?, by: UUID? = nil) -> Panel {
    Panel(id: UUID(), name: name, pluginId: "preview", placement: .canvas, paddockId: paddock, createdBy: by)
}

private func groups(_ andares: [Andar], _ terminals: [TerminalRecord], paddock: Paddock?, connections: [Connection] = [],
                    panels: [Panel] = [], selected: UUID? = nil, infos: [AndarInfo] = []) -> [SidebarModel.AndarGroup] {
    SidebarModel.andarGroups(andares: andares, terminals: terminals, connections: connections, badges: [:], pending: [:],
                             panels: panels, paddock: paddock, collapsed: [], selected: selected, infos: infos)
}

@Suite(.appPT) struct SidebarAndaresTests {
    @Test func andarTerminalLeavesTheBaseTreeAndJoinsItsGroup() {
        let p = paddock("p"), a = andar("rel", in: p), main = term("Main", shepherd: true, paddock: p.id), x = term("x", paddock: p.id, andar: a.id)
        let base = SidebarModel.tree(terminals: [main, x], connections: [], badges: [:], pending: [:], panels: [], paddock: p.id, collapsed: [])
        #expect(base.map(\.id) == [main.id])
        #expect(AgentTree.rows(terminals: [main, x], connections: [], badges: [:], pending: [:], paddock: p.id, collapsed: []).map(\.id) == [main.id])
        #expect(groups([a], [main, x], paddock: p).first?.agents.map(\.id) == [x.id])
    }

    @Test func twoAndaresSeparateGroupsInCreationOrder() {
        let p = paddock("p"), late = andar("b", in: p, at: 20), early = andar("a", in: p, at: 10)
        let x = term("x", paddock: p.id, andar: late.id), y = term("y", paddock: p.id, andar: early.id)
        let out = groups([late, early], [x, y], paddock: p)
        #expect(out.map(\.name) == ["a", "b"])
        #expect(out.map { $0.agents.map(\.id) } == [[y.id], [x.id]])
        #expect(out.map(\.branch) == ["collie/andar/a", "collie/andar/b"])
    }

    @Test func otherPaddocksAndarIsNotShown() {
        let p = paddock("p"), q = paddock("q")
        #expect(groups([andar("fora", in: q)], [], paddock: p).isEmpty)
    }

    @Test func baseShepherdAndWorkerStillNested() {
        let p = paddock("p"), a = andar("rel", in: p)
        let main = term("Main", shepherd: true, paddock: p.id), w = term("w", paddock: p.id), x = term("x", paddock: p.id, andar: a.id)
        let base = SidebarModel.tree(terminals: [main, w, x], connections: [Connection(a: main.id, b: w.id), Connection(a: main.id, b: x.id)],
                                     badges: [:], pending: [:], panels: [], paddock: p.id, collapsed: [])
        #expect(base.map(\.id) == [main.id, w.id])
        #expect(base.map(\.depth) == [0, 1])
        #expect(base.map(\.role) == ["Pastor", nil])
    }

    @Test func panelGoesWithItsOpenersContext() {
        let p = paddock("p"), a = andar("rel", in: p), x = term("x", paddock: p.id, andar: a.id), b = term("b", paddock: p.id)
        let byAndar = panel("pa", paddock: p.id, by: x.id), ownerless = panel("solto", paddock: p.id), byBase = panel("pb", paddock: p.id, by: b.id)
        let all = [byAndar, ownerless, byBase]
        #expect(SidebarModel.contextOf(panel: byAndar, terminals: [x, b]) == a.id)
        #expect(SidebarModel.contextOf(panel: ownerless, terminals: [x, b]) == nil)
        let base = SidebarModel.tree(terminals: [x, b], connections: [], badges: [:], pending: [:], panels: all, paddock: p.id, collapsed: [])
        #expect(base.map(\.id) == [b.id, byBase.id, ownerless.id])
        let g = groups([a], [x, b], paddock: p, panels: all)
        #expect(g.first?.agents.map(\.id) == [x.id, byAndar.id])
        #expect(g.first?.agents.map(\.depth) == [0, 1])
    }

    @Test func labelChipAndNeedsOwnerPerState() {
        let all: [Andar.State] = [.ativo, .pronto, .verificando, .bloqueado, .aguardandoPR, .aterrissado, .descartado]
        #expect(all.map(\.label) == ["ativo", "pronto", "verificando", "bloqueado", "aguardando PR", "aterrissado", "descartado"])
        #expect(all.map(\.chip) == [.ok, .warn, .info, .danger, .info, .muted, .muted])
        #expect(all.filter(\.needsOwner) == [.pronto, .bloqueado])
    }

    @Test func unknownStateDecodesAsAtivoWithItsChip() throws {
        let s = try JSONDecoder().decode([Andar.State].self, from: Data(#"["voando"]"#.utf8))
        #expect(s == [.ativo])
        #expect(s.first?.chip == .ok)
        #expect(s.first?.label == "ativo")
    }

    @Test func missingWorktreeIsAWarningChip() {
        let p = paddock("p"), a = andar("rel", in: p, state: .bloqueado), b = andar("ok", in: p, at: 5)
        let info = AndarInfo(name: "rel", branch: a.branch, state: .bloqueado, commits: nil, terminals: [], missing: true)
        let out = groups([a, b], [], paddock: p, infos: [info])
        #expect(out.map(\.missing) == [true, false])
        #expect(out.map(\.chip) == [.warn, .ok])
        #expect(out.first?.state == .bloqueado)
    }

    @Test func selectedGroupMarkedAndActivityInWords() {
        let p = paddock("p"), a = andar("a", in: p), b = andar("b", in: p, at: 1)
        let x = term("x", paddock: p.id, andar: b.id)
        let out = SidebarModel.andarGroups(andares: [a, b], terminals: [x], connections: [], badges: [x.id: .working], pending: [:],
                                           panels: [], paddock: p, collapsed: [], selected: b.id)
        #expect(out.map(\.isSelected) == [false, true])
        #expect(out.map(\.activity.text) == ["parado", "1 trabalhando"])
    }

    @Test func folderPaddockAndPastoHaveNoAndares() {
        var f = paddock("f"); f.kind = .folder
        #expect(groups([andar("x", in: f)], [], paddock: f).isEmpty)
        #expect(groups([andar("x", in: paddock("p"))], [], paddock: nil).isEmpty)
    }
}
