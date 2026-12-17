import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private let flowText = """
name: Triagem
lanes:
  intake: { steps: [intake] }
  bug: { steps: [fix] }
  feat: { steps: [build] }
steps:
  intake:
    source: { provider: github, query: "label:ready-for-dev", claim: { add: [in-progress], remove: [ready-for-dev] }, accept: { authors: [dono] } }
    triage: { agent: claude, spec: docs/triage.md, may: { labels: [bug, feature], lanes: [bug, feat] } }
  fix:
    needs: [intake]
    agent: claude
    spec: fix.md
  build:
    needs: [intake]
    agent: claude
    spec: build.md
"""

private func source(_ doc: FabDoc) -> FabSourceSpec? {
    for s in doc.steps { if case .source(let src) = s.kind { return src } }
    return nil
}

private func data(_ s: String) -> Data { Data(s.utf8) }

private struct Rig {
    let dir: URL, state: FabState, host: FabFakeHost, runner: FabRunner, source: FabFakeSource
    init() async {
        dir = URL(fileURLWithPath: "/tmp/collie-fabtri-\(UUID().uuidString.prefix(8))")
        state = FabState(dir: dir, now: { Date() })
        await state.load()
        host = FabFakeHost()
        source = FabFakeSource()
        runner = FabRunner(state: state, host: host, clock: ManualClock())
    }
    var feed: FabFeed { FabFeed(source: source, accept: FabAccept(unverified: true)) }
    func settled(_ flow: String, _ ok: (FabRunState) -> Bool) async -> FabRunState {
        while true {
            let v = await state.version(flow)
            if let r = await state.get(flow), ok(r) { return r }
            _ = await state.changed(flow, since: v)
        }
    }
    func cleanup(_ item: String) {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(atPath: "/tmp/fab-fake-\(item)")
    }
}

private func ended(_ r: FabRunState) -> Bool {
    !r.items.isEmpty && r.items.allSatisfy { [.done, .failed, .blocked, .human].contains($0.phase) }
}

@Suite struct FabTriageTests {
    @Test func yamlLeClaimETriage() throws {
        let doc = try FabYAML.parse(flowText)
        let src = try #require(source(doc))
        #expect(src.claimLabels == FabLabelEdit(add: ["in-progress"], remove: ["ready-for-dev"]))
        #expect(src.commands.claim == nil)
        #expect(src.triage == FabTriage(agent: "claude", spec: "docs/triage.md", may: FabMay(labels: ["bug", "feature"], lanes: ["bug", "feat"])))
        #expect(FabValidator.validate(doc).filter { $0.level == .error }.isEmpty)
    }

    @Test func yamlAntigoSemClaimNemTriageFicaIgual() throws {
        let doc = try FabYAML.parse("name: X\nsteps:\n  intake:\n    source: { provider: command, list: ./ls, claim: ./take }\n")
        let src = try #require(source(doc))
        #expect(src.commands.claim == "./take" && src.claimLabels == nil && src.triage == nil)
        #expect(try FabYAML.parse(doc.yaml()) == doc)
    }

    @Test func escritorPreservaClaimETriageEmYamlEJson() throws {
        let doc = try FabYAML.parse(flowText)
        #expect(try FabYAML.parse(doc.yaml()) == doc)
        #expect(try FabYAML.parse(doc.json()) == doc)
    }

    @Test func triageForaDaFonteOuComChaveDesconhecidaEErro() {
        #expect(throws: ProtocolError.self) { try FabYAML.parse("name: X\nsteps:\n  a:\n    agent: c\n    spec: s.md\n    triage: { agent: c }\n") }
        #expect(throws: ProtocolError.self) { try FabYAML.parse("name: X\nsteps:\n  a:\n    source: { provider: github }\n    triage: { agent: c, may: { steps: [x] } }\n") }
        #expect(throws: ProtocolError.self) { try FabYAML.parse("name: X\nsteps:\n  a:\n    source: { provider: github, claim: { add: [x], keep: [y] } }\n") }
    }

