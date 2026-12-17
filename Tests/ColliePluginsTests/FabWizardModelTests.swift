import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins

private actor Fake {
    var calls: [(String, [String: JSONValue])] = []
    var failDiscover = false
    var failSave = false

    func setFailDiscover() { failDiscover = true }
    func setFailSave() { failSave = true }

    func handle(_ cmd: String, _ a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        calls.append((cmd, a))
        switch cmd {
        case "fab.discover":
            if failDiscover { throw ProtocolError(code: .invalidArgs, message: "servidor fora do ar") }
            return .object(["fields": .array([.string("title"), .string("state")]),
                            "tools": .array([.object(["name": .string("list_issues")]), .object(["name": .string("update_issue")])]),
                            "suggested": .object(["list": .string("list_issues"), "report": .string("update_issue")]),
                            "statuses": .array([.string("Todo"), .string("Doing")])])
        case "fab.save":
            if failSave { throw ProtocolError(code: .invalidArgs, message: "já existe") }
            return .object(["id": a["id"] ?? .null, "issues": .array([])])
        case "herd.list":
            return .array([herd("meu-time"), herd("outro")])
        default:
            return .object([:])
        }
    }

    private func herd(_ id: String) -> JSONValue {
        .object(["id": .string(id), "source": .string("saved"), "name": .string(id), "summary": .string(""),
                 "wantsPaddock": .bool(false), "terminals": .number(1), "panels": .number(0)])
    }

    func last(_ c: String) -> [String: JSONValue]? { calls.last { $0.0 == c }?.1 }
    func count(_ c: String) -> Int { calls.filter { $0.0 == c }.count }
}

@MainActor private func make(existing: [String] = [], doc: FabDoc? = nil) -> (FabWizardModel, Fake) {
    let f = Fake()
    return (FabWizardModel(cwd: "/tmp/proj", existing: existing, doc: doc, call: { c, a throws(ProtocolError) in try await f.handle(c, a) }), f)
}

private func branching() -> FabDoc {
    var d = FabDoc.template("feature")
    if let i = d.steps.firstIndex(where: { $0.id == "decide" }) { d.steps[i].needs.append("plan") }
    return d
}

@MainActor @Suite(.pt) struct FabWizardModelTests {
    @Test func percorreAsQuatroTelas() {
        let (m, _) = make()
        #expect(m.screen == .start && m.canNext)
        m.choose(.bugs)
        m.next()
        #expect(m.screen == .source && m.canNext)
        m.setProvider(.command)
        m.setDiscoverCommand("./tasks.sh discover")
        m.setQuery("label:ready")
        m.setAuthors("maria, joao")
        m.next()
        #expect(m.screen == .stages && m.canNext && m.linear)
        m.next()
        #expect(m.screen == .limits && !m.canNext)
        m.next()
        #expect(m.screen == .limits)
        m.back()
        #expect(m.screen == .stages)
        let s = m.source
        #expect(s.provider == "command" && s.discover == "./tasks.sh discover" && s.query == "label:ready" && s.authors == ["maria", "joao"])
        #expect(m.doc.steps.contains { $0.id == "repro" })
    }

    @Test func proximoBloqueadoSemNome() {
        let (m, _) = make()
        m.setName("   ")
        #expect(!m.canNext)
        m.next()
        #expect(m.screen == .start)
        #expect(!m.canSave)
        m.setName("Minha fábrica")
        #expect(m.canNext)
        m.next()
        #expect(m.screen == .source)
    }

    @Test func proximoBloqueadoSemServidorMcp() {
        let (m, _) = make()
        m.next()
        m.setProvider(.mcp)
        #expect(!m.canNext)
        m.next()
        #expect(m.screen == .source)
        m.setServer("linear")
        #expect(m.canNext)
    }

    @Test func modeloFeaturesGeraDocValido() {
        for t in FabWizardTemplate.allCases {
            let (m, _) = make()
            m.choose(t)
            #expect(!m.hasErrors, "\(t)")
            #expect(m.doc.chain() != nil)
        }
        let (m, _) = make()
        m.choose(.features)
        #expect(m.order == ["intake", "plan", "build", "decide", "review", "ship"])
        #expect(m.stages.map(\.id) == ["dev", "qa"])
        #expect(m.actions(in: "dev").map(\.id) == ["plan", "build", "decide"])
        #expect(m.worstCaseTerminals != nil)
    }

