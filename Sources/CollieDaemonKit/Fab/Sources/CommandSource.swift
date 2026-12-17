import Foundation
import CollieCore
import CollieProtocol

enum FabProcess {
    static let extraPath = ["/opt/homebrew/bin", "/usr/local/bin"]

    static func cleanEnv(_ user: [String: String]) -> [String: String] {
        var env = user.filter { RouterLoopHost.checkEnvKeys.contains($0.key) }
        let dirs = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        env["PATH"] = (dirs + extraPath.filter { !dirs.contains($0) }).joined(separator: ":")
        return env
    }

    static func checkArgv(_ argv: [String]) throws(ProtocolError) {
        guard let head = argv.first, !head.isEmpty, !head.hasPrefix("-"), !head.contains("="),
              !argv.contains(where: { $0.contains("\u{0}") }) else {
            throw ProtocolError(code: .invalidArgs, message: tr("comando inválido", "invalid command"))
        }
    }

    static func run(_ argv: [String], cwd: URL, stdin: Data?, timeout: Duration,
                    env: [String: String]) async throws(ProtocolError) -> ProcessResult {
        try checkArgv(argv)
        return try await exec(URL(fileURLWithPath: "/usr/bin/env"), argv, cwd: cwd, stdin: stdin, timeout: timeout, env: env)
    }

    static func raw(_ executable: URL, _ args: [String], cwd: URL, stdin: Data?, timeout: Duration,
                    env: [String: String], add: [String: String] = [:]) async throws(ProtocolError) -> ProcessResult {
        guard !args.contains(where: { $0.contains("\u{0}") }) else {
            throw ProtocolError(code: .invalidArgs, message: tr("comando inválido", "invalid command"))
        }
        return try await BoundedProcess.run(executable: executable, args: args, in: cwd,
                                            env: cleanEnv(env).merging(add) { $1 }, timeout: timeout, cap: FabLimits.output, stdin: stdin)
    }

    static func exec(_ executable: URL, _ args: [String], cwd: URL, stdin: Data?, timeout: Duration,
                     env: [String: String], add: [String: String] = [:]) async throws(ProtocolError) -> ProcessResult {
        let result = try await raw(executable, args, cwd: cwd, stdin: stdin, timeout: timeout, env: env, add: add)
        guard result.status == 0 else {
            let why = FabIntake.clean(result.stderr, max: 200)
            throw ProtocolError(code: .unavailable, message: tr("o comando saiu com \(result.status): \(why)", "the command exited with \(result.status): \(why)"))
        }
        guard !result.truncated else {
            throw ProtocolError(code: .unavailable, message: tr("a saída do comando passou do limite", "the command output went past the limit"))
        }
        return result
    }

    static func items(from data: Data) throws(ProtocolError) -> [FabItem] {
        struct Lenient: Decodable { let item: FabItem?; init(from d: Decoder) throws { item = try? FabItem(from: d) } }
        struct Wrapped: Decodable { let items: [Lenient] }
        let decoder = JSONDecoder()
        if let list = try? decoder.decode([Lenient].self, from: data) { return list.compactMap(\.item) }
        if let wrapped = try? decoder.decode(Wrapped.self, from: data) { return wrapped.items.compactMap(\.item) }
        throw ProtocolError(code: .unavailable, message: tr("a fonte devolveu um JSON que não é uma lista de itens", "the source returned JSON that is not a list of items"))
    }

    static func payload(_ op: String, query: String? = nil, item: FabItem? = nil, event: String? = nil, result: String? = nil, note: String? = nil) -> Data {
        struct Body: Encodable { var op: String; var query: String?; var item: FabItem?; var event: String?; var result: String?; var note: String? }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(Body(op: op, query: query, item: item, event: event, result: result, note: note))) ?? Data("{}".utf8)
    }
}

struct CommandSource: FabSource {
    struct Commands: Sendable, Equatable {
        var list: [String]
        var claim: [String]?
        var report: [String]?
        var close: [String]?
        var discover: [String]?
        init(list: [String], claim: [String]? = nil, report: [String]? = nil, close: [String]? = nil, discover: [String]? = nil) {
            self.list = list; self.claim = claim; self.report = report; self.close = close; self.discover = discover
        }
    }

    let commands: Commands
    let cwd: URL
    let timeout: Duration
    let env: [String: String]

    init(commands: Commands, cwd: URL, timeout: Duration = .seconds(60), env: [String: String] = ProcessInfo.processInfo.environment) {
        self.commands = commands; self.cwd = cwd; self.timeout = timeout; self.env = env
    }

    func discover() async throws -> FabDiscovery {
        guard let argv = commands.discover else { return FabDiscovery() }
        let out = try await FabProcess.run(argv, cwd: cwd, stdin: FabProcess.payload("discover"), timeout: timeout, env: env)
        guard let found = try? JSONDecoder().decode(FabDiscovery.self, from: out.stdoutData) else {
            throw ProtocolError(code: .unavailable, message: tr("discover devolveu um JSON inválido", "discover returned invalid JSON"))
        }
        return found
    }

    func list(query: String) async throws -> [FabItem] {
        let out = try await FabProcess.run(commands.list, cwd: cwd, stdin: FabProcess.payload("list", query: query), timeout: timeout, env: env)
        return try FabProcess.items(from: out.stdoutData)
    }

    func claim(_ item: FabItem) async throws {
        guard let argv = commands.claim else { return }
        _ = try await FabProcess.run(argv, cwd: cwd, stdin: FabProcess.payload("claim", item: item), timeout: timeout, env: env)
    }

    func report(_ item: FabItem, _ event: FabStatusEvent) async throws {
        guard let argv = commands.report else { return }
        _ = try await FabProcess.run(argv, cwd: cwd, stdin: FabProcess.payload("report", item: item, event: event.rawValue), timeout: timeout, env: env)
    }

    func report(_ item: FabItem, _ event: FabStatusEvent, word: String?, note: String) async throws {
        guard let argv = commands.report else { return }
        let text = FabIntake.clean(note, max: FabLimits.note)
        guard !text.isEmpty else { return }
        let body = FabProcess.payload("report", item: item, event: event.rawValue, note: text)
        _ = try await FabProcess.run(argv, cwd: cwd, stdin: body, timeout: timeout, env: env)
    }

    func close(_ item: FabItem, _ result: FabCloseResult) async throws {
        guard let argv = commands.close else { return }
        _ = try await FabProcess.run(argv, cwd: cwd, stdin: FabProcess.payload("close", item: item, result: result.rawValue), timeout: timeout, env: env)
    }
}
