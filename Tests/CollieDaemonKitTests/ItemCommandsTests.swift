import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func itemPlace(_ id: String, bay: UUID) {
        guard let i = ws.terminals.firstIndex(where: { $0.id.uuidString == id }) else { return }
        ws.terminals[i].bayId = bay
    }
    func itemAdd(_ p: Paddock, _ b: Bay) { ws.paddocks.append(p); ws.bays.append(b) }
}

private typealias Term = (id: String, token: String)

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}

private func spawn(_ d: Daemon, _ p: Paths, _ name: String, cwd: URL) async throws -> Term {
    let r = try await admin(d, p, "admin.spawn", ["name": .string(name), "preset": .string("shell"), "cwd": .string(cwd.path)])
    guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
    return (id, try await tokenOf(d, id))
}

private func asTerminal(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "t", terminalId: t.id, token: t.token, command: cmd, args: args), timeoutSeconds: 60)
}

private struct Rig {
    let dir: URL, worker: Term, other: Term
    static func make(_ d: Daemon, _ p: Paths) async throws -> Rig {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-item-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let w = try await spawn(d, p, "W", cwd: dir), o = try await spawn(d, p, "O", cwd: dir)
        let pad = Paddock(id: UUID(), name: "p", repoRoot: dir.path, path: dir.path, branch: "collie/p", baseBranch: "main")
        let bay = Bay(name: "b", paddockId: pad.id, branch: "collie/b", base: "main", path: dir.path, createdAt: Date())
        await d.router.itemAdd(pad, bay)
        await d.router.itemPlace(w.id, bay: bay.id)
        let ref = BayRef(id: bay.id, name: bay.name, path: bay.path, starter: nil)
        await d.router.fabState.update("f") { r in
            r.status = .running
            r.cwd = dir.path
            r.items = [FabItemState(id: "i1", flow: "f", step: "a", phase: .running, attempts: [:], loops: [:], bayId: bay.id, events: [], bay: ref),
                       FabItemState(id: "i2", flow: "f", step: "a", phase: .running, attempts: [:], loops: [:], events: [])]
        }
        return Rig(dir: dir, worker: w, other: o)
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

private func item(_ d: Daemon, _ id: String) async -> FabItemState? {
    await d.router.fabState.get("f")?.items.first { $0.id == id }
}

private func askCard(_ d: Daemon) async -> AppCard? {
    let asks = await d.router.asks
    let pulses = asks.changed.changes()
    if let c = await d.router.appCards.first(where: { $0.app == CommandRouter.fabAskApp }) { return c }
    for await _ in pulses {
        if let c = await d.router.appCards.first(where: { $0.app == CommandRouter.fabAskApp }) { return c }
    }
    return nil
}

private func askGone(_ d: Daemon) async {
    let asks = await d.router.asks
    let pulses = asks.changed.changes()
    if await !d.router.appCards.contains(where: { $0.app == CommandRouter.fabAskApp }) { return }
    for await _ in pulses {
        if await !d.router.appCards.contains(where: { $0.app == CommandRouter.fabAskApp }) { return }
    }
}

@Suite(.serialized, .daemonPt) struct ItemCommandsTests {
    @Test func stopRetiraCartaoDaPergunta() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { rig.cleanup() }
            let r = try await asTerminal(p, rig.worker, "item.ask", ["question": .string("posso apagar a tabela?")])
            #expect(r.ok, "\(r)")
            let card = await askCard(d)
            #expect(card != nil, "\(r)")
            let stop = try await admin(d, p, "fab.stop", ["id": .string("f")])
            #expect(stop.ok, "\(stop)")
            await askGone(d)
            let left = await d.router.appCards.filter { $0.app == CommandRouter.fabAskApp }
            #expect(left.isEmpty, "\(left)")
            let now = await item(d, "i1")
            #expect(now?.events.contains { $0.text.hasPrefix("note: ask answered") } == false, "\(String(describing: now))")
        }
    }

