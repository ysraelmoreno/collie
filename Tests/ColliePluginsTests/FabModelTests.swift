import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins

private func sampleDoc() -> FabDoc {
    FabDoc(name: "Feature",
           lanes: [FabLane(id: "dev", herd: "team", wip: 2, steps: ["a", "b"])],
           steps: [FabStep(id: "a", kind: .task(agent: "x", spec: "s.md", scope: [], check: nil, produces: nil, delegate: nil)),
                   FabStep(id: "b", needs: ["a"], kind: .land(.merge))])
}

private actor Fake {
    var calls: [(String, [String: JSONValue])] = []
    func handle(_ cmd: String, _ a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        calls.append((cmd, a))
        switch cmd {
        case "fab.list":
            let items = JSONValue.array([item("um"), item("dois")])
            guard a["cwd"] == .string("/tmp/avisos") else { return items }
            return .object(["items": items, "warnings": .array([.string(".collie/factories/x.yaml: linha 1: x")])])
        case "fab.get":
            guard a["id"] != .string("falha") else { throw ProtocolError(code: .invalidArgs, message: "sem acesso") }
            let issues = [FabIssue(level: .error, step: "b", message: "b: sem entrada"), FabIssue(level: .warning, step: nil, message: "sem budget")]
            return .object(["id": a["id"] ?? .null, "name": .string("Feature"), "doc": json(sampleDoc()), "text": .string("name: Feature\n"),
                            "issues": json(issues), "worstCaseTerminals": .number(59)])
        default: return .object([:])
        }
    }
    private func json(_ v: some Encodable) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(v)) }
    private func item(_ id: String) -> JSONValue {
        .object(["id": .string(id), "name": .string(id), "continuous": .bool(true), "steps": .number(2), "lanes": .number(1),
                 "errors": .number(0), "warnings": .number(1), "running": .bool(false)])
    }
    func last(_ c: String) -> [String: JSONValue]? { calls.last { $0.0 == c }?.1 }
}

@MainActor private func make() -> (FabModel, Fake) {
    let f = Fake()
    return (FabModel(call: { c, a throws(ProtocolError) in try await f.handle(c, a) }), f)
}

@MainActor @Suite(.pt) struct FabModelTests {
    @Test func recarregaALista() async {
        let (m, f) = make()
        await m.reload(cwd: "/tmp/repo")
        #expect(m.items.map(\.id) == ["um", "dois"] && m.items[0].continuous && m.items[0].warnings == 1)
        #expect(m.listWarnings.isEmpty && m.error == nil)
        #expect(await f.last("fab.list")?["cwd"] == .string("/tmp/repo"))
    }

    @Test func listaComAvisosDoDaemon() async {
        let (m, _) = make()
        await m.reload(cwd: "/tmp/avisos")
        #expect(m.items.count == 2 && m.listWarnings == [".collie/factories/x.yaml: linha 1: x"])
    }

    @Test func abreComAvisos() async {
        let (m, f) = make()
        await m.open("um", cwd: "/tmp/repo")
        let d = m.selected
        #expect(d?.id == "um" && d?.doc == sampleDoc() && d?.worstCaseTerminals == 59)
        #expect(d?.issues.map(\.level) == [.error, .warning] && d?.issues.first?.step == "b")
        #expect(await f.last("fab.get") == ["id": .string("um"), "cwd": .string("/tmp/repo")])
        #expect(m.error == nil && !m.busy)
    }

    @Test func erroDoDaemonVaiParaError() async {
        let (m, _) = make()
        await m.open("falha", cwd: "/tmp/repo")
        #expect(m.error == "sem acesso" && m.selected == nil && !m.busy)
    }

    @Test func textoHostilSaneado() {
        let hostile = "linha1\nlinha2\u{1b}[31mvermelho\r\u{202E}fim"
        let one = FabText.shown(hostile)
        #expect(!one.contains("\n") && !one.contains("\r") && !one.contains("\u{1b}") && !one.contains("\u{202E}"))
        let big = FabText.shown(String(repeating: "x", count: 5_000))
        #expect(big.count == 200 && big.hasSuffix("…") && !big.contains("\n"))
        #expect(FabText.shown("curto") == "curto")
        #expect(FabText.shown(String(repeating: "y", count: 200)).count == 200)
        #expect(FabText.shown(String(repeating: "z", count: 10), max: 4) == "zzz…")
    }

    @Test func blocoTruncaLinhasELargura() {
        let text = (0..<10).map { _ in String(repeating: "k", count: 50) }.joined(separator: "\n")
        let block = FabText.block(text, lines: 3, width: 10)
        #expect(block.split(separator: "\n", omittingEmptySubsequences: false).count == 4)
        #expect(block.hasSuffix("…") && block.hasPrefix("kkkkkkkkk…"))
        #expect(FabText.block("a\u{1b}b\r\nc") == "a b\nc")
    }
}
