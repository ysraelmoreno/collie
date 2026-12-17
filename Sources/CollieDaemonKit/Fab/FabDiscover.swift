import Foundation
import CollieCore
import CollieProtocol

struct FabDiscoverResult: Codable, Sendable, Equatable {
    var fields: [String] = []
    var tools: [MCPToolInfo] = []
    var suggested = MCPMapping()
    var statuses: [String] = []
    var labels: [String] = []
    var capabilities: [String] = []
}

enum FabDiscover {
    static func argv(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    static func run(provider: String, server: String?, discover: [String]? = nil, project: URL, runDir: URL,
                    timeout: Duration = .seconds(30),
                    env: [String: String] = ProcessInfo.processInfo.environment) async throws -> FabDiscoverResult {
        switch provider {
        case "mcp":
            guard let server, !server.isEmpty else {
                throw ProtocolError(code: .invalidArgs, message: tr("provedor mcp sem server", "mcp provider without server"))
            }
            let source = try MCPSource(serverName: server, project: project, runDir: runDir, timeout: timeout, handshakeTimeout: timeout, env: env)
            let found = try await source.describe()
            return FabDiscoverResult(fields: found.fields, tools: found.tools, suggested: found.suggested,
                                     capabilities: found.suggested.capabilities)
        case "command":
            guard let discover, !discover.isEmpty else { return FabDiscoverResult() }
            let source = CommandSource(commands: .init(list: discover, discover: discover), cwd: project, timeout: timeout, env: env)
            return from(try await source.discover())
        case "github":
            return from(try await GitHubSource(cwd: project, timeout: timeout, env: env).discover())
        case "folder":
            return from(FabDiscovery(statuses: FolderSource.subfolders, capabilities: ["claim", "report", "close"]))
        default:
            throw ProtocolError(code: .invalidArgs, message: tr("provedor sem descoberta: \(FabIntake.clean(provider, max: 50))",
                                                                 "provider without discovery: \(FabIntake.clean(provider, max: 50))"))
        }
    }

    private static func from(_ found: FabDiscovery) -> FabDiscoverResult {
        FabDiscoverResult(fields: found.fields, statuses: found.statuses, labels: found.labels, capabilities: found.capabilities)
    }
}
