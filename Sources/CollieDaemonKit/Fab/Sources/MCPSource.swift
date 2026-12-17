import Foundation
import CollieCore
import CollieProtocol

struct MCPServerSpec: Sendable, Equatable {
    var command: String
    var args: [String]
    var env: [String: String]
}

struct MCPMapping: Codable, Sendable, Equatable {
    var list: String?
    var claim: String?
    var report: String?
    var close: String?

    init(list: String? = nil, claim: String? = nil, report: String? = nil, close: String? = nil) {
        self.list = list; self.claim = claim; self.report = report; self.close = close
    }

    var names: Set<String> { Set([list, claim, report, close].compactMap { $0 }) }

    var capabilities: [String] {
        [("list", list), ("claim", claim), ("report", report), ("close", close)].compactMap { $0.1 == nil ? nil : $0.0 }
    }
}

struct MCPToolInfo: Codable, Sendable, Equatable {
    var name: String
    var description: String
    var fields: [String]
    var required: [String]
}

struct MCPDiscovery: Codable, Sendable, Equatable {
    var fields: [String]
    var tools: [MCPToolInfo]
    var suggested: MCPMapping
}

enum MCPConfig {
    static let maxBytes = 256 * 1024
    static let maxArgs = 64
    static let maxEnv = 64

    static func resolve(server: String, project: URL) throws(ProtocolError) -> MCPServerSpec {
        guard !server.isEmpty, server.count <= FabLimits.id, !server.contains("\u{0}") else {
            throw ProtocolError(code: .invalidArgs, message: tr("nome de servidor MCP inválido", "invalid MCP server name"))
        }
        let file = project.appendingPathComponent(".mcp.json")
        let outside = ProtocolError(code: .invalidArgs, message: tr(".mcp.json precisa ser um arquivo comum dentro do projeto", ".mcp.json must be a regular file inside the project"))
        var st = Darwin.stat()
        guard Darwin.lstat(file.path, &st) == 0 else {
            throw ProtocolError(code: .notFound, message: tr("o projeto não tem .mcp.json", "the project has no .mcp.json"))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG, ProjectRoot.contains(file.path, root: project) else { throw outside }
        guard Int(st.st_size) <= maxBytes, let data = FileManager.default.contents(atPath: file.path), data.count <= maxBytes else {
            throw ProtocolError(code: .invalidArgs, message: tr(".mcp.json grande demais", ".mcp.json is too large"))
        }
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data), case .object(let top) = root,
              case .object(let servers)? = top["mcpServers"] else {
            throw ProtocolError(code: .invalidArgs, message: tr(".mcp.json inválido: falta mcpServers", "invalid .mcp.json: mcpServers is missing"))
        }
        guard case .object(let entry)? = servers[server] else {
            throw ProtocolError(code: .notFound, message: tr("servidor MCP não está no .mcp.json: \(FabIntake.clean(server, max: 100))",
                                                              "MCP server is not in .mcp.json: \(FabIntake.clean(server, max: 100))"))
        }
        let remote = ProtocolError(code: .invalidArgs, message: tr("só servidor MCP local (stdio) é aceito, sem url", "only a local (stdio) MCP server is accepted, no url"))
        if entry["url"] != nil { throw remote }
        if case .string(let type)? = entry["type"], type != "stdio" { throw remote }
        guard case .string(let command)? = entry["command"] else { throw remote }
        var args: [String] = []
        if let raw = entry["args"] {
            guard case .array(let list) = raw, list.count <= maxArgs else { throw badEntry() }
            for value in list {
                guard case .string(let s) = value else { throw badEntry() }
                args.append(s)
            }
        }
        var env: [String: String] = [:]
        if let raw = entry["env"] {
            guard case .object(let map) = raw, map.count <= maxEnv else { throw badEntry() }
            for (k, value) in map {
                guard case .string(let s) = value, !k.isEmpty, !k.contains("="), !k.contains("\u{0}"), !s.contains("\u{0}") else { throw badEntry() }
                env[k] = s
            }
        }
        let resolved = try location(command, project: project)
        try FabProcess.checkArgv([resolved] + args)
        return MCPServerSpec(command: resolved, args: args, env: env)
    }

    private static func badEntry() -> ProtocolError {
        ProtocolError(code: .invalidArgs, message: tr("entrada do servidor MCP inválida no .mcp.json", "invalid MCP server entry in .mcp.json"))
    }

