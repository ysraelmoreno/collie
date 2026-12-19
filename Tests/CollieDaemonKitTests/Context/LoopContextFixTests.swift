import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func task(_ id: String, _ check: String) -> WorkTask { WorkTask(id: id, title: "Task \(id)", check: check) }
private let lost = ProtocolError(code: .timeout, message: "'w-task-a-t1' is still busy with an earlier turn; prompt not delivered")

/// The context review's fix plan, FIX-A (loop L6, S5 and the lane memory key), and D9 for the real host.
@Suite struct LoopContextFixTests {
    // D9: the real host's state store is on whatever the repository's `collie-work.json` says (no per-project key)
    @Test func routerHostIgnoresTheProjectFile() async throws {
        try await withDaemon { d, p in
            let repo = try await makeRepo(); defer { try? FileManager.default.removeItem(at: repo) }
            try await commit(ProjectWorkConfig.fileName, #"{"version":1,"context":{"state":false,"packet":false}}"#, in: repo)
            let w = try await d.router.work.start(title: "W", terminal: UUID(), paddockId: UUID(), branch: "main")
            try await d.router.work.update(w.id) { $0.loop = WorkLoopState() }
            let host = RouterLoopHost(router: d.router, starter: UUID(), root: p.root, work: w.id, paddock: UUID(), dir: repo, sandbox: nil)
            #expect(await host.stateStore()?.root == p.root)
        }
    }

    // L6: a prompt retry dismisses one agent per try: the attempt's record sums them all
    @Test func spentSumsEveryAgentOfTheAttempt() async throws {
        let r = try await LoopRig([task("a", "test -f done.txt")]); defer { r.cleanup() }
        attemptLogRoots.withLock { _ = $0.insert(r.host.root.path) }
        defer { attemptLogRoots.withLock { _ = $0.remove(r.host.root.path) } }
        await r.host.setTokens("w-task-a-t1", TokenCount(input: 100))
        await r.host.queueAskErrors("w-task-a-t1", [lost])
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("done.txt", "ok\n", in: $0) }))
        #expect(await r.run() == .finished)
        let all = AttemptLog(root: r.host.root).all(work: r.work)
        #expect(all.count == 1 && all.first?.tokensIn == 200, "\(all.map(\.tokensIn))")
    }

    // S5: the attempt's prompt carries only this task's failures and no `next`
    @Test func thePromptsStateIsTheTasksOwn() async throws {
        let r = try await LoopRig([task("b", "false"), task("a", "test -f done.txt"), task("c", "true")], tries: 2); defer { r.cleanup() }
        for n in 1...2 { await r.host.set("w-task-b-t\(n)", LoopScript(act: { try await commit("b\(n).txt", "x\n", in: $0) })) }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("wrong.txt", "bad\n", in: $0) }))
        await r.host.set("w-task-a-t2", LoopScript(act: { try await commit("done.txt", "ok\n", in: $0) }))
        await r.host.set("w-task-c-t1", LoopScript(act: { try await commit("c.txt", "ok\n", in: $0) }))
        _ = await r.run()
        let p = try #require(await r.host.prompts["w-task-a-t2"])
        #expect(p.contains("Falhou:") && p.contains("Task a, tentativa 1/2"))
        #expect(!p.contains("Task b, tentativa"), "another task's failure stays out")
        #expect(!p.contains("Próximo:") && !p.contains("Next:"), "no next task to start")
        // the store keeps the whole state for the handoff and the advice
        let s = try #require(StateStore(root: r.host.root).load(work: r.work))
        #expect(s.failed.contains { $0.what.hasPrefix("Task b, ") })
    }

    // codex lane note: a lane's memory is the paddock's (or the bay's), never the lane worktree's own
    @Test func aLanesMemoryIsKeyedOnWhereItCameFrom() {
        let dir = URL(fileURLWithPath: "/repo/lane-a"), lane = Lane(repoRoot: URL(fileURLWithPath: "/repo"), path: dir, branch: "collie/lane/x", base: "c0")
        #expect(RouterLoopHost.memoryCwd(dir: dir, lane: nil, bayPath: nil, paddockPath: "/pad") == "/repo/lane-a")
        #expect(RouterLoopHost.memoryCwd(dir: dir, lane: lane, bayPath: nil, paddockPath: "/pad") == "/pad")
        #expect(RouterLoopHost.memoryCwd(dir: dir, lane: lane, bayPath: "/bay", paddockPath: "/pad") == "/bay")
        #expect(RouterLoopHost.memoryCwd(dir: dir, lane: lane, bayPath: nil, paddockPath: nil) == "/repo")
    }
}
