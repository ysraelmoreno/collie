import Foundation
import CollieCore
import CollieProtocol

struct FabShownCommand: Sendable, Equatable {
    var op: String
    var argv: [String]
}

struct FabFeedBuild: Sendable {
    var feed: FabFeed
    var shown: [FabShownCommand]
}

enum FabFeedBuilder {
    static func spec(_ doc: FabDoc) -> FabSourceSpec? {
        for s in doc.steps {
            if case .source(let spec) = s.kind { return spec }
        }
        return nil
    }

    static func argv(_ text: String?) -> [String]? {
        guard let text else { return nil }
        let a = FabDiscover.argv(text)
        return a.isEmpty ? nil : a
    }

    static func commands(_ spec: FabSourceSpec) -> CommandSource.Commands? {
        let base = argv(spec.command)
        guard let list = argv(spec.commands.list) ?? base else { return nil }
        return CommandSource.Commands(list: list, claim: argv(spec.commands.claim) ?? base, report: argv(spec.commands.report) ?? base,
                                      close: argv(spec.commands.close) ?? base, discover: argv(spec.discover) ?? base)
    }

    static func shown(_ c: CommandSource.Commands) -> [FabShownCommand] {
        let all: [(String, [String]?)] = [("list", c.list), ("claim", c.claim), ("report", c.report), ("close", c.close), ("discover", c.discover)]
        return all.compactMap { pair in pair.1.map { FabShownCommand(op: pair.0, argv: $0) } }
    }

    static func mapping(_ tools: FabSourceOps) -> MCPMapping {
        func name(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
            return t
        }
        return MCPMapping(list: name(tools.list), claim: name(tools.claim), report: name(tools.report), close: name(tools.close))
    }

    private static func refuse(_ pt: String, _ en: String) -> ProtocolError {
        ProtocolError(code: .invalidArgs, message: tr("fonte: " + pt, "source: " + en))
    }

    static func build(_ doc: FabDoc, cwd: URL, runDir: URL, env: [String: String]) throws(ProtocolError) -> FabFeedBuild? {
        guard let spec = Self.spec(doc) else { return nil }
        let accept = FabAccept(authors: spec.authors, unverified: spec.unverified)
        guard !accept.authors.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) || accept.unverified else {
            throw refuse("sem filtro de autores: informe accept.authors ou accept.unverified",
                         "no author filter: set accept.authors or accept.unverified")
        }
        let poll = spec.poll.map { Duration.seconds($0) }
        var query = spec.query
        var shown: [FabShownCommand] = []
        let source: any FabSource
        switch spec.provider {
        case "github":
            if let repo = spec.repo, !FabValidator.isRepo(repo) {
                throw refuse("repo inválido: use dono/nome", "invalid repo: use owner/name")
            }
            source = GitHubSource(repo: spec.repo, claim: spec.claimLabels ?? FabLabelEdit(), cwd: cwd, env: env)
        case "command":
            guard let c = commands(spec) else {
                throw refuse("command sem list nem command", "command without list or command")
            }
            for a in [c.list, c.claim, c.report, c.close, c.discover].compactMap({ $0 }) { try FabProcess.checkArgv(a) }
            shown = Self.shown(c)
            source = CommandSource(commands: c, cwd: cwd, env: env)
        case "mcp":
            guard let server = spec.server, !server.isEmpty else { throw refuse("mcp sem server", "mcp without server") }
            let tools = mapping(spec.tools)
            guard tools.list != nil else { throw refuse("mcp sem tools.list", "mcp without tools.list") }
            let resolved = try MCPConfig.resolve(server: server, project: cwd)
            shown = [FabShownCommand(op: "mcp", argv: [resolved.command] + resolved.args)]
            source = MCPSource(server: resolved, tools: tools, runDir: runDir, env: env)
        case "folder":
            let path = spec.folder ?? spec.query
            guard !path.isEmpty else { throw refuse("folder sem pasta", "folder without a folder") }
            source = try FolderSource(folder: path, root: cwd)
            query = ""
        default:
            throw refuse("provedor desconhecido: \(FabIntake.clean(spec.provider, max: 50))",
                         "unknown provider: \(FabIntake.clean(spec.provider, max: 50))")
        }
        return FabFeedBuild(feed: FabFeed(source: source, accept: accept, query: query, poll: poll), shown: shown)
    }
}
