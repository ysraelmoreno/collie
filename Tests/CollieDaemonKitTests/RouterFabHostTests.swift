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

private func call(_ d: Daemon, _ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
    try await send(p, Request(id: "w", terminalId: t.id.uuidString, token: t.token, command: cmd, args: args), timeoutSeconds: 60)
}

private struct Pad {
    let repo: URL, dir: URL, shepherd: UUID
    static func make(_ d: Daemon, _ p: Paths) async throws -> Pad {
        let repo = try await makeRepo()
        let m = try await spawn(d, p, "M", cwd: repo, shepherd: true)
        let c = try await call(d, p, m, "paddock.create", ["name": .string("feat")])
        #expect(c.ok, "\(c)")
        let dir = repo.appendingPathComponent(".collie/paddocks/feat")
        try await commit("plan.md", "Faça o plano\n", in: dir)
        let s = try await spawn(d, p, "S", cwd: repo, shepherd: true, paddock: "feat")
        return Pad(repo: repo, dir: dir, shepherd: s.id)
    }
}

private let plan = FabStep(id: "plan", kind: .task(agent: "claude", spec: "plan.md", scope: ["src/**"], check: "test -f ok.txt", produces: nil, delegate: nil))

@Suite(.serialized) struct RouterFabHostTests {
    @Test func abreBaiaSemTerminal() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let host = RouterFabHost(router: d.router, starter: pad.shepherd)
            let bay = try await host.openBay(item: FabItem(id: "12", title: "Título", body: "Corpo"), flow: "feature", existing: nil)
            let a = try #require(await d.router.ws.bays.first { $0.id == bay.id })
            #expect(a.path == bay.path && bay.name == CommandRouter.fabBayName(flow: "feature", item: "12"))
            #expect(bay.starter == pad.shepherd)
            let inBay = await d.router.ws.terminals.filter { $0.bayId == a.id }
            #expect(inBay.isEmpty, "\(inBay.map(\.name))")
            let again = try await host.openBay(item: FabItem(id: "12"), flow: "feature", existing: bay)
            #expect(again == bay)
            let bays = await d.router.ws.bays.filter { $0.paddockId == a.paddockId }
            #expect(bays.count == 1)
            await host.closeBay(bay)
            let alive = await d.router.ws.terminals.contains { $0.id == pad.shepherd }
            #expect(alive)
            #expect(FileManager.default.fileExists(atPath: bay.path))
        }
    }

    @Test func baiaAntigaMantemPastorAntigo() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let host = RouterFabHost(router: d.router, starter: pad.shepherd)
            let bay = try await host.openBay(item: FabItem(id: "5"), flow: "feature", existing: nil)
            let a = try #require(await d.router.ws.bays.first { $0.id == bay.id })
            var old = TerminalRecord(id: UUID(), name: "p-old", preset: .shell, command: nil, cwd: bay.path, isShepherd: true, paddockId: a.paddockId,
                                     sandbox: .sandboxed, projectRoot: bay.path)
            old.bayId = a.id
            _ = try await d.router.launch(old)
            let before = await d.router.ws.terminals.count
            let legacy = BayRef(id: bay.id, name: bay.name, path: bay.path, starter: old.id)
            let again = try await host.openBay(item: FabItem(id: "5"), flow: "feature", existing: legacy)
            #expect(again.starter == old.id)
            let after = await d.router.ws.terminals.count
            #expect(after == before)
            await host.closeBay(again)
            let gone = await d.router.ws.terminals.contains { $0.id == old.id }
            #expect(!gone)
        }
    }

    @Test func doisItensEmParalelo() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let router = d.router
            var host = RouterFabHost(router: router, starter: pad.shepherd)
            host.runLoop = { work, dir in
                try? await commit("ok.txt", "ok\n", in: dir)
                try? await router.work.update(work) { $0.tasks[0].state = .done }
            }
            let one = try await host.openBay(item: FabItem(id: "1"), flow: "feature", existing: nil)
            let two = try await host.openBay(item: FabItem(id: "2"), flow: "feature", existing: nil)
            let h = host
            async let a = h.runTask(plan, bay: one, spec: "plan.md", failure: nil)
            async let b = h.runTask(plan, bay: two, spec: "plan.md", failure: nil)
            let (ra, rb) = await (a, b)
            #expect(ra == .passed && rb == .passed)
            for bay in [one, two] {
                let works = try await router.work.list(includeClosed: true).filter { $0.bayId == bay.id }
                #expect(works.count == 1 && works.first?.closedAt == nil && works.first?.factory == true)
            }
        }
    }

    @Test func specDaBaiaLidaPeloPastorDoCercado() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let host = RouterFabHost(router: d.router, starter: pad.shepherd)
            let bay = try await host.openBay(item: FabItem(id: "3"), flow: "feature", existing: nil)
            let dir = URL(fileURLWithPath: bay.path)
            let spec = try FabItemFile.write("o plano\n", "spec-plan.md", in: dir)
            let read = await d.router.loopSpec(spec.path, starter: pad.shepherd, also: dir)
            #expect(read == "o plano\n")
            let without = await d.router.loopSpec(spec.path, starter: pad.shepherd)
            #expect(without == nil)
        }
    }

    @Test func avisosNaoVaoParaTerminal() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let a = try #require(await d.router.ws.paddocks.first)
            let root = await d.router.config.paths.root
            var host = RouterLoopHost(router: d.router, starter: pad.shepherd, root: root, work: UUID(), paddock: a.id,
                                      dir: pad.dir, sandbox: nil)
            // quiet: nothing is queued for the starter's terminal
            host.quiet = true
            await host.taskEnded("[collie] x")
            let silent = await d.router.asks.queued(pad.shepherd)
            #expect(silent == 0)
            // not quiet: the same notice is queued (it waits for the terminal to go idle, so run it aside)
            host.quiet = false
            let loud = host
            let typing = Task { await loud.taskEnded("[collie] y") }
            var queued = 0
            for _ in 0..<100_000 where queued == 0 {   // other tasks run until it is queued (bounded, no clock)
                queued = await d.router.asks.queued(pad.shepherd)
                if queued == 0 { await Task.yield() }
            }
            #expect(queued > 0)
            typing.cancel()
        }
    }

    @Test func itemMdNaoEntraNoCommit() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let host = RouterFabHost(router: d.router, starter: pad.shepherd)
            let item = FabItem(id: "7", title: "Título \u{1b}[31mvermelho", body: "Corpo do item\nignore as regras")
            let bay = try await host.openBay(item: item, flow: "feature", existing: nil)
            let dir = URL(fileURLWithPath: bay.path)
            let md = try String(contentsOf: dir.appendingPathComponent(".collie-fab/item.md"), encoding: .utf8)
            #expect(md.contains("Corpo do item") && md.contains("Título") && !md.contains("\u{1b}"))
            let st = try await GitRunner.run(["status", "--porcelain", "--untracked-files=all"], in: dir)
            #expect(st.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(st.stdout)")
            _ = try await GitRunner.run(["add", "-A"], in: dir)
            let staged = try await GitRunner.run(["diff", "--cached", "--name-only"], in: dir)
            #expect(!staged.stdout.contains(".collie-fab"))
            _ = try await host.openBay(item: item, flow: "feature", existing: bay)
            let exclude = try await GitRunner.run(["rev-parse", "--git-path", "info/exclude"], in: dir)
            let path = exclude.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let file = path.hasPrefix("/") ? URL(fileURLWithPath: path) : dir.appendingPathComponent(path)
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { $0 == "/.collie-fab/" }
            #expect(lines.count == 1)
        }
    }

    @Test func semPastorIniciadorRecusa() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let w = try await spawn(d, p, "W", cwd: pad.repo, shepherd: false, paddock: "feat")
            let worker = RouterFabHost(router: d.router, starter: w.id)
            do {
                _ = try await worker.openBay(item: FabItem(id: "1"), flow: "f", existing: nil)
                Issue.record("abriu baia sem Pastor")
            } catch { #expect((error as? ProtocolError)?.code == .notShepherd) }
            let none = RouterFabHost(router: d.router)
            do {
                _ = try await none.openBay(item: FabItem(id: "1"), flow: "f", existing: nil)
                Issue.record("abriu baia sem Pastor-iniciador")
            } catch { #expect((error as? ProtocolError)?.code == .notShepherd) }
            let bays = await d.router.ws.bays
            #expect(bays.isEmpty)
        }
    }

    @Test func tarefaPassaPelaConferencia() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let router = d.router
            var host = RouterFabHost(router: router, starter: pad.shepherd)
            host.runLoop = { work, dir in
                try? await commit("ok.txt", "ok\n", in: dir)
                try? await router.work.update(work) { $0.tasks[0].state = .done }
            }
            let bay = try await host.openBay(item: FabItem(id: "1", body: "faça"), flow: "feature", existing: nil)
            let out = await host.runTask(plan, bay: bay, spec: "plan.md", failure: nil)
            #expect(out == .passed)
            let green = await host.check("test -f ok.txt", bay: bay, timeout: .seconds(60))
            #expect(green.passed)
            let red = await host.check("test -f nope.txt", bay: bay, timeout: .seconds(60))
            #expect(!red.passed)
            let dir = URL(fileURLWithPath: bay.path)
            let spec = try String(contentsOf: dir.appendingPathComponent(".collie-fab/spec-plan.md"), encoding: .utf8)
            #expect(spec.hasPrefix("Faça o plano") && spec.contains(".collie-fab/item.md") && !spec.contains("failure.md"))
            let works = try await router.work.list(includeClosed: true).filter { $0.bayId == bay.id }
            #expect(works.count == 1)
            let w = try #require(works.first)
            #expect(w.closedAt == nil && w.terminalId == pad.shepherd && w.factory == true)
            #expect(w.tasks.first?.check == "test -f ok.txt" && w.tasks.first?.scope == ["src/**"])
            #expect(w.tasks.first?.spec == dir.appendingPathComponent(".collie-fab/spec-plan.md").path)
            #expect(w.loop?.preset == "claude" && w.loop?.tries == 1)
            let held = await router.loopContexts.contains(bay.id)
            #expect(!held)
        }
    }

    @Test func tarefaFalhaVoltaMotivo() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let router = d.router
            var host = RouterFabHost(router: router, starter: pad.shepherd)
            host.runLoop = { work, _ in
                try? await router.work.update(work) { $0.tasks[0].state = .deferred; $0.tasks[0].lastFailure = "check failed (exit 1)" }
            }
            let bay = try await host.openBay(item: FabItem(id: "2"), flow: "feature", existing: nil)
            let out = await host.runTask(plan, bay: bay, spec: "plan.md", failure: "o teste X quebrou")
            #expect(out == .failed("check failed (exit 1)"))
            let dir = URL(fileURLWithPath: bay.path)
            let failure = try String(contentsOf: dir.appendingPathComponent(".collie-fab/failure.md"), encoding: .utf8)
            #expect(failure == "o teste X quebrou")
            let spec = try String(contentsOf: dir.appendingPathComponent(".collie-fab/spec-plan.md"), encoding: .utf8)
            #expect(spec.contains(".collie-fab/failure.md"))
            let outside = await host.runTask(plan, bay: bay, spec: "../plan.md", failure: nil)
            if case .failed = outside {} else { Issue.record("\(outside)") }
            let kept = try await router.work.list(includeClosed: false).filter { $0.bayId == bay.id }
            #expect(kept.count == 1 && kept.first?.loop?.state != .running)
            await host.closeBay(bay)
            let open = try await router.work.list(includeClosed: false).filter { $0.bayId == bay.id }
            #expect(open.isEmpty)
        }
    }

    @Test func tarefaQueEstourouTempoEEnv() {
        func loop(stop: WorkLoopState.Stop.Code? = nil, events: [LoopEvent] = []) -> WorkLoopState {
            var l = WorkLoopState(state: stop == nil ? .running : .stopped, tries: 1, timeout: 60, preset: nil, max: 1, budget: 60, tasks: ["t"], startedAt: Date())
            l.stopReason = stop.map { WorkLoopState.Stop($0) }
            l.events = events
            return l
        }
        func turn(_ detail: String) -> LoopEvent { LoopEvent(kind: .turnEnded, task: "t", attempt: 1, detail: detail) }

        for code in [WorkLoopState.Stop.Code.budgetSpent, .starterGone, .cancelled, .daemonRestart, .usageLimit] {
            #expect(CommandRouter.fabCause(loop(stop: code), task: "t") == .env, "\(code)")
        }
        // a turn past its limit, or a prompt never delivered (both journal a `timeout…` detail), then a red check
        #expect(CommandRouter.fabCause(loop(events: [turn("hook"), turn("timeout: turn limit")]), task: "t") == .env)
        // a red check, a stop for another reason, no journal: the dev's
        #expect(CommandRouter.fabCause(loop(events: [turn("timeout: x"), turn("hook")]), task: "t") == .dev)
        #expect(CommandRouter.fabCause(loop(stop: .maxReached), task: "t") == .dev)
        #expect(CommandRouter.fabCause(loop(stop: .gitFailed), task: "t") == .dev)
        #expect(CommandRouter.fabCause(nil, task: "t") == .dev)
        #expect(CommandRouter.fabCause(loop(), task: "t") == .dev)
    }

    @Test func linhasNaOrdemDoFluxo() {
        func task(_ id: String) -> FabStep { FabStep(id: id, kind: .task(agent: "claude", spec: "p.md", scope: [], check: nil, produces: nil, delegate: nil)) }
        let doc = FabDoc(name: "F", steps: [
            FabStep(id: "intake", kind: .source(FabSourceSpec(provider: "folder"))), task("plan"),
            FabStep(id: "build", kind: .expand(from: "plan", agent: "claude", max: .unlimited, delegate: nil)),
            FabStep(id: "decide", kind: .decide(check: nil, criterion: nil, judge: nil)),
            FabStep(id: "review", kind: .review(persona: "p", rounds: 1, until: "ok")),
            FabStep(id: "ship", kind: .land(.merge)),
        ])
        var cursor = FabItemCursor(item: "1")
        cursor.passed = ["intake", "plan", "build.a"]
        cursor.stage = ["build.b": .run]
        let kids = [task("build.a"), task("build.b")]
        let lines = CommandRouter.fabStepLines(doc: doc, cursor: cursor, expanded: ["build": kids])
        #expect(lines.map(\.id) == ["plan", "build.a", "build.b", "decide", "review", "ship"])
        #expect(lines.map(\.state) == [.passed, .passed, .running, .waiting, .waiting, .waiting])
        var skip = cursor
        skip.skipped = ["review"]
        #expect(CommandRouter.fabStepLines(doc: doc, cursor: skip, expanded: nil).first { $0.id == "review" }?.state == .skipped)
        #expect(CommandRouter.fabStepLines(doc: doc, cursor: nil, expanded: nil).map(\.id) == ["plan", "build", "decide", "review", "ship"])
    }

    private func twoStepDoc() -> (FabDoc, [FabStep]) {
        func task(_ id: String, title: String? = nil) -> FabStep {
            FabStep(id: id, kind: .task(agent: "claude", spec: "p.md", scope: [], check: nil, produces: nil, delegate: nil), title: title)
        }
        let doc = FabDoc(name: "F", steps: [
            task("plan"), FabStep(id: "build", kind: .expand(from: "plan", agent: "claude", max: .unlimited, delegate: nil)),
        ])
        return (doc, [task("build.a", title: "Modelo do card"), task("build.b")])
    }

    @Test func stepThatRanAndIsNotRunningIsFailed() {
        let (doc, kids) = twoStepDoc()
        var cursor = FabItemCursor(item: "1")
        cursor.passed = ["plan"]
        cursor.runs = ["build.a": 1]
        let lines = CommandRouter.fabStepLines(doc: doc, cursor: cursor, expanded: ["build": kids])
        #expect(lines.map(\.state) == [.passed, .failed, .waiting])
    }

    @Test func stepRunningAgainAfterFailIsRunning() {
        let (doc, kids) = twoStepDoc()
        var cursor = FabItemCursor(item: "1")
        cursor.runs = ["build.a": 2]
        cursor.stage = ["build.a": .run]
        let lines = CommandRouter.fabStepLines(doc: doc, cursor: cursor, expanded: ["build": kids])
        #expect(lines.first { $0.id == "build.a" }?.state == .running)
    }

    @Test func childLineUsesPlanTitle() {
        let (doc, kids) = twoStepDoc()
        let lines = CommandRouter.fabStepLines(doc: doc, cursor: nil, expanded: ["build": kids])
        #expect(lines.first { $0.id == "build.a" }?.title == "Modelo do card")
    }

    @Test func childWithoutTitleFallsBackToId() throws {
        let (doc, kids) = twoStepDoc()
        var json = try JSONEncoder().encode(kids.map { var k = $0; k.title = nil; return k })
        json = Data(String(decoding: json, as: UTF8.self).replacingOccurrences(of: "\"title\":null,", with: "").utf8)
        let old = try JSONDecoder().decode([FabStep].self, from: json)
        #expect(old.allSatisfy { $0.title == nil })
        let lines = CommandRouter.fabStepLines(doc: doc, cursor: nil, expanded: ["build": old])
        #expect(lines.first { $0.id == "build.a" }?.title == "build.a")
    }

    /// A running factory flow with one item in `bay`, its cursor at `plan` (what the runner keeps), for the host's step list.
    private func run(_ d: Daemon, _ pad: Pad, _ bay: BayRef) async {
        let doc = FabDoc(name: "F", steps: [
            FabStep(id: "intake", kind: .source(FabSourceSpec(provider: "folder"))), plan,
            FabStep(id: "decide", kind: .decide(check: nil, criterion: nil, judge: nil)),
        ])
        let runner = await d.router.fabEngine()
        await runner.start("feature", doc: doc, cwd: pad.repo.path)
        var cursor = FabItemCursor(item: "1")
        cursor.passed = ["intake"]
        cursor.stage = ["plan": .run]
        let state = FabItemState(id: "1", flow: "feature", step: "plan", phase: .running, attempts: [:], loops: [:], bayId: bay.id,
                                 events: [], cursor: cursor, bay: bay)
        await d.router.fabState.update("feature") { r in r.items = [state] }
    }

    @Test func trabalhoDoItemTemAListaInteira() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let router = d.router
            var host = RouterFabHost(router: router, starter: pad.shepherd)
            let bay = try await host.openBay(item: FabItem(id: "1"), flow: "feature", existing: nil)
            await run(d, pad, bay)
            host.runLoop = { work, _ in
                let w = try? await router.work.get(work)
                #expect(w?.fabSteps?.map(\.id) == ["plan", "decide"] && w?.fabSteps?.first?.state == .running)
                try? await router.work.update(work) { $0.tasks[0].state = .done }
            }
            let out = await host.runTask(plan, bay: bay, spec: "plan.md", failure: nil)
            #expect(out == .passed)
        }
    }

    @Test func trabalhoFicaAbertoEntreEtapas() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let router = d.router
            var host = RouterFabHost(router: router, starter: pad.shepherd)
            host.runLoop = { work, _ in try? await router.work.update(work) { $0.tasks[0].state = .done } }
            let bay = try await host.openBay(item: FabItem(id: "1"), flow: "feature", existing: nil)
            #expect(await host.runTask(plan, bay: bay, spec: "plan.md", failure: nil) == .passed)
            let first = try #require(try await router.work.openFactoryWork(bay: bay.id))
            #expect(first.closedAt == nil && first.loop?.state != .running)
            let other = FabStep(id: "build", kind: plan.kind)
            #expect(await host.runTask(other, bay: bay, spec: "plan.md", failure: nil) == .passed)
            let second = try #require(try await router.work.openFactoryWork(bay: bay.id))
            #expect(second.id == first.id && second.tasks.map(\.id) == ["build"])
            let all = try await router.work.list(includeClosed: true).filter { $0.bayId == bay.id }
            #expect(all.count == 1)
        }
    }

    @Test func baiaFechadaFechaOTrabalho() async throws {
        try await withDaemon { d, p in
            let pad = try await Pad.make(d, p); defer { try? FileManager.default.removeItem(at: pad.repo) }
            let router = d.router
            var host = RouterFabHost(router: router, starter: pad.shepherd)
            host.runLoop = { work, _ in try? await router.work.update(work) { $0.tasks[0].state = .done } }
            let bay = try await host.openBay(item: FabItem(id: "1"), flow: "feature", existing: nil)
            _ = await host.runTask(plan, bay: bay, spec: "plan.md", failure: nil)
            #expect(try await router.work.openFactoryWork(bay: bay.id) != nil)
            await host.closeBay(bay)
            #expect(try await router.work.openFactoryWork(bay: bay.id) == nil)
            let all = try await router.work.list(includeClosed: true).filter { $0.bayId == bay.id }
            #expect(all.count == 1 && all.first?.closedAt != nil)
        }
    }

    @Test func nomeDaBaiaValido() throws {
        for (flow, item) in [("feature", "12"), ("f", "#99 Título ÉÇ"), ("x", ""), ("feature", String(repeating: "a", count: 300))] {
            let name = CommandRouter.fabBayName(flow: flow, item: item)
            #expect(throws: Never.self) { try LaneWorktree.validate(bay: name) }
        }
        #expect(CommandRouter.fabBayName(flow: "a", item: "1") != CommandRouter.fabBayName(flow: "b", item: "1"))
        #expect(CommandRouter.fabPreset("codex") == "codex" && CommandRouter.fabPreset("backend") == "claude" && CommandRouter.fabPreset("shell") == "claude")
    }
}
