import Foundation
import Observation
import CollieClient
import CollieCore
import CollieProtocol

/// What the `@` mode needs from the app; `PaddockActions` in the app, a fake in the tests.
@MainActor protocol AskBackend: AnyObject {
    func planAsk(_ request: String, folder: String?) async throws -> AskPlan
    func cancelAsk() async
    /// The created record, from the `paddock.create` reply: the mirror (`paddocks`) may not have it yet.
    func createPaddock(name: String, repo: String) async throws -> Paddock
    func openAgent(name: String, preset: Preset, cwd: String, paddock: String, task: String) async throws -> String?
    var paddocks: [Paddock] { get }
    func select(_ id: UUID?)
    /// The app's alert: where an error goes while the bar is closed.
    var message: String? { get set }
}

/// The palette's `@` mode: holds the `AskBarState`, runs its effects and is the plan's `AskHost`. It lives in
/// `ContentView`, not in the sheet, so closing the bar does not stop a run; reopening shows how it goes.
@MainActor @Observable final class AskModel: AskHost {
    private(set) var bar = AskBarState()
    /// Whether the palette is on screen (the sheet sets it); closed, a run's failure goes to `backend.message`.
    var open = false
    /// Closes the palette (the `close` effect).
    var onClose: () -> Void = {}
    /// The last folder of "Novo cercado": one more root for the repo candidates.
    var folder: () -> String? = { UserDefaults.standard.string(forKey: PaddockActions.repoKey) }
    private let backend: any AskBackend
    /// Paddocks this model created, by the `paddock.create` reply (ahead of the mirror).
    private var created: [Paddock] = []
    private(set) var planTask: Task<Void, Never>?
    private(set) var runTask: Task<Void, Never>?
    /// The steps of the last confirmed plan (the view shows them beside their states).
    private(set) var runSteps: [AskStep] = []

    init(backend: any AskBackend) { self.backend = backend }

    /// The palette's text field and keys.
    func edit(_ s: String) { send(.edit(s)) }
    func submit() { send(.submit) }
    func escape() { send(.escape) }

    /// Whether the palette shows this mode (not the command list).
    var active: Bool {
        if case .typing = bar.phase { return bar.text.hasPrefix("@") }
        return true
    }

    func send(_ e: AskBarState.Event) {
        for effect in bar.apply(e) { perform(effect) }
    }

    private func perform(_ effect: AskBarState.Effect) {
        switch effect {
        case .plan(let text, let ticket):
            planTask = Task { [backend, folder] in
                do { send(.planned(ticket: ticket, try await backend.planAsk(text, folder: folder()))) }
                catch { send(.planFailed(ticket: ticket, (error as? ProtocolError)?.message ?? error.localizedDescription)) }
            }
        case .cancelPlan:
            planTask?.cancel()
            Task { [backend] in await backend.cancelAsk() }
        case .run(let steps):
            created = []
            runSteps = steps
            runTask = Task {
                let states = await AskRunner.run(steps, host: self) { i, s in await self.send(.step(i, s)) }
                let open = self.open
                send(.finished)
                guard !open else { return }
                let problems = states.compactMap { s -> String? in
                    if case .failed(let m) = s { return m }
                    if case .undelivered(let m) = s { return tr("tarefa não entregue: \(m)", "task not delivered: \(m)") }
                    return nil
                }
                if !problems.isEmpty { backend.message = problems.joined(separator: "\n") }
            }
        case .close:
            onClose()
        case .goTo(let name):
            if let p = paddock(name) { backend.select(p.id) }
        }
    }

    /// Names compare without case, as the plan's validation and the daemon do; a paddock created by this run is found
    /// before the mirror has it.
    private func paddock(_ name: String) -> Paddock? {
        (created + backend.paddocks).first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    // MARK: AskHost

    func createPaddock(name: String, repo: String) async throws {
        created.append(try await backend.createPaddock(name: name, repo: repo))
    }

    func openAgent(paddock name: String, name agent: String, preset: String, task: String) async throws -> String? {
        guard let p = paddock(name) else {
            throw ProtocolError(code: .invalidArgs, message: tr("cercado \(name) não encontrado", "paddock \(name) not found"))
        }
        return try await backend.openAgent(name: agent, preset: Preset(rawValue: preset) ?? .claude, cwd: p.path,
                                           paddock: p.name, task: task)
    }

    func go(paddock name: String) async throws {
        guard let p = paddock(name) else {
            throw ProtocolError(code: .invalidArgs, message: tr("cercado \(name) não encontrado", "paddock \(name) not found"))
        }
        backend.select(p.id)
    }
}

extension PaddockActions: AskBackend {
    func planAsk(_ request: String, folder: String?) async throws -> AskPlan { try await client.planAsk(request, folder: folder) }
    func cancelAsk() async { await client.cancelAsk() }
    func createPaddock(name: String, repo: String) async throws -> Paddock { try await client.createPaddock(name: name, folder: repo) }
    func openAgent(name: String, preset: Preset, cwd: String, paddock: String, task: String) async throws -> String? {
        try await client.openAgent(name: name, preset: preset, cwd: cwd, paddock: paddock, task: task)
    }
    var paddocks: [Paddock] { client.paddocks }
}
