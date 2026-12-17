import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins

private actor PlaceFake {
    var calls: [(String, [String: JSONValue])] = []
    var failWith: ProtocolError?

    func set(failWith: ProtocolError?) { self.failWith = failWith }

    func handle(_ cmd: String, _ a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        calls.append((cmd, a))
        if let failWith, cmd == "fab.start" { throw failWith }
        if cmd == "fab.status" { throw ProtocolError(code: .notFound, message: "não está ligada") }
        return .object([:])
    }

    func last(_ c: String) -> [String: JSONValue]? { calls.last { $0.0 == c }?.1 }
}

@MainActor private func make() -> (FabModel, PlaceFake) {
    let f = PlaceFake()
    return (FabModel(call: { c, a throws(ProtocolError) in try await f.handle(c, a) }), f)
}

private func paddock(_ name: String, root: String = "/r") -> Paddock {
    Paddock(id: UUID(), name: name, repoRoot: root, path: "\(root)/.collie/paddocks/\(name)", branch: "collie/\(name)", baseBranch: "main")
}

private func shepherd(_ name: String, in p: Paddock, bay: UUID? = nil) -> TerminalRecord {
    var t = TerminalRecord(id: UUID(), name: name, preset: .claude, command: nil, cwd: p.path, isShepherd: true, paddockId: p.id)
    t.bayId = bay
    return t
}

@MainActor @Suite(.pt) struct FabPlaceTests {
    @Test func opcoesSoComPastorEWorktreeDoProjeto() {
        let a = paddock("a"), b = paddock("b"), outro = paddock("outro", root: "/x")
        let pasta = Paddock.folder(name: "pasta", path: "/r")
        let semPastor = paddock("vazio")
        let terms = [shepherd("pa", in: a), shepherd("pb", in: b), shepherd("po", in: outro), shepherd("pp", in: pasta),
                     shepherd("baia", in: semPastor, bay: UUID())]
        let options = FabPlace.options(paddocks: [a, b, outro, pasta, semPastor], terminals: terms, projectRoot: "/r/")
        #expect(options == [FabPlace(paddock: "a", shepherd: "pa"), FabPlace(paddock: "b", shepherd: "pb")], "\(options)")
    }

    @Test func padraoEOCercadoAtualEEscolhaVence() {
        let (m, _) = make()
        let places = [FabPlace(paddock: "a", shepherd: "pa"), FabPlace(paddock: "b", shepherd: "pb")]
        m.setPlaces(places, current: "b")
        #expect(m.place(for: "f1") == places[1], "\(String(describing: m.place(for: "f1")))")
        m.choose("a", for: "f1")
        #expect(m.place(for: "f1") == places[0] && m.place(for: "f2") == places[1])
        m.setPlaces([places[1]], current: nil)
        #expect(m.place(for: "f1") == places[1], "escolha que sumiu cai no que existe")
        m.setPlaces([], current: nil)
        #expect(m.place(for: "f1") == nil)
    }

    @Test func ligarEnviaOPastorEscolhido() async {
        let (m, f) = make()
        m.setPlaces([FabPlace(paddock: "a", shepherd: "pa"), FabPlace(paddock: "b", shepherd: "pb")], current: "a")
        m.choose("b", for: "f1")
        await m.startRun("f1", cwd: "/r")
        let args = await f.last("fab.start")
        #expect(args == ["id": .string("f1"), "cwd": .string("/r"), "shepherd": .string("pb")], "\(String(describing: args))")
    }

    @Test func semOpcoesLigaSemShepherd() async {
        let (m, f) = make()
        await m.startRun("f1", cwd: "/r")
        let args = await f.last("fab.start")
        #expect(args == ["id": .string("f1"), "cwd": .string("/r")], "\(String(describing: args))")
    }

    @Test func semPastorViraExplicacaoSemEsconderOErro() async {
        let (m, f) = make()
        await f.set(failWith: ProtocolError(code: .notShepherd, message: "nenhum Pastor deste projeto num cercado"))
        await m.startRun("f1", cwd: "/r")
        #expect(m.needsPlace && m.runError == "nenhum Pastor deste projeto num cercado", "\(String(describing: m.runError))")
        await f.set(failWith: ProtocolError(code: .conflict, message: "já ligada"))
        await m.startRun("f1", cwd: "/r")
        #expect(!m.needsPlace && m.runError == "já ligada")
        await f.set(failWith: nil)
        await m.startRun("f1", cwd: "/r")
        #expect(!m.needsPlace && m.runError == nil)
    }
}
