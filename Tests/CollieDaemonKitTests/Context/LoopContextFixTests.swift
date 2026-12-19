import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func task(_ id: String, _ check: String) -> WorkTask { WorkTask(id: id, title: "Task \(id)", check: check) }
private let lost = ProtocolError(code: .timeout, message: "'w-task-a-t1' is still busy with an earlier turn; prompt not delivered")

/// The context review's fix plan, FIX-A (loop L1, L6, S5 and the lane memory key).
@Suite struct LoopContextFixTests {
    // L1: the switches come from the config `work run` already parsed, carried on the loop; off stays absent (nil)
    @Test func loopContextCarriesTheParsedSwitches() throws {
        let base = WorkLoopState()
        var on = base, off = base, none = base
        let c = try ProjectWorkConfig.parse(Data(#"{"context":{"state":true,"packet":true}}"#.utf8)).get().config
        let f = try ProjectWorkConfig.parse(Data(#"{"context":{"state":false,"packet":false}}"#.utf8)).get().config
        CommandRouter.loopContext(&on, c)
        CommandRouter.loopContext(&off, f)
        CommandRouter.loopContext(&none, nil)   // #26: no config is on
        #expect(on.contextState == true && on.contextPacket == true)
        #expect(none.contextState == true && none.contextPacket == true)
        #expect(off.contextState == nil && off.contextPacket == nil)
        #expect(off == base)
    }

    // L1: the real host reads them from the work's loop, never from the repository (no git): a committed file that
    // says on changes nothing when the loop says off
    @Test func routerHostReadsTheLoopNotTheFile() async throws {
        try await withDaemon { d, p in
            let repo = try await makeRepo(); defer { try? FileManager.default.removeItem(at: repo) }
            try await commit(ProjectWorkConfig.fileName, #"{"version":1,"context":{"state":true,"packet":true}}"#, in: repo)
            let w = try await d.router.work.start(title: "W", terminal: UUID(), paddockId: UUID(), branch: "main")
            try await d.router.work.update(w.id) { $0.loop = WorkLoopState() }
            let host = RouterLoopHost(router: d.router, starter: UUID(), root: p.root, work: w.id, paddock: UUID(), dir: repo, sandbox: nil)
            #expect(await host.stateStore() == nil)
            #expect(await host.packetEnabled() == false)
            try await d.router.work.update(w.id) { $0.loop?.contextState = true; $0.loop?.contextPacket = true }
            #expect(await host.stateStore() != nil)
            #expect(await host.packetEnabled())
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
        stateOnRoots.withLock { _ = $0.insert(r.host.root.path) }
        defer { stateOnRoots.withLock { _ = $0.remove(r.host.root.path) } }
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
