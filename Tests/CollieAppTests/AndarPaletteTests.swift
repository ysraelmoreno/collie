import Foundation
import Testing
import CollieClient
import CollieCore
@testable import CollieApp

private func term(_ name: String, paddock: UUID? = nil, andar: UUID? = nil) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: name, preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: paddock)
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

@Suite(.appPT) struct AndarNeedsTests {
    @Test func andarSandboxRequestCountsInTheAndarNotTheBase() {
        let p = paddock("p"), a = andar("bug-login", in: p), x = term("x", paddock: p.id, andar: a.id), main = term("Main", paddock: p.id)
        let pending = AgentTree.pending(accessCards: [SandboxDenial(terminal: x.id, op: "read", path: "/etc/x")], leashRequests: [], appCards: [])
        #expect(AndarNeeds.count(andar: a.id, terminals: [x, main], badges: [:], pending: pending) == 1)
        #expect(AndarNeeds.count(andar: nil, terminals: [x, main], badges: [:], pending: pending) == 0)
        #expect(AndarNeeds.waitingTabs(andares: [a], terminals: [x, main], badges: [:], pending: pending) == [.andar(a.id), .todos])
    }

    @Test func attentionWithoutRequestCountsOne() {
        let p = paddock("p"), a = andar("a", in: p), x = term("x", paddock: p.id, andar: a.id)
        #expect(AndarNeeds.count(andar: a.id, terminals: [x], badges: [x.id: .attention], pending: [:]) == 1)
        #expect(AndarNeeds.count(andar: a.id, terminals: [x], badges: [x.id: .attention], pending: [x.id: 2]) == 2)
    }

    @Test func blockedAndReadyWaitForTheOwnerWithoutTerminals() {
        let p = paddock("p")
        for s in [Andar.State.bloqueado, .pronto] {
            #expect(AndarNeeds.waiting(andar: andar("a", in: p, state: s), terminals: [], badges: [:], pending: [:]), "\(s)")
        }
    }

    @Test func activeAndarWithoutRequestDoesNotWait() {
        let p = paddock("p"), a = andar("a", in: p), x = term("x", paddock: p.id, andar: a.id)
        #expect(!AndarNeeds.waiting(andar: a, terminals: [x], badges: [x.id: .working], pending: [:]))
        #expect(AndarNeeds.waitingTabs(andares: [a], terminals: [x], badges: [x.id: .working], pending: [:]).isEmpty)
    }

    @Test func todosWaitsWhenAnyContextWaits() {
        let p = paddock("p"), a = andar("a", in: p), b = andar("b", in: p, state: .bloqueado), main = term("Main", paddock: p.id)
        #expect(AndarNeeds.waitingTabs(andares: [a, b], terminals: [main], badges: [:], pending: [:]) == [.andar(b.id), .todos])
        #expect(AndarNeeds.waitingTabs(andares: [a], terminals: [main], badges: [main.id: .attention], pending: [:]) == [.base, .todos])
    }

    @Test func contextOfATerminal() {
        let p = paddock("p"), a = andar("a", in: p)
        #expect(AndarNeeds.context(of: term("x", paddock: p.id, andar: a.id), andares: [a]) == .andar(a.id))
        #expect(AndarNeeds.context(of: term("Main", paddock: p.id), andares: [a]) == .base)
        #expect(AndarNeeds.context(of: term("old", paddock: p.id), andares: []) == .base)   // a record before andares
        #expect(AndarNeeds.context(of: term("gone", paddock: p.id, andar: UUID()), andares: [a]) == .base)
    }

    @Test func cardLabelSaysTheContext() {
        let p = paddock("p"), a = andar("bug-login", in: p)
        #expect(AndarNeeds.label(of: term("x", paddock: p.id, andar: a.id), andares: [a]) == "· andar bug-login")
        #expect(AndarNeeds.label(of: term("Main", paddock: p.id), andares: [a]) == "· cercado base")
        #expect(AndarNeeds.label(of: term("Main", paddock: p.id), andares: []) == nil)
        #expect(AndarNeeds.label(of: term("solto"), andares: [a]) == nil)
    }
}

@MainActor @Suite(.appPT) struct AndarPaletteTests {
    private func cmds(_ andares: [Andar], _ p: Paddock?, selected: Andar? = nil) -> [PaletteCommand] {
        AndarPalette.commands(andares: andares, paddock: p, select: { _ in }, newAndar: {}, selected: selected)
    }

    @Test func oneCommandPerAndarOfTheCurrentPaddock() {
        let p = paddock("p"), q = paddock("q"), a = andar("bug-login", in: p, at: 1), b = andar("rel", in: p, at: 2), fora = andar("fora", in: q)
        let ids = cmds([b, fora, a], p).map(\.id)
        #expect(ids.filter { $0.hasPrefix("andar.") && UUID(uuidString: String($0.dropFirst(6))) != nil }
                == ["andar.\(a.id.uuidString)", "andar.\(b.id.uuidString)"])
        #expect(cmds([b, fora, a], p).first?.title == "Ir para o andar bug-login")
    }

    @Test func newAndarInEveryGitPaddockOnly() {
        let p = paddock("p")
        #expect(cmds([], p).map(\.id) == ["andar.new"])
        #expect(cmds([], p).first?.title == "Novo andar…")
        #expect(cmds([], .folder(name: "f", path: "/f")).isEmpty)
        #expect(cmds([], nil).isEmpty)
    }

    @Test func filterFindsByAndarAndByPartOfTheName() {
        let p = paddock("p"), a = andar("bug-login", in: p), b = andar("relatorio", in: p)
        let c = cmds([a, b], p)
        #expect(CommandPalette.filter(c, "andar").map(\.id) == ["andar.\(a.id.uuidString)", "andar.\(b.id.uuidString)", "andar.new"])
        #expect(CommandPalette.filter(c, "login").map(\.id) == ["andar.\(a.id.uuidString)"])
    }

    @Test func eachCommandRunsItsInjectedAction() {
        let p = paddock("p"), a = andar("a", in: p)
        var picked: [ContextTab] = [], news = 0, done: [AndarAction] = []
        let c = AndarPalette.commands(andares: [a], paddock: p, select: { picked.append($0) }, newAndar: { news += 1 },
                                      selected: a, perform: { act, _ in done.append(act) })
        for x in c { x.run() }
        #expect(picked == [.andar(a.id), .todos, .base])
        #expect(news == 1)
        #expect(done == [.newAgent, .discard])
    }

    @Test func idsAreUnique() {
        let p = paddock("p"), a = andar("a", in: p), b = andar("b", in: p)
        let ids = cmds([a, b], p, selected: a).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func noAndarNoGoToTodos() {
        let p = paddock("p")
        #expect(!cmds([], p).contains { $0.id == "andar.todos" || $0.id == "andar.base" })
        #expect(cmds([andar("a", in: p)], p).contains { $0.title == "Ir para Todos" })
    }

    @Test func disabledActionsStayOut() {
        let p = paddock("p"), a = andar("a", in: p)
        let titles = cmds([a], p, selected: a).map(\.title)
        #expect(!titles.contains { $0.hasPrefix("Aterrissar") || $0.hasPrefix("Abrir PR") })
        #expect(titles.contains("Descartar andar · a"))
        // an andar of another paddock as `selected` brings no action
        #expect(!cmds([a], paddock("q"), selected: a).contains { $0.id.hasPrefix("andar.discard") })
    }
}
