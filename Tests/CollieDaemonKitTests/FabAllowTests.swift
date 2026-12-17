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

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}

private func asTerminal(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "w", terminalId: t.id.uuidString, token: t.token, command: cmd, args: args), timeoutSeconds: 60)
}

private let flowText = "name: Entrega\nsteps:\n  a:\n    agent: claude\n    spec: plan.md\n    check: 'true'\n"

private struct Rig {
    let repo: URL, starter: Term, pastor: Term
    static func make(_ d: Daemon, _ p: Paths) async throws -> Rig {
        let repo = try await makeRepo()
        let folder = repo.appendingPathComponent(".collie/factories")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(flowText.utf8).write(to: folder.appendingPathComponent("entrega.yaml"))
        let m = try await spawn(d, p, "M", cwd: repo, shepherd: true)
        let c = try await asTerminal(p, m, "paddock.create", ["name": .string("feat")])
        #expect(c.ok, "\(c)")
        let s = try await spawn(d, p, "S", cwd: repo, shepherd: true, paddock: "feat")
        return Rig(repo: repo, starter: s, pastor: m)
    }
    func start(_ d: Daemon, _ p: Paths, id: String = "entrega") async throws -> Response {
        try await admin(d, p, "fab.start", ["id": .string(id), "cwd": .string(repo.path), "shepherd": .string("S")])
    }
}

private func card(_ d: Daemon) async -> AppCard? {
    let asks = await d.router.asks
    let pulses = asks.changed.changes()
    if let c = await d.router.appCards.first(where: { $0.app == "fab-run" }) { return c }
    for await _ in pulses {
        if let c = await d.router.appCards.first(where: { $0.app == "fab-run" }) { return c }
    }
    return nil
}

private func gone(_ d: Daemon) async {
    let asks = await d.router.asks
    let pulses = asks.changed.changes()
    if await !d.router.appCards.contains(where: { $0.app == "fab-run" }) { return }
    for await _ in pulses {
        if await !d.router.appCards.contains(where: { $0.app == "fab-run" }) { return }
    }
}

private func reaches(_ d: Daemon, _ flow: String, _ ok: (FabRunState?) -> Bool) async {
    let state = d.router.fabState
    while true {
        let v = await state.version(flow)
        if ok(await state.get(flow)) { return }
        _ = await state.changed(flow, since: v)
    }
}

private func answer(_ d: Daemon, _ p: Paths, _ c: AppCard, allow: Bool, extra: [String: JSONValue] = [:]) async throws -> Response {
    var a: [String: JSONValue] = ["id": .string(c.id.uuidString), "allow": .bool(allow)]
    for (k, v) in extra { a[k] = v }
    return try await admin(d, p, "admin.app.answer", a)
}

private func status(_ r: Response) -> String? {
    guard case .object(let o)? = r.result, case .string(let s)? = o["status"] else { return nil }
    return s
}

