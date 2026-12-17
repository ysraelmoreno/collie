import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private typealias Term = (id: UUID, token: String)

private func spawn(_ d: Daemon, _ p: Paths, _ name: String, cwd: URL, shepherd: Bool, paddock: String? = nil) async throws -> Term {
    var a: [String: JSONValue] = ["name": .string(name), "preset": .string("shell"), "cwd": .string(cwd.path), "shepherd": .bool(shepherd)]
    if let paddock { a["paddock"] = .string(paddock); a["cwd"] = nil }
    let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: a), timeoutSeconds: 60)
    guard case .object(let o)? = r.result, case .string(let s)? = o["id"], let id = UUID(uuidString: s) else {
        throw ProtocolError(code: .internal, message: "\(r)")
    }
    return (id, try await tokenOf(d, s))
}

private func call(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
    try await send(p, Request(id: "w", terminalId: t.id.uuidString, token: t.token, command: cmd, args: args), timeoutSeconds: 60)
}

private func worker(_ p: Paths, _ t: Term, _ name: String, _ extra: [String: JSONValue] = [:]) async throws -> Response {
    var args: [String: JSONValue] = ["name": .string(name), "preset": .string("shell")]
    for (k, v) in extra { args[k] = v }
    return try await call(p, t, "summon", args)
}

private struct Item {
    let repo: URL, shepherd: UUID, bay: BayRef, starter: UUID, agent: Term

    static func make(_ d: Daemon, _ p: Paths, delegate: FabDelegate?, status: FabRunState.Status = .running,
                     stage: FabStage = .run, maxTerminals: Int? = nil) async throws -> Item {
        let repo = try await makeRepo()
        let m = try await spawn(d, p, "M", cwd: repo, shepherd: true)
        let c = try await call(p, m, "paddock.create", ["name": .string("feat")])
        #expect(c.ok, "\(c)")
        try await commit("plan.md", "Faça o plano\n", in: repo.appendingPathComponent(".collie/paddocks/feat"))
        let s = try await spawn(d, p, "S", cwd: repo, shepherd: true, paddock: "feat")
        let host = RouterFabHost(router: d.router, starter: s.id)
        let bay = try await host.openBay(item: FabItem(id: "1"), flow: "f", existing: nil)
        let starter = try #require(bay.starter)
        let found = await d.router.ws.bays.first { $0.id == bay.id }
        let a = try #require(found)
        let agent = try await d.router.loopSummon(Request(id: "t", command: "summon", args: ["name": .string("agente"), "preset": .string("shell")]),
                                                  as: starter, bay: a)
        let doc = FabDoc(name: "F", maxTerminals: maxTerminals, steps: [
            FabStep(id: "build", kind: .task(agent: "claude", spec: "plan.md", scope: [], check: nil, produces: nil, delegate: delegate)),
        ])
        let runner = await d.router.fabEngine()
        await runner.start("f", doc: doc, cwd: repo.path)
        var cursor = FabItemCursor(item: "1")
        cursor.stage = ["build": stage]
        let state = FabItemState(id: "1", flow: "f", step: "build", phase: .running, attempts: [:], loops: [:], bayId: bay.id,
                                 events: [], cursor: cursor, bay: bay)
        await d.router.fabState.update("f") { r in
            r.status = status
            r.items = [state]
        }
        let token = try await tokenOf(d, agent.uuidString)
        return Item(repo: repo, shepherd: s.id, bay: bay, starter: starter, agent: (agent, token))
    }
}

private func record(_ d: Daemon, _ name: String) async -> TerminalRecord? {
    await d.router.ws.terminals.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
}

@Suite(.serialized) struct FabDelegationTests {
    @Test func pastorDeItemInvocaAteNOperarios() async throws {
        try await withDaemon { d, p in
            let it = try await Item.make(d, p, delegate: FabDelegate(workers: .count(2), agents: []))
            defer { try? FileManager.default.removeItem(at: it.repo) }
            for n in ["op1", "op2"] {
                let r = try await worker(p, it.agent, n)
                #expect(r.ok, "\(r)")
                let w = await record(d, n)
                #expect(w?.bayId == it.bay.id && w?.summonedBy == it.agent.id && w?.isShepherd == false, "\(String(describing: w))")
            }
            let third = try await worker(p, it.agent, "op3")
            #expect(third.error?.code == .invalidArgs && third.error?.message.contains("2") == true, "\(third)")
            let gone = try await call(p, it.agent, "dismiss", ["target": .string("op1")])
            #expect(gone.ok, "\(gone)")
            let again = try await worker(p, it.agent, "op3")
            #expect(again.ok, "\(again)")
        }
    }