    @Test func nomeDigitadoSobreviveAoModelo() {
        let (m, _) = make()
        m.setName("Entrega do time A")
        m.choose(.bugs)
        #expect(m.name == "Entrega do time A")
        let (n, _) = make()
        n.choose(.bugs)
        #expect(n.name == FabDoc.template("bugs").name)
    }

    @Test func moverAcaoReligaSequencia() {
        let (m, _) = make()
        m.moveAction("build", by: -1)
        #expect(m.error == nil)
        #expect(m.order == ["intake", "build", "plan", "decide", "review", "ship"])
        #expect(m.step("build")?.needs == ["intake"])
        #expect(m.step("plan")?.needs == ["build"])
        #expect(m.step("decide")?.needs == ["plan"])
        #expect(m.actions(in: "dev").map(\.id) == ["build", "plan", "decide"])
    }

    @Test func removerAcaoReligaVizinhos() {
        let (m, _) = make()
        m.removeAction("build")
        #expect(m.order == ["intake", "plan", "decide", "review", "ship"])
        #expect(m.step("decide")?.needs == ["plan"])
    }

    @Test func entregarSempreUltimo() {
        let (m, _) = make()
        let added = m.addAction(.task, in: "qa")
        #expect(added != nil && m.order.last == "ship")
        #expect(m.addAction(.human, in: "qa") != nil && m.order.last == "ship")
        m.moveAction("ship", by: -1)
        #expect(m.error != nil && m.order.last == "ship")
        let before = m.order
        m.moveAction("review", by: 1)
        #expect(m.order.last == "ship" && m.order.count == before.count)
        #expect(m.actions(in: "qa").last?.id == "ship")
    }

    @Test func fonteNaoViraAcao() {
        let (m, _) = make()
        #expect(m.addAction(.source, in: "dev") == nil)
        #expect(!m.actions(in: "intake").contains { $0.id == "intake" })
        #expect(!m.stages.contains { $0.id == "intake" })
    }

    @Test func fluxoComRamificacaoAvisaEOfereceEditor() {
        let (m, _) = make(doc: branching())
        #expect(!m.linear && m.needsEditor)
        m.go(to: .limits)
        #expect(m.screen == .start)
        m.next()
        m.next()
        #expect(m.screen == .stages && !m.canNext)
        m.next()
        #expect(m.screen == .stages)
        _ = m.addAction(.task, in: "dev")
        #expect(m.error == FabEditError.notLinear.message)
    }

    @Test func limitesVaziosViramSemLimiteEAviso() {
        let (m, _) = make()
        for f in [FabWizardBudgetField.attempts, .minutes, .tokens, .daily] { m.setBudget(f, "") }
        #expect(m.doc.budget == FabBudget())
        #expect(!m.hasErrors)
        let text = m.issues.filter { $0.level == .warning }.map(\.message).joined(separator: "\n")
        #expect(text.contains("sem orçamento por item"))
        #expect(text.contains("teto diário"))
        m.setBudget(.attempts, "abc")
        #expect(m.error != nil && m.doc.budget.attempts == nil)
        m.setBudget(.tokens, "3M")
        m.setBudget(.daily, "40M")
        m.setBudget(.attempts, "4")
        #expect(m.budgetValue(.tokens) == "3M" && m.budgetValue(.attempts) == "4" && m.budgetValue(.minutes) == "")
        #expect(!m.issues.contains { $0.message.contains("teto diário") })
        m.setBudget(.tokens, "muito")
        #expect(m.hasErrors)
    }

    @Test func delegacaoSemLimiteTiraOTetoDeTerminais() {
        let (m, _) = make()
        #expect(m.worstCaseTerminals != nil)
        m.set(.workers, "*", of: "plan")
        #expect(m.value(.workers, of: "plan") == "*")
        #expect(m.worstCaseTerminals == nil)
        m.set(.workers, "3", of: "plan")
        m.set(.delegateAgents, "sonnet, haiku", of: "plan")
        #expect(m.value(.workers, of: "plan") == "3" && m.value(.delegateAgents, of: "plan") == "sonnet, haiku")
        m.set(.workers, "", of: "plan")
        #expect(m.value(.workers, of: "plan") == "" && m.value(.delegateAgents, of: "plan") == "")
    }

