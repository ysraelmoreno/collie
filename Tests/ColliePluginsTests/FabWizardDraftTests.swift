import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins

private actor Daemon {
    var reply: JSONValue = .object([:])
    var fail: String?
    var calls: [(String, [String: JSONValue])] = []
    var discover: JSONValue = .object([:])

    func set(reply: JSONValue) { self.reply = reply }
    func set(fail: String?) { self.fail = fail }
    func set(discover: JSONValue) { self.discover = discover }

    func handle(_ cmd: String, _ a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        calls.append((cmd, a))
        switch cmd {
        case "fab.draft":
            if let fail { throw ProtocolError(code: .invalidArgs, message: fail) }
            return reply
        case "fab.discover": return discover
        case "fab.draft.spec":
            if let fail { throw ProtocolError(code: .invalidArgs, message: fail) }
            return .object(["path": a["path"] ?? .null, "written": .bool(true)])
        case "fab.labels.create":
            if let fail { throw ProtocolError(code: .invalidArgs, message: fail) }
            return .object(["created": a["labels"] ?? .array([])])
        default: return .object([:])
        }
    }
    func last(_ c: String) -> [String: JSONValue]? { calls.last { $0.0 == c }?.1 }
    func count(_ c: String) -> Int { calls.filter { $0.0 == c }.count }
}

@MainActor private func make() -> (FabWizardModel, Daemon) {
    let d = Daemon()
    return (FabWizardModel(cwd: "/tmp/proj", call: { c, a throws(ProtocolError) in try await d.handle(c, a) }), d)
}

private func answer(_ doc: FabDoc, summary: String = "feito", missing: [String: [String]] = [:]) throws -> JSONValue {
    let raw = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(doc))
    return .object(["text": .string(doc.yaml()), "doc": raw, "issues": .array([]), "summary": .string(summary),
                    "missing": .object(missing.mapValues { .array($0.map(JSONValue.string)) })])
}

@MainActor @Suite(.pt) struct FabWizardDraftTests {
    @Test func descreverAdotaRascunho() async throws {
        let (m, d) = make()
        var drafted = FabDoc.template("features")
        drafted.name = "Do pedido"
        drafted.lanes[0].herd = "ghost"
        await d.set(reply: try answer(drafted, missing: ["herds": ["ghost"]]))
        let before = m.revision
        await m.describe("  issues com ready-for-dev  ")
        #expect(m.doc.name == "Do pedido" && m.revision == before + 1 && m.screen == .start)
        #expect(m.turns.count == 1 && m.turns[0].reply == "feito" && m.turns[0].mine == "issues com ready-for-dev" && !m.turns[0].question)
        #expect(m.missing.herds == ["ghost"] && m.pending == nil && !m.drafting && m.error == nil)
        #expect(m.herdChoices.contains("ghost"))
    }

    @Test func remocaoEsperaConfirmacao() async throws {
        let (m, d) = make()
        var drafted = m.doc
        let gone = drafted.steps.removeLast().id
        await d.set(reply: try answer(drafted))
        let old = m.doc
        await m.describe("tire a última etapa")
        #expect(m.doc == old && m.pending?.removed == [gone])
        m.adoptPending()
        #expect(m.doc == drafted && m.pending == nil)
        await d.set(reply: try answer(old))
        await m.describe("volte")
        #expect(m.pending == nil && m.doc == old, "só acrescenta \(gone): adotado direto")
        #expect(m.turns.last?.diff?.added == [gone])
    }

    @Test func recusarMantemOAtual() async throws {
        let (m, d) = make()
        var drafted = m.doc
        _ = drafted.steps.removeLast()
        await d.set(reply: try answer(drafted))
        let old = m.doc
        await m.describe("tire")
        m.declinePending()
        #expect(m.doc == old && m.pending == nil)
        m.adoptPending()
        #expect(m.doc == old)
    }

    @Test func pergunta() async throws {
        let (m, d) = make()
        await d.set(reply: .object(["summary": .string(""), "question": .string("Qual repo?"),
                                    "missing": .object([:])]))
        let old = m.doc, rev = m.revision
        await m.describe("faça uma fábrica")
        #expect(m.turns.count == 1 && m.turns[0].question && m.turns[0].reply == "Qual repo?")
        #expect(m.doc == old && m.revision == rev)
    }

