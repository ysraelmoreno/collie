import CollieCore
import CollieProtocol
import Foundation
import Testing

/// Records every host call and every reported state; fails the paddocks in `failing`.
actor FakeHost: AskHost {
    var calls: [String] = []
    var updates: [String] = []
    let failing: Set<String>
    let undelivered: String?
    let error: any Error

    init(failing: Set<String> = [], undelivered: String? = nil,
         error: any Error = ProtocolError(code: .invalidArgs, message: "worktree já existe")) {
        self.failing = failing; self.undelivered = undelivered; self.error = error
    }

    func createPaddock(name: String, repo: String) async throws {
        calls.append("create \(name)")
        if failing.contains(name) { throw error }
    }
    func openAgent(paddock: String, name: String, preset: String, task: String) async throws -> String? {
        calls.append("open \(paddock)/\(name)")
        return undelivered
    }
    func go(paddock: String) async throws { calls.append("go \(paddock)") }
    func record(_ i: Int, _ s: AskStepState) { updates.append("\(i) \(s)") }
}

struct AskRunnerTests {
    static let showon = [
        AskStep(action: "paddock.create", args: ["name": "front", "repo": "/r/live-show-react"]),
        AskStep(action: "agent.open", args: ["paddock": "front", "name": "front", "preset": "claude", "task": "X"]),
        AskStep(action: "paddock.create", args: ["name": "back", "repo": "/r/live-show-orchestrator"]),
        AskStep(action: "agent.open", args: ["paddock": "back", "name": "back", "preset": "codex", "task": "Y"]),
    ]

    func run(_ host: FakeHost, _ steps: [AskStep] = showon) async -> [AskStepState] {
        await AskRunner.run(steps, host: host) { i, s in await host.record(i, s) }
    }

    @Test func stepsRunInOrder() async {
        let host = FakeHost()
        let states = await run(host, Self.showon + [AskStep(action: "go.to", args: ["paddock": "front"])])
        #expect(await host.calls == ["create front", "open front/front", "create back", "open back/back", "go front"])
        #expect(states == Array(repeating: .done, count: 5))
    }

    @Test func aFailedPaddockSkipsOnlyItsAgents() async {
        let host = FakeHost(failing: ["front"])
        let states = await run(host)
        #expect(states == [.failed("worktree já existe"), .skipped, .done, .done])
        #expect(await host.calls == ["create front", "create back", "open back/back"])
    }

    @Test func promptErrorBecomesUndelivered() async {
        let host = FakeHost(undelivered: "approval prompt open")
        let states = await run(host, Array(Self.showon.prefix(2)))
        #expect(states == [.done, .undelivered("approval prompt open")])
    }

    @Test func everyStateIsReported() async {
        let host = FakeHost(failing: ["front"])
        _ = await run(host)
        #expect(await host.updates == [
            "0 running", "0 failed(\"worktree já existe\")", "1 skipped",
            "2 running", "2 done", "3 running", "3 done",
        ])
    }

    /// The real client throws `ProtocolError`, which is not a `LocalizedError`: its `message` must reach the bar.
    @Test func daemonErrorKeepsItsMessage() async {
        let host = FakeHost(failing: ["front"], error: ProtocolError(code: .notFound, message: "repositório sumiu"))
        let states = await run(host, Array(Self.showon.prefix(1)))
        #expect(states == [.failed("repositório sumiu")])
    }
}