    @Test func camposPorTipoERejeitaInvalido() {
        let (m, _) = make()
        m.set(.max, "", of: "build")
        #expect(m.value(.max, of: "build") == "")
        m.set(.max, "4", of: "build")
        #expect(m.value(.max, of: "build") == "4" && m.error == nil)
        m.set(.max, "muitos", of: "build")
        #expect(m.value(.max, of: "build") == "4" && m.error != nil)
        m.set(.rounds, "0", of: "review")
        #expect(m.value(.rounds, of: "review") == "3" && m.error != nil)
        m.set(.persona, "simplicity", of: "review")
        m.set(.criterion, "", of: "decide")
        m.set(.check, "scripts/check.sh", of: "decide")
        #expect(m.value(.persona, of: "review") == "simplicity" && m.value(.criterion, of: "decide") == "" && m.value(.check, of: "decide") == "scripts/check.sh")
        m.set(.scope, "services/**, docs/**", of: "plan")
        #expect(m.value(.scope, of: "plan") == "services/**, docs/**")
        m.set(.agent, "claude", of: "decide")
        #expect(m.value(.agent, of: "decide") == "")
    }

    @Test func seNaoPassaVoltaParaUmaAcaoAnterior() {
        let (m, _) = make()
        #expect(m.failTargets(for: "decide") == ["plan", "build"])
        #expect(m.failGoto(of: "decide") == "plan" && m.failMax(of: "decide") == "3")
        m.setFailGoto("build", of: "decide")
        #expect(m.failGoto(of: "decide") == "build" && m.failMax(of: "decide") == "3")
        m.setFailMax("", of: "decide")
        #expect(m.failMax(of: "decide") == "")
        m.setFailThen(.defer, of: "decide")
        #expect(m.failThen(of: "decide") == .defer)
        m.setFailGoto(nil, of: "decide")
        #expect(m.failGoto(of: "decide") == nil)
        m.setFailGoto("plan", of: "decide")
        #expect(m.failMax(of: "decide") == "3")
    }

    @Test func etapasAdicionaRenomeiaMoveERemove() {
        let (m, _) = make()
        m.addStage()
        #expect(m.stages.map(\.id) == ["dev", "qa", "etapa1"])
        m.addStage()
        #expect(m.stages.last?.id == "etapa2")
        m.renameStage("etapa1", to: "Ruim Nome")
        #expect(m.error != nil)
        m.renameStage("etapa1", to: "deploy")
        #expect(m.stages.map(\.id) == ["dev", "qa", "deploy", "etapa2"])
        _ = m.addAction(.human, in: "deploy")
        #expect(m.actions(in: "deploy").map(\.id) == ["approve", "ship"])
        m.moveStage("deploy", by: -1)
        #expect(m.stages.map(\.id) == ["dev", "deploy", "qa", "etapa2"])
        #expect(m.order.last == "ship")
        m.removeStage("deploy")
        #expect(!m.stages.contains { $0.id == "deploy" } && !m.order.contains("approve"))
        m.setLane(.wip, "0", of: "dev")
        #expect(m.laneValue(.wip, of: "dev") == "1" && m.error != nil)
        m.setLane(.wip, "3", of: "dev")
        m.setLane(.herd, "backend", of: "dev")
        m.setLane(.enter, "", of: "dev")
        #expect(m.laneValue(.wip, of: "dev") == "3" && m.laneValue(.herd, of: "dev") == "backend" && m.laneValue(.enter, of: "dev") == "")
    }

    @Test func criarTimeSelecionaOTime() async {
        let (m, _) = make()
        let herds = HerdsModel(call: { c, a throws(ProtocolError) in try await Fake().handle(c, a) }, nodeName: { _ in nil })
        await m.selectCreatedHerd(named: "Meu Time", in: "dev", herds: herds)
        #expect(m.laneValue(.herd, of: "dev") == "meu-time")
        #expect(m.herdChoices == ["meu-time", "outro"])
        #expect(m.error == nil)
        await m.selectCreatedHerd(named: "Inexistente", in: "qa", herds: herds)
        #expect(m.error != nil && m.laneValue(.herd, of: "qa") == "")
    }

