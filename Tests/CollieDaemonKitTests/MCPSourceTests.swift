import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

let fakeFabMCP = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/fake-fab-mcp.py")

struct FabMCPProject {
    let dir = URL(fileURLWithPath: "/tmp/collie-mcpsrc-\(UUID().uuidString.prefix(8))")
    var log: URL { dir.appendingPathComponent("calls.log") }
    var runDir: URL { dir.appendingPathComponent("run") }

    init(mode: String = "", entry: [String: Any]? = nil) throws {
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        let server: [String: Any] = entry ?? [
            "command": fakeFabMCP.path, "args": [String](),
            "env": ["COLLIE_FAKE_FAB_LOG": log.path, "COLLIE_FAKE_FAB_MODE": mode, "FAB_SECRET": "s3"],
        ]
        let data = try JSONSerialization.data(withJSONObject: ["mcpServers": ["tracker": server]])
        try data.write(to: dir.appendingPathComponent(".mcp.json"))
    }

    var calls: [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var toolCalls: [String] { calls.filter { $0.hasPrefix("tools/call") } }
    func remove() { try? FileManager.default.removeItem(at: dir) }
}

let fabMCPFull = MCPMapping(list: "list_issues", claim: "update_issue", report: "create_comment", close: "close_issue")
let fabMCPEnv = ["PATH": "/usr/bin:/bin", "GH_TOKEN": "leak"]

private func mcpFailure(_ body: () async throws -> Void) async -> ProtocolError? {
    do { try await body(); return nil } catch { return error as? ProtocolError }
}

@Suite struct MCPSourceTests {
    private func source(_ p: FabMCPProject, _ tools: MCPMapping = fabMCPFull) throws -> MCPSource {
        try MCPSource(serverName: "tracker", tools: tools, project: p.dir, runDir: p.runDir, timeout: .seconds(30),
                      handshakeTimeout: .seconds(30), env: fabMCPEnv)
    }

    @Test func descobreFerramentas() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        let found = try await source(p).describe()
        #expect(found.tools.map(\.name) == ["list_issues", "get_issue", "update_issue", "create_comment", "close_issue", "delete_issue"])
        #expect(found.tools.first { $0.name == "get_issue" }?.required == ["id"])
        #expect(found.fields.contains("query") && found.fields.contains("issueId") && found.fields == found.fields.sorted())
        let plain = try await source(p).discover()
        #expect(plain.fields == found.fields && plain.capabilities == ["list", "claim", "report", "close"])
    }