@Suite(.serialized) struct FabAllowTests {
    @Test func startCriaCartaoComResumoCompleto() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            let r = try await rig.start(d, p)
            #expect(r.ok, "\(r)")
            let c = try #require(await card(d))
            #expect(c.kind == .confirm && c.command == nil && c.by == nil)
            let text = try #require(c.call)
            #expect(text.count <= FabAllowText.limit && text.contains("«Entrega»") && text.contains("«a»"))
            #expect(text.contains(FabAllowText.mark), "no budget is red")
            let s = try await admin(d, p, "fab.status", ["id": .string("entrega"), "cwd": .string(rig.repo.path)])
            #expect(status(s) == "awaitingAllow", "\(s)")
            let again = try await rig.start(d, p)
            #expect(again.error?.code == .conflict)
        }
    }

    @Test func negarNaoLiga() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            _ = try await rig.start(d, p)
            let c = try #require(await card(d))
            let a = try await answer(d, p, c, allow: false)
            #expect(a.ok, "\(a)")
            await reaches(d, "entrega") { $0?.status == .off }
            let runner = await d.router.fabRunner
            #expect(runner == nil)
            let starter = await d.router.fabStarter("entrega")
            #expect(starter == nil)
        }
    }

    @Test func permitirLiga() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            _ = try await rig.start(d, p)
            let c = try #require(await card(d))
            let a = try await answer(d, p, c, allow: true)
            #expect(a.ok, "\(a)")
            await reaches(d, "entrega") { $0?.status == .running }
            let starter = await d.router.fabStarter("entrega")
            #expect(starter == rig.starter.id)
            let s = try await admin(d, p, "fab.status", ["id": .string("entrega"), "cwd": .string(rig.repo.path)])
            #expect(status(s) == "running", "\(s)")
            let stop = try await admin(d, p, "fab.stop", ["id": .string("entrega")])
            #expect(stop.ok, "\(stop)")
            await reaches(d, "entrega") { $0?.status == .off }
            let after = await d.router.fabStarter("entrega")
            #expect(after == nil)
        }
    }

    @Test func semAlwaysNemSessaoNoServidor() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            _ = try await rig.start(d, p)
            let c = try #require(await card(d))
            let always = try await answer(d, p, c, allow: true, extra: ["always": .bool(true)])
            #expect(always.error?.code == .invalidArgs)
            let trusted = await d.router.ws.paddocks.contains { $0.trustLoops == true }
            #expect(!trusted)
            let sessions = await d.router.appSessionAllows
            let ok = try await answer(d, p, c, allow: true, extra: ["session": .bool(true)])
            #expect(ok.ok, "\(ok)")
            let after = await d.router.appSessionAllows
            #expect(after.count == sessions.count)
        }
    }

    @Test func stopRetiraCartaoPendente() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            _ = try await rig.start(d, p)
            _ = try #require(await card(d))
            let stop = try await admin(d, p, "fab.stop", ["id": .string("entrega")])
            #expect(stop.ok, "\(stop)")
            await gone(d)
            await reaches(d, "entrega") { $0?.status == .off }
            let runner = await d.router.fabRunner
            #expect(runner != nil)
            let starter = await d.router.fabStarter("entrega")
            #expect(starter == nil)
            let nothing = try await admin(d, p, "fab.stop", ["id": .string("entrega")])
            #expect(nothing.error?.code == .invalidArgs)
        }
    }

    @Test func pastorNaoLigaNemPara() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            for cmd in ["fab.start", "fab.stop"] {
                let r = try await asTerminal(p, rig.pastor, cmd, ["id": .string("entrega"), "cwd": .string(rig.repo.path)])
                #expect(r.error?.code == .unauthorized, "\(cmd): \(r)")
            }
            let cards = await d.router.appCards.filter { $0.app == "fab-run" }
            #expect(cards.isEmpty)
            let st = await d.router.fabState.get("entrega")
            #expect(st == nil)
            let read = try await asTerminal(p, rig.pastor, "fab.status", ["id": .string("entrega")])
            #expect(read.error?.code == .notFound, "\(read)")
        }
    }

    @Test func reinicioPedeAllowDeNovo() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            await d.router.fabState.update("entrega") { $0.cwd = rig.repo.path; $0.status = .running }
            await d.router.fabState.reconcile()
            let restarted = await d.router.fabState.get("entrega")
            #expect(restarted?.status == .awaitingAllow)
            let runner = await d.router.fabRunner
            #expect(runner == nil)
            let r = try await rig.start(d, p)
            #expect(r.ok, "\(r)")
            let c = try #require(await card(d))
            let a = try await answer(d, p, c, allow: true)
            #expect(a.ok, "\(a)")
            await reaches(d, "entrega") { $0?.status == .running }
        }
    }

    @Test func fluxoComErroNaoLiga() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            let bad = "name: Ruim\nsteps:\n  a:\n    agent: claude\n    spec: x.md\n    needs: [fantasma]\n"
            try Data(bad.utf8).write(to: rig.repo.appendingPathComponent(".collie/factories/ruim.yaml"))
            let r = try await rig.start(d, p, id: "ruim")
            #expect(!r.ok)
            let cards = await d.router.appCards.filter { $0.app == "fab-run" }
            #expect(cards.isEmpty)
        }
    }
}

private let feedText = """
name: Entrada
budget: { attempts: 1, daily: "10" }
steps:
  intake:
    source: { provider: command, command: "sh fake/tasks.sh", accept: { authors: [maintainer-a] } }
  approve:
    needs: [intake]
    human: allow
"""

private let fakeTasks = """
#!/bin/sh
input=$(cat)
case "$input" in
  *'"op":"list"'*)
    printf '%s\\n' '[{"id":"T-1","title":"um","author":"maintainer-a","version":"1"},{"id":"T-2","title":"dois","author":"maintainer-a","version":"1"},{"id":"T-3","title":"tres","author":"outsider","version":"1"}]'
    ;;
esac
"""

private let fakeDiscover = """
#!/bin/sh
cat >/dev/null
: > ran-discover
printf '%s\\n' '{"statuses":["todo"],"labels":[],"fields":["prio"],"capabilities":["claim"]}'
"""

