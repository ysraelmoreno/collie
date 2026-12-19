import Foundation
import CryptoKit
import CollieCore
import CollieProtocol

struct GitHubSource: FabSource {
    struct Labels: Sendable, Equatable {
        var started: String?
        var inProgress: String?
        var needsHuman: String?
        var failed: String?
        var done: String?

        init(started: String? = nil, inProgress: String? = nil, needsHuman: String? = nil, failed: String? = nil, done: String? = nil) {
            self.started = started; self.inProgress = inProgress; self.needsHuman = needsHuman; self.failed = failed; self.done = done
        }

        func name(_ event: FabStatusEvent) -> String? {
            switch event {
            case .started: started
            case .inProgress: inProgress
            case .needsHuman: needsHuman
            case .failed: failed
            case .done: done
            }
        }

        var all: [String] { FabStatusEvent.allCases.compactMap(name) }
    }

    static let listFields = "number,title,body,labels,author,url"

    static func comment(_ event: FabStatusEvent) -> String {
        switch event {
        case .started: tr("Collie: tarefa reivindicada.", "Collie: task claimed.")
        case .inProgress: tr("Collie: em andamento.", "Collie: in progress.")
        case .needsHuman: tr("Collie: aguardando uma pessoa.", "Collie: waiting for a person.")
        case .failed: tr("Collie: não foi possível concluir.", "Collie: could not be completed.")
        case .done: tr("Collie: concluída.", "Collie: done.")
        }
    }

    let repo: String?
    let labels: Labels
    let claimLabels: FabLabelEdit
    let cwd: URL
    let gh: URL?
    let timeout: Duration
    let env: [String: String]
    let limit: Int
    let searchPath: [String]

    init(repo: String? = nil, labels: Labels = Labels(), claim: FabLabelEdit = FabLabelEdit(), cwd: URL, gh: URL? = nil,
         timeout: Duration = .seconds(60), env: [String: String] = ProcessInfo.processInfo.environment, limit: Int = 100,
         searchPath: [String] = FabProcess.extraPath) {
        self.repo = repo; self.labels = labels; self.claimLabels = claim; self.cwd = cwd; self.gh = gh; self.timeout = timeout; self.env = env; self.limit = limit
        self.searchPath = searchPath
    }

    func discover() async throws -> FabDiscovery {
        let args = ["label", "list", "--json", "name", "--limit", "200"] + (try repoArgs())
        let names = try decode([Named].self, from: try await run(args)).map(\.name)
        let found = names.prefix(FabLimits.discovered).map { FabIntake.clean($0, max: FabLimits.discoveredText) }.filter { !$0.isEmpty }
        return FabDiscovery(statuses: found, labels: found, fields: [], capabilities: ["claim", "report", "close"])
    }

    func list(query: String) async throws -> [FabItem] {
        var args = ["issue", "list", "--state", "open", "--limit", String(limit), "--json", Self.listFields]
        if !query.isEmpty { args.append("--search=\(query)") }
        args += try repoArgs()
        let taken = Set(labels.all).union(claimLabels.add)
        return try decode([Issue].self, from: try await run(args)).compactMap { (issue: Issue) -> FabItem? in
            guard issue.labels.allSatisfy({ !taken.contains($0.name) }) else { return nil }
            return issue.item
        }
    }

    func claim(_ item: FabItem) async throws {
        try await relabel(item, add: claimLabels.add, remove: claimLabels.remove)
        try await apply(item, .started)
    }

    func relabel(_ item: FabItem, add: [String], remove: [String]) async throws {
        let add = Self.names(add), remove = Self.names(remove).filter { !add.contains($0) }
        guard !add.isEmpty || !remove.isEmpty else { return }
        var args = ["issue", "edit", try number(item)]
        for name in add { args.append("--add-label=" + name) }
        for name in remove { args.append("--remove-label=" + name) }
        _ = try await run(args + (try repoArgs()))
    }

    /// `gh label create` for each valid name, in order; the ones that already exist are skipped. Returns the ones created.
    func createLabels(_ names: [String]) async throws(ProtocolError) -> [String] {
        var created: [String] = []
        for name in Self.names(names) where !name.hasPrefix("-") {   // a leading "-" would be read as a gh flag
            do { _ = try await run(["label", "create", name] + (try repoArgs())) } catch {
                if error.message.lowercased().contains("already exists") { continue }
                throw error
            }
            created.append(name)
        }
        return created
    }

    static func names(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { FabValidator.isLabel($0) && seen.insert($0).inserted }
    }

    func report(_ item: FabItem, _ event: FabStatusEvent) async throws {
        try await apply(item, event)
    }