    @Test func routeValidoDentroDoMay() {
        let may = FabMay(labels: ["bug", "triaged"], lanes: ["bug", "feat"])
        let v = FabRoute.judge(data(#"{"lane": "bug", "labels": {"add": ["bug"], "remove": ["triaged"]}, "note": "é bug"}"#), may: may)
        #expect(v == .apply(FabRoute(lane: "bug", add: ["bug"], remove: ["triaged"], note: "é bug")))
    }

    @Test func routeForaDoMayERecusado() {
        let may = FabMay(labels: ["bug"], lanes: ["bug", "feat"])
        guard case .refused = FabRoute.judge(data(#"{"lane": "ship"}"#), may: may) else { Issue.record("lane fora do may"); return }
        guard case .refused = FabRoute.judge(data(#"{"lane": "bug", "labels": {"add": ["Bug"]}}"#), may: may) else { Issue.record("label fora do may"); return }
        guard case .refused = FabRoute.judge(data(#"{"lane": "bug", "labels": {"remove": ["bug\u200b"]}}"#), may: may) else { Issue.record("label disfarçado"); return }
        guard case .refused = FabRoute.judge(data(#"{"lane": "bug"}"#), may: FabMay(labels: ["bug"])) else { Issue.record("lane sem may.lanes"); return }
    }

    @Test func routeMalformado() {
        let may = FabMay(labels: ["bug"], lanes: ["bug"])
        for text in ["[]", "nada", #"{"lane": 3}"#, #"{"lane": "bug", "extra": 1}"#, #"{"lane": "bug", "labels": ["bug"]}"#,
                     #"{"lane": "bug", "labels": {"add": [1]}}"#, #"{"lane": "bug", "labels": {"set": []}}"#, #"{"labels": {}}"#,
                     #"{"lane": "bug", "labels": {"add": ["bug"], "remove": ["bug"]}}"#] {
            guard case .malformed = FabRoute.judge(data(text), may: may) else { Issue.record("deveria ser malformado: \(text)"); continue }
        }
    }

    @Test func triagemEntregaAEtapaEOMotorAplicaRotulos() async throws {
        let r = await Rig(); let item = "tri-\(UUID().uuidString.prefix(8))"; defer { r.cleanup(item) }
        await r.host.routing([#"{"lane": "bug", "labels": {"add": ["bug"]}, "note": "parece bug"}"#])
        await r.runner.start("f", doc: try FabYAML.parse(flowText), cwd: "/p", feed: r.feed)
        await r.runner.add("f", FabItem(id: item))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .done)
        #expect(await r.host.tasks == ["\(item)/intake", "\(item)/fix"])
        #expect(await r.source.relabels == ["\(item) +bug -"])
        #expect(s.items[0].note == "parece bug")
        #expect(s.items[0].cursor?.skipped == ["build"])
    }

    @Test func triagemForaDoMayChamaODonoSemAplicar() async throws {
        let r = await Rig(); let item = "tri-\(UUID().uuidString.prefix(8))"; defer { r.cleanup(item) }
        await r.host.routing([#"{"lane": "ship", "labels": {"add": ["bug"]}}"#])
        await r.host.answering([false])
        await r.runner.start("f", doc: try FabYAML.parse(flowText), cwd: "/p", feed: r.feed)
        await r.runner.add("f", FabItem(id: item))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .failed)
        #expect(await r.host.asked == ["intake"])
        #expect(await r.host.summaries.first?.contains("ship") == true)
        #expect(await r.host.tasks == ["\(item)/intake"])
        #expect(await r.source.relabels.isEmpty)
    }

    @Test func routeMalformadoFalhaOPassoSemAplicarEPermitirRodaDeNovo() async throws {
        let r = await Rig(); let item = "tri-\(UUID().uuidString.prefix(8))"; defer { r.cleanup(item) }
        await r.host.routing(["{ quebrado", #"{"lane": "feat"}"#])
        await r.host.answering([true])
        await r.runner.start("f", doc: try FabYAML.parse(flowText), cwd: "/p", feed: r.feed)
        await r.runner.add("f", FabItem(id: item))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .done)
        #expect(await r.host.asked == ["intake"])
        #expect(await r.host.tasks == ["\(item)/intake", "\(item)/intake", "\(item)/build"])
        #expect(await r.source.relabels.isEmpty)
        #expect(s.items[0].events.contains { $0.text == "triage intake malformed" })
    }

    @Test func semRouteJsonEFalhaDoPasso() async throws {
        let r = await Rig(); let item = "tri-\(UUID().uuidString.prefix(8))"; defer { r.cleanup(item) }
        await r.host.answering([false])
        await r.runner.start("f", doc: try FabYAML.parse(flowText), cwd: "/p", feed: r.feed)
        await r.runner.add("f", FabItem(id: item))
        let s = await r.settled("f", ended)
        #expect(s.items[0].phase == .failed)
        #expect(await r.host.tasks == ["\(item)/intake"])
    }
}