private func script(_ repo: URL, _ name: String, _ body: String) throws {
    let dir = repo.appendingPathComponent("fake")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    try Data(body.utf8).write(to: url)
    _ = chmod(url.path, 0o755)
}

private func appCard(_ d: Daemon, _ app: String) async -> AppCard? {
    let asks = await d.router.asks
    let pulses = asks.changed.changes()
    if let c = await d.router.appCards.first(where: { $0.app == app }) { return c }
    for await _ in pulses {
        if let c = await d.router.appCards.first(where: { $0.app == app }) { return c }
    }
    return nil
}

@Suite(.serialized) struct FabAllowFeedTests {
    @Test func fonteCommandLigadaPeloAllowEntregaItensAoRunner() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            try script(rig.repo, "tasks.sh", fakeTasks)
            try Data(feedText.utf8).write(to: rig.repo.appendingPathComponent(".collie/factories/entrada.yaml"))
            let r = try await rig.start(d, p, id: "entrada")
            #expect(r.ok, "\(r)")
            let c = try #require(await card(d))
            let text = c.call ?? ""
            let reds = text.split(separator: "\n").filter { $0.hasPrefix(FabAllowText.mark) }
            #expect(reds.contains { $0.contains("«sh» «fake/tasks.sh»") && $0.contains("list") }, "\(text)")
            let a = try await answer(d, p, c, allow: true)
            #expect(a.ok, "\(a)")
            await reaches(d, "entrada") { run in
                let ids = Set(run?.items.map(\.id) ?? [])
                return ids.contains("T-1") && ids.contains("T-2")
            }
            let run = await d.router.fabState.get("entrada")
            let ids = run?.items.map(\.id) ?? []
            #expect(!ids.contains("T-3"), "\(ids)")
            #expect(run?.sourceError == nil, "\(String(describing: run?.sourceError))")
            let stop = try await admin(d, p, "fab.stop", ["id": .string("entrada")])
            #expect(stop.ok, "\(stop)")
            await reaches(d, "entrada") { $0?.status == .off }
        }
    }

    @Test func fonteSemComoListarNaoMostraCartao() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            let text = feedText.replacingOccurrences(of: "command: \"sh fake/tasks.sh\"", with: "discover: \"sh fake/tasks.sh\"")
            try Data(text.utf8).write(to: rig.repo.appendingPathComponent(".collie/factories/entrada.yaml"))
            let r = try await rig.start(d, p, id: "entrada")
            #expect(r.error?.code == .invalidArgs, "\(r)")
            let cards = await d.router.appCards.filter { $0.app == "fab-run" }
            #expect(cards.isEmpty, "\(cards)")
            let st = await d.router.fabState.get("entrada")
            #expect(st == nil || st?.status == .off, "\(String(describing: st))")
        }
    }

    @Test func discoverDeComandoPedeCartaoDoDono() async throws {
        try await withDaemon { d, p in
            let rig = try await Rig.make(d, p); defer { try? FileManager.default.removeItem(at: rig.repo) }
            try script(rig.repo, "discover.sh", fakeDiscover)
            let args: [String: JSONValue] = ["provider": .string("command"), "discover": .string("sh fake/discover.sh"), "cwd": .string(rig.repo.path)]
            let marker = rig.repo.appendingPathComponent("ran-discover")
            async let denied = admin(d, p, "fab.discover", args)
            let c1 = try #require(await appCard(d, "fab-discover"))
            #expect(c1.kind == .confirm && c1.command == nil && c1.by == nil, "\(c1)")
            #expect((c1.call ?? "").contains("«sh» «fake/discover.sh»"), "\(c1.call ?? "")")
            let always = try await answer(d, p, c1, allow: true, extra: ["always": .bool(true)])
            #expect(always.error?.code == .invalidArgs, "\(always)")
            let no = try await answer(d, p, c1, allow: false)
            #expect(no.ok, "\(no)")
            let r1 = try await denied
            #expect(r1.error?.code == .unauthorized, "\(r1)")
            #expect(!FileManager.default.fileExists(atPath: marker.path), "\(marker.path)")
            async let allowed = admin(d, p, "fab.discover", args)
            let c2 = try #require(await appCard(d, "fab-discover"))
            let yes = try await answer(d, p, c2, allow: true)
            #expect(yes.ok, "\(yes)")
            let r2 = try await allowed
            #expect(r2.ok, "\(r2)")
            guard case .object(let o)? = r2.result else { Issue.record("\(r2)"); return }
            #expect(o["statuses"] == .array([.string("todo")]), "\(o)")
            #expect(FileManager.default.fileExists(atPath: marker.path), "\(marker.path)")
            let folder = try await admin(d, p, "fab.discover", ["provider": .string("folder"), "cwd": .string(rig.repo.path)])
            #expect(folder.ok, "\(folder)")
        }
    }
}

