import Foundation
import CollieProtocol

/// cr-1: the typed TypeScript API (`.d.ts`) of Collie's commands, generated from `CommandSpec` (pure, no execution).
/// `work.task.add` -> `collie.work.taskAdd(args)`; a one-word command (`ask`) sits on `collie` itself (`collie.ask`),
/// listed in the index as the namespace `collie`. Shape: `declare const collie: { work: { taskAdd(...): ... } }`, so a
/// reserved word is a valid member name (`collie.artifact.new`). Visibility is `MCPSchema.tools`': only `exposedToMCP`,
/// `shepherdOnly` only for the Shepherd, `MCPSchema.ownerOnlyParams` left out of the type.
public enum DtsGenerator {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let message: String
        public var description: String { message }
    }

    /// One generated function. `namespace` is `collie` for one-word commands.
    public struct Function: Equatable, Sendable {
        public let command: String, namespace: String, name: String, summary: String
        /// Members of the namespace object, two-space indented, ending in `;`.
        public let declaration: String
        public var path: String { namespace == top ? "collie.\(name)" : "collie.\(namespace).\(name)" }
    }

    /// Key of the one-word commands in the index and in `namespace(...)`.
    public static let top = "collie"

    /// Command name -> plug-in id of the external plug-ins (`source != .builtIn`) in `PluginRegistry.all`.
    public static func externalPlugins() -> [String: String] {
        Dictionary(PluginRegistry.all.filter { $0.source != .builtIn }.flatMap { p in p.commands.map { ($0.name, p.id) } },
                   uniquingKeysWith: { a, _ in a })
    }

    /// The visible functions, sorted by namespace then name. Throws on a name that is no identifier after the
    /// camelCase or that collides with another (never silenced).
    public static func functions(_ specs: [CommandSpec], shepherd: Bool = false, external: [String: String] = [:]) throws -> [Function] {
        var seen: [String: String] = [:]   // path -> command
        var out: [Function] = []
        for c in specs where c.exposedToMCP && (shepherd || !c.shepherdOnly) {
            let parts = c.name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            let ns = parts.count == 1 ? top : try identifier(camel(parts[0]), of: c.name)
            let name = try identifier(camel(parts.count == 1 ? parts[0] : parts.dropFirst().joined(separator: "-")), of: c.name)
            if parts.count > 1, ns == top { throw Failure(message: "'\(c.name)': the namespace '\(top)' is reserved for one-word commands") }
            let f = Function(command: c.name, namespace: ns, name: name, summary: text(c.summary, external[c.name]),
                             declaration: declaration(c, name: name, external: external[c.name]))
            if let other = seen[f.path] { throw Failure(message: "'\(c.name)' and '\(other)' both become \(f.path)") }
            seen[f.path] = c.name
            out.append(f)
        }
        // a one-word command and a namespace of the same name collide on `collie.<x>`
        let namespaces = Set(out.map(\.namespace))
        if let clash = out.first(where: { $0.namespace == top && namespaces.contains($0.name) }) {
            throw Failure(message: "'\(clash.command)' collides with the namespace collie.\(clash.name)")
        }
        return out.sorted { ($0.namespace, $0.name) < ($1.namespace, $1.name) }
    }

    /// The whole `.d.ts`.
    public static func declaration(of fs: [Function]) -> String {
        let groups = Dictionary(grouping: fs, by: \.namespace)
        var body = groups[top].map { $0.map(\.declaration).joined(separator: "\n") + "\n" } ?? ""
        for ns in groups.keys.sorted() where ns != top { body += block(ns, groups[ns] ?? []) }
        return header + "declare const collie: {\n" + body + "};\n"
    }

    /// The declaration of one namespace (`collie` = the one-word commands); nil when it has no function.
    public static func namespace(_ ns: String, of fs: [Function]) -> String? {
        let mine = fs.filter { $0.namespace == ns }
        guard !mine.isEmpty else { return nil }
        let body = ns == top ? mine.map(\.declaration).joined(separator: "\n") + "\n" : block(ns, mine)
        return header + "declare const collie: {\n" + body + "};\n"
    }

    /// One line per namespace: its path, how many functions, their names (cut at 160 characters).
    public static func index(of fs: [Function]) -> String {
        let groups = Dictionary(grouping: fs, by: \.namespace)
        let lines = groups.keys.sorted().map { ns -> String in
            let names = (groups[ns] ?? []).map(\.name)
            let path = ns == top ? "collie" : "collie.\(ns)"
            let line = "\(path) (\(names.count) function\(names.count == 1 ? "" : "s")): " + names.joined(separator: ", ")
            return line.count > 160 ? String(line.prefix(159)) + "…" : line
        }
        return "Collie API index (\(fs.count) functions). collie_api {namespace} gives its declaration, {search} finds functions."
            + " Every function takes one object and returns Promise<any> (the daemon's JSON).\n" + lines.joined(separator: "\n") + "\n"
    }

    /// Functions whose command, path or summary contains `query` (case ignored), as one-line signatures.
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
