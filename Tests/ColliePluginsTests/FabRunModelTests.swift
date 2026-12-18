import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins

private actor RunFake {
    var calls: [(String, [String: JSONValue])] = []
    var status: JSONValue?
    var failWith: ProtocolError?

    func set(status: JSONValue?, failWith: ProtocolError? = nil) { self.status = status; self.failWith = failWith }

    func handle(_ cmd: String, _ a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        calls.append((cmd, a))
        if let failWith { throw failWith }
        if cmd == "fab.status" {
            guard let status else { throw ProtocolError(code: .notFound, message: "não está ligada") }
            return status
        }
        return .object([:])
    }

    func commands() -> [String] { calls.map(\.0) }
    func last(_ c: String) -> [String: JSONValue]? { calls.last { $0.0 == c }?.1 }
}

@MainActor private func make() -> (FabModel, RunFake) {
    let f = RunFake()
    return (FabModel(call: { c, a throws(ProtocolError) in try await f.handle(c, a) }), f)
}

private func statusJSON(mode: String = "running", extra: [String: JSONValue] = [:]) -> JSONValue {
    var o: [String: JSONValue] = [
        "id": .string("f1"), "status": .string(mode), "awaitingCard": .bool(false),
        "items": .array([
            .object(["id": .string("i1"), "step": .string("dev"), "phase": .string("running"), "note": .string("codando"),
                     "log": .array([.string("a"), .string("b")])]),
            .object(["id": .string("i2"), "step": .string("dev"), "phase": .string("failed")]),
            .object(["id": .string("i3"), "step": .string("qa"), "phase": .string("estranha")])
        ])
    ]
    for (k, v) in extra { o[k] = v }
    return .object(o)
}

@MainActor @Suite(.pt) struct FabRunModelTests {
    @Test func statusAgrupaPorEtapaEFase() async {
        let (m, f) = make()
        await f.set(status: statusJSON(extra: ["sourceError": .string("sem rede"), "daily": .number(3)]))
        await m.refreshRun("f1", cwd: "/tmp/repo")
        let run = m.run
        #expect(run?.mode == .running && run?.sourceError == "sem rede" && run?.daily == 3, "\(String(describing: run))")
        #expect(run?.byStep.map(\.step) == ["dev", "qa"])
        #expect(run?.byStep.first?.items.map(\.phase) == [.running, .failed])
        #expect(run?.items.last?.phase == .waiting)
        #expect(run?.items.first?.log == ["a", "b"] && run?.items.first?.note == "codando")
        let args = await f.last("fab.status")
        #expect(args == ["id": .string("f1"), "cwd": .string("/tmp/repo")])
        #expect(m.runError == nil)
    }

    @Test func contagemDiariaComoMapa() async {
        let (m, f) = make()
        await f.set(status: statusJSON(extra: ["daily": .object(["2026-12-17": .number(2), "2026-12-16": .number(5)])]))
        await m.refreshRun("f1", cwd: "/tmp/repo")
        #expect(m.run?.daily == 7)
    }

    @Test func naoLigadaZeraOEstado() async {
        let (m, f) = make()
        await f.set(status: statusJSON())
        await m.refreshRun("f1", cwd: "/tmp/repo")
        #expect(m.run != nil)
        await f.set(status: nil)
        await m.refreshRun("f1", cwd: "/tmp/repo")
        #expect(m.run == nil && m.runError == nil)
    }

    @Test func erroDoDaemonVaiParaRunError() async {
        let (m, f) = make()
        await f.set(status: nil, failWith: ProtocolError(code: .invalidArgs, message: "sem acesso"))
        await m.refreshRun("f1", cwd: "/tmp/repo")
        #expect(m.runError == "sem acesso" && m.run == nil)
    }

    @Test func ligarChamaStartEAtualiza() async {
        let (m, f) = make()
        await f.set(status: statusJSON(mode: "awaitingAllow"))
        await m.startRun("f1", cwd: "/tmp/repo")
        let cmds = await f.commands()
        #expect(cmds == ["fab.start", "fab.status"], "\(cmds)")
        let args = await f.last("fab.start")
        #expect(args == ["id": .string("f1"), "cwd": .string("/tmp/repo")])
        #expect(m.run?.mode == .awaitingAllow && !m.runBusy)
    }

    @Test func pausarRetomarPararChamamOsComandos() async {
        let (m, f) = make()
        await f.set(status: statusJSON())
        await m.pauseRun("f1", cwd: "/c")
        await m.resumeRun("f1", cwd: "/c")
        await m.stopRun("f1", cwd: "/c")
        let cmds = await f.commands().filter { $0 != "fab.status" }
        #expect(cmds == ["fab.pause", "fab.resume", "fab.stop"], "\(cmds)")
    }

    @Test func retrySendsItemAndRefreshes() async {
        let (m, f) = make()
        await f.set(status: statusJSON())
        await m.retry(item: "14", flow: "f1", cwd: "/c")
        let cmds = await f.commands()
        #expect(cmds == ["fab.item.retry", "fab.status"], "\(cmds)")
        let args = await f.last("fab.item.retry")
        #expect(args == ["id": .string("f1"), "item": .string("14"), "cwd": .string("/c")])
        #expect(!m.runBusy)
    }

    @Test func falhaDoComandoMostraErroEAindaAtualiza() async {
        let (m, f) = make()
        await f.set(status: nil, failWith: ProtocolError(code: .conflict, message: "já ligada"))
        await m.startRun("f1", cwd: "/c")
        #expect(m.runError == "já ligada" && !m.runBusy)
    }

    @Test func semLimiteVemDosIssuesDoValidador() {
        func detail(_ issues: [FabIssue]) -> FabDetail {
            FabDetail(id: "x", name: "x", doc: FabDoc(name: "x", lanes: [], steps: []), text: "", issues: issues, worstCaseTerminals: nil)
        }
        let noBudget = FabIssue(level: .warning, step: nil, message: "sem orçamento por item (budget: attempts, tokens, minutes): um item pode rodar sem fim")
        let noDaily = FabIssue(level: .warning, step: nil, message: "fábrica ligada sem teto diário (budget.daily): puxa itens")
        let other = FabIssue(level: .error, step: "a", message: "a: sem entrada")
        #expect(!detail([other]).hasNoLimit)
        #expect(detail([noBudget]).hasNoItemBudget && detail([noBudget]).hasNoLimit)
        #expect(detail([noDaily]).hasNoDailyCap && detail([noDaily]).hasNoLimit)
    }
}