@Suite struct FabAllowTextTests {
    @Test func comandosDaFonteAparecemEmVermelho() {
        let doc = FabDoc(name: "f", budget: FabBudget(attempts: 1, daily: "5"), steps: [
            FabStep(id: "in", kind: .source(FabSourceSpec(provider: "command", authors: ["a"], command: "sh t.sh"))),
        ])
        let shown = [FabShownCommand(op: "list", argv: ["./l.sh", "--open"])]
            + ["claim", "report", "close", "discover"].map { FabShownCommand(op: $0, argv: ["sh", "t.sh"]) }
        let text = FabAllowText.summary(doc, commands: shown)
        let reds = text.split(separator: "\n").filter { $0.hasPrefix(FabAllowText.mark) }
        #expect(reds.count == 2, "\(text)")
        #expect(reds.contains { $0.contains("«./l.sh» «--open»") && $0.contains("list") }, "\(text)")
        #expect(reds.contains { $0.contains("«sh» «t.sh»") && $0.contains("claim, report, close, discover") }, "\(text)")
        let many = (0..<6).map { FabShownCommand(op: "op\($0)", argv: ["c\($0)"]) }
        let capped = FabAllowText.summary(doc, commands: many)
        let cappedReds = capped.split(separator: "\n").filter { $0.hasPrefix(FabAllowText.mark) }
        #expect(capped.count <= FabAllowText.limit && cappedReds.count == 4, "\(capped)")
        #expect(!FabAllowText.summary(doc).contains(FabAllowText.mark), "\(FabAllowText.summary(doc))")
    }

    private func task(_ i: Int, check: String? = "swift test") -> FabStep {
        FabStep(id: "s\(i)", needs: i > 0 ? ["s\(i - 1)"] : [], kind: .task(agent: "claude", spec: "x.md", scope: [], check: check, produces: nil, delegate: nil),
                onFail: i > 0 ? FabFail(goto: "s\(i - 1)", max: .unlimited) : nil)
    }

    @Test func cartaoCabeNoLimiteSemOmitirAviso() {
        var steps = (0..<80).map { task($0) }
        steps.append(FabStep(id: "src", kind: .source(FabSourceSpec(provider: "github", server: nil, discover: nil, query: "", authors: [], unverified: false))))
        steps.append(FabStep(id: "j", needs: ["src"], kind: .decide(check: nil, criterion: "bom", judge: nil)))
        steps.append(FabStep(id: "land-juiz", needs: ["j"], kind: .land))
        steps.append(FabStep(id: "t", needs: ["src"], kind: .task(agent: "claude", spec: "x.md", scope: [], check: nil, produces: nil, delegate: nil)))
        steps.append(FabStep(id: "land-nu", needs: ["t"], kind: .land))
        let text = FabAllowText.summary(FabDoc(name: String(repeating: "n", count: 500), steps: steps))
        #expect(text.count <= FabAllowText.limit, "\(text.count)")
        let reds = text.split(separator: "\n").filter { $0.hasPrefix(FabAllowText.mark) }
        #expect(reds.count == 6, "\(reds)")
        #expect(reds.contains { $0.contains("«land-juiz»") } && reds.contains { $0.contains("«land-nu»") } && reds.contains { $0.contains("«src»") })
        #expect(text.split(separator: "\n").contains { $0.hasPrefix("…") })
    }

    @Test func avisoVermelhoSoQuandoFalta() {
        let doc = FabDoc(name: "ok", budget: FabBudget(attempts: 3, daily: "5"), steps: [
            FabStep(id: "a", kind: .task(agent: "claude", spec: "x.md", scope: [], check: "true", produces: nil, delegate: nil)),
            FabStep(id: "b", needs: ["a"], kind: .task(agent: "claude", spec: "x.md", scope: [], check: "true", produces: nil, delegate: nil),
                    onFail: FabFail(goto: "a", max: .count(2))),
            FabStep(id: "ship", needs: ["b"], kind: .land)])
        let text = FabAllowText.summary(doc)
        #expect(!text.contains(FabAllowText.mark), "\(text)")
    }
}
