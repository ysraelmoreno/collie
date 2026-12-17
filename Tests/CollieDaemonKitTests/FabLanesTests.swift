import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func task(_ id: String, needs: [String] = [], agent: String = "claude") -> FabStep {
    FabStep(id: id, needs: needs, kind: .task(agent: agent, spec: "\(id).md", scope: [], check: nil, produces: nil, delegate: nil))
}
private func decide(_ id: String, needs: [String], check: String, fail: FabFail? = nil) -> FabStep {
    FabStep(id: id, needs: needs, kind: .decide(check: check, criterion: nil, judge: nil), onFail: fail)
}

private actor Lookups {
    var asked: [String] = []
    func ask(_ herd: String, _ cwd: String) { asked.append(herd + "@" + cwd) }
}

private struct Rig {
    let dir: URL, state: FabState, host: FabFakeHost, runner: FabRunner, lookups: Lookups
    init(team: FabTeam? = nil) async {
        let seen = Lookups()
        lookups = seen
        dir = URL(fileURLWithPath: "/tmp/collie-fablanes-\(UUID().uuidString.prefix(8))")
        state = FabState(dir: dir, now: { Date() })
        await state.load()
        host = FabFakeHost()
        runner = FabRunner(state: state, host: host, clock: ManualClock(), team: { herd, cwd in
            await seen.ask(herd, cwd)
            return team
        })
    }
    func settled(_ flow: String, _ ok: (FabRunState) -> Bool) async -> FabRunState {
        while true {
            let v = await state.version(flow)
            if let r = await state.get(flow), ok(r) { return r }
            _ = await state.changed(flow, since: v)
        }
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

private func allDone(_ n: Int) -> (FabRunState) -> Bool {
    { r in r.items.count == n && r.items.allSatisfy { $0.phase == .done } }
}

@Suite struct FabLanesTests {
    @Test func wipLimitaSimultaneos() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", lanes: [FabLane(id: "dev", wip: 2, steps: ["plan"])], steps: [task("plan")])
        await r.host.hold(["plan"])
        await r.runner.start("f", doc: doc, cwd: "/p")
        for id in ["i1", "i2", "i3", "i4"] { await r.runner.add("f", FabItem(id: id)) }
        await r.host.started.wait(for: 2)
        #expect(await r.runner.live("f") == 2)
        #expect(await r.host.running == 2)
        let opened = await r.host.opened
        #expect(Set(opened) == ["i1", "i2"])
        await r.host.releaseAll()
        _ = await r.settled("f", allDone(4))
        #expect(await r.host.most == 2)
        #expect(await r.host.tasks.count == 4)
    }

    @Test func filaRespeitaOrdemDeChegada() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", lanes: [FabLane(id: "dev", wip: 1, steps: ["plan"])], steps: [task("plan")])
        await r.host.hold(["plan"])
        await r.runner.start("f", doc: doc, cwd: "/p")
        for id in ["i1", "i2", "i3"] { await r.runner.add("f", FabItem(id: id)) }
        await r.host.started.wait(for: 1)
        #expect(await r.host.tasks == ["i1/plan"])
        await r.host.releaseAll()
        _ = await r.settled("f", allDone(3))
        #expect(await r.host.tasks == ["i1/plan", "i2/plan", "i3/plan"])
        #expect(await r.host.opened == ["i1", "i2", "i3"])
    }

