import Foundation
import Testing
import CollieClient
import CollieCore
@testable import CollieApp

private func term(_ name: String, paddock: UUID?, bay: UUID? = nil) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: name, preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: paddock)
    t.bayId = bay
    return t
}

private func paddock(_ name: String) -> Paddock {
    Paddock(id: UUID(), name: name, repoRoot: "/r", path: "/r/\(name)", branch: "collie/\(name)", baseBranch: "main")
}

private func bay(_ name: String, in p: Paddock, at t: TimeInterval = 0, state: Bay.State = .ativo) -> Bay {
    Bay(name: name, paddockId: p.id, branch: "collie/bay/\(name)", base: "abc", path: "/r/bay-\(name)",
          createdAt: Date(timeIntervalSince1970: t), state: state)
}

private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: "ContextTabsTests.\(UUID().uuidString)")! }

@Suite(.appPT) struct ContextTabsTests {
    @Test func paddockWithoutBayHasNoTabsAndShowsTheBase() {
        let p = paddock("p")
        #expect(ContextTabs.tabs(paddock: p, bays: [], terminals: [term("Main", paddock: p.id)], selected: .base).isEmpty)
        #expect(ContextTabs.selection(stored: .todos, bays: []) == .base)
        #expect(ContextTabs.selection(stored: nil, bays: []) == .base)
    }

    @Test func twoBaysGiveTodosBaseThenBaysByCreation() {
        let p = paddock("p"), b = bay("b", in: p, at: 20, state: .pronto), a = bay("a", in: p, at: 10)
        let ts = [term("Main", paddock: p.id), term("x", paddock: p.id, bay: a.id), term("y", paddock: p.id, bay: a.id)]
        let items = ContextTabs.tabs(paddock: p, bays: [b, a], terminals: ts, selected: .todos)
        #expect(items.map(\.tab) == [.todos, .base, .bay(a.id), .bay(b.id)])
        #expect(items.map(\.title) == ["Todos", "Cercado · base", "a", "b"])
        #expect(items.map(\.meta) == ["", "", "", "pronta"])
        let picked = ContextTabs.tabs(paddock: p, bays: [b, a], terminals: ts, selected: .bay(b.id))
        #expect(picked.map(\.meta) == ["", "", "", ""])
    }

    @Test func storedBayThatIsGoneFallsBackToTodos() {
        let p = paddock("p"), a = bay("a", in: p)
        #expect(ContextTabs.selection(stored: .bay(UUID()), bays: [a]) == .todos)
        #expect(ContextTabs.selection(stored: nil, bays: [a]) == .todos)
        #expect(ContextTabs.selection(stored: .bay(a.id), bays: [a]) == .bay(a.id))
        #expect(ContextTabs.selection(stored: .base, bays: [a]) == .base)
    }

    @MainActor @Test func choiceIsPerPaddockAndPersisted() {
        let p = paddock("p"), q = paddock("q"), a = bay("a", in: p), b = bay("b", in: q)
        let d = freshDefaults(), tabs = TabViewport(defaults: d)
        tabs.pick(.bay(a.id), paddock: p.id)
        #expect(tabs.tab(paddock: p, bays: [a, b]) == .bay(a.id))
        #expect(tabs.tab(paddock: q, bays: [a, b]) == .todos)   // p's pick does not leak into q
        #expect(d.string(forKey: "collie.contextTab.\(p.id.uuidString)") == a.id.uuidString)
        #expect(TabViewport(defaults: d).tab(paddock: p, bays: [a, b]) == .bay(a.id))   // read back after a relaunch
    }

    @Test func contextTabRoundTripsThroughAString() throws {
        let id = UUID()
        for t in [ContextTab.todos, .base, .bay(id)] {
            #expect(ContextTab(string: t.string) == t)
            let data = try JSONEncoder().encode([t])
            #expect(String(data: data, encoding: .utf8) == "[\"\(t.string)\"]")
            #expect(try JSONDecoder().decode([ContextTab].self, from: data) == [t])
        }
        #expect(ContextTab(string: "nada") == nil)
    }

    @Test func waitingComesFromTheParameter() {
        let p = paddock("p"), a = bay("a", in: p)
        let items = ContextTabs.tabs(paddock: p, bays: [a], terminals: [], selected: .base, waiting: [.bay(a.id)])
        #expect(items.map(\.waiting) == [false, false, true])
    }

    @Test func selectedTabIsMarked() {
        let p = paddock("p"), a = bay("a", in: p)
        let items = ContextTabs.tabs(paddock: p, bays: [a], terminals: [], selected: .bay(a.id))
        #expect(items.map(\.isSelected) == [false, false, true])
    }

    @Test func newAgentGoesToTheBayOnlyOnABayTab() {
        let id = UUID()
        #expect(NewAgentTarget.bay(for: .bay(id)) == id)
        #expect(NewAgentTarget.bay(for: .base) == nil)
        #expect(NewAgentTarget.bay(for: .todos) == nil)
    }

    @Test func otherPaddocksBaysAndFolderPaddockGiveNoTabs() {
        let p = paddock("p"), q = paddock("q")
        #expect(ContextTabs.tabs(paddock: p, bays: [bay("fora", in: q)], terminals: [], selected: .base).isEmpty)
        #expect(ContextTabs.tabs(paddock: nil, bays: [bay("a", in: p)], terminals: [], selected: .base).isEmpty)
    }
}