    @Test func semLimiteNaoRecusa() async throws {
        try await withDaemon { d, p in
            let it = try await Item.make(d, p, delegate: FabDelegate(workers: .unlimited, agents: []))
            defer { try? FileManager.default.removeItem(at: it.repo) }
            let many = CommandRouter.subShepherdCeiling + 1
            for i in 1...many {
                let r = try await worker(p, it.agent, "op\(i)")
                #expect(r.ok, "\(r)")
            }
            let count = await d.router.ws.terminals.filter { $0.summonedBy == it.agent.id }.count
            #expect(count == many, "\(count)")
        }
    }

    @Test func agenteForaDaListaRecusado() async throws {
        try await withDaemon { d, p in
            let it = try await Item.make(d, p, delegate: FabDelegate(workers: .count(3), agents: ["shell"]))
            defer { try? FileManager.default.removeItem(at: it.repo) }
            let codex = try await call(p, it.agent, "summon", ["name": .string("cx"), "preset": .string("codex")])
            #expect(codex.error?.code == .invalidArgs && codex.error?.message.contains("shell") == true, "\(codex)")
            for (k, v) in [("paddock", JSONValue.string("feat")), ("shepherd", .bool(true)), ("cwd", .string("/tmp"))] {
                let r = try await worker(p, it.agent, "fora", [k: v])
                #expect(r.error?.code == .invalidArgs, "\(k): \(r)")
            }
            let none = await record(d, "cx")
            #expect(none == nil)
            let ok = try await worker(p, it.agent, "op1")
            #expect(ok.ok, "\(ok)")
            let other = try await call(p, it.agent, "dismiss", ["target": .string("S")])
            #expect(!other.ok, "\(other)")
        }
    }

    @Test func agentesPermitidosPorPresetOuModelo() {
        #expect(CommandRouter.fabAgentAllowed([], preset: .codex, model: nil))
        #expect(CommandRouter.fabAgentAllowed(["codex"], preset: .codex, model: nil))
        #expect(CommandRouter.fabAgentAllowed(["sonnet", "haiku"], preset: .claude, model: "sonnet"))
        #expect(CommandRouter.fabAgentAllowed(["Sonnet"], preset: .claude, model: "claude-sonnet-5-5"))
        #expect(!CommandRouter.fabAgentAllowed(["sonnet"], preset: .claude, model: nil))
        #expect(!CommandRouter.fabAgentAllowed(["sonnet"], preset: .claude, model: "opus"))
        #expect(!CommandRouter.fabAgentAllowed(["sonnet"], preset: .custom, model: "sonnet"))
        let note = CommandRouter.fabDelegateNote(FabDelegate(workers: .count(4), agents: ["sonnet"]))
        #expect(note.contains("4") && note.contains("sonnet") && note.contains("collie summon"), "\(note)")
    }

    @Test func operariosSomemComABaia() async throws {
        try await withDaemon { d, p in
            let it = try await Item.make(d, p, delegate: FabDelegate(workers: .count(3), agents: []))
            defer { try? FileManager.default.removeItem(at: it.repo) }
            for n in ["op1", "op2"] {
                let r = try await worker(p, it.agent, n)
                #expect(r.ok, "\(r)")
            }
            let live = await d.router.fabLiveTerminals("f")
            #expect(live == 3, "\(live)")
            await RouterFabHost(router: d.router, starter: it.shepherd).closeBay(it.bay)
            let left = await d.router.ws.terminals.filter { $0.bayId == it.bay.id }.map(\.name)
            #expect(left.isEmpty, "\(left)")
            let shepherd = await d.router.ws.terminals.contains { $0.id == it.shepherd }
            #expect(shepherd)
        }
    }

