import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins

private actor Fake {
    var calls: [(String, [String: JSONValue])] = []
    var failWith: String?
    func fail(_ message: String?) { failWith = message }
    func handle(_ cmd: String, _ a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        calls.append((cmd, a))
        if let m = failWith { throw ProtocolError(code: .invalidArgs, message: m) }
        return .object(["id": a["id"] ?? .null, "issues": .array([])])
    }
    func count(_ c: String) -> Int { calls.filter { $0.0 == c }.count }
    func last(_ c: String) -> [String: JSONValue]? { calls.last { $0.0 == c }?.1 }
}

@MainActor private func make(original: String = "name: x\n", doc: FabDoc = FabDoc.template("Features")) -> (FabEditorModel, Fake) {
    let f = Fake()
    let m = FabEditorModel(id: "feature", doc: doc, original: original, cwd: "/tmp/repo", call: { c, a throws(ProtocolError) in try await f.handle(c, a) })
    return (m, f)
}

private func renamed(_ name: String) -> (FabDoc) throws -> FabDoc {
    { d in
        var n = d
        n.name = name
        return n
    }
}

@MainActor @Suite(.pt) struct FabEditorModelTests {
    @Test func desfazerERefazer() throws {
        let (m, _) = make()
        let start = m.doc
        #expect(!m.canUndo && !m.canRedo)
        m.apply { try $0.addStep(kind: .task, after: "plan", in: "dev") }
        let edited = m.doc
        #expect(edited != start && m.canUndo && !m.canRedo && m.isDirty)
        m.undo()
        #expect(m.doc == start && !m.canUndo && m.canRedo && !m.isDirty)
        m.redo()
        #expect(m.doc == edited && m.canUndo && !m.canRedo)
    }

    @Test func desfazerLimitadoACem() {
        let (m, _) = make()
        for i in 0..<150 { m.apply(renamed("n\(i)")) }
        var undone = 0
        while m.canUndo {
            m.undo()
            undone += 1
        }
        #expect(undone == 100 && m.doc.name == "n49")
    }

    @Test func novaEdicaoLimpaORefazer() {
        let (m, _) = make()
        m.apply(renamed("a"))
        m.apply(renamed("b"))
        m.undo()
        #expect(m.canRedo)
        m.apply(renamed("c"))
        #expect(!m.canRedo && m.doc.name == "c")
        m.undo()
        #expect(m.doc.name == "a")
    }

    @Test func edicaoIgualNaoEmpilha() {
        let (m, _) = make()
        m.apply { $0 }
        #expect(!m.canUndo && !m.isDirty)
    }

    @Test func edicaoInvalidaVaiParaErrorSemMexerNoDoc() {
        let (m, _) = make()
        let start = m.doc
        m.apply { try $0.removeStep("nao-existe") }
        #expect(m.doc == start && !m.canUndo && m.error != nil)
        m.apply(renamed("ok"))
        #expect(m.error == nil)
    }

    @Test func issuesAcompanham() {
        let (m, _) = make()
        #expect(!m.issues.contains { $0.level == .error } && !m.hasErrors)
        m.apply { d in
            var n = d
            n.steps[1].needs = ["nao-existe"]
            return n
        }
        #expect(m.hasErrors && m.issues == FabValidator.validate(m.doc))
        m.undo()
        #expect(!m.hasErrors && m.issues == FabValidator.validate(m.doc))
    }

    @Test func campoDoPassoEditaPeloTipo() {
        let (m, _) = make()
        m.set(.agent, of: "plan", to: " reviewer ")
        m.set(.max, of: "build", to: "4")
        m.set(.rounds, of: "review", to: "abc")
        m.set(.query, of: "plan", to: "ignorado")
        guard case .task(let agent, _, _, _, _, _)? = m.doc.steps.first(where: { $0.id == "plan" })?.kind,
              case .expand(_, _, let max, _)? = m.doc.steps.first(where: { $0.id == "build" })?.kind,
              case .review(_, let rounds, _)? = m.doc.steps.first(where: { $0.id == "review" })?.kind
        else { Issue.record("tipos mudaram"); return }
        #expect(agent == "reviewer" && max == .count(4) && rounds == 3)
        m.set(.max, of: "build", to: "")
        guard case .expand(_, _, let none, _)? = m.doc.steps.first(where: { $0.id == "build" })?.kind else { return }
        #expect(none == .unlimited)
    }

    @Test func ancestraisEmOrdem() {
        let (m, _) = make()
        #expect(m.ancestors(of: "build") == ["plan", "intake"])
        #expect(m.ancestors(of: "intake").isEmpty)
    }

    @Test func salvarPedeConfirmacaoComComentario() async {
        let (m, f) = make(original: "# nota do dono\nname: x\n")
        #expect(m.needsCommentConfirmation)
        let refused = await m.save(replace: true)
        #expect(!refused)
        #expect(await f.count("fab.save") == 0)
        m.confirmComments()
        #expect(!m.needsCommentConfirmation)
        let saved = await m.save(replace: true)
        #expect(saved)
        let sent = await f.last("fab.save")
        #expect(sent?["id"] == .string("feature") && sent?["cwd"] == .string("/tmp/repo") && sent?["replace"] == .bool(true))
        #expect(sent?["text"] == .string(m.doc.yaml()))
        #expect(!m.isDirty)
    }

    @Test func salvarSemComentarioGravaDireto() async {
        let (m, f) = make()
        #expect(!m.needsCommentConfirmation)
        m.apply(renamed("Outro nome"))
        let saved = await m.save(replace: true)
        #expect(saved && !m.isDirty)
        #expect(await f.count("fab.save") == 1)
    }

    @Test func salvarNaoGravaDocComErro() async {
        let (m, f) = make()
        m.apply { d in
            var n = d
            n.steps[1].needs = ["nao-existe"]
            return n
        }
        let saved = await m.save(replace: true)
        #expect(!saved && m.error != nil && m.isDirty)
        #expect(await f.count("fab.save") == 0)
    }

    @Test func erroDoDaemonNoSave() async {
        let (m, f) = make()
        await f.fail("sem permissão")
        m.apply(renamed("Outro"))
        let saved = await m.save(replace: true)
        #expect(!saved && m.error == "sem permissão" && m.isDirty && !m.saving)
        await f.fail(nil)
        let again = await m.save(replace: true)
        #expect(again && m.error == nil && !m.isDirty)
    }

    @Test func seletorDeEntregaMudaOModoComDesfazer() {
        let (m, _) = make()
        let ship = m.doc.steps.first { $0.id == "ship" }
        #expect(ship.flatMap(FabEditorModel.landMode(of:)) == .merge, "\(String(describing: ship?.kind))")
        m.setLandMode(.pr, of: "ship")
        let now = m.doc.steps.first { $0.id == "ship" }?.kind
        #expect(now == .land(.pr) && m.isDirty && m.canUndo, "\(String(describing: now))")
        m.undo()
        let undone = m.doc.steps.first { $0.id == "ship" }?.kind
        #expect(undone == .land(.merge), "\(String(describing: undone))")
        m.setLandMode(.pr, of: "decide")
        #expect(m.error != nil && m.doc.steps.first { $0.id == "decide" }?.kind != .land(.pr), "\(m.error ?? "")")
        #expect(FabLandMode.merge.label == "Mesclar" && FabLandMode.pr.label == "Abrir PR", "\(FabLandMode.pr.label)")
    }
}
