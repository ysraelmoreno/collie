import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins

private func task(_ id: String, _ needs: [String] = []) -> FabStep {
    FabStep(id: id, needs: needs, kind: .task(agent: "a", spec: "s.md", scope: [], check: nil, produces: nil, delegate: nil))
}

private func place(_ places: [FabGraphLayout.Place], _ id: String) -> FabGraphLayout.Place? { places.first { $0.id == id } }

@Suite(.pt) struct FabGraphLayoutTests {
    @Test func colunaPorProfundidade() {
        let doc = FabDoc(name: "d", steps: [task("a"), task("b", ["a"]), task("c", ["a"]), task("d", ["b", "c"]), task("e", ["a", "d"])])
        let p = FabGraphLayout.places(doc)
        #expect(["a", "b", "c", "d", "e"].map { place(p, $0)?.column } == [0, 1, 1, 2, 3])
    }

    @Test func etapasNaOrdemDoDocumento() {
        let doc = FabDoc(name: "d",
                         lanes: [FabLane(id: "qa", steps: ["c", "a"]), FabLane(id: "dev", steps: ["b"])],
                         steps: [task("a"), task("b", ["a"]), task("c", ["b"]), task("solto", ["a"])])
        let p = FabGraphLayout.places(doc)
        #expect(p.map(\.id) == ["a", "c", "b", "solto"])
        #expect(p.map(\.lane) == ["qa", "qa", "dev", nil])
        #expect(p.map(\.row) == [0, 1, 0, 0])
    }

    @Test func semEtapasUmaLinhaPorNo() {
        let doc = FabDoc(name: "d", steps: [task("a"), task("b", ["a"]), task("c")])
        let p = FabGraphLayout.places(doc)
        #expect(p.map(\.row) == [0, 1, 2] && p.allSatisfy { $0.lane == nil })
    }

    @Test func exemploSeisColunas() {
        let source = FabStep(id: "intake", kind: .source(FabSourceSpec(provider: "github", server: nil, discover: nil, query: "label:ready", authors: ["x"], unverified: false)))
        let expand = FabStep(id: "build", needs: ["plan"], kind: .expand(from: "plan.json", agent: "backend", max: .count(6), delegate: nil))
        let doc = FabDoc(name: "Feature",
                         lanes: [FabLane(id: "intake", steps: ["intake"]), FabLane(id: "dev", steps: ["plan", "build", "decide"]),
                                 FabLane(id: "qa", steps: ["review", "ship"])],
                         steps: [source, task("plan", ["intake"]), expand,
                                 FabStep(id: "decide", needs: ["build"], kind: .decide(check: "c.sh", criterion: "ok", judge: nil)),
                                 FabStep(id: "review", needs: ["decide"], kind: .review(persona: "security", rounds: 3, until: "no-major")),
                                 FabStep(id: "ship", needs: ["review"], kind: .land(.merge))])
        let p = FabGraphLayout.places(doc)
        #expect(["intake", "plan", "build", "decide", "review", "ship"].map { place(p, $0)?.column } == [0, 1, 2, 3, 4, 5])
        #expect(Set(p.compactMap(\.lane)) == ["intake", "dev", "qa"])
    }

    @Test func cicloEReferenciaInexistenteNaoTravam() {
        let doc = FabDoc(name: "d", steps: [task("a", ["b"]), task("b", ["a"]), task("c", ["fantasma"])])
        let p = FabGraphLayout.places(doc)
        #expect(p.count == 3 && place(p, "c")?.column == 0)
    }