    @Test func enviaDocAtualEditado() async throws {
        let (m, d) = make()
        let step = try #require(m.doc.steps.first { if case .task = $0.kind { true } else { false } })
        m.set(.agent, "alterado-a-mao", of: step.id)
        let edited = m.doc.yaml()
        await d.set(reply: try answer(m.doc))
        await m.describe("agora com revisão")
        let sent = await d.last("fab.draft")
        #expect(sent?["current"] == .string(edited) && sent?["request"] == .string("agora com revisão"))
        #expect(sent?["cwd"] == .string("/tmp/proj"))
    }

    @Test func modeloIntactoNaoMandaAtual() async throws {
        let (m, d) = make()
        await d.set(reply: try answer(m.doc))
        await m.describe("do zero")
        #expect(await d.last("fab.draft")?["current"] == nil)
    }

    @Test func labelsDaDescoberta() async throws {
        let (m, d) = make()
        await d.set(discover: .object(["fields": .array([]), "tools": .array([]), "statuses": .array([]),
                                       "labels": .array([.string("bug"), .string("ready")])]))
        m.next()
        await m.discover()
        await d.set(reply: try answer(m.doc))
        await m.describe("x")
        #expect(await d.last("fab.draft")?["labels"] == .array([.string("bug"), .string("ready")]))
    }

    @Test func erroViraErroSemMudarODoc() async throws {
        let (m, d) = make()
        await d.set(fail: "sem rede")
        let old = m.doc
        await m.describe("x")
        #expect(m.error == "sem rede" && !m.drafting && m.doc == old && m.turns.isEmpty)
    }

    @Test func pedidoVazioNaoChama() async {
        let (m, d) = make()
        await m.describe("   ")
        #expect(await d.count("fab.draft") == 0 && m.turns.isEmpty)
    }

    @Test func especFaltandoViraRascunho() async throws {
        let (m, d) = make()
        var drafted = m.doc
        let i = try #require(drafted.steps.firstIndex { if case .task = $0.kind { true } else { false } })
        if case .task(let agent, _, let scope, let check, let produces, let delegate) = drafted.steps[i].kind {
            drafted.steps[i].kind = .task(agent: agent, spec: "docs/x/nova.md", scope: scope, check: check, produces: produces, delegate: delegate)
        }
        let id = drafted.steps[i].id
        await d.set(reply: try answer(drafted, missing: ["specs": ["docs/x/nova.md"]]))
        await m.describe("crie a spec")
        #expect(m.missing.specs == ["docs/x/nova.md"])
        await m.createSpec("docs/x/nova.md")
        let sent = await d.last("fab.draft.spec")
        #expect(sent?["path"] == .string("docs/x/nova.md") && sent?["step"] == .string(id) && sent?["request"] == .string("crie a spec"))
        #expect(m.missing.specs.isEmpty && m.notice?.contains("commit") == true && m.error == nil && m.creating.isEmpty)
    }

    @Test func rotulosFaltandoSoNoGithub() async throws {
        let (m, d) = make()
        await d.set(reply: try answer(m.doc, missing: ["labels": ["zzz", "yyy"]]))
        await m.describe("x")
        await m.createLabels(m.missing.labels)
        let sent = await d.last("fab.labels.create")
        #expect(sent?["provider"] == .string("github") && sent?["labels"] == .array([.string("zzz"), .string("yyy")]))
        #expect(m.missing.labels.isEmpty && m.error == nil)
        m.setProvider(.folder)
        let calls = await d.count("fab.labels.create")
        await m.createLabels(["outro"])
        #expect(await d.count("fab.labels.create") == calls, "fonte que não é github não chama")
    }

    @Test func falhaAoCriarMantemAFalta() async throws {
        let (m, d) = make()
        await d.set(reply: try answer(m.doc, missing: ["labels": ["zzz"]]))
        await m.describe("x")
        await d.set(fail: "gh sem login")
        await m.createLabels(["zzz"])
        #expect(m.missing.labels == ["zzz"] && m.error == "gh sem login")
    }

    @Test func cancelarSoQuandoRascunhando() async {
        let (m, d) = make()
        await m.cancelDraft()
        #expect(await d.count("fab.draft.cancel") == 0)
    }
}