    func report(_ item: FabItem, _ event: FabStatusEvent, word: String?, note: String) async throws {
        let text = FabIntake.clean(note, max: FabLimits.note)
        guard !text.isEmpty else { return }
        _ = try await run(["issue", "comment", try number(item), "--body", text] + (try repoArgs()))
    }

    func close(_ item: FabItem, _ result: FabCloseResult) async throws {
        switch result {
        case .done:
            let number = try number(item)
            try await edit(number, .done)
            _ = try await run(["issue", "close", number, "--reason", "completed", "--comment", Self.comment(.done)] + (try repoArgs()))
        case .failed: try await apply(item, .failed)
        case .deferred: try await apply(item, .needsHuman)
        }
    }

    private func apply(_ item: FabItem, _ event: FabStatusEvent) async throws {
        let number = try number(item)
        try await edit(number, event)
        _ = try await run(["issue", "comment", number, "--body", Self.comment(event)] + (try repoArgs()))
    }

    private func edit(_ number: String, _ event: FabStatusEvent) async throws {
        guard let add = labels.name(event) else { return }
        var args = ["issue", "edit", number, "--add-label", add]
        for other in Set(labels.all).subtracting([add]).sorted() { args += ["--remove-label", other] }
        _ = try await run(args + (try repoArgs()))
    }

    private func number(_ item: FabItem) throws(ProtocolError) -> String {
        guard !item.id.isEmpty, item.id.count <= 10, item.id.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw ProtocolError(code: .invalidArgs, message: tr("id de issue inválido", "invalid issue id"))
        }
        return item.id
    }

    private func repoArgs() throws(ProtocolError) -> [String] {
        guard let repo else { return [] }
        let ok = repo.range(of: #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil
        guard ok, !repo.hasPrefix("-"), !repo.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw ProtocolError(code: .invalidArgs, message: tr("repositório inválido: use dono/nome", "invalid repository: use owner/name"))
        }
        return ["--repo", repo]
    }

    private func executable() throws(ProtocolError) -> URL {
        if let gh { return gh }
        let dirs = (env["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init) + searchPath
        for dir in dirs {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("gh")
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        throw ProtocolError(code: .unavailable, message: tr("gh não encontrado: instale o GitHub CLI e rode gh auth login", "gh not found: install the GitHub CLI and run gh auth login"))
    }

    private func run(_ args: [String]) async throws(ProtocolError) -> Data {
        let result = try await FabProcess.raw(try executable(), args, cwd: cwd, stdin: nil, timeout: timeout, env: env,
                                               add: ["GH_PROMPT_DISABLED": "1", "NO_COLOR": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1"])
        guard result.status == 0 else { throw failure(result) }
        guard !result.truncated else {
            throw ProtocolError(code: .unavailable, message: tr("a saída do gh passou do limite", "the gh output went past the limit"))
        }
        return result.stdoutData
    }

    private func failure(_ result: ProcessResult) -> ProtocolError {
        let text = result.stderr.lowercased()
        let why = FabIntake.clean(result.stderr, max: 200)
        if result.status == 4 || text.contains("gh auth login") || text.contains("not logged in") || text.contains("authentication") {
            return ProtocolError(code: .unavailable, message: tr("gh sem login: rode gh auth login", "gh is not logged in: run gh auth login"))
        }
        if text.contains("no git remotes") || text.contains("could not determine base repo") || text.contains("not a git repository") {
            return ProtocolError(code: .unavailable, message: tr("o projeto não tem remoto do GitHub: \(why)", "the project has no GitHub remote: \(why)"))
        }
        return ProtocolError(code: .unavailable, message: tr("o gh saiu com \(result.status): \(why)", "gh exited with \(result.status): \(why)"))
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws(ProtocolError) -> T {
        guard let value = try? JSONDecoder().decode(type, from: data) else {
            throw ProtocolError(code: .unavailable, message: tr("o gh devolveu um JSON inesperado", "gh returned unexpected JSON"))
        }
        return value
    }

    private struct Named: Decodable { let name: String }

    private struct Issue: Decodable {
        struct Author: Decodable { let login: String? }
        let number: Int
        let title: String?
        let body: String?
        let labels: [Named]
        let author: Author?
        let url: String?

        var item: FabItem {
            let title = title ?? "", body = body ?? ""
            let digest = SHA256.hash(data: Data((title + "\u{0}" + body).utf8)).map { String(format: "%02x", $0) }.joined()
            return FabItem(id: String(number), title: title, body: body, labels: labels.map(\.name), url: url,
                            author: author?.login, version: String(digest.prefix(16)))
        }
    }
}
