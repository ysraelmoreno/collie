import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

private func task(_ id: String, _ check: String) -> WorkTask { WorkTask(id: id, title: "Task \(id)", check: check) }

/// D9: the one place for `ContextEngine.enabled == false` (`COLLIE_CONTEXT=off`). The engines are off: no state is
/// written or injected, the packet gets no memory nor report, and the loop's prompt is the packet's minimal body (goal,
/// check, rules, spec and the last failure), as the loop's prompt was before the context layer.
@Suite struct ContextEngineOffTests {
    @Test func theRealHostKeepsNoStoreNoMemoryNoReport() async throws {
        try await withDaemon { d, p in
            let repo = try await makeRepo(); defer { try? FileManager.default.removeItem(at: repo) }
            let w = try await d.router.work.start(title: "W", terminal: UUID(), paddockId: UUID(), branch: "main")
            let host = RouterLoopHost(router: d.router, starter: UUID(), root: p.root, work: w.id, paddock: UUID(), dir: repo, sandbox: nil, engine: false)
            #expect(await host.stateStore() == nil)
            #expect(await host.packetMemories(task("a", "true"), header: nil).isEmpty)
            #expect(await host.priorReport(work: w.id, task: "a", attempt: 1) == nil)
            #expect(await host.forLane(Lane(repoRoot: repo, path: repo, branch: "b", base: "c0")).engine == false)
        }
    }

    @Test func theLoopWritesNoStateAndSendsTheMinimalPacket() async throws {
        let r = try await LoopRig([task("a", "test -f done.txt")], tries: 2); defer { r.cleanup() }
        engineOffRoots.withLock { _ = $0.insert(r.host.root.path) }
        defer { engineOffRoots.withLock { _ = $0.remove(r.host.root.path) } }
        await r.host.set("w-task-a-t1", LoopScript(act: { try await commit("wrong.txt", "bad\n", in: $0) }))
        await r.host.set("w-task-a-t2", LoopScript(act: { try await commit("done.txt", "ok\n", in: $0) }))
        #expect(await r.run() == .finished)
        #expect(!FileManager.default.fileExists(atPath: r.host.root.appendingPathComponent("state").path))
        let p2 = try #require(await r.host.prompts["w-task-a-t2"])
        #expect(p2.contains("Tarefa \"Task a\", tentativa 2 de 2") && p2.contains("test -f done.txt") && p2.contains(WorkLoop.commitRule))
        #expect(p2.contains("A última falha, por inteiro:") && p2.contains("[loop a] Task a, tentativa 1/2"))
        #expect(!p2.contains("## Estado do trabalho") && !p2.contains("## Work state"))
    }

    @Test func theHandoffCarriesNoState() {
        let w = Work(title: "W", terminalId: UUID(), paddockId: UUID())
        let text = Handoff.text(w, memories: [], nextWave: nil, state: nil, now: Date(timeIntervalSince1970: 0))
        #expect(!text.contains("## Estado do trabalho") && !text.contains("## Work state"))
    }
}
