import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import CollieApp

/// Records every call. A created paddock is never added to `paddocks`: the app's mirror gets it from the event
/// stream, with no order against the `paddock.create` reply.
@MainActor private final class FakeAskBackend: AskBackend {
    var calls: [String] = []
    var paddocks: [Paddock] = []
    var message: String?
    var selected: [UUID?] = []
    var plan = AskPlan(steps: [])
    var onPlan: () -> Void = {}
    var onCreate: () throws -> Void = {}

    func planAsk(_ request: String, folder: String?) async throws -> AskPlan {
        calls.append("plan \(request)"); onPlan(); return plan
    }
    func cancelAsk() async { calls.append("cancel") }
    func createPaddock(name: String, repo: String) async throws -> Paddock {
        calls.append("create \(name) \(repo)")
        try onCreate()
        return Paddock(id: UUID(), name: name, repoRoot: repo, path: "\(repo)/.collie/paddocks/\(name)",
                       branch: "collie/\(name)", baseBranch: "main")
    }
    func openAgent(name: String, preset: Preset, cwd: String, paddock: String, task: String) async throws -> String? {
        calls.append("open \(name) \(preset.rawValue) \(cwd) \(paddock) \(task)"); onOpen(); return promptError
    }
    var promptError: String?
    var onOpen: () -> Void = {}
    func select(_ id: UUID?) { selected.append(id) }
}

private func step(_ action: String, _ args: [String: String]) -> AskStep { AskStep(action: action, args: args) }

@MainActor @Suite(.appPT) struct AskModelTests {
    /// Types the request, waits for the plan, confirms it and waits for the run.
    private func confirm(_ model: AskModel) async {
        model.edit("@do it")
        model.submit()
        await model.planTask?.value
        model.submit()
        await model.runTask?.value
    }

    @Test func confirmedPlanCallsTheBackendInOrder() async {
        let b = FakeAskBackend()
        b.plan = AskPlan(steps: [
            step("paddock.create", ["name": "front", "repo": "/r/react"]),
            step("paddock.create", ["name": "back", "repo": "/r/api"]),
            step("agent.open", ["paddock": "front", "name": "front", "preset": "claude", "task": "X"]),
            step("agent.open", ["paddock": "back", "name": "back", "preset": "codex", "task": "Y"]),
        ])
        let model = AskModel(backend: b)
        model.folder = { nil }
        await confirm(model)
        // the agents open in paddocks the mirror has not seen yet: cwd comes from the create reply
        #expect(b.calls == ["plan do it", "create front /r/react", "create back /r/api",
                            "open front claude /r/react/.collie/paddocks/front front X",
                            "open back codex /r/api/.collie/paddocks/back back Y"])
        #expect(b.selected.count == 1 && b.selected.first! != nil)   // clean finish: goes to the first new paddock
        #expect(model.bar.phase == .typing && b.message == nil)
    }

    @Test func paddockNamesMatchWithoutCaseAndAMissingOneSelectsNothing() async {
        let b = FakeAskBackend()
        let old = Paddock(id: UUID(), name: "old", repoRoot: "/r/api", path: "/r/api/.collie/paddocks/old",
                          branch: "collie/old", baseBranch: "main")
        b.paddocks = [old]
        b.plan = AskPlan(steps: [step("agent.open", ["paddock": "OLD", "name": "a", "preset": "claude", "task": "T"]),
                                 step("go.to", ["paddock": "Old"])])
        let model = AskModel(backend: b)
        model.folder = { nil }
        await confirm(model)
        #expect(b.calls.last == "open a claude /r/api/.collie/paddocks/old old T")
        #expect(b.selected == [old.id, old.id])   // the go.to step, then the clean finish

        let ghost = FakeAskBackend()
        ghost.paddocks = [old]
        ghost.plan = AskPlan(steps: [step("go.to", ["paddock": "ghost"])])
        let m2 = AskModel(backend: ghost)
        m2.folder = { nil }
        await confirm(m2)
        #expect(ghost.selected.isEmpty)   // never select(nil): the current paddock stays
        guard case .running(let states) = m2.bar.phase, case .failed = states.first else {
            Issue.record("the go.to step should fail: \(m2.bar.phase)"); return
        }
    }

    @Test func lateAnswerAfterEscapeShowsNothing() async {
        let b = FakeAskBackend()
        b.plan = AskPlan(steps: [step("go.to", ["paddock": "old"])])
        let model = AskModel(backend: b)
        model.folder = { nil }
        b.onPlan = { model.escape() }   // the owner presses esc while the model plans; the answer arrives after
        model.edit("@go")
        model.submit()
        await model.planTask?.value
        #expect(model.bar.phase == .typing)
        #expect(model.bar.text == "@go")
        model.submit()   // the field still works: a new request plans again
        #expect(model.bar.phase == .planning)
    }

    @Test func closedBarErrorReachesTheAlert() async {
        let b = FakeAskBackend()
        b.plan = AskPlan(steps: [step("paddock.create", ["name": "front", "repo": "/r/react"])])
        let model = AskModel(backend: b)
        model.folder = { nil }
        model.open = true
        model.onClose = { model.open = false }
        b.onCreate = {
            model.escape()   // the owner closes the bar while it runs
            throw ProtocolError(code: .internal, message: "disk full")
        }
        await confirm(model)
        #expect(!model.open)
        #expect(b.message?.contains("disk full") == true)

        let shown = FakeAskBackend()
        shown.plan = b.plan
        shown.onCreate = { throw ProtocolError(code: .internal, message: "disk full") }
        let m2 = AskModel(backend: shown)
        m2.folder = { nil }
        m2.open = true
        await confirm(m2)
        #expect(shown.message == nil)   // the open bar shows it in the step
    }

    @Test func undeliveredTaskStaysInTheBarOrReachesTheAlert() async {
        let plan = AskPlan(steps: [
            step("paddock.create", ["name": "front", "repo": "/r/react"]),
            step("agent.open", ["paddock": "front", "name": "front", "preset": "claude", "task": "X"]),
        ])
        let shown = FakeAskBackend()
        shown.plan = plan
        shown.promptError = "trust dialog"
        let model = AskModel(backend: shown)
        model.folder = { nil }
        model.open = true
        await confirm(model)
        guard case .running(let states) = model.bar.phase else {
            Issue.record("an undelivered task keeps the result on screen: \(model.bar.phase)"); return
        }
        #expect(states.last == .undelivered("trust dialog"))
        #expect(shown.selected.isEmpty && shown.message == nil)

        let closed = FakeAskBackend()
        closed.plan = plan
        closed.promptError = "trust dialog"
        let m2 = AskModel(backend: closed)
        m2.folder = { nil }
        m2.open = true
        m2.onClose = { m2.open = false }
        closed.onOpen = { m2.escape() }   // the owner closes the bar while it runs
        await confirm(m2)
        #expect(!m2.open)
        #expect(closed.message?.contains("trust dialog") == true)
        #expect(closed.message?.hasPrefix(tr("tarefa não entregue", "task not delivered")) == true)
    }

    @Test func commandsStillFilterWithoutAt() {
        let commands = [PaletteCommand(id: "terminal", title: "Novo terminal", run: {}),
                        PaletteCommand(id: "fit", title: "Ajustar à tela", run: {})]
        let model = AskModel(backend: FakeAskBackend())
        model.edit("termi")
        #expect(!model.active)
        #expect(CommandPalette.filter(commands, model.bar.text).map(\.id) == ["terminal"])
        model.edit("@termi")
        #expect(model.active)
        model.submit()
        #expect(model.bar.phase == .planning)
    }
}