    @Test func itemQueTerminaRetiraCartaoDaPergunta() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { rig.cleanup() }
            let r = try await asTerminal(p, rig.worker, "item.ask", ["question": .string("sigo?")])
            #expect(r.ok, "\(r)")
            #expect(await askCard(d) != nil, "\(r)")
            let b = try await asTerminal(p, rig.worker, "item.block", ["reason": .string("sem acesso")])
            #expect(b.ok, "\(b)")
            await askGone(d)
            let left = await d.router.appCards.filter { $0.app == CommandRouter.fabAskApp }
            #expect(left.isEmpty, "\(left)")
        }
    }

    @Test func itemNoteSoDoPropriaItem() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { rig.cleanup() }
            let ok = try await asTerminal(p, rig.worker, "item.note", ["text": .string("compilando")])
            #expect(ok.ok, "\(ok)")
            let mine = await item(d, "i1"), theirs = await item(d, "i2")
            #expect(mine?.events.contains { $0.text == "note: compilando" } == true, "\(String(describing: mine))")
            #expect(theirs?.events.isEmpty == true)
            let no = try await asTerminal(p, rig.other, "item.note", ["text": .string("x")])
            #expect(no.error?.code == .unauthorized, "\(no)")
        }
    }

    @Test func itemBlockMudaFase() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { rig.cleanup() }
            let r = try await asTerminal(p, rig.worker, "item.block", ["reason": .string("falta acesso ao banco")])
            #expect(r.ok, "\(r)")
            let now = await item(d, "i1")
            #expect(now?.phase == .blocked && now?.note == "falta acesso ao banco", "\(String(describing: now))")
            let other = try await asTerminal(p, rig.other, "item.block", ["reason": .string("x")])
            #expect(other.error?.code == .unauthorized, "\(other)")
            #expect(await item(d, "i2")?.phase == .running)
        }
    }

    @Test func itemAskCriaCartao() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { rig.cleanup() }
            let r = try await asTerminal(p, rig.worker, "item.ask", ["question": .string("uso a API v2?")])
            #expect(r.ok, "\(r)")
            let card = await askCard(d)
            #expect(card?.call?.contains("uso a API v2?") == true && card?.call?.contains("i1") == true, "\(String(describing: card))")
            guard case .object(let o)? = r.result, case .string(let id)? = o["card"] else { Issue.record("\(r)"); return }
            #expect(card?.id.uuidString.lowercased() == id)
            let now = await item(d, "i1")
            #expect(now?.events.contains { $0.text == "note: ask: uso a API v2?" } == true, "\(String(describing: now))")
        }
    }

    @Test func agenteNaoMarcaPronto() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { rig.cleanup() }
            for (cmd, key) in [("item.note", "text"), ("item.ask", "question")] {
                let r = try await asTerminal(p, rig.worker, cmd, [key: .string("pronto, terminei")])
                #expect(r.ok, "\(r)")
                #expect(await item(d, "i1")?.phase == .running)
            }
            for cmd in ["item.done", "item.pass", "item.finish"] {
                let r = try await asTerminal(p, rig.worker, cmd, ["text": .string("x")])
                #expect(!r.ok, "\(r)")
            }
            #expect(await item(d, "i1")?.phase == .running)
        }
    }

    @Test func adminERecusado() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { rig.cleanup() }
            for (cmd, key) in [("item.note", "text"), ("item.block", "reason"), ("item.ask", "question")] {
                let r = try await admin(d, p, cmd, [key: .string("x")])
                #expect(r.error?.code == .unauthorized, "\(cmd): \(r)")
            }
            #expect(await item(d, "i1")?.phase == .running)
        }
    }

    @Test func pauseEResumeSoDoApp() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { rig.cleanup() }
            await d.router.fabEngine().start("g", doc: FabDoc(name: "G"), cwd: rig.dir.path)
            let refused = try await asTerminal(p, rig.worker, "fab.pause", ["id": .string("g")])
            #expect(refused.error?.code == .unauthorized, "\(refused)")
            let paused = try await admin(d, p, "fab.pause", ["id": .string("g")])
            #expect(paused.ok, "\(paused)")
            #expect(await d.router.fabState.get("g")?.status == .paused)
            let twice = try await admin(d, p, "fab.pause", ["id": .string("g")])
            #expect(twice.error?.code == .invalidArgs, "\(twice)")
            let resumed = try await admin(d, p, "fab.resume", ["id": .string("g")])
            #expect(resumed.ok, "\(resumed)")
            #expect(await d.router.fabState.get("g")?.status == .running)
            let again = try await admin(d, p, "fab.resume", ["id": .string("g")])
            #expect(again.error?.code == .invalidArgs, "\(again)")
        }
    }
}
