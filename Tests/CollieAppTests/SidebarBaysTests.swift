import Foundation
import Testing
import CollieClient
import CollieCore
@testable import CollieApp

private func term(_ name: String, shepherd: Bool = false, paddock: UUID? = nil, bay: UUID? = nil) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: name, preset: .claude, command: nil, cwd: "/", isShepherd: shepherd, paddockId: paddock)
    t.bayId = bay
    return t
}

private func paddock(_ name: String) -> Paddock {
    Paddock(id: UUID(), name: name, repoRoot: "/r", path: "/r/\(name)", branch: "collie/\(name)", baseBranch: "main")
}

private func bay(_ name: String, in p: Paddock, at t: TimeInterval = 0, state: Bay.State = .ativo) -> Bay {
    Bay(name: name, paddockId: p.id, branch: "collie/bay/\(name)", base: "abc", path: "/r/.collie/paddocks/bay-\(name)",
          createdAt: Date(timeIntervalSince1970: t), state: state)
}

private func panel(_ name: String, paddock: UUID?, by: UUID? = nil) -> Panel {
    Panel(id: UUID(), name: name, pluginId: "preview", placement: .canvas, paddockId: paddock, createdBy: by)
}

private func groups(_ bays: [Bay], _ terminals: [TerminalRecord], paddock: Paddock?, connections: [Connection] = [],
                    panels: [Panel] = [], selected: UUID? = nil, infos: [BayInfo] = []) -> [SidebarModel.BayGroup] {
    SidebarModel.bayGroups(bays: bays, terminals: terminals, connections: connections, badges: [:], pending: [:],
                             panels: panels, paddock: paddock, collapsed: [], selected: selected, infos: infos)
}

@Suite(.appPT) struct SidebarBaysTests {
    @Test func bayTerminalLeavesTheBaseTreeAndJoinsItsGroup() {
        let p = paddock("p"), a = bay("rel", in: p), main = term("Main", shepherd: true, paddock: p.id), x = term("x", paddock: p.id, bay: a.id)
        let base = SidebarModel.tree(terminals: [main, x], connections: [], badges: [:], pending: [:], panels: [], paddock: p.id, collapsed: [])
        #expect(base.map(\.id) == [main.id])
        #expect(AgentTree.rows(terminals: [main, x], connections: [], badges: [:], pending: [:], paddock: p.id, collapsed: []).map(\.id) == [main.id])
        #expect(groups([a], [main, x], paddock: p).first?.agents.map(\.id) == [x.id])
    }

    @Test func twoBaysSeparateGroupsInCreationOrder() {
        let p = paddock("p"), late = bay("b", in: p, at: 20), early = bay("a", in: p, at: 10)
        let x = term("x", paddock: p.id, bay: late.id), y = term("y", paddock: p.id, bay: early.id)
        let out = groups([late, early], [x, y], paddock: p)
        #expect(out.map(\.name) == ["a", "b"])
        #expect(out.map { $0.agents.map(\.id) } == [[y.id], [x.id]])
        #expect(out.map(\.branch) == ["collie/bay/a", "collie/bay/b"])
    }

    @Test func otherPaddocksBayIsNotShown() {
        let p = paddock("p"), q = paddock("q")
        #expect(groups([bay("fora", in: q)], [], paddock: p).isEmpty)
    }

    @Test func baseShepherdAndWorkerStillNested() {
        let p = paddock("p"), a = bay("rel", in: p)
        let main = term("Main", shepherd: true, paddock: p.id), w = term("w", paddock: p.id), x = term("x", paddock: p.id, bay: a.id)
        let base = SidebarModel.tree(terminals: [main, w, x], connections: [Connection(a: main.id, b: w.id), Connection(a: main.id, b: x.id)],
                                     badges: [:], pending: [:], panels: [], paddock: p.id, collapsed: [])
        #expect(base.map(\.id) == [main.id, w.id])
        #expect(base.map(\.depth) == [0, 1])
        #expect(base.map(\.role) == ["Pastor", nil])
    }

    @Test func panelGoesWithItsOpenersContext() {
        let p = paddock("p"), a = bay("rel", in: p), x = term("x", paddock: p.id, bay: a.id), b = term("b", paddock: p.id)
        let byBay = panel("pa", paddock: p.id, by: x.id), ownerless = panel("solto", paddock: p.id), byBase = panel("pb", paddock: p.id, by: b.id)
        let all = [byBay, ownerless, byBase]
        #expect(SidebarModel.contextOf(panel: byBay, terminals: [x, b]) == a.id)
        #expect(SidebarModel.contextOf(panel: ownerless, terminals: [x, b]) == nil)
        let base = SidebarModel.tree(terminals: [x, b], connections: [], badges: [:], pending: [:], panels: all, paddock: p.id, collapsed: [])
        #expect(base.map(\.id) == [b.id, byBase.id, ownerless.id])
        let g = groups([a], [x, b], paddock: p, panels: all)
        #expect(g.first?.agents.map(\.id) == [x.id, byBay.id])
        #expect(g.first?.agents.map(\.depth) == [0, 1])
    }

    @Test func labelChipAndNeedsOwnerPerState() {
        let all: [Bay.State] = [.ativo, .pronto, .verificando, .bloqueado, .aguardandoPR, .aterrissado, .descartado]
        #expect(all.map(\.label) == ["ativa", "pronta", "verificando", "bloqueada", "aguardando PR", "aterrissada", "descartada"])
        #expect(all.map(\.chip) == [.ok, .warn, .info, .danger, .info, .muted, .muted])
        #expect(all.filter(\.needsOwner) == [.pronto, .bloqueado])
    }

    @Test func unknownStateDecodesAsAtivoWithItsChip() throws {
        let s = try JSONDecoder().decode([Bay.State].self, from: Data(#"["voando"]"#.utf8))
        #expect(s == [.ativo])
        #expect(s.first?.chip == .ok)
        #expect(s.first?.label == "ativa")
    }

    @Test func missingWorktreeIsAWarningChip() {
        let p = paddock("p"), a = bay("rel", in: p, state: .bloqueado), b = bay("ok", in: p, at: 5)
        let info = BayInfo(name: "rel", branch: a.branch, state: .bloqueado, commits: nil, terminals: [], missing: true)
        let out = groups([a, b], [], paddock: p, infos: [info])
        #expect(out.map(\.missing) == [true, false])
        #expect(out.map(\.chip) == [.warn, .ok])
        #expect(out.first?.state == .bloqueado)
    }

    @Test func selectedGroupMarkedAndActivityInWords() {
        let p = paddock("p"), a = bay("a", in: p), b = bay("b", in: p, at: 1)
        let x = term("x", paddock: p.id, bay: b.id)
        let out = SidebarModel.bayGroups(bays: [a, b], terminals: [x], connections: [], badges: [x.id: .working], pending: [:],
                                           panels: [], paddock: p, collapsed: [], selected: b.id)
        #expect(out.map(\.isSelected) == [false, true])
        #expect(out.map(\.activity.text) == ["parado", "1 trabalhando"])
    }

    @Test func folderPaddockAndPastoHaveNoBays() {
        var f = paddock("f"); f.kind = .folder
        #expect(groups([bay("x", in: f)], [], paddock: f).isEmpty)
        #expect(groups([bay("x", in: paddock("p"))], [], paddock: nil).isEmpty)
    }
}
