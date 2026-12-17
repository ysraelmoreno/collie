import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite struct FabDiscoverTests {
    private func run(_ provider: String, server: String? = nil, discover: [String]? = nil, _ p: FabMCPProject) async throws -> FabDiscoverResult {
        try await FabDiscover.run(provider: provider, server: server, discover: discover, project: p.dir, runDir: p.runDir,
                                  timeout: .seconds(30), env: fabMCPEnv)
    }

    @Test func mcpDevolveCamposFerramentasESugestao() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        let found = try await run("mcp", server: "tracker", p)
        #expect(found.tools.count == 6 && found.suggested == fabMCPFull && found.fields.contains("query"))
        #expect(found.capabilities == ["list", "claim", "report", "close"])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(found)) as? [String: Any]
        #expect(json?["fields"] != nil && json?["tools"] != nil && json?["suggested"] != nil)
        #expect((json?["suggested"] as? [String: String])?["close"] == "close_issue")
        #expect(p.toolCalls.isEmpty)
    }

    @Test func mcpSemServerOuComServidorRemotoEErro() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        await #expect(throws: ProtocolError.self) { _ = try await run("mcp", p) }
        await #expect(throws: ProtocolError.self) { _ = try await run("mcp", server: "nope", p) }
        let remote = try FabMCPProject(entry: ["type": "http", "url": "https://mcp.example.test"]); defer { remote.remove() }
        await #expect(throws: ProtocolError.self) { _ = try await run("mcp", server: "tracker", remote) }
    }

    @Test func commandDevolveCamposEStatus() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        let script = p.dir.appendingPathComponent("discover.sh")
        try Data("#!/bin/sh\nprintf '{\"statuses\": [\"todo\"], \"fields\": [\"priority\"], \"capabilities\": [\"claim\"]}'\n".utf8).write(to: script)
        _ = chmod(script.path, 0o755)
        let found = try await run("command", discover: [script.path], p)
        #expect(found.statuses == ["todo"] && found.fields == ["priority"] && found.capabilities == ["claim"] && found.tools.isEmpty)
        #expect(try await run("command", p) == FabDiscoverResult())
    }

    @Test func folderEProvedorDesconhecido() async throws {
        let p = try FabMCPProject(); defer { p.remove() }
        #expect(try await run("folder", p).statuses == FolderSource.subfolders)
        await #expect(throws: ProtocolError.self) { _ = try await run("carrier-pigeon", p) }
    }

    @Test func argvSeparaPorEspacoSemShell() {
        #expect(FabDiscover.argv("  ./discover.sh  --json\t$(x) ") == ["./discover.sh", "--json", "$(x)"])
        #expect(FabDiscover.argv("").isEmpty)
    }
}