    private static func location(_ command: String, project: URL) throws(ProtocolError) -> String {
        guard !command.isEmpty, !command.hasPrefix("-"), !command.contains("="), !command.contains("\u{0}") else { throw badEntry() }
        guard command.contains("/"), !command.hasPrefix("/") else { return command }
        let url = project.appendingPathComponent(command)
        guard !command.split(separator: "/").contains(".."), ProjectRoot.contains(url.path, root: project) else {
            throw ProtocolError(code: .invalidArgs, message: tr("o comando do servidor MCP sai do projeto", "the MCP server command leaves the project"))
        }
        return url.path
    }
}

enum MCPSuggest {
    private static let nouns: Set<String> = ["issue", "issues", "task", "tasks", "ticket", "tickets", "item", "items", "card", "cards",
                                              "story", "stories", "work", "page", "pages", "row", "rows", "record", "records", "todo", "todos"]
    private static let queryFields: Set<String> = ["query", "filter", "search", "q"]

    static func mapping(_ tools: [MCPToolInfo]) -> MCPMapping {
        let sorted = tools.sorted { $0.name < $1.name }
        return MCPMapping(
            list: best(sorted, verbs: ["list", "search", "find", "query", "fetch", "get"], listing: true),
            claim: best(sorted, verbs: ["claim", "assign", "start", "take", "update"], listing: false),
            report: best(sorted, verbs: ["comment", "note", "report", "reply"], listing: false),
            close: best(sorted, verbs: ["close", "complete", "resolve", "finish", "archive"], listing: false))
    }

    static func tokens(_ name: String) -> [String] {
        var spaced = ""
        var previous: Character?
        for ch in name {
            if ch.isUppercase, let p = previous, p.isLowercase || p.isNumber { spaced.append("_") }
            spaced.append(ch)
            previous = ch
        }
        return spaced.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func idLike(_ field: String) -> Bool {
        let lower = field.lowercased()
        return lower == "id" || lower.hasSuffix("id") || lower.hasSuffix("_id")
    }

    private static func best(_ tools: [MCPToolInfo], verbs: [String], listing: Bool) -> String? {
        var top: (name: String, score: Int)?
        for tool in tools {
            let words = tokens(tool.name)
            guard let index = verbs.firstIndex(where: { words.contains($0) }) else { continue }
            var score = 100 - index * 10
            if listing {
                if words.contains(where: { nouns.contains($0) }) { score += 5 }
                if tool.fields.contains(where: { queryFields.contains($0.lowercased()) }) { score += 3 }
                if tool.name.hasSuffix("s") { score += 3 }
                if tool.required.contains(where: { idLike($0) }) { score -= 20 }
            } else if tool.fields.contains(where: { idLike($0) }) {
                score += 5
            }
            if score > (top?.score ?? Int.min) { top = (tool.name, score) }
        }
        return top?.name
    }
}

struct MCPSource: FabSource {
    static let maxTools = 200

    let server: MCPServerSpec
    let tools: MCPMapping
    let runDir: URL
    let timeout: Duration
    let handshakeTimeout: Duration
    let env: [String: String]

    init(server: MCPServerSpec, tools: MCPMapping = MCPMapping(), runDir: URL, timeout: Duration = .seconds(60),
         handshakeTimeout: Duration = .seconds(30), env: [String: String] = ProcessInfo.processInfo.environment) {
        self.server = server; self.tools = tools; self.runDir = runDir; self.timeout = timeout
        self.handshakeTimeout = handshakeTimeout; self.env = env
    }

    init(serverName: String, tools: MCPMapping = MCPMapping(), project: URL, runDir: URL, timeout: Duration = .seconds(60),
         handshakeTimeout: Duration = .seconds(30), env: [String: String] = ProcessInfo.processInfo.environment) throws(ProtocolError) {
        self.init(server: try MCPConfig.resolve(server: serverName, project: project), tools: tools, runDir: runDir,
                  timeout: timeout, handshakeTimeout: handshakeTimeout, env: env)
    }

    func describe() async throws(ProtocolError) -> MCPDiscovery {
        let client = try await connect()
        defer { client.close() }
        let raw: [JSONValue]
        do throws(ProtocolError) { raw = try await client.listTools(timeout: timeout) } catch { throw Self.surface(error) }
        let found = Self.parse(raw)
        let fields = Set(found.flatMap(\.fields)).sorted().prefix(FabLimits.discovered)
        return MCPDiscovery(fields: Array(fields), tools: found, suggested: MCPSuggest.mapping(found))
    }

    func discover() async throws -> FabDiscovery {
        let found = try await describe()
        return FabDiscovery(statuses: [], labels: [], fields: found.fields, capabilities: found.suggested.capabilities)
    }

    func list(query: String) async throws -> [FabItem] {
        guard let tool = tools.list else {
            throw ProtocolError(code: .invalidArgs, message: tr("o mapeamento MCP não tem a ferramenta list", "the MCP mapping has no list tool"))
        }
        return try Self.items(try await call(tool, ["query": .string(query)]))
    }

