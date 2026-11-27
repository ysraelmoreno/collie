import Foundation
import Testing
import CollieClient
import CollieCore
import CollieProtocol
@testable import CollieApp

private let paddock = Paddock(id: UUID(), name: "p", repoRoot: "/r", path: "/r/p", branch: "collie/p", baseBranch: "main")

private func andar(_ name: String) -> Andar {
    Andar(name: name, paddockId: paddock.id, branch: "collie/andar/\(name)", base: "abc", path: "/r/andar-\(name)",
          createdAt: Date(timeIntervalSince1970: 0))
}

/// The ops' calls, recorded: no daemon.
@MainActor private final class Calls {
    var created: [(UUID, String)] = []
    var dropped: [String] = []
    var spawned: [UUID] = []
    var any: Int { created.count + dropped.count + spawned.count }
}

@MainActor private func actions(createFails: Bool = false, dropFails: Bool = false) -> (AndarActions, Calls, TabViewport) {
    let client = DaemonClient(paths: Paths(root: FileManager.default.temporaryDirectory.appendingPathComponent("collie-andar-\(UUID())")))
    let tabs = TabViewport(defaults: UserDefaults(suiteName: "AndarActionsTests.\(UUID().uuidString)")!)
    let a = AndarActions(client: client, tabs: tabs), calls = Calls()
    a.createOp = { p, n in
        calls.created.append((p, n))
        if createFails { throw ProtocolError(code: .internal, message: "já existe um andar 'x'") }
        return Andar(name: n, paddockId: p, branch: "collie/andar/\(n)", base: "abc", path: "/r/andar-\(n)", createdAt: Date(timeIntervalSince1970: 0))
    }
    a.dropOp = { _, n in
        calls.dropped.append(n)
        if dropFails { throw ProtocolError(code: .internal, message: "o patch falhou") }
        return ["/r/.collie/patches/\(n).patch"]
    }
    a.spawnOp = { calls.spawned.append($0.id) }
    return (a, calls, tabs)
}

@MainActor @Suite(.appPT) struct AndarActionsTests {
    @Test func createCallsTheOpAndPicksTheAndarTab() async throws {
        let (a, calls, tabs) = actions()
        await a.create(NewAndarForm(name: "Relatório Mensal"), paddock: paddock)?.value
        #expect(calls.created.count == 1 && calls.created.first?.0 == paddock.id && calls.created.first?.1 == "relatorio-mensal")
        guard case .andar = tabs.stored(paddock.id) else { Issue.record("no andar tab picked"); return }
        #expect(a.message == nil)
    }

    @Test func createFailureIsAMessageAndPicksNothing() async {
        let (a, _, tabs) = actions(createFails: true)
        await a.create(NewAndarForm(name: "x"), paddock: paddock)?.value
        #expect(a.message == "já existe um andar 'x'")
        #expect(tabs.stored(paddock.id) == nil)
    }

    @Test func landAndPRCallNoOp() {
        let (a, calls, _) = actions()
        let x = andar("x")
        #expect(a.perform(.land, on: x) == nil)
        #expect(a.perform(.openPR, on: x) == nil)
        #expect(calls.any == 0 && a.last == nil)
    }

    @Test func firstDiscardOnlyArmsAndWarns() {
        let (a, calls, _) = actions()
        let x = andar("x")
        #expect(a.perform(.discard, on: x) == "Clique de novo para descartar. Um patch das mudanças fica guardado.")
        #expect(a.armed == x.id && calls.dropped.isEmpty)
    }

    @Test func secondDiscardOnTheSameAndarDropsOnceShowsThePatchAndGoesToTodos() async {
        let (a, calls, tabs) = actions()
        let x = andar("x")
        tabs.pick(.andar(x.id), paddock: paddock.id)
        a.perform(.discard, on: x)
        a.perform(.discard, on: x)
        await a.last?.value
        #expect(calls.dropped == ["x"])
        #expect(a.armed == nil)
        #expect(a.message?.contains("/r/.collie/patches/x.patch") == true)
        #expect(tabs.stored(paddock.id) == .todos)
    }

    @Test func discardOnAThenBArmsBAndDropsNothing() {
        let (a, calls, _) = actions()
        let x = andar("a"), y = andar("b")
        a.perform(.discard, on: x)
        #expect(a.perform(.discard, on: y) != nil)
        #expect(a.armed == y.id && calls.dropped.isEmpty)
    }

    @Test func aTabChangeBetweenTheClicksDisarms() {
        let (a, calls, tabs) = actions()
        let x = andar("x")
        a.perform(.discard, on: x)
        tabs.pick(.base, paddock: paddock.id)
        #expect(a.armed == nil)
        #expect(a.perform(.discard, on: x) != nil)   // arms again, no drop
        #expect(calls.dropped.isEmpty)
    }

    @Test func anotherActionBetweenTheClicksDisarms() {
        let (a, calls, _) = actions()
        let x = andar("x")
        a.perform(.discard, on: x)
        a.perform(.land, on: x)
        #expect(a.armed == nil)
        a.perform(.discard, on: x)
        #expect(calls.dropped.isEmpty && a.armed == x.id)
    }

    @Test func theAndarLeavingTheMirrorDisarms() {
        let (a, _, _) = actions()
        let x = andar("x")
        a.perform(.discard, on: x)
        a.sync([x])
        #expect(a.armed == x.id)
        a.sync([])
        #expect(a.armed == nil)
    }

    @Test func dropFailureIsAMessageAndDisarms() async {
        let (a, calls, tabs) = actions(dropFails: true)
        let x = andar("x")
        tabs.pick(.andar(x.id), paddock: paddock.id)
        a.perform(.discard, on: x)
        a.perform(.discard, on: x)
        await a.last?.value
        #expect(calls.dropped == ["x"] && a.message == "o patch falhou" && a.armed == nil)
        #expect(tabs.stored(paddock.id) == .andar(x.id))
    }

    @Test func newAgentAsksTheTerminalAimedAtTheAndar() {
        let (a, calls, tabs) = actions()
        let x = andar("x")
        a.perform(.newAgent, on: x)
        #expect(calls.spawned == [x.id])
        #expect(tabs.stored(paddock.id) == .andar(x.id))
        #expect(NewAgentTarget.andar(for: tabs.stored(paddock.id)!) == x.id)
    }
}