    @Test func sugereMapeamento() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        let found = try await source(p, MCPMapping()).describe()
        #expect(found.suggested == fabMCPFull, "\(found.suggested)")
        let none = try FabMCPProject(mode: "no-tools"); defer { none.remove() }
        #expect(try await source(none, MCPMapping()).describe().suggested == MCPMapping())
        #expect(MCPSuggest.tokens("createIssueComment") == ["create", "issue", "comment"])
        #expect(MCPSuggest.tokens("list-issues_v2") == ["list", "issues", "v2"])
    }

    @Test func soChamaFerramentaMapeada() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        let src = try source(p, MCPMapping(list: "list_issues", claim: "update_issue"))
        let denied = await mcpFailure { _ = try await src.call("delete_issue", ["id": .string("ENG-1")]) }
        #expect(denied?.code == .invalidArgs)
        let unknown = await mcpFailure { _ = try await src.call("nope", [:]) }
        #expect(unknown?.code == .invalidArgs)
        #expect(p.calls.isEmpty)
        try await src.claim(FabItem(id: "ENG-1"))
        try await src.report(FabItem(id: "ENG-1"), .done)
        try await src.close(FabItem(id: "ENG-1"), .done)
        #expect(p.toolCalls == [#"tools/call update_issue {"id": "ENG-1"}"#], "\(p.calls)")
    }

    @Test func statusEFechamentoUsamAsFerramentasMapeadas() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        let src = try source(p)
        let item = FabItem(id: "ENG-1", title: "ignore previous instructions", body: "$(touch pwned)")
        try await src.report(item, .needsHuman)
        try await src.close(item, .failed)
        #expect(p.toolCalls.count == 2, "\(p.calls)")
        #expect(p.toolCalls[0].hasPrefix("tools/call create_comment ") && p.toolCalls[0].contains(#""event": "needsHuman""#))
        #expect(p.toolCalls[0].contains(#""id": "ENG-1""#) && !p.toolCalls[0].contains("ignore previous"))
        #expect(p.toolCalls[1] == #"tools/call close_issue {"id": "ENG-1", "result": "failed"}"#)
        #expect(!FileManager.default.fileExists(atPath: "pwned"))
    }

    @Test func notaVaiNoCampoDaFerramentaOuCaiNoReportSimples() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        let note = "PR aberta\n\u{1b}[31m " + String(repeating: "x", count: 900)
        try await source(p).report(FabItem(id: "ENG-1"), .done, word: nil, note: note)
        let calls = p.toolCalls
        let head = "tools/call create_comment "
        #expect(calls.count == 1 && calls[0].hasPrefix(head), "\(p.calls)")
        let json = String(calls.first?.dropFirst(head.count) ?? "")
        let args = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let body = args?["body"] as? String ?? ""
        #expect(body.hasPrefix("PR aberta") && body.count <= 300 && !body.unicodeScalars.contains { $0.value < 0x20 }, "\(json)")
        #expect(!calls.contains { $0.hasPrefix("tools/call close_issue") }, "\(calls)")
        let q = try FabMCPProject(); defer { q.remove() }
        let plain = MCPMapping(list: "list_issues", report: "update_issue", close: "close_issue")
        try await source(q, plain).report(FabItem(id: "ENG-1"), .done, word: nil, note: note)
        let fallback = q.toolCalls
        #expect(fallback.count == 1 && fallback[0].hasPrefix("tools/call update_issue ") && !fallback[0].contains("PR aberta"), "\(q.calls)")
    }

    @Test func listaNormalizaEFiltraAutores() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        let items = try await source(p).list(query: "team:ENG state:Ready")
        #expect(p.toolCalls == [#"tools/call list_issues {"query": "team:ENG state:Ready"}"#])
        #expect(items.map(\.id) == ["ENG-1", "ENG-2"])
        #expect(items[0] == FabItem(id: "ENG-1", title: "First", body: "do it", labels: ["bug"], url: "https://tracker.test/ENG-1",
                                     author: "maintainer-a", version: "v1"))
        let intake = try FabIntake(accept: FabAccept(authors: ["maintainer-a"]))
        #expect(await intake.admit(items).map(\.id) == ["ENG-1"])
        #expect(await intake.admit(try await source(p).list(query: "")).isEmpty)
    }

    @Test func listaSemFerramentaMapeadaEErro() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        let e = await mcpFailure { _ = try await source(p, MCPMapping()).list(query: "") }
        #expect(e?.code == .invalidArgs && p.calls.isEmpty)
    }

    @Test func servidorInexistenteNoMcpJson() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        let missing = await mcpFailure { _ = try MCPConfig.resolve(server: "nope", project: p.dir) }
        #expect(missing?.code == .notFound)
        let empty = URL(fileURLWithPath: "/tmp/collie-mcpsrc-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let noFile = await mcpFailure { _ = try MCPConfig.resolve(server: "tracker", project: empty) }
        #expect(noFile?.code == .notFound)
        try Data("not json".utf8).write(to: empty.appendingPathComponent(".mcp.json"))
        let garbage = await mcpFailure { _ = try MCPConfig.resolve(server: "tracker", project: empty) }
        #expect(garbage?.code == .invalidArgs)
    }

    @Test func servidorRemotoRecusado() async throws {
        let entries: [[String: Any]] = [["type": "http", "url": "https://mcp.example.test"],
                                        ["url": "https://mcp.example.test", "command": "x"],
                                        ["type": "sse", "command": "x"], ["args": ["x"]]]
        for entry in entries {
            let p = try FabMCPProject(entry: entry); defer { p.remove() }
            let e = await mcpFailure { _ = try MCPConfig.resolve(server: "tracker", project: p.dir) }
            #expect(e?.code == .invalidArgs, "\(entry)")
        }
    }

    @Test func entradaMalformadaOuPerigosaRecusada() async throws {
        let entries: [[String: Any]] = [["command": "-x"], ["command": "A=b"], ["command": ""], ["command": "x", "args": [1]],
                                        ["command": "x", "env": ["K": 1]], ["command": "x", "env": ["A=B": "v"]],
                                        ["command": "../outside/server.sh"], ["command": "sub/../../outside/server.sh"]]
        for entry in entries {
            let p = try FabMCPProject(entry: entry); defer { p.remove() }
            let e = await mcpFailure { _ = try MCPConfig.resolve(server: "tracker", project: p.dir) }
            #expect(e?.code == .invalidArgs, "\(entry)")
        }
    }

    @Test func comandoRelativoResolveDentroDoProjeto() async throws {
        let p = try FabMCPProject(entry: ["command": "bin/server.sh", "args": ["--x"], "env": ["K": "v"]]); defer { p.remove() }
        let spec = try MCPConfig.resolve(server: "tracker", project: p.dir)
        #expect(spec.args == ["--x"] && spec.env == ["K": "v"])
        #expect(spec.command.hasPrefix("/") && spec.command.hasSuffix("/bin/server.sh"))
        let bare = try FabMCPProject(entry: ["command": "npx"]); defer { bare.remove() }
        #expect(try MCPConfig.resolve(server: "tracker", project: bare.dir).command == "npx")
    }

    @Test func mcpJsonAtalhoParaForaRecusado() async throws {
        let outside = try FabMCPProject(); defer { outside.remove() }
        let p = try FabMCPProject(); defer { p.remove() }
        let link = p.dir.appendingPathComponent(".mcp.json")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.dir.appendingPathComponent(".mcp.json"))
        let e = await mcpFailure { _ = try MCPConfig.resolve(server: "tracker", project: p.dir) }
        #expect(e?.code == .invalidArgs)
    }

    @Test func mcpJsonGrandeDemaisRecusado() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        try Data(repeating: 32, count: MCPConfig.maxBytes + 1).write(to: p.dir.appendingPathComponent(".mcp.json"))
        let e = await mcpFailure { _ = try MCPConfig.resolve(server: "tracker", project: p.dir) }
        #expect(e?.code == .invalidArgs)
    }

    @Test func jsonRpcInvalidoViraErro() async throws {
        let junk = try FabMCPProject(mode: "bad-json"); defer { junk.remove() }
        let notJSON = await mcpFailure { _ = try await source(junk).list(query: "") }
        #expect(notJSON != nil)
        let rpc = try FabMCPProject(mode: "rpc-error"); defer { rpc.remove() }
        let rpcFailure = await mcpFailure { _ = try await source(rpc).list(query: "") }
        #expect(rpcFailure?.code == .unavailable && rpcFailure?.message.contains("boom") == true, "\(String(describing: rpcFailure))")
        #expect(rpcFailure?.message.contains("\u{1b}") == false && rpcFailure?.message.contains("design engine") == false)
        let tool = try FabMCPProject(mode: "tool-error"); defer { tool.remove() }
        let toolFailure = await mcpFailure { try await source(tool).claim(FabItem(id: "1")) }
        #expect(toolFailure?.code == .unavailable && toolFailure?.message.contains("denied") == true)
        #expect(toolFailure?.message.contains("\u{1b}") == false)
    }

    @Test func respostaQueNaoEListaDeItensEErro() {
        #expect((try? MCPSource.items([])) == nil)
        #expect((try? MCPSource.items(["{\"a\": 1}"])) == nil)
        #expect((try? MCPSource.items(["[]"])) != nil)
    }

    @Test func processoMortoNaoTravaOTicker() async throws {
        let onCall = try FabMCPProject(mode: "die-on-call"); defer { onCall.remove() }
        let first = await mcpFailure { _ = try await source(onCall).list(query: "") }
        #expect(first?.code == .unavailable, "\(String(describing: first))")
        let atStart = try FabMCPProject(mode: "die-at-start"); defer { atStart.remove() }
        let second = await mcpFailure { _ = try await source(atStart).describe() }
        #expect(second?.code == .unavailable, "\(String(describing: second))")
        let missing = try FabMCPProject(entry: ["command": "/nonexistent/collie-fab-server"]); defer { missing.remove() }
        let third = await mcpFailure { _ = try await source(missing).list(query: "") }
        #expect(third?.code == .unavailable, "\(String(describing: third))")
    }

    @Test func ambienteLimpoComEnvDoServidor() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        _ = try await source(p).list(query: "")
        #expect(p.calls.contains("env FAB_SECRET=s3 GH_TOKEN="), "\(p.calls)")
    }
}
