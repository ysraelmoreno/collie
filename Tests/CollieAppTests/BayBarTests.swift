import Foundation
import Testing
import CollieClient
import CollieCore
import CollieTheme
@testable import CollieApp

private let paddock = Paddock(id: UUID(), name: "p", repoRoot: "/r", path: "/r/p", branch: "collie/p", baseBranch: "main")
private let allStates: [Bay.State] = [.ativo, .pronto, .verificando, .bloqueado, .aguardandoPR, .aterrissado, .descartado]

private func bay(_ state: Bay.State = .ativo) -> Bay {
    Bay(name: "bug-login", paddockId: paddock.id, branch: "collie/bay/bug-login", base: "abc", path: "/r/bay-bug-login",
          createdAt: Date(timeIntervalSince1970: 0), state: state)
}

private func term(_ bay: UUID?) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: "t\(UUID().uuidString.prefix(4))", preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: paddock.id)
    t.bayId = bay
    return t
}

@Suite(.appPT) struct BayBarTests {
    @Test func landAndPROffInEveryStateWithOneHint() {
        for s in allStates {
            for a in [BayAction.land, .openPR] {
                #expect(!a.enabled(state: s))
                #expect(a.hint(state: s) == "chega na próxima onda")
                #expect(a.hint(state: s) == BayAction.nextWave)
            }
        }
    }

    @Test func discardIsDestructiveAndOnUnlessDiscarded() {
        #expect(BayAction.discard.destructive)
        #expect(BayAction.allCases.filter(\.destructive) == [.discard])
        for s in allStates {
            #expect(BayAction.discard.enabled(state: s) == (s != .descartado))
            #expect(BayAction.newAgent.enabled(state: s) == (s != .descartado))
        }
    }

    @Test func actionsInThePrototypeOrder() {
        let b = BayBar.model(bay: bay(), info: nil, terminals: [], badges: [:], pending: [:])
        #expect(b.actions == [.land, .openPR, .newAgent, .discard])
        #expect(b.actions.map(\.title) == ["Aterrissar…", "Abrir PR", "Novo agente nesta baia", "Descartar baia"])
    }

    @Test func factsCountCommitsAgentsAndAMissingWorktree() {
        let a = bay()
        let ts = [term(a.id), term(a.id), term(nil)]
        let info = BayInfo(name: a.name, branch: a.branch, state: .ativo, commits: 3, terminals: [], missing: true)
        let b = BayBar.model(bay: a, info: info, terminals: ts, badges: [:], pending: [:])
        #expect(b.facts == ["3 commits à frente", "2 agentes", "worktree ausente"])
        #expect(b.name == "bug-login" && b.branch == "collie/bay/bug-login")
        let one = BayBar.model(bay: a, info: BayInfo(name: a.name, branch: a.branch, state: .ativo, commits: 1, terminals: [], missing: false),
                                 terminals: [ts[0]], badges: [:], pending: [:])
        #expect(one.facts == ["1 commit à frente", "1 agente"])
        #expect(BayBar.model(bay: a, info: nil, terminals: [], badges: [:], pending: [:]).facts == ["0 agentes"])
    }

    @Test func chipFollowsTheState() {
        for s in allStates {
            let b = BayBar.model(bay: bay(s), info: nil, terminals: [], badges: [:], pending: [:])
            #expect(b.chip == s.chip && b.state == s)
        }
    }

    @Test func waitingWhenAnAgentOfTheBayWaits() {
        let a = bay(), t = term(a.id), other = term(nil)
        #expect(BayBar.model(bay: a, info: nil, terminals: [t], badges: [t.id: .attention], pending: [:]).waiting)
        #expect(!BayBar.model(bay: a, info: nil, terminals: [t, other], badges: [other.id: .attention], pending: [:]).waiting)
    }

    @Test func todosAndBaseBarsHaveNoBayAction() throws {
        let todos = try #require(BayBar.model(tab: .todos, paddock: paddock))
        #expect(todos.name == "Todos os contextos" && todos.actions.isEmpty && todos.chip == nil)
        #expect(todos.tip == "Cada quadro é o canvas da baia. Para ficar só em um, abra a aba dele.")
        let base = try #require(BayBar.model(tab: .base, paddock: paddock))
        #expect(base.name == "Cercado · base" && base.actions.isEmpty && base.branch == "collie/p")
        #expect(BayBar.model(tab: .bay(UUID()), paddock: paddock) == nil)
    }

    @Test func baseBarCountsTheBaseAgentsOnce() throws {
        let ts = [term(nil), term(nil), term(UUID())]
        let base = try #require(BayBar.model(tab: .base, paddock: paddock, terminals: ts))
        #expect(base.facts == ["2 agentes"])
        #expect(try #require(BayBar.model(tab: .todos, paddock: paddock, terminals: ts)).facts.isEmpty)
    }

    @Test func chipTierFollowsTheChipKind() {
        let kinds: [ChipKind] = [.ok, .info, .warn, .danger, .muted]
        #expect(kinds.map(\.tier) == [.accent, .info, .attention, .danger, .neutral])
    }

    @Test func irreversibleActionsKeepTextWithTheirIcon() {
        #expect(BayAction.newAgent.icon == .new && BayAction.discard.icon == .delete && BayAction.openPR.icon == .openExternally)
        #expect(BayAction.land.icon == nil)
        #expect(BayAction.discard.icon?.keepsText == true)
        #expect(BayAction.land.kind(armed: false) == .primary)
        #expect(BayAction.discard.kind(armed: false) == .secondary && BayAction.discard.kind(armed: true) == .attention)
    }
}
