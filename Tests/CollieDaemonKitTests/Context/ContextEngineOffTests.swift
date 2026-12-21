import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func task(_ id: String, _ check: String) -> WorkTask { WorkTask(id: id, title: "Task \(id)", check: check) }

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let ended = Date(timeIntervalSince1970: 1_800_000_000 - 7_200)
private typealias Term = (id: UUID, token: String)

private func spawn(_ d: Daemon, _ p: Paths, _ name: String, _ extra: [String: JSONValue]) async throws -> Term {
    var a: [String: JSONValue] = ["name": .string(name), "preset": .string("shell")]
    a.merge(extra) { $1 }
    let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: a), timeoutSeconds: 60)
    guard case .object(let o)? = r.result, case .string(let s)? = o["id"], let id = UUID(uuidString: s) else { throw ProtocolError(code: .internal, message: "\(r)") }
    return (id, try await tokenOf(d, s))
}

/// D9, Revision 3: the router's brake (`DaemonConfig.contextEngine`) is what every engine reads: the output wrap, the
/// result store, the state, the rotation, the dreaming, the advice and the handoff. On and off, so the off half is
/// never vacuous. ponytail: the loop's packet reads its host's `engine` (WorkLoopCommands, not this daemon config).
@Suite(.serialized, .daemonPt) struct DaemonBrakeTests {
    @Test(arguments: [true, false]) func theDaemonsBrakeStopsEveryEngine(_ on: Bool) async throws {
        let repo = try await makeRepo(), fm = FileManager.default
        try Data(#"{"version":1}"#.utf8).write(to: repo.appendingPathComponent(ProjectWorkConfig.fileName))
        let folder = fm.temporaryDirectory.appendingPathComponent("brake-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? fm.removeItem(at: folder) }
        let fake = FakeCurator()
        try await withDaemon(configure: { $0.contextEngine = on; $0.curatorRunner = fake }) { d, p in
            defer { fake.open() }
            let mk = Request(id: "k", token: d.adminToken, command: "paddock.create", args: ["name": .string("k"), "folder": .string(folder.path)])
            #expect(try await send(p, mk, timeoutSeconds: 60).ok)
            let k = try await spawn(d, p, "K", ["paddock": .string("k")])
            let s = try await spawn(d, p, "S", ["cwd": .string(repo.path), "shepherd": .bool(true)])
            let l = try await spawn(d, p, "L", ["cwd": .string(repo.path)])
            func call(_ t: Term, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
                try await send(p, Request(id: "c", terminalId: t.id.uuidString, token: t.token, command: cmd, args: args), timeoutSeconds: 60)
            }
            func obj(_ r: Response) -> [String: JSONValue] { if case .object(let o)? = r.result { o } else { [:] } }

            // the output wrap and the result store (a paddock terminal)
            let kRec = try #require(await d.router.ws.terminals.first { $0.id == k.id })
            let big = Response(id: "w", ok: true, result: .object(["output": .string(String(repeating: "row of words\n", count: 2_000))]))
            let wrapped = await d.router.wrapOutput(Request(id: "w", terminalId: k.id.uuidString, token: k.token, command: "work.list"), big, caller: kRec)
            #expect((obj(wrapped)["truncated"] != nil) == on)
            #expect((obj(try await call(k, "result.put", ["source": .string("x"), "text": .string("y")]))["ref"] != nil) == on)

            // the state, and with it the advice and the handoff
            #expect(try await call(s, "work.start", ["title": .string("W")]).ok)
            let w = try #require(try await d.router.work.active(terminal: s.id))
            #expect((obj(try await call(s, "state.set", ["goal": .string("g")]))["enabled"] == .bool(true)) == on)
            #expect(StateStore(root: p.root).update(work: w.id, now: t0) { $0.goal = "g" })   // on disk either way
            let sRec = try #require(await d.router.ws.terminals.first { $0.id == s.id })
            #expect((await d.router.adviceState(sRec) != nil) == on)
            let pid = UUID()
            await d.router.writeHandoff(w, paddock: pid)
            let handoff = (try? String(contentsOf: Handoff.file(root: p.root, paddock: pid), encoding: .utf8)) ?? ""
            #expect((handoff.contains("## Estado do trabalho") || handoff.contains("## Work state")) == on, "\(handoff)")

            // the rotation (a loop's agent)
            await d.router.noteLoopTerminal(l.id)
            let due = RotationDecision(rotate: true, reason: .toolCallCount)
            #expect(await d.router.loopRotation(agent: l.id, work: UUID(), task: "a", now: t0, decide: due)
                    == (on ? .rotated(.toolCallCount) : .skipped(.toolCallCount, .engineOff)))

            // the dreaming: the schedule and `memory dream --dry-run`'s report
            let store = await d.router.memory.repo(for: repo.path)
            writeDreamReadyBase(p.root, store: store.key, now: t0, ended: ended)
            let log = AttemptLog(root: p.root), w1 = UUID(), w2 = UUID()
            for (n, sig) in ["alfa", "beta", "gama"].enumerated() {   // the gate: 30 attempts in the window, 3 repeated failures
                for i in 0..<4 {
                    log.append(AttemptRecord(work: i % 2 == 0 ? w1 : w2, task: "t\(i)", attempt: n * 4 + i + 1, agent: "claude", outcome: "failed",
                                             failure: "build falhou: símbolo \(sig) não encontrado", store: store.key, startedAt: ended, endedAt: ended), now: t0)
                }
            }
            let rep = try await d.router.dreamCommand(Request(id: "d", command: "memory.dream", args: ["dryRun": .bool(true)]), repo: store, now: t0)
            if case .object(let o) = rep { #expect(o["enabled"] == .bool(on)) } else { Issue.record("\(rep)") }
            if case .object(let o) = rep { #expect(o["ready"] == .bool(true), "\(rep)") }
            #expect(await d.router.dreamIfDue(store, now: t0) == (on ? 3 : 0))
        }
    }
}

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
            #expect(await host.priorReport(work: w.id, task: "a", attempt: 1, state: nil, outcome: .failed, failure: "x") == nil)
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