    @Test func itemAvancaDeEtapa() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F",
                         lanes: [FabLane(id: "dev", wip: 1, steps: ["plan"]), FabLane(id: "qa", wip: 1, steps: ["verify"])],
                         steps: [task("plan"), task("verify", needs: ["plan"])])
        await r.host.hold(["verify"])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        await r.runner.add("f", FabItem(id: "i2"))
        let queued = await r.settled("f") { s in
            s.items.count == 2 && s.items[1].phase == .waiting && s.items[1].lane == "qa" && s.items[1].cursor != nil
        }
        #expect(queued.items[0].lane == "qa")
        #expect(await r.host.tasks.contains("i1/verify"))
        #expect(await r.host.tasks.contains("i2/verify") == false)
        #expect(await r.host.running == 1)
        await r.host.releaseAll()
        _ = await r.settled("f", allDone(2))
        #expect(await r.host.tasks.filter { $0.hasSuffix("/verify") } == ["i1/verify", "i2/verify"])
        #expect(await r.host.opened == ["i1", "i2"])
        #expect(await r.host.reopened == ["i2"])
    }

    @Test func timeDefineAgenteDoPasso() async throws {
        let team = FabTeam(herd: "backend", agent: "codex", prompt: "P", rules: "R")
        let r = await Rig(team: team); defer { r.cleanup() }
        let doc = FabDoc(name: "F", lanes: [FabLane(id: "dev", herd: "backend", wip: 1, steps: ["plan"])], steps: [task("plan", agent: "claude")])
        await r.runner.start("f", doc: doc, cwd: "/proj")
        await r.runner.add("f", FabItem(id: "i1"))
        await r.runner.add("f", FabItem(id: "i2"))
        _ = await r.settled("f", allDone(2))
        #expect(await r.host.agents == ["codex", "codex"])
        #expect(await r.host.crews == [team, team])
        #expect(await r.lookups.asked == ["backend@/proj"])
        #expect(team.note?.contains("R") == true && team.note?.contains("P") == true)
    }

    @Test func semTimeUsaAgenteDoPasso() async throws {
        let r = await Rig(team: FabTeam(herd: "x", agent: "codex")); defer { r.cleanup() }
        let doc = FabDoc(name: "F", lanes: [FabLane(id: "dev", wip: 1, steps: ["plan"])], steps: [task("plan", agent: "claude")])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        _ = await r.settled("f", allDone(1))
        #expect(await r.host.agents == ["claude"])
        #expect(await r.host.crews == [nil])
        #expect(await r.lookups.asked.isEmpty)
    }

    @Test func statusTraduzidoPorEtapa() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let source = FabFakeSource()
        let doc = FabDoc(name: "F",
                         lanes: [FabLane(id: "dev", wip: 1, steps: ["plan"], enter: "doing"),
                                 FabLane(id: "qa", wip: 1, steps: ["verify"], enter: "review", done: "done", fail: "rework")],
                         steps: [task("plan"), decide("verify", needs: ["plan"], check: "make test", fail: FabFail(goto: "plan", max: .count(3)))])
        await r.host.checking("make test", [CheckOutcome(passed: false, output: "red")])
        await r.runner.start("f", doc: doc, cwd: "/p", feed: FabFeed(source: source, accept: FabAccept(unverified: true)))
        await r.runner.add("f", FabItem(id: "i1", title: "T"))
        await source.closed.wait(for: 1)
        _ = await r.settled("f", allDone(1))
        let sent = await source.reports.map { [$0.event.rawValue, $0.word ?? "-"] }
        #expect(sent == [["inProgress", "doing"], ["inProgress", "review"], ["failed", "rework"], ["inProgress", "review"]])
        #expect(await source.closes == [FabFakeSource.Close(id: "i1", result: .done)])
        await r.runner.stop("f")
    }

    @Test func statusSemFonteSoRegistra() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", lanes: [FabLane(id: "dev", wip: 1, steps: ["plan"], enter: "doing")], steps: [task("plan")])
        await r.runner.start("f", doc: doc, cwd: "/p")
        await r.runner.add("f", FabItem(id: "i1"))
        let s = await r.settled("f", allDone(1))
        #expect(s.items[0].events.contains { $0.text == "status inProgress" })
        #expect(s.items[0].events.contains { $0.text == "status done" })
    }

    @Test func wipVazioNaoTravaFluxo() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let doc = FabDoc(name: "F", lanes: [FabLane(id: "dev", wip: 0, steps: ["plan"])], steps: [task("plan"), task("loose", needs: ["plan"])])
        await r.runner.start("f", doc: doc, cwd: "/p")
        for id in ["i1", "i2"] { await r.runner.add("f", FabItem(id: id)) }
        _ = await r.settled("f", allDone(2))
        #expect(await r.host.tasks.count == 4)
        #expect(FabRunner.wip(doc, lane: "dev") == 1)
    }

    @Test func portaoPromoveNaOrdemEEsquece() {
        var g = FabLaneGate()
        let a1 = g.request("a", lane: "x", wip: 1)
        let a2 = g.request("a", lane: "x", wip: 1)
        let b = g.request("b", lane: "x", wip: 1)
        let c = g.request("c", lane: "x", wip: 1)
        #expect(a1 && a2 && !b && !c)
        #expect(g.waiting("x") == ["b", "c"])
        g.forget("b")
        #expect(g.waiting("x") == ["c"])
        g.release("a")
        var taken: [String] = []
        g.promote("x", wip: 1) { id in
            taken.append(id)
            return .take
        }
        #expect(taken == ["c"])
        #expect(g.holds("c", "x") && g.waiting("x").isEmpty)
        let moved = g.request("c", lane: "y", wip: 1)
        #expect(moved && g.count("x") == 0)
    }

    @Test func palavraDaEtapaPorEvento() {
        let doc = FabDoc(name: "F", lanes: [FabLane(id: "dev", enter: "doing", done: "review", fail: "rework"), FabLane(id: "qa", enter: "review", done: "shipped")])
        #expect(FabLanes.word(.inProgress, before: nil, after: "dev", doc) == "doing")
        #expect(FabLanes.word(.failed, before: "dev", after: "qa", doc) == "rework")
        #expect(FabLanes.word(.done, before: "qa", after: "qa", doc) == "shipped")
        #expect(FabLanes.word(.needsHuman, before: "dev", after: "dev", doc) == nil)
        #expect(FabLanes.word(.inProgress, before: nil, after: "ghost", doc) == nil)
    }
}
