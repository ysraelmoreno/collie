import Foundation
import Testing
import CollieClient
import CollieCore
@testable import CollieApp

private func term(_ name: String, paddock: UUID?, andar: UUID? = nil) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: name, preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: paddock)
    t.andarId = andar
    return t
}

private func paddock(_ name: String) -> Paddock {
    Paddock(id: UUID(), name: name, repoRoot: "/r", path: "/r/\(name)", branch: "collie/\(name)", baseBranch: "main")
}

private func andar(_ name: String, in p: Paddock, at t: TimeInterval = 0, state: Andar.State = .ativo) -> Andar {
    Andar(name: name, paddockId: p.id, branch: "collie/andar/\(name)", base: "abc", path: "/r/andar-\(name)",
          createdAt: Date(timeIntervalSince1970: t), state: state)
}

private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: "ContextTabsTests.\(UUID().uuidString)")! }

@Suite(.appPT) struct ContextTabsTests {
    @Test func paddockWithoutAndarHasNoTabsAndShowsTheBase() {
        let p = paddock("p")
        #expect(ContextTabs.tabs(paddock: p, andares: [], terminals: [term("Main", paddock: p.id)], selected: .base).isEmpty)
        #expect(ContextTabs.selection(stored: .todos, andares: []) == .base)
        #expect(ContextTabs.selection(stored: nil, andares: []) == .base)
    }

    @Test func twoAndaresGiveTodosBaseThenAndaresByCreation() {
        let p = paddock("p"), b = andar("b", in: p, at: 20, state: .pronto), a = andar("a", in: p, at: 10)
        let ts = [term("Main", paddock: p.id), term("x", paddock: p.id, andar: a.id), term("y", paddock: p.id, andar: a.id)]
        let items = ContextTabs.tabs(paddock: p, andares: [b, a], terminals: ts, selected: .todos)
        #expect(items.map(\.tab) == [.todos, .base, .andar(a.id), .andar(b.id)])
        #expect(items.map(\.title) == ["Todos", "Cercado · base", "a", "b"])
        #expect(items.map(\.meta) == ["3 contextos", "1 agente", "2 agentes", "pronto"])
    }

    @Test func storedAndarThatIsGoneFallsBackToTodos() {
        let p = paddock("p"), a = andar("a", in: p)
        #expect(ContextTabs.selection(stored: .andar(UUID()), andares: [a]) == .todos)
        #expect(ContextTabs.selection(stored: nil, andares: [a]) == .todos)
        #expect(ContextTabs.selection(stored: .andar(a.id), andares: [a]) == .andar(a.id))
        #expect(ContextTabs.selection(stored: .base, andares: [a]) == .base)
    }

    @MainActor @Test func choiceIsPerPaddockAndPersisted() {
        let p = paddock("p"), q = paddock("q"), a = andar("a", in: p), b = andar("b", in: q)
        let d = freshDefaults(), tabs = TabViewport(defaults: d)
        tabs.pick(.andar(a.id), paddock: p.id)
        #expect(tabs.tab(paddock: p, andares: [a, b]) == .andar(a.id))
        #expect(tabs.tab(paddock: q, andares: [a, b]) == .todos)   // p's pick does not leak into q
        #expect(d.string(forKey: "collie.contextTab.\(p.id.uuidString)") == a.id.uuidString)
        #expect(TabViewport(defaults: d).tab(paddock: p, andares: [a, b]) == .andar(a.id))   // read back after a relaunch
    }

    @Test func contextTabRoundTripsThroughAString() throws {
        let id = UUID()
        for t in [ContextTab.todos, .base, .andar(id)] {
            #expect(ContextTab(string: t.string) == t)
            let data = try JSONEncoder().encode([t])
            #expect(String(data: data, encoding: .utf8) == "[\"\(t.string)\"]")
            #expect(try JSONDecoder().decode([ContextTab].self, from: data) == [t])
        }
        #expect(ContextTab(string: "nada") == nil)
    }

    @Test func waitingComesFromTheParameter() {
        let p = paddock("p"), a = andar("a", in: p)
        let items = ContextTabs.tabs(paddock: p, andares: [a], terminals: [], selected: .base, waiting: [.andar(a.id)])
        #expect(items.map(\.waiting) == [false, false, true])
    }

    @Test func selectedTabIsMarked() {
        let p = paddock("p"), a = andar("a", in: p)
        let items = ContextTabs.tabs(paddock: p, andares: [a], terminals: [], selected: .andar(a.id))
        #expect(items.map(\.isSelected) == [false, false, true])
    }

    @Test func newAgentGoesToTheAndarOnlyOnAnAndarTab() {
        let id = UUID()
        #expect(NewAgentTarget.andar(for: .andar(id)) == id)
        #expect(NewAgentTarget.andar(for: .base) == nil)
        #expect(NewAgentTarget.andar(for: .todos) == nil)
    }

    @Test func otherPaddocksAndaresAndFolderPaddockGiveNoTabs() {
        let p = paddock("p"), q = paddock("q")
        #expect(ContextTabs.tabs(paddock: p, andares: [andar("fora", in: q)], terminals: [], selected: .base).isEmpty)
        #expect(ContextTabs.tabs(paddock: nil, andares: [andar("a", in: p)], terminals: [], selected: .base).isEmpty)
    }
}
