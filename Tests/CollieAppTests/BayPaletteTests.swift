import Foundation
import Testing
import CollieClient
import CollieCore
@testable import CollieApp

private func term(_ name: String, paddock: UUID? = nil, bay: UUID? = nil) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: name, preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: paddock)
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

@Suite(.appPT) struct BayNeedsTests {
    @Test func baySandboxRequestCountsInTheBayNotTheBase() {
        let p = paddock("p"), a = bay("bug-login", in: p), x = term("x", paddock: p.id, bay: a.id), main = term("Main", paddock: p.id)
        let pending = AgentTree.pending(accessCards: [SandboxDenial(terminal: x.id, op: "read", path: "/etc/x")], leashRequests: [], appCards: [])
        #expect(BayNeeds.count(bay: a.id, terminals: [x, main], badges: [:], pending: pending) == 1)
        #expect(BayNeeds.count(bay: nil, terminals: [x, main], badges: [:], pending: pending) == 0)
        #expect(BayNeeds.waitingTabs(bays: [a], terminals: [x, main], badges: [:], pending: pending) == [.bay(a.id), .todos])
    }

    @Test func attentionWithoutRequestCountsOne() {
        let p = paddock("p"), a = bay("a", in: p), x = term("x", paddock: p.id, bay: a.id)
        #expect(BayNeeds.count(bay: a.id, terminals: [x], badges: [x.id: .attention], pending: [:]) == 1)
        #expect(BayNeeds.count(bay: a.id, terminals: [x], badges: [x.id: .attention], pending: [x.id: 2]) == 2)
    }

    @Test func blockedAndReadyWaitForTheOwnerWithoutTerminals() {
        let p = paddock("p")
        for s in [Bay.State.bloqueado, .pronto] {
            #expect(BayNeeds.waiting(bay: bay("a", in: p, state: s), terminals: [], badges: [:], pending: [:]), "\(s)")
        }
    }

    @Test func activeBayWithoutRequestDoesNotWait() {
        let p = paddock("p"), a = bay("a", in: p), x = term("x", paddock: p.id, bay: a.id)
        #expect(!BayNeeds.waiting(bay: a, terminals: [x], badges: [x.id: .working], pending: [:]))
        #expect(BayNeeds.waitingTabs(bays: [a], terminals: [x], badges: [x.id: .working], pending: [:]).isEmpty)
    }

    @Test func todosWaitsWhenAnyContextWaits() {
        let p = paddock("p"), a = bay("a", in: p), b = bay("b", in: p, state: .bloqueado), main = term("Main", paddock: p.id)
        #expect(BayNeeds.waitingTabs(bays: [a, b], terminals: [main], badges: [:], pending: [:]) == [.bay(b.id), .todos])
        #expect(BayNeeds.waitingTabs(bays: [a], terminals: [main], badges: [main.id: .attention], pending: [:]) == [.base, .todos])
    }

    @Test func contextOfATerminal() {
        let p = paddock("p"), a = bay("a", in: p)
        #expect(BayNeeds.context(of: term("x", paddock: p.id, bay: a.id), bays: [a]) == .bay(a.id))
        #expect(BayNeeds.context(of: term("Main", paddock: p.id), bays: [a]) == .base)
        #expect(BayNeeds.context(of: term("old", paddock: p.id), bays: []) == .base)   // a record before bays
        #expect(BayNeeds.context(of: term("gone", paddock: p.id, bay: UUID()), bays: [a]) == .base)
    }

    @Test func cardLabelSaysTheContext() {
        let p = paddock("p"), a = bay("bug-login", in: p)
        #expect(BayNeeds.label(of: term("x", paddock: p.id, bay: a.id), bays: [a]) == "· baia bug-login")
        #expect(BayNeeds.label(of: term("Main", paddock: p.id), bays: [a]) == "· cercado base")
        #expect(BayNeeds.label(of: term("Main", paddock: p.id), bays: []) == nil)
        #expect(BayNeeds.label(of: term("solto"), bays: [a]) == nil)
    }
}

@MainActor @Suite(.appPT) struct BayPaletteTests {
    private func cmds(_ bays: [Bay], _ p: Paddock?, selected: Bay? = nil) -> [PaletteCommand] {
        BayPalette.commands(bays: bays, paddock: p, select: { _ in }, newBay: {}, selected: selected)
    }

    @Test func oneCommandPerBayOfTheCurrentPaddock() {
        let p = paddock("p"), q = paddock("q"), a = bay("bug-login", in: p, at: 1), b = bay("rel", in: p, at: 2), fora = bay("fora", in: q)
        let ids = cmds([b, fora, a], p).map(\.id)
        #expect(ids.filter { $0.hasPrefix("bay.") && UUID(uuidString: String($0.dropFirst(4))) != nil }
                == ["bay.\(a.id.uuidString)", "bay.\(b.id.uuidString)"])
        #expect(cmds([b, fora, a], p).first?.title == "Ir para a baia bug-login")
    }

    @Test func newBayInEveryGitPaddockOnly() {
        let p = paddock("p")
        #expect(cmds([], p).map(\.id) == ["bay.new"])
        #expect(cmds([], p).first?.title == "Nova baia…")
        #expect(cmds([], .folder(name: "f", path: "/f")).isEmpty)
        #expect(cmds([], nil).isEmpty)
    }

    @Test func filterFindsByBayAndByPartOfTheName() {
        let p = paddock("p"), a = bay("bug-login", in: p), b = bay("relatorio", in: p)
        let c = cmds([a, b], p)
        #expect(CommandPalette.filter(c, "baia").map(\.id) == ["bay.\(a.id.uuidString)", "bay.\(b.id.uuidString)", "bay.new"])
        #expect(CommandPalette.filter(c, "login").map(\.id) == ["bay.\(a.id.uuidString)"])
    }

    @Test func eachCommandRunsItsInjectedAction() {
        let p = paddock("p"), a = bay("a", in: p)
        var picked: [ContextTab] = [], news = 0, done: [BayAction] = []
        let c = BayPalette.commands(bays: [a], paddock: p, select: { picked.append($0) }, newBay: { news += 1 },
                                      selected: a, perform: { act, _ in done.append(act) })
        for x in c { x.run() }
        #expect(picked == [.bay(a.id), .todos, .base])
        #expect(news == 1)
        #expect(done == [.newAgent, .discard])
    }

    @Test func idsAreUnique() {
        let p = paddock("p"), a = bay("a", in: p), b = bay("b", in: p)
        let ids = cmds([a, b], p, selected: a).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func noBayNoGoToTodos() {
        let p = paddock("p")
        #expect(!cmds([], p).contains { $0.id == "bay.todos" || $0.id == "bay.base" })
        #expect(cmds([bay("a", in: p)], p).contains { $0.title == "Ir para Todos" })
    }

    @Test func disabledActionsStayOut() {
        let p = paddock("p"), a = bay("a", in: p)
        let titles = cmds([a], p, selected: a).map(\.title)
        #expect(!titles.contains { $0.hasPrefix("Aterrissar") || $0.hasPrefix("Abrir PR") })
        #expect(titles.contains("Descartar baia · a"))
        // a bay of another paddock as `selected` brings no action
        #expect(!cmds([a], paddock("q"), selected: a).contains { $0.id.hasPrefix("bay.discard") })
    }
}
