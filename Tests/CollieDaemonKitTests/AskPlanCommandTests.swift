import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func askTestAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func askTestInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func askTestToken(_ id: UUID) async -> String { await auth.issue(for: id) }
}

/// A runner that holds each `run` until released or cancelled, and can hold `availability`; it records whether
/// `BoundedProcess.killOnCancel` was on in each run (the real runner's process dies on cancel only then).
private final class HeldRunner: CuratorRunner, @unchecked Sendable {
    private let lock = NSLock()
    let info = ClaudeCuratorRunner.claudeInfo
    let started: AsyncStream<Void>, availAsked: AsyncStream<Void>
    private let startedK: AsyncStream<Void>.Continuation, availK: AsyncStream<Void>.Continuation
    private var runK: [UUID: CheckedContinuation<Void, Never>] = [:], released = false
    private var availHeld: Bool, availWaiter: CheckedContinuation<Void, Never>?
    private var _kill: [Bool] = [], _cancelled = 0
    var output = CuratorOutput(json: .object(["steps": .array([]), "question": .string("qual repositório?")]))
    var kill: [Bool] { lock.withLock { _kill } }
    var cancelled: Int { lock.withLock { _cancelled } }
    var runs: Int { kill.count }

    init(holdAvailability: Bool = false) {
        availHeld = holdAvailability
        (started, startedK) = AsyncStream.makeStream()
        (availAsked, availK) = AsyncStream.makeStream()
    }
    func models() async -> [String] { [] }
    func billing() async -> CuratorBilling { .included("teste") }
    func availability() async -> CuratorAvailability {
        if lock.withLock({ availHeld }) {
            availK.yield()
            await withCheckedContinuation { k in lock.withLock { availWaiter = k } }
        }
        return .available
    }
    func releaseAvailability() { let k = lock.withLock { availHeld = false; defer { availWaiter = nil }; return availWaiter }; k?.resume() }
    /// Lets every held run (and later ones) answer.
    func release() { let ks = lock.withLock { released = true; defer { runK = [:] }; return runK.values }; ks.forEach { $0.resume() } }

    func run(_ c: CuratorCall, model: String, timeout: Duration) async throws(ProtocolError) -> CuratorOutput {
        let id = UUID()
        lock.withLock { _kill.append(BoundedProcess.killOnCancel) }
        startedK.yield()
        await withTaskCancellationHandler {
            await withCheckedContinuation { k in
                let now = lock.withLock { () -> Bool in
                    if released || Task.isCancelled { return true }
                    runK[id] = k; return false
                }
                if now { k.resume() }
            }
        } onCancel: {
            let k = lock.withLock { _cancelled += 1; defer { runK[id] = nil }; return runK[id] }
            k?.resume()
        }
        if Task.isCancelled { throw ProtocolError(code: .timeout, message: "killed") }
        return output
    }
}

private func call() -> CuratorCall { CuratorCall(instructions: "i", input: "x", schema: "{}") }
private func asking(_ c: Curator) -> Task<Result<CuratorOutput, ProtocolError>, Never> {
    Task { do throws(ProtocolError) { return .success(try await c.ask(call())) } catch { return .failure(error) } }
}
private func curatorDir() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("collie-ask-\(UUID().uuidString.prefix(8))/curator")
}
private let cancelled = ProtocolError(code: .conflict, message: "pedido cancelado")
private func failure(_ r: Result<CuratorOutput, ProtocolError>) -> ProtocolError? { if case .failure(let e) = r { e } else { nil } }

/// Repos under a temp dir: `live-show` (a repo) with `react` and `api` inside, each with its own `.git`.
private func tree() throws -> URL {
    let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("collie-askt-\(UUID().uuidString.prefix(8))")
    for d in ["live-show/.git", "live-show/react/.git", "live-show/api/.git"] {
        try FileManager.default.createDirectory(at: base.appendingPathComponent(d), withIntermediateDirectories: true)
    }
    return base
}

private func step(_ action: String, _ args: [String: String]) -> AskStep { AskStep(action: action, args: args) }
private func json(_ plan: AskPlan) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(plan))
}