    func claim(_ item: FabItem) async throws {
        guard let tool = tools.claim else { return }
        _ = try await call(tool, ["id": .string(item.id)])
    }

    func report(_ item: FabItem, _ event: FabStatusEvent) async throws {
        guard let tool = tools.report else { return }
        _ = try await call(tool, ["id": .string(item.id), "event": .string(event.rawValue), "comment": .string(GitHubSource.comment(event))])
    }

    static let noteFields = ["note", "comment", "body"]

    func report(_ item: FabItem, _ event: FabStatusEvent, word: String?, note: String) async throws {
        guard let tool = tools.report else { return }
        let text = FabIntake.clean(note, max: FabLimits.note)
        guard !text.isEmpty else { return }
        let fields = try await describe().tools.first { $0.name == tool }?.fields ?? []
        guard let field = Self.noteFields.first(where: { fields.contains($0) }) else {
            try await report(item, event)
            return
        }
        var args: [String: JSONValue] = ["id": .string(item.id), "event": .string(event.rawValue), "comment": .string(GitHubSource.comment(event))]
        args[field] = .string(text)
        _ = try await call(tool, args)
    }

    func close(_ item: FabItem, _ result: FabCloseResult) async throws {
        guard let tool = tools.close else { return }
        _ = try await call(tool, ["id": .string(item.id), "result": .string(result.rawValue)])
    }

    func call(_ tool: String, _ args: [String: JSONValue]) async throws(ProtocolError) -> [String] {
        guard tools.names.contains(tool) else {
            throw ProtocolError(code: .invalidArgs, message: tr("ferramenta MCP fora do mapeamento: \(FabIntake.clean(tool, max: 100))",
                                                                 "MCP tool outside the mapping: \(FabIntake.clean(tool, max: 100))"))
        }
        let client = try await connect()
        defer { client.close() }
        do throws(ProtocolError) { return try await client.call(tool, args, timeout: timeout).texts } catch { throw Self.surface(error) }
    }

    private func connect() async throws(ProtocolError) -> MCPStdioClient {
        let argv = [server.command] + server.args
        try FabProcess.checkArgv(argv)
        let childEnv = FabProcess.cleanEnv(env).merging(server.env) { $1 }
        return try await MCPStdioClient(executable: URL(fileURLWithPath: "/usr/bin/env"), args: argv, env: childEnv, runDir: runDir,
                                        name: "collie-fab", stoppedMessage: tr("o servidor MCP parou", "the MCP server stopped"),
                                        handshakeTimeout: handshakeTimeout)
    }

    static func surface(_ e: ProtocolError) -> ProtocolError {
        switch e.code {
        case .timeout:
            return ProtocolError(code: .timeout, message: tr("o servidor MCP não respondeu a tempo", "the MCP server did not answer in time"))
        case .unavailable:
            return e
        default:
            let why = FabIntake.clean(e.message.replacingOccurrences(of: "design engine: ", with: ""), max: 200)
            return ProtocolError(code: .unavailable, message: tr("o servidor MCP falhou: \(why)", "the MCP server failed: \(why)"))
        }
    }

    static func items(_ texts: [String]) throws(ProtocolError) -> [FabItem] {
        guard !texts.isEmpty else {
            throw ProtocolError(code: .unavailable, message: tr("o servidor MCP não devolveu itens", "the MCP server returned no items"))
        }
        var out: [FabItem] = []
        for text in texts {
            out += try FabProcess.items(from: Data(text.utf8))
            if out.count >= FabLimits.items { break }
        }
        return out
    }

    static func parse(_ raw: [JSONValue]) -> [MCPToolInfo] {
        var out: [MCPToolInfo] = []
        for case .object(let o) in raw.prefix(maxTools) {
            guard case .string(let name)? = o["name"], !name.isEmpty, FabIntake.clean(name, max: FabLimits.id) == name else { continue }
            var description = ""
            if case .string(let d)? = o["description"] { description = FabIntake.clean(d, max: 300) }
            var fields: [String] = []
            var required: [String] = []
            if case .object(let schema)? = o["inputSchema"] {
                if case .object(let props)? = schema["properties"] {
                    fields = props.keys.sorted().prefix(50).map { FabIntake.clean($0, max: FabLimits.fieldKey) }.filter { !$0.isEmpty }
                }
                if case .array(let list)? = schema["required"] {
                    for case .string(let r) in list.prefix(50) { required.append(FabIntake.clean(r, max: FabLimits.fieldKey)) }
                }
            }
            out.append(MCPToolInfo(name: name, description: description, fields: fields, required: required))
        }
        return out
    }
}
