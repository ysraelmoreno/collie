import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func folder() throws -> URL {
    let dir = URL(fileURLWithPath: "/tmp/collie-fabexp-\(UUID().uuidString.prefix(8).lowercased())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func put(_ dir: URL, _ name: String, _ text: String) throws {
    let f = dir.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: f)
}

private func task(_ id: String, scope: [String] = [], needs: [String] = [], agent: String? = nil, extra: String = "") -> String {
    let s = scope.map { "\"\($0)\"" }.joined(separator: ",")
    let n = needs.map { "\"\($0)\"" }.joined(separator: ",")
    return "{\"id\":\"\(id)\",\"title\":\"T \(id)\",\"spec\":\"faça \(id)\",\"scope\":[\(s)],\"needs\":[\(n)]"
        + (agent.map { ",\"agent\":\"\($0)\"" } ?? "") + extra + "}"
}

private func plan(_ tasks: String...) -> String { "[" + tasks.joined(separator: ",") + "]" }

private func planner(scope: [String] = [], produces: String = "plan-*.json") -> FabStep {
    FabStep(id: "plan", kind: .task(agent: "claude", spec: "plan.md", scope: scope, check: nil, produces: produces, delegate: nil))
}

private func splitter(from: String = "plan-*.json", max: FabLimit = .unlimited, agents: [String] = [], fail: FabFail? = nil) -> FabStep {
    FabStep(id: "split", needs: ["plan"], kind: .expand(from: from, agent: "claude", max: max, delegate: agents.isEmpty ? nil : FabDelegate(agents: agents)),
            onFail: fail)
}

private func doc(_ steps: FabStep...) -> FabDoc { FabDoc(name: "F", steps: steps) }

private func refused(_ body: () throws(ProtocolError) -> [FabExpandChild]) -> ProtocolError? {
    do { _ = try body(); return nil } catch { return error }
}

private struct Rig {
    let dir: URL, state: FabState, host: FabFakeHost, runner: FabRunner
    init() async {
        dir = URL(fileURLWithPath: "/tmp/collie-fabexprun-\(UUID().uuidString.prefix(8))")
        state = FabState(dir: dir, now: { Date() })
        await state.load()
        host = FabFakeHost()
        runner = FabRunner(state: state, host: host, clock: ManualClock())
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

private func ended(_ r: FabRunState) -> Bool {
    !r.items.isEmpty && r.items.allSatisfy { [.done, .failed, .blocked, .human].contains($0.phase) }
}

@Suite struct FabExpandTests {
    @Test func expandLeCuringaEmOrdem() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        try put(dir, "plan-b.json", plan(task("c"), task("d", needs: ["a"])))
        try put(dir, "plan-a.json", plan(task("a"), task("b")))
        try put(dir, "other.json", plan(task("z")))
        let d = doc(planner(), splitter())
        let kids = try FabExpand.plan(d.steps[1], doc: d, dir: dir)
        #expect(kids.map(\.step.id) == ["split.a", "split.b", "split.c", "split.d"], "\(kids.map(\.step.id))")
        #expect(kids[3].step.needs == ["split", "split.a"], "\(kids[3].step.needs)")
        guard case .task(let agent, let spec, _, let check, _, _) = kids[0].step.kind else { Issue.record("\(kids[0])"); return }
        #expect(agent == "claude" && spec == FabItemFile.folder + "/plan-split.a.md" && check == nil, "\(spec)")
        #expect(kids[0].text.contains("T a") && kids[0].text.contains("faça a"), "\(kids[0].text)")
        #expect(FabExpand.matches("plan-?.json", "plan-a.json") && !FabExpand.matches("plan-?.json", "plan-ab.json"))
    }

    private func verifying() -> FabDoc {
        var s = splitter(fail: FabFail(goto: "self", max: .count(2), env: FabRetry(retry: 2), escalate: FabEscalate(goto: "plan")))
        s.verify = FabVerify(check: "swift test --filter '{tests}'", judge: "claude", spec: "docs/fabrica/specs/verify.md")
        return doc(planner(), s)
    }

    @Test func expandSetsChildTitleFromPlan() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        try put(dir, "plan-a.json", plan(task("a"), task("b")))
        let d = doc(planner(), splitter())
        let kids = try FabExpand.plan(d.steps[1], doc: d, dir: dir)
        #expect(kids.map(\.step.title) == ["T a", "T b"])
    }