    @Test func tarefaTerminadaLevaOsOperarios() async throws {
        try await withDaemon { d, p in
            let it = try await Item.make(d, p, delegate: FabDelegate(workers: .count(3), agents: []))
            defer { try? FileManager.default.removeItem(at: it.repo) }
            let r = try await worker(p, it.agent, "op1")
            #expect(r.ok, "\(r)")
            await d.router.fabDropWorkers(it.bay)
            let left = await d.router.ws.terminals.filter { $0.bayId == it.bay.id }.map(\.id)
            #expect(left == [it.starter], "\(left)")
        }
    }

    @Test func delegacaoSoComAllowDoFluxo() async throws {
        for status in [FabRunState.Status.awaitingAllow, .off] {
            try await withDaemon { d, p in
                let it = try await Item.make(d, p, delegate: FabDelegate(workers: .count(2), agents: []), status: status)
                defer { try? FileManager.default.removeItem(at: it.repo) }
                let r = try await worker(p, it.agent, "op1")
                #expect(r.error?.code == .notShepherd, "\(status): \(r)")
                let none = await record(d, "op1")
                #expect(none == nil)
            }
        }
        try await withDaemon { d, p in
            let it = try await Item.make(d, p, delegate: FabDelegate(workers: .count(2), agents: []), status: .paused)
            defer { try? FileManager.default.removeItem(at: it.repo) }
            let r = try await worker(p, it.agent, "op1")
            #expect(r.ok, "\(r)")
        }
        try await withDaemon { d, p in
            let it = try await Item.make(d, p, delegate: FabDelegate(workers: .count(2), agents: []), stage: .check)
            defer { try? FileManager.default.removeItem(at: it.repo) }
            let r = try await worker(p, it.agent, "op1")
            #expect(r.error?.code == .notShepherd, "\(r)")
        }
        try await withDaemon { d, p in
            let it = try await Item.make(d, p, delegate: nil)
            defer { try? FileManager.default.removeItem(at: it.repo) }
            let r = try await worker(p, it.agent, "op1")
            #expect(r.error?.code == .notShepherd, "\(r)")
        }
    }

    @Test func agenteComumEPastorManualNuncaGanhamOCaminho() async throws {
        try await withDaemon { d, p in
            let it = try await Item.make(d, p, delegate: FabDelegate(workers: .unlimited, agents: []))
            defer { try? FileManager.default.removeItem(at: it.repo) }
            for id in [it.shepherd, it.starter] {
                let rec = await d.router.ws.terminals.first { $0.id == id }
                let t = try #require(rec)
                let grant = await d.router.fabWorkerGrant(t)
                #expect(grant == nil, "\(t.name)")
            }
            let plain = try await spawn(d, p, "W", cwd: it.repo, shepherd: false, paddock: "feat")
            let r = try await worker(p, plain, "x1")
            #expect(r.error?.code == .notShepherd, "\(r)")
            let op = try await worker(p, it.agent, "op1")
            #expect(op.ok, "\(op)")
            let opRec = await record(d, "op1")
            let opId = try #require(opRec?.id)
            let opTok = try await tokenOf(d, opId.uuidString)
            let sub = try await worker(p, (opId, opTok), "x2")
            #expect(sub.error?.code == .notShepherd, "\(sub)")
            let sTok = try await tokenOf(d, it.shepherd.uuidString)
            let made = try await call(p, (it.shepherd, sTok), "summon", ["name": .string("sub"), "preset": .string("shell"), "shepherd": .bool(true)])
            #expect(made.ok, "\(made)")
            let subRec = await record(d, "sub")
            let subId = try #require(subRec?.id)
            let subTok = try await tokenOf(d, subId.uuidString)
            var capped: [Response] = []
            for i in 1...(CommandRouter.subShepherdCeiling + 1) { capped.append(try await worker(p, (subId, subTok), "c\(i)")) }
            #expect(capped.prefix(CommandRouter.subShepherdCeiling).allSatisfy { $0.ok }, "\(capped)")
            #expect(capped.last?.error?.code == .invalidArgs, "\(String(describing: capped.last))")
        }
    }
}
