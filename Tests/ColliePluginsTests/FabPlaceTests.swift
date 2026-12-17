import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins

private actor PlaceFake {
    var calls: [(String, [String: JSONValue])] = []
    var failWith: ProtocolError?

    var failSpawn: ProtocolError?
    var failCreate: ProtocolError?

    func set(failWith: ProtocolError?) { self.failWith = failWith }
    func set(failCreate: ProtocolError?, failSpawn: ProtocolError?) { self.failCreate = failCreate; self.failSpawn = failSpawn }
    func commands() -> [String] { calls.map(\.0) }

    func handle(_ cmd: String, _ a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        calls.append((cmd, a))
        if cmd == "paddock.create" {
            if let failCreate { throw failCreate }
            return .object(["name": a["name"] ?? .null, "path": .string("/r/.collie/paddocks/x")])
        }
        if cmd == "admin.spawn", let failSpawn { throw failSpawn }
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

    @Test func nomeInvalidoERecusadoSemChamarODaemon() async {
        let (m, f) = make()
        for bad in ["", "  ", "Meu Cercado", "a/b", "../x", "ação"] {
            let ok = await m.createPlace(for: "f1", name: bad, repo: "/r")
            #expect(!ok && m.createError != nil, "\(bad)")
        }
        #expect(await f.commands().isEmpty)
        #expect(FabModel.defaultPlaceName(for: "Minha Fábrica!") == "fabrica-minha-fabrica")
    }

    @Test func criacaoOkSelecionaOCercadoENaoLiga() async {
        let (m, f) = make()
        m.setPlaces([FabPlace(paddock: "a", shepherd: "pa")], current: "a")
        let ok = await m.createPlace(for: "f1", name: "fabrica-f1", repo: "/r")
        #expect(ok && m.createError == nil && !m.creating)
        #expect(m.place(for: "f1") == FabPlace(paddock: "fabrica-f1", shepherd: "pastor-fabrica-f1"), "\(String(describing: m.place(for: "f1")))")
        #expect(await f.commands() == ["paddock.create", "admin.spawn"])
        let create = await f.last("paddock.create"), spawn = await f.last("admin.spawn")
        #expect(create == ["name": .string("fabrica-f1"), "repo": .string("/r")], "\(String(describing: create))")
        #expect(spawn?["shepherd"] == .bool(true) && spawn?["paddock"] == .string("fabrica-f1") && spawn?["cwd"] == .string("/r/.collie/paddocks/x"),
                "\(String(describing: spawn))")
        m.setPlaces([FabPlace(paddock: "a", shepherd: "pa")], current: "a")
        #expect(m.place(for: "f1")?.paddock == "fabrica-f1", "o cercado novo sobrevive ao espelho atrasado")
        m.setPlaces([FabPlace(paddock: "a", shepherd: "pa"), FabPlace(paddock: "fabrica-f1", shepherd: "pastor-fabrica-f1")], current: "a")
        #expect(m.places.count == 2)
    }

    @Test func falhaAoCriarMostraErroENadaFicaSelecionado() async {
        let (m, f) = make()
        await f.set(failCreate: ProtocolError(code: .invalidArgs, message: "paddock 'x' already exists"), failSpawn: nil)
        let ok = await m.createPlace(for: "f1", name: "x", repo: "/r")
        #expect(!ok && m.createError == "paddock 'x' already exists" && m.places.isEmpty, "\(String(describing: m.createError))")
        #expect(await f.commands() == ["paddock.create"])
    }

    @Test func falhaDoPastorDizQualCercadoFoiCriado() async {
        let (m, f) = make()
        await f.set(failCreate: nil, failSpawn: ProtocolError(code: .internal, message: "sem pty"))
        let ok = await m.createPlace(for: "f1", name: "x", repo: "/r")
        #expect(!ok && m.places.isEmpty)
        #expect(m.createError?.contains("'x'") == true && m.createError?.contains("sem pty") == true, "\(String(describing: m.createError))")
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