    @Test func filhaHerdaVerifyEOnFail() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        try put(dir, "plan-a.json", plan(task("a", extra: ",\"tests\":\"FooTests|BarTests\"")))
        let d = verifying()
        let kid = try #require(try FabExpand.plan(d.steps[1], doc: d, dir: dir).first).step
        #expect(kid.verify == FabVerify(check: "swift test --filter 'FooTests|BarTests'", judge: "claude", spec: "docs/fabrica/specs/verify.md"))
        #expect(kid.onFail == d.steps[1].onFail && kid.onFail?.goto == "self")
        #expect(d.steps[1].verify?.check == "swift test --filter '{tests}'")
    }

    @Test func testsComCaractereProibidoRecusaPlano() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let d = verifying()
        for bad in ["x'; rm -rf ~", "a b", "$(x)", String(repeating: "a", count: 201), ""] {
            let json = String(data: try JSONSerialization.data(withJSONObject: [bad]), encoding: .utf8)!.dropFirst().dropLast()
            try put(dir, "plan-a.json", plan(task("a", extra: ",\"tests\":\(json)")))
            let e = refused { () throws(ProtocolError) in try FabExpand.plan(d.steps[1], doc: d, dir: dir) }
            #expect(e?.message.contains("tests") == true, "\(bad.prefix(10)): \(e?.message ?? "nil")")
        }
        try put(dir, "plan-a.json", plan(task("a", extra: ",\"tests\":\"A_b.c|d/e-1\"")))
        #expect((try? FabExpand.plan(d.steps[1], doc: d, dir: dir))?.count == 1)
    }

    @Test func semTestsComTemplateRecusa() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        try put(dir, "plan-a.json", plan(task("a")))
        let d = verifying()
        let e = refused { () throws(ProtocolError) in try FabExpand.plan(d.steps[1], doc: d, dir: dir) }
        #expect(e?.message.contains("'a' precisa de tests") == true || e?.message.contains("'a' needs tests") == true, "\(e?.message ?? "nil")")
    }

    @Test func semVerifyNadaMuda() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        try put(dir, "plan-a.json", plan(task("a")))
        let d = doc(planner(), splitter(fail: FabFail(goto: "plan", max: .count(2))))
        let kid = try #require(try FabExpand.plan(d.steps[1], doc: d, dir: dir).first).step
        #expect(kid.verify == nil && kid.onFail == nil)
        guard case .task(_, _, _, let check, _, _) = kid.kind else { Issue.record("\(kid)"); return }
        #expect(check == nil)
    }

    @Test func expandRecusaBarraInicialEPontoPonto() throws {
        let dir = try folder(), outside = try folder()
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: outside) }
        try put(outside, "plan-x.json", plan(task("x")))
        try put(dir, "sub/plan-a.json", plan(task("a")))
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("fora").path, withDestinationPath: outside.path)
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("plan-l.json").path,
                                                   withDestinationPath: outside.appendingPathComponent("plan-x.json").path)
        for from in ["/tmp/plan-*.json", "../plan-*.json", "sub/../plan-*.json", "**/plan-*.json", "fora/plan-*.json", "plan-l.json", "s*/plan-a.json", ""] {
            let d = doc(planner(), splitter(from: from))
            let e = refused { () throws(ProtocolError) in try FabExpand.plan(d.steps[1], doc: d, dir: dir) }
            #expect(e != nil, "\(from)")
        }
        let d = doc(planner(), splitter(from: "sub/plan-*.json"))
        let kids = try FabExpand.plan(d.steps[1], doc: d, dir: dir)
        #expect(kids.map(\.step.id) == ["split.a"])
    }

    @Test func expandIdsRepetidosEntreArquivos() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        try put(dir, "plan-1.json", plan(task("a")))
        try put(dir, "plan-2.json", plan(task("a")))
        let d = doc(planner(), splitter())
        let e = refused { () throws(ProtocolError) in try FabExpand.plan(d.steps[1], doc: d, dir: dir) }
        #expect(e?.message.contains("'a'") == true, "\(String(describing: e))")
    }

    @Test func expandSemArquivoFalha() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        try put(dir, "outro.json", plan(task("a")))
        let d = doc(planner(), splitter())
        let e = refused { () throws(ProtocolError) in try FabExpand.plan(d.steps[1], doc: d, dir: dir) }
        #expect(e != nil)
        try put(dir, "plan-1.json", "[]")
        let empty = refused { () throws(ProtocolError) in try FabExpand.plan(d.steps[1], doc: d, dir: dir) }
        #expect(empty != nil)
    }

    @Test func expandMaxContaTotal() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        try put(dir, "plan-1.json", plan(task("a"), task("b")))
        try put(dir, "plan-2.json", plan(task("c"), task("d")))
        let tight = doc(planner(), splitter(max: .count(3)))
        let e = refused { () throws(ProtocolError) in try FabExpand.plan(tight.steps[1], doc: tight, dir: dir) }
        #expect(e != nil)
        let fits = doc(planner(), splitter(max: .count(4)))
        #expect(try FabExpand.plan(fits.steps[1], doc: fits, dir: dir).count == 4)
        let open = doc(planner(), splitter())
        #expect(try FabExpand.plan(open.steps[1], doc: open, dir: dir).count == 4)
    }

    @Test func expandEscopoForaDaMaeRecusado() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let d = doc(planner(scope: ["src/api/**"]), splitter())
        try put(dir, "plan-1.json", plan(task("a", scope: ["src/web"])))
        let e = refused { () throws(ProtocolError) in try FabExpand.plan(d.steps[1], doc: d, dir: dir) }
        #expect(e != nil)
        try put(dir, "plan-1.json", plan(task("a", scope: ["src/api/x"]), task("b")))
        let kids = try FabExpand.plan(d.steps[1], doc: d, dir: dir)
        guard case .task(_, _, let inherited, _, _, _) = kids[1].step.kind else { Issue.record("\(kids)"); return }
        #expect(inherited == ["src/api/**"], "\(inherited)")
        #expect(!FabExpand.within("src/api/../web", ["src/api"]) && !FabExpand.within("/src/api", ["src/api"]))
    }

    @Test func expandAgenteForaDaListaRecusado() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let d = doc(planner(), splitter(agents: ["codex"]))
        try put(dir, "plan-1.json", plan(task("a", agent: "cursor")))
        let e = refused { () throws(ProtocolError) in try FabExpand.plan(d.steps[1], doc: d, dir: dir) }
        #expect(e != nil)
        try put(dir, "plan-1.json", plan(task("a", agent: "codex"), task("b")))
        let kids = try FabExpand.plan(d.steps[1], doc: d, dir: dir)
        let agents = kids.compactMap { k -> String? in if case .task(let a, _, _, _, _, _) = k.step.kind { a } else { nil } }
        #expect(agents == ["codex", "claude"], "\(agents)")
    }

    @Test func expandNaoCriaHumanNemLand() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let d = doc(planner(), splitter())
        for extra in [",\"kind\":\"land\"", ",\"human\":true", ",\"source\":\"github\"", ",\"goto\":\"plan\""] {
            try put(dir, "plan-1.json", plan(task("a"), task("b", extra: extra)))
            let e = refused { () throws(ProtocolError) in try FabExpand.plan(d.steps[1], doc: d, dir: dir) }
            #expect(e != nil, "\(extra)")
        }
        try put(dir, "plan-1.json", plan(task("a", needs: ["b"]), task("b", needs: ["a"])))
        let cycle = refused { () throws(ProtocolError) in try FabExpand.plan(d.steps[1], doc: d, dir: dir) }
        #expect(cycle != nil)
    }

    @Test func expandInvalidoNaoCriaNenhumFilho() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let id = "x" + UUID().uuidString.prefix(8).lowercased()
        let bay = URL(fileURLWithPath: "/tmp/fab-fake-\(id)")
        try FileManager.default.createDirectory(at: bay, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bay) }
        try put(bay, "plan-1.json", plan(task("a"), task("a")))
        let d = doc(planner(), splitter(fail: FabFail(goto: "plan", max: .count(1), then: .stop)),
                    FabStep(id: "end", needs: ["split"], kind: .task(agent: "claude", spec: "end.md", scope: [], check: nil, produces: nil, delegate: nil)))
        await r.runner.start("f", doc: d, cwd: "/p")
        await r.runner.add("f", FabItem(id: id))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .failed, "\(s.items[0])")
        #expect(s.items[0].expanded?["split"] == nil)
        let tasks = await r.host.tasks
        #expect(tasks == ["\(id)/plan", "\(id)/plan"], "\(tasks)")
        let given = await r.host.given
        #expect(given.count == 2 && given[1]?.contains("split") == true && given[1]?.contains("'a'") == true, "\(given)")
        #expect(!FileManager.default.fileExists(atPath: bay.appendingPathComponent(FabItemFile.folder + "/plan-split.a.md").path))
    }

    @Test func expandRodaFilhosAntesDoSeguinte() async throws {
        let r = await Rig(); defer { r.cleanup() }
        let id = "x" + UUID().uuidString.prefix(8).lowercased()
        let bay = URL(fileURLWithPath: "/tmp/fab-fake-\(id)")
        try FileManager.default.createDirectory(at: bay, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bay) }
        try put(bay, "plan-1.json", plan(task("b", needs: ["a"]), task("a")))
        let d = doc(planner(), splitter(),
                    FabStep(id: "end", needs: ["split"], kind: .task(agent: "claude", spec: "end.md", scope: [], check: nil, produces: nil, delegate: nil)))
        await r.runner.start("f", doc: d, cwd: "/p")
        await r.runner.add("f", FabItem(id: id))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .done, "\(s.items[0])")
        let tasks = await r.host.tasks
        #expect(tasks == ["\(id)/plan", "\(id)/split.a", "\(id)/split.b", "\(id)/end"], "\(tasks)")
        #expect(s.items[0].expanded?["split"]?.map(\.id) == ["split.b", "split.a"])
        #expect(FileManager.default.fileExists(atPath: bay.appendingPathComponent(FabItemFile.folder + "/plan-split.a.md").path))
        let effective = FabExpand.doc(d, s.items[0].expanded)
        #expect(effective.steps.first { $0.id == "end" }?.needs == ["split", "split.b", "split.a"])
    }
}