    @Test func descobrirMostraFerramentasEStatus() async {
        let (m, f) = make()
        m.setProvider(.mcp)
        m.setServer("linear")
        await m.discover()
        #expect(m.discovery?.tools == ["list_issues", "update_issue"])
        #expect(m.discovery?.fields == ["title", "state"] && m.discovery?.suggested["list"] == "list_issues")
        #expect(m.statusSuggestions == ["Todo", "Doing"])
        let args = await f.last("fab.discover")
        #expect(args?["provider"] == .string("mcp") && args?["server"] == .string("linear") && args?["cwd"] == .string("/tmp/proj"))
        #expect(!m.discovering && m.error == nil)
        m.setProvider(.github)
        #expect(m.discovery == nil && m.statusSuggestions.isEmpty)
    }

    @Test func descobrirComErroDoDaemon() async {
        let (m, f) = make()
        await f.setFailDiscover()
        m.setProvider(.command)
        await m.discover()
        #expect(m.discovery == nil && m.error == "servidor fora do ar" && !m.discovering)
    }

    @Test func salvarGravaOYamlDoDoc() async {
        let (m, f) = make()
        m.setName("Fábrica de teste")
        await m.saveAndOpen()
        let args = await f.last("fab.save")
        #expect(m.savedId == "fabrica-de-teste" && m.error == nil && !m.saving)
        #expect(args?["id"] == .string("fabrica-de-teste") && args?["cwd"] == .string("/tmp/proj") && args?["replace"] == .bool(false))
        guard case .string(let text)? = args?["text"] else { Issue.record("sem texto"); return }
        #expect(text == m.doc.yaml())
    }

    @Test func salvarEvitaIdExistenteENaoGravaComErro() async {
        let (m, _) = make(existing: ["fabrica-de-teste"])
        m.setName("Fábrica de teste")
        await m.saveAndOpen()
        #expect(m.savedId == "fabrica-de-teste-2")

        let (n, g) = make()
        n.setBudget(.tokens, "muito")
        await n.saveAndOpen()
        let saves = await g.count("fab.save")
        #expect(saves == 0 && n.savedId == nil)
    }

    @Test func frasesDoFluxoEAcoesPermitidas() {
        let (m, _) = make()
        #expect(m.sentence(of: "decide") == "confere: critério em texto")
        #expect(m.sentence(of: "build") == "divide plan.json em até 6 subtarefas")
        #expect(m.sentence(of: "ship") == "entrega na base (merge)")
        #expect(m.sentence(of: "plan").hasPrefix("shepherd faz: "))
        #expect(m.backEdge(of: "decide") == "↩ plan (3x)")
        #expect(m.backEdge(of: "plan") == nil)
        #expect(!m.canAdd(.land) && m.canAdd(.task) && m.canAdd(.human) && !m.canAdd(.source))
        m.set(.spec, "a\u{1b}[31m\nb", of: "plan")
        #expect(!m.sentence(of: "plan").unicodeScalars.contains { $0.value < 32 })
    }

    @Test func salvarMostraErroDoDaemon() async {
        let (m, f) = make()
        await f.setFailSave()
        await m.saveAndOpen()
        #expect(m.savedId == nil && m.error == "já existe" && !m.saving)
    }

    @Test func assistenteEscolheEntregaPorPR() {
        let (m, _) = make()
        #expect(m.landMode(of: "ship") == .merge, "\(String(describing: m.landMode(of: "ship")))")
        m.setLandMode(.pr, of: "ship")
        #expect(m.landMode(of: "ship") == .pr && m.error == nil, "\(m.error ?? "")")
        #expect(m.sentence(of: "ship") == "abre uma PR para a base (sem merge)", "\(m.sentence(of: "ship"))")
        #expect(m.doc.yaml().contains("mode: pr"), "\(m.doc.yaml())")
        m.setLandMode(.pr, of: "decide")
        #expect(m.error != nil, "\(m.error ?? "")")
    }
}
