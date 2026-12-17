import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func flow(_ spec: FabSourceSpec?) -> FabDoc {
    var steps: [FabStep] = []
    if let spec { steps.append(FabStep(id: "in", kind: .source(spec))) }
    steps.append(FabStep(id: "a", needs: spec == nil ? [] : ["in"],
                         kind: .task(agent: "x", spec: "docs/do.md", scope: [], check: nil, produces: nil, delegate: nil)))
    return FabDoc(name: "f", steps: steps)
}

private func scratch() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-feed-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("tasks/inbox"), withIntermediateDirectories: true)
    return dir
}

private func build(_ spec: FabSourceSpec?, _ dir: URL) throws(ProtocolError) -> FabFeedBuild? {
    try FabFeedBuilder.build(flow(spec), cwd: dir, runDir: dir, env: ["PATH": "/usr/bin:/bin"])
}

private func refusal(_ spec: FabSourceSpec, _ dir: URL) -> ProtocolError? {
    do { _ = try build(spec, dir); return nil } catch { return error }
}

@Suite struct FabFeedBuilderTests {
    @Test func semFonteSemFeed() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let none = try build(nil, dir)
        #expect(none == nil, "\(String(describing: none))")
    }

    @Test func commandUsaComandoBaseEOsDeCadaOperacao() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let spec = FabSourceSpec(provider: "command", query: "status:open", authors: ["a"], poll: 90, command: "sh tasks.sh",
                                 commands: FabSourceOps(list: "./list.sh  --open", close: "./close.sh"))
        let got = try #require(try build(spec, dir))
        let source = try #require(got.feed.source as? CommandSource)
        #expect(source.commands == CommandSource.Commands(list: ["./list.sh", "--open"], claim: ["sh", "tasks.sh"], report: ["sh", "tasks.sh"],
                                                          close: ["./close.sh"], discover: ["sh", "tasks.sh"]), "\(source.commands)")
        #expect(source.cwd == dir && got.feed.query == "status:open" && got.feed.poll == .seconds(90), "\(got.feed)")
        #expect(got.feed.accept == FabAccept(authors: ["a"]), "\(got.feed.accept)")
        #expect(got.shown.map(\.op) == ["list", "claim", "report", "close", "discover"], "\(got.shown)")
        #expect(got.shown.first?.argv == ["./list.sh", "--open"], "\(got.shown)")
    }

    @Test func githubFolderEMcpMontamAFonteCerta() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let gh = try #require(try build(FabSourceSpec(provider: "github", query: "label:ready", authors: ["a"], repo: "owner/name"), dir))
        let source = try #require(gh.feed.source as? GitHubSource)
        #expect(source.repo == "owner/name" && gh.feed.query == "label:ready" && gh.shown.isEmpty, "\(gh.shown)")
        let folder = try #require(try build(FabSourceSpec(provider: "folder", query: "ignored", unverified: true, folder: "tasks/inbox"), dir))
        #expect(folder.feed.source is FolderSource && folder.feed.query.isEmpty && folder.feed.accept.unverified, "\(folder.feed)")
        let p = try FabMCPProject(); defer { p.remove() }
        let mcp = try #require(try build(FabSourceSpec(provider: "mcp", server: "tracker", authors: ["a"],
                                                       tools: FabSourceOps(list: "list_issues", close: " close_issue ")), p.dir))
        let m = try #require(mcp.feed.source as? MCPSource)
        #expect(m.tools == MCPMapping(list: "list_issues", close: "close_issue"), "\(m.tools)")
        #expect(mcp.shown == [FabShownCommand(op: "mcp", argv: [fakeFabMCP.path])], "\(mcp.shown)")
        #expect(p.calls.isEmpty, "\(p.calls)")
    }

    @Test func fonteIncompletaOuPerigosaNaoLiga() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let refused: [(String, FabSourceSpec)] = [
            ("sem autores", FabSourceSpec(provider: "github")),
            ("autor vazio", FabSourceSpec(provider: "github", authors: [" "])),
            ("command sem list", FabSourceSpec(provider: "command", discover: "./d.sh", authors: ["a"])),
            ("argv com traço", FabSourceSpec(provider: "command", authors: ["a"], command: "-rf x")),
            ("mcp sem server", FabSourceSpec(provider: "mcp", authors: ["a"], tools: FabSourceOps(list: "l"))),
            ("mcp sem tools.list", FabSourceSpec(provider: "mcp", server: "tracker", authors: ["a"])),
            ("mcp sem .mcp.json", FabSourceSpec(provider: "mcp", server: "tracker", authors: ["a"], tools: FabSourceOps(list: "l"))),
            ("folder sem pasta", FabSourceSpec(provider: "folder", unverified: true)),
            ("folder fora", FabSourceSpec(provider: "folder", unverified: true, folder: "../fora")),
            ("repo ruim", FabSourceSpec(provider: "github", authors: ["a"], repo: "a/b/c")),
            ("desconhecido", FabSourceSpec(provider: "pombo", authors: ["a"])),
        ]
        for (name, spec) in refused {
            let e = refusal(spec, dir)
            #expect(e?.code == .invalidArgs || e?.code == .notFound, "\(name): \(String(describing: e))")
        }
    }
}
