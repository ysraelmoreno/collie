import Foundation
import Testing
import CollieClient
import CollieCore
@testable import CollieApp

private let paddock = Paddock(id: UUID(), name: "p", repoRoot: "/r", path: "/r/p", branch: "collie/p", baseBranch: "main")
private let allStates: [Andar.State] = [.ativo, .pronto, .verificando, .bloqueado, .aguardandoPR, .aterrissado, .descartado]

private func andar(_ state: Andar.State = .ativo) -> Andar {
    Andar(name: "bug-login", paddockId: paddock.id, branch: "collie/andar/bug-login", base: "abc", path: "/r/andar-bug-login",
          createdAt: Date(timeIntervalSince1970: 0), state: state)
}

private func term(_ andar: UUID?) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: "t\(UUID().uuidString.prefix(4))", preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: paddock.id)
    t.andarId = andar
    return t
}

@Suite(.appPT) struct AndarBarTests {
    @Test func landAndPROffInEveryStateWithOneHint() {
        for s in allStates {
            for a in [AndarAction.land, .openPR] {
                #expect(!a.enabled(state: s))
                #expect(a.hint(state: s) == "chega na próxima onda")
                #expect(a.hint(state: s) == AndarAction.nextWave)
            }
        }
    }

    @Test func discardIsDestructiveAndOnUnlessDiscarded() {
        #expect(AndarAction.discard.destructive)
        #expect(AndarAction.allCases.filter(\.destructive) == [.discard])
        for s in allStates {
            #expect(AndarAction.discard.enabled(state: s) == (s != .descartado))
            #expect(AndarAction.newAgent.enabled(state: s) == (s != .descartado))
        }
    }

    @Test func actionsInThePrototypeOrder() {
        let b = AndarBar.model(andar: andar(), info: nil, terminals: [], badges: [:], pending: [:])
        #expect(b.actions == [.land, .openPR, .newAgent, .discard])
        #expect(b.actions.map(\.title) == ["Aterrissar…", "Abrir PR", "Novo agente neste andar", "Descartar andar"])
    }

    @Test func factsCountCommitsAgentsAndAMissingWorktree() {
        let a = andar()
        let ts = [term(a.id), term(a.id), term(nil)]
        let info = AndarInfo(name: a.name, branch: a.branch, state: .ativo, commits: 3, terminals: [], missing: true)
        let b = AndarBar.model(andar: a, info: info, terminals: ts, badges: [:], pending: [:])
        #expect(b.facts == ["3 commits à frente", "2 agentes", "worktree ausente"])
        #expect(b.name == "bug-login" && b.branch == "collie/andar/bug-login")
        let one = AndarBar.model(andar: a, info: AndarInfo(name: a.name, branch: a.branch, state: .ativo, commits: 1, terminals: [], missing: false),
                                 terminals: [ts[0]], badges: [:], pending: [:])
        #expect(one.facts == ["1 commit à frente", "1 agente"])
        #expect(AndarBar.model(andar: a, info: nil, terminals: [], badges: [:], pending: [:]).facts == ["0 agentes"])
    }

    @Test func chipFollowsTheState() {
        for s in allStates {
            let b = AndarBar.model(andar: andar(s), info: nil, terminals: [], badges: [:], pending: [:])
            #expect(b.chip == s.chip && b.state == s)
        }
    }

    @Test func waitingWhenAnAgentOfTheAndarWaits() {
        let a = andar(), t = term(a.id), other = term(nil)
        #expect(AndarBar.model(andar: a, info: nil, terminals: [t], badges: [t.id: .attention], pending: [:]).waiting)
        #expect(!AndarBar.model(andar: a, info: nil, terminals: [t, other], badges: [other.id: .attention], pending: [:]).waiting)
    }

    @Test func todosAndBaseBarsHaveNoAndarAction() throws {
        let todos = try #require(AndarBar.model(tab: .todos, paddock: paddock))
        #expect(todos.name == "Todos os contextos" && todos.actions.isEmpty && todos.chip == nil)
        #expect(todos.tip == "Cada quadro é o canvas do andar. Para ficar só em um, abra a aba dele.")
        let base = try #require(AndarBar.model(tab: .base, paddock: paddock))
        #expect(base.name == "Cercado · base" && base.actions.isEmpty && base.branch == "collie/p")
        #expect(AndarBar.model(tab: .andar(UUID()), paddock: paddock) == nil)
    }
}