@Suite(.serialized, .curatorPT) struct AskPlanCommandTests {
    private func plan(_ d: Daemon, _ p: Paths, _ args: [String: JSONValue]) async throws -> Response {
        try await send(p, Request(id: "a", token: d.adminToken, command: "admin.ask.plan", args: args), timeoutSeconds: 30)
    }

    /// A workspace with the paddock `old` (repoRoot `live-show`) and the dead terminal `dead`.
    private func seed(_ d: Daemon, _ base: URL) async -> String {
        let root = base.appendingPathComponent("live-show").path
        await d.router.askTestAdd(Paddock(id: UUID(), name: "old", repoRoot: root, path: root + "/.collie/paddocks/old",
                                          branch: "collie/old", baseBranch: "main"))
        await d.router.askTestInsert(TerminalRecord(id: UUID(), name: "dead", preset: .shell, command: nil, cwd: "/tmp",
                                                    isShepherd: false, paddockId: nil, projectRoot: "/tmp"))
        return root
    }

    @Test func planReturnsTheModelSteps() async throws {
        let base = try tree(); defer { try? FileManager.default.removeItem(at: base) }
        let fake = FakeCurator()
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let root = await seed(d, base)
            let showon = AskPlan(steps: [
                step("paddock.create", ["name": "front", "repo": root + "/react"]),
                step("paddock.create", ["name": "back", "repo": root + "/api"]),
                step("agent.open", ["paddock": "front", "name": "front", "preset": "claude", "task": "faça X"]),
                step("agent.open", ["paddock": "back", "name": "back", "preset": "codex", "task": "faça Y"]),
                step("agent.open", ["paddock": "old", "name": "rev", "preset": "claude", "task": "revise"]),
            ])
            fake.output = CuratorOutput(json: try json(showon))
            let r = try await plan(d, p, ["request": .string("abra front e back")])
            guard case .object(let o)? = r.result else { Issue.record("\(r)"); return }
            #expect(o["plan"] == (try json(showon)))
            guard case .array(let repos)? = o["repos"] else { Issue.record("\(o)"); return }
            #expect(Set(repos.compactMap { if case .string(let s) = $0 { s } else { nil } }) == [root, root + "/react", root + "/api"] && repos.count == 3)
            // the model got the paddock's repo and its children, the paddock and the dead terminal; sonnet
            let input = try #require(fake.inputs.first)
            let world = try JSONDecoder().decode(AskWorld.self, from: Data(input.utf8))
            #expect(Set(world.repos) == [root, root + "/react", root + "/api"])
            #expect(world.paddocks == ["old": root] && world.terminals == ["dead"] && world.request == "abra front e back")
            #expect(fake.models == ["sonnet"])
        }
    }

    @Test func invalidPlanIsAnError() async throws {
        let base = try tree(); defer { try? FileManager.default.removeItem(at: base) }
        let fake = FakeCurator()
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let root = await seed(d, base)
            let answers: [JSONValue] = [
                // a dead terminal's name (admin.spawn would replace it)
                try json(AskPlan(steps: [step("agent.open", ["paddock": "old", "name": "Dead", "preset": "claude", "task": "t"])])),
                // an invented action
                try json(AskPlan(steps: [step("paddock.delete", ["name": "old"])])),
                // a missing parameter
                try json(AskPlan(steps: [step("paddock.create", ["name": "front"])])),
                // no steps and no question
                try json(AskPlan(steps: [])),
                // not a plan at all
                .object(["ops": .array([])]),
                .object(["steps": .string("x")]),
            ]
            for a in answers {
                fake.output = CuratorOutput(json: a)
                let r = try await plan(d, p, ["request": .string("pedido")])
                #expect(r.error?.code == .invalidArgs && r.result == nil, "\(a) → \(r)")
            }
            // the same agent in the existing paddock under a free name passes: the refusal above was the name
            fake.output = CuratorOutput(json: try json(AskPlan(steps: [step("agent.open", ["paddock": "old", "name": "live", "preset": "claude", "task": "t"])])))
            #expect(try await plan(d, p, ["request": .string("pedido")]).ok)
            _ = root
        }
    }

    @Test func terminalTokenIsRefused() async throws {
        let fake = FakeCurator()
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let t = TerminalRecord(id: UUID(), name: "W", preset: .shell, command: nil, cwd: "/tmp", isShepherd: true, paddockId: nil, projectRoot: "/tmp")
            await d.router.askTestInsert(t)
            let tok = await d.router.askTestToken(t.id)
            for cmd in ["admin.ask.plan", "admin.ask.cancel"] {
                let r = try await send(p, Request(id: "t", terminalId: t.id.uuidString, token: tok, command: cmd, args: ["request": .string("abra")]))
                #expect(r.error?.code == .unauthorized, "\(cmd): \(r)")
            }
            #expect(fake.calls == 0)
            // the admin token reaches the planner
            #expect(try await plan(d, p, ["request": .string("abra")]).error?.code == .invalidArgs && fake.calls == 1)
        }
    }

    @Test func notExposedToMCP() {
        for c in ["admin.ask.plan", "admin.ask.cancel"] {
            let spec = Commands.spec(c)
            #expect(spec != nil && spec?.exposedToMCP == false, "\(c)")
        }
        let tools = "\(MCPSchema.tools(shepherd: true))"
        #expect(!tools.contains("ask.plan") && !tools.contains("ask_plan") && !tools.contains("ask.cancel") && !tools.contains("ask_cancel"))
    }

    @Test func requestOver4000IsRefusedWithoutCallingTheModel() async throws {
        let fake = FakeCurator()
        fake.output = CuratorOutput(json: .object(["steps": .array([]), "question": .string("qual?")]))
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let over = try await plan(d, p, ["request": .string(String(repeating: "a", count: 4001))])
            #expect(over.error?.code == .invalidArgs && fake.calls == 0, "\(over)")
            let at = try await plan(d, p, ["request": .string(String(repeating: "a", count: 4000))])
            #expect(at.ok && fake.calls == 1, "\(at)")
        }
    }

    @Test func meteredLoginWithoutConsentNeverRuns() async throws {
        let fake = FakeCurator()
        fake.bills = .metered("API")
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let r = try await plan(d, p, ["request": .string("abra")])
            #expect(r.error?.code == .unavailable && fake.calls == 0, "\(r)")
            let m = r.error?.message ?? ""
            #expect(m.contains("Preferências") || m.contains("Preferences"), "\(m)")
            // with the consent on file it runs
            _ = try await send(p, Request(id: "c", token: d.adminToken, command: "memory.curator", args: ["consent": .string("claude")]), timeoutSeconds: 30)
            fake.output = CuratorOutput(json: .object(["steps": .array([]), "question": .string("qual?")]))
            #expect(try await plan(d, p, ["request": .string("abra")]).ok && fake.calls == 1)
        }
    }

    @Test func cancelEndsThePendingCall() async throws {
        let held = HeldRunner()
        try await withDaemon(configure: { $0.curatorRunner = held }) { d, p in
            var started = held.started.makeAsyncIterator()
            let pending = Task { try await plan(d, p, ["request": .string("abra")]) }
            await started.next()
            let c = try await send(p, Request(id: "x", token: d.adminToken, command: "admin.ask.cancel"))
            #expect(c.ok, "\(c)")
            let r = try await pending.value
            #expect(r.error?.code == .conflict, "\(r)")
            // the run saw the cancel with killOnCancel on: the real claude's process group is killed
            #expect(held.cancelled == 1 && held.kill == [true])
        }
    }

    @Test func aSecondAskCancelsTheFirst() async throws {
        let held = HeldRunner()
        let c = Curator(dir: curatorDir(), runner: held, clock: ManualClock())
        var started = held.started.makeAsyncIterator()
        let first = asking(c)
        await started.next()
        let second = asking(c)
        await started.next()
        #expect(failure(await first.value) == cancelled)
        #expect(held.cancelled == 1 && held.kill == [true, true])
        held.release()   // the second was still pending: it gets its own answer
        #expect((try? (await second.value).get())?.json == held.output.json)
    }

    @Test func cancelWhileCheckingAvailabilityDropsTheRequest() async throws {
        let held = HeldRunner(holdAvailability: true)
        let c = Curator(dir: curatorDir(), runner: held, clock: ManualClock())
        var asked = held.availAsked.makeAsyncIterator()
        let pending = asking(c)
        await asked.next()
        await c.cancelAsk()
        held.releaseAvailability()
        #expect(failure(await pending.value) == cancelled)
        #expect(held.runs == 0)
    }
}