    @Test func faceDosNos() {
        let judge = FabStep(id: "d", kind: .decide(check: "c.sh", criterion: "texto", judge: nil))
        let f = FabGraphLayout.face(judge)
        #expect(f.label == "Conferir" && f.tags.map(\.text) == ["check", "juiz"])
        let land = FabStep(id: "ship", kind: .land(.merge))
        let only = FabIssue(level: .warning, step: "ship", message: "ship: land decidido só por juiz (⚖)")
        #expect(FabGraphLayout.face(land).tags.isEmpty)
        #expect(FabGraphLayout.face(land, issues: [only]).tags.map(\.text) == ["só juiz"])
        let hostile = FabStep(id: "t", kind: .task(agent: String(repeating: "a", count: 500), spec: "x\n\u{1b}[31m", scope: [], check: nil, produces: nil, delegate: FabDelegate(workers: .unlimited)))
        let h = FabGraphLayout.face(hostile)
        #expect(h.summary.count <= 125 && !h.summary.contains("\n") && h.tags.map(\.text) == ["delega ∞"])
        #expect(FabGraphLayout.face(FabStep(id: "h", kind: .human)).label == "Sua aprovação")
    }

    @Test func planoCobreTodosOsNosEAsBandas() {
        let doc = FabDoc.template("Features")
        let plan = FabGraphLayout.plan(doc)
        #expect(plan.order == doc.steps.map(\.id) && plan.rects.count == doc.steps.count)
        #expect(plan.bands.compactMap(\.lane) == doc.lanes.map(\.id))
        #expect(plan.rects.values.allSatisfy { $0.maxX <= plan.size.width && $0.maxY <= plan.size.height })
    }

    @Test func hitAcertaONoMaisAlto() {
        let doc = FabDoc.template("Features")
        var plan = FabGraphLayout.plan(doc)
        let first = plan.rects["plan"]!
        let center = CGPoint(x: first.midX, y: first.midY)
        #expect(plan.hit(point: center) == "plan")
        #expect(plan.hit(point: CGPoint(x: -5, y: -5)) == nil)
        plan.rects["build"] = first
        #expect(plan.hit(point: center) == "build")
    }

    @Test func portaDeSaidaEntrada() {
        let doc = FabDoc.template("Features")
        let plan = FabGraphLayout.plan(doc)
        let r = plan.rects["plan"]!
        let out = plan.port(of: "plan", side: .output)!
        let into = plan.port(of: "plan", side: .input)!
        #expect(out == CGPoint(x: r.maxX, y: r.midY) && into == CGPoint(x: r.minX, y: r.midY))
        #expect(plan.port(of: "fantasma", side: .output) == nil)
        #expect(plan.portHit(point: CGPoint(x: out.x + 3, y: out.y - 2)) == FabGraphLayout.PortHit(id: "plan", side: .output))
        #expect(plan.portHit(point: CGPoint(x: into.x - 3, y: into.y + 2)) == FabGraphLayout.PortHit(id: "plan", side: .input))
        #expect(plan.portHit(point: CGPoint(x: r.midX, y: r.midY)) == nil)
    }

    @MainActor @Test func soltarEmOutraEtapaMudaEtapa() {
        let doc = FabDoc.template("Features")
        let model = FabEditorModel(id: "f", doc: doc, original: "", cwd: "/tmp",
                                   call: { _, _ throws(ProtocolError) in .null })
        let plan = FabGraphLayout.plan(doc)
        let from = plan.rects["plan"]!, target = plan.rects["review"]!
        #expect(plan.lane(at: CGPoint(x: from.midX, y: from.midY)) == "dev")
        let drop = CGPoint(x: from.midX + 10, y: from.midY + (target.midY - from.midY))
        let lane = plan.lane(at: drop)
        #expect(lane == "qa")
        model.move(step: "plan", toLane: lane ?? "")
        #expect(model.laneId(of: "plan") == "qa" && model.doc.lanes.filter { $0.steps.contains("plan") }.count == 1)
        model.undo()
        #expect(model.laneId(of: "plan") == "dev")
        model.move(step: "plan", toLane: "dev")
        #expect(!model.canUndo)
    }

    @Test func foraDasBandasNaoTemEtapa() {
        let plan = FabGraphLayout.plan(FabDoc.template("Features"))
        #expect(plan.lane(at: CGPoint(x: -20, y: -20)) == nil)
    }
}
