import Foundation
import CollieProtocol

/// cr-1: the typed TypeScript API (`.d.ts`) of Collie's commands, generated from `CommandSpec` (pure, no execution).
/// The namespace is the command's first word, the function the rest in camelCase (`work.task.add` ->
/// `collie.work.taskAdd(args)`, hyphens too: `artifact.import-claude` -> `importClaude`). A one-word command is the call
/// signature of its namespace (`ask` -> `collie.ask(args)`, beside `ask.result` -> `collie.ask.result(args)`). Shape:
/// `declare const collie: { work: { taskAdd(...): ... } }`, so a reserved word is a valid member (`collie.artifact.new`).
/// Visibility is `MCPSchema.tools`': only `exposedToMCP`, `shepherdOnly` only for the Shepherd,
/// `MCPSchema.ownerOnlyParams` left out of the type.
public enum DtsGenerator {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let message: String
        public var description: String { message }
    }

    /// One generated function. `name` is empty for a one-word command (the namespace's call signature).
    public struct Function: Equatable, Sendable {
        public let command: String, namespace: String, name: String, summary: String
        /// A member of the namespace object, two-space indented, ending in `;`.
        public let declaration: String
        public var path: String { name.isEmpty ? "collie.\(namespace)" : "collie.\(namespace).\(name)" }
    }

    /// Command name -> plug-in id of the external plug-ins (`source != .builtIn`) in `PluginRegistry.all`.
    public static func externalPlugins() -> [String: String] {
        Dictionary(PluginRegistry.all.filter { $0.source != .builtIn }.flatMap { p in p.commands.map { ($0.name, p.id) } },
                   uniquingKeysWith: { a, _ in a })
    }

    /// The visible functions, sorted by namespace then name (the call signature first). Throws on a name that is no
    /// identifier after the camelCase or that collides with another (never silenced). An external plug-in's bad
    /// function is left out instead (`catalog` says which).
    public static func functions(_ specs: [CommandSpec], shepherd: Bool = false, external: [String: String] = [:]) throws -> [Function] {
        try catalog(specs, shepherd: shepherd, external: external).functions
    }

    /// The functions and one warning per external plug-in function left out.
    public struct Catalog: Sendable {
        public let functions: [Function], warnings: [String]
    }

    /// cr-2b: a malformed external plug-in (a name that is no identifier, or a collision) costs only its own
    /// function, with a warning; the built-in commands still throw. Built-ins go first, so a plug-in never pushes one out.
    public static func catalog(_ specs: [CommandSpec], shepherd: Bool = false, external: [String: String] = [:]) throws -> Catalog {
        var seen: [String: String] = [:]   // path -> command
        var out: [Function] = [], warnings: [String] = []
        let visible = specs.filter { $0.exposedToMCP && (shepherd || !$0.shepherdOnly) }
        for c in visible.filter({ external[$0.name] == nil }) + visible.filter({ external[$0.name] != nil }) {
            do {
                let f = try function(c, external: external[c.name])
                if let other = seen[f.path] { throw Failure(message: "'\(c.name)' and '\(other)' both become \(f.path)") }
                seen[f.path] = c.name
                out.append(f)
            } catch let e as Failure {
                guard let plugin = external[c.name] else { throw e }
                warnings.append(String(text("left out of plug-in \(plugin): \(e.message)", nil).prefix(300)))
            }
        }
        return Catalog(functions: out.sorted { ($0.namespace, $0.name) < ($1.namespace, $1.name) }, warnings: warnings)
    }

    private static func function(_ c: CommandSpec, external: String?) throws -> Function {
        let parts = c.name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.contains(where: \.isEmpty) { throw Failure(message: "'\(c.name)' has an empty part") }
        let ns = try identifier(camel(parts[0]), of: c.name)
        let name = parts.count == 1 ? "" : try identifier(camel(parts.dropFirst().joined(separator: "-")), of: c.name)
        return Function(command: c.name, namespace: ns, name: name, summary: text(c.summary, external),
                        declaration: declaration(c, name: name, external: external))
    }

    /// The whole `.d.ts`.
    public static func declaration(of fs: [Function]) -> String {
        let groups = Dictionary(grouping: fs, by: \.namespace)
        return header + "declare const collie: {\n" + groups.keys.sorted().map { block($0, groups[$0] ?? []) }.joined() + "};\n"
    }

    /// The declaration of one namespace; nil when it has no function.
    /// cr-2c: `collie_api`'s answer: index, one namespace or a search over the specs this terminal sees. A malformed
    /// external plug-in loses only its own function, said once per function (cr-2b).
    public static func answer(namespace ns: String?, search q: String?, specs: [CommandSpec], shepherd: Bool,
                              external: [String: String]) -> (text: String, isError: Bool) {
        let catalog: Catalog
        do { catalog = try self.catalog(specs, shepherd: shepherd, external: external) } catch { return ("internal: \(error)", true) }
        let fs = catalog.functions, note = catalog.warnings.map { "// warning: \($0)\n" }.joined()
        if let ns, !ns.isEmpty {
            guard let d = namespace(ns, of: fs) else { return (note + "invalidArgs: no namespace '\(ns)'; call collie_api with no argument for the index", true) }
            return (note + d, false)
        }
        if let q, !q.isEmpty { return (note + search(q, in: fs), false) }
        return (note + index(of: fs), false)
    }

    public static func namespace(_ ns: String, of fs: [Function]) -> String? {
        let mine = fs.filter { $0.namespace == ns }
        return mine.isEmpty ? nil : header + "declare const collie: {\n" + block(ns, mine) + "};\n"
    }

    /// One line per namespace: its path, how many functions, their names (`()` = the namespace itself; cut at 160).
    public static func index(of fs: [Function]) -> String {
        let groups = Dictionary(grouping: fs, by: \.namespace)
        let lines = groups.keys.sorted().map { ns -> String in
            let names = (groups[ns] ?? []).map { $0.name.isEmpty ? "()" : $0.name }
            let line = "collie.\(ns) (\(names.count) function\(names.count == 1 ? "" : "s")): " + names.joined(separator: ", ")
            return line.count > 160 ? String(line.prefix(159)) + "…" : line
        }
        return "Collie API index (\(fs.count) functions). collie_api {namespace} gives its declaration, {search} finds functions."
            + " Every function takes one object and returns Promise<any> (the daemon's JSON).\n" + lines.joined(separator: "\n") + "\n"
    }

    /// Functions whose command, path or summary contains `query` (case ignored), one line each: path and summary.
    public static func search(_ query: String, in fs: [Function]) -> String {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        let hits = q.isEmpty ? [] : fs.filter { [$0.command, $0.path, $0.summary].contains { $0.lowercased().contains(q) } }
        guard !hits.isEmpty else { return "no function matches '\(query)'\n" }
        return hits.map { "\($0.path): \($0.summary)" }.joined(separator: "\n") + "\n"
    }

    // MARK: - private

    private static let header = "// Collie API (generated from the command catalog). Every call returns Promise<any>: the daemon's JSON.\n"
    static func isIdentifier(_ s: String) -> Bool {
        guard let f = s.unicodeScalars.first, f.isASCII, CharacterSet.letters.contains(f) || f == "_" || f == "$" else { return false }
        return s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "$") }
    }

    private static func block(_ ns: String, _ fs: [Function]) -> String {
        "  \(ns): {\n" + fs.map { indent($0.declaration) }.joined(separator: "\n") + "\n  };\n"
    }
    private static func indent(_ s: String) -> String {
        s.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }.joined(separator: "\n")
    }

    /// `task-add` / `import-claude` -> `taskAdd` / `importClaude`.
    static func camel(_ s: String) -> String {
        let words = s.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        return words.enumerated().map { i, w in i == 0 ? w : w.prefix(1).uppercased() + w.dropFirst() }.joined()
    }
    private static func identifier(_ s: String, of command: String) throws -> String {
        guard isIdentifier(s) else {
            throw Failure(message: "'\(command)' gives '\(s)', not a TypeScript identifier")
        }
        return s
    }

    /// Author text of an external plug-in is data: marked and cut like `MCPSchema.tools`. One line, and never closes
    /// the comment it sits in.
    private static func text(_ s: String, _ plugin: String?) -> String {
        let t = plugin.map { String(("[plug-in \($0)] " + s).prefix(200)) } ?? s
        return t.replacingOccurrences(of: "*/", with: "*\\/").components(separatedBy: .newlines).joined(separator: " ")
    }

    /// A member name that is no identifier (`dry-run`) as a string literal, escaped.
    private static func quoted(_ s: String) -> String {
        let e = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .components(separatedBy: .newlines).joined(separator: "\\n")
        return "\"\(e)\""
    }

    private static func declaration(_ c: CommandSpec, name: String, external: String?) -> String {
        let params = c.params.filter { !(MCPSchema.ownerOnlyParams[c.name]?.contains($0.name) ?? false) }
        var s = "  /** \(text(c.summary, external)) */\n"
        guard !params.isEmpty else { return s + "  \(name)(): Promise<any>;" }
        s += "  \(name)(args\(params.contains(where: \.required) ? "" : "?"): {\n"
        for p in params {
            let type = switch p.kind { case .int: "number"; case .flag: "boolean"; case .list: "string[]"; default: "string" }
            let key = isIdentifier(p.name) ? p.name : quoted(p.name)
            if !p.help.isEmpty { s += "    /** \(text(p.help, external)) */\n" }
            s += "    \(key)\(p.required ? "" : "?"): \(type);\n"
        }
        return s + "  }): Promise<any>;"
    }
}
