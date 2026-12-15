import Foundation
import CollieProtocol

/// A piece of rules or context as written: the text itself, or a `{file}` of the project.
public enum HerdText: Codable, Sendable, Equatable { case inline(String), file(String) }

public struct HerdDocTerminal: Codable, Sendable, Equatable {
    public var key: String
    public var preset: Preset
    public var command: String?     // custom only
    public var isShepherd: Bool
    public var rules: [HerdText]
    public var context: [HerdText]
    public var prompt: String?
    public var frame: HerdFrame?
    public init(key: String, preset: Preset, command: String? = nil, isShepherd: Bool = false, rules: [HerdText] = [],
                context: [HerdText] = [], prompt: String? = nil, frame: HerdFrame? = nil) {
        self.key = key; self.preset = preset; self.command = command; self.isShepherd = isShepherd
        self.rules = rules; self.context = context; self.prompt = prompt; self.frame = frame
    }
}

/// The authoring document of a herd (YAML or JSON): `{file}` references kept, nothing resolved or validated.
public struct HerdDoc: Codable, Sendable, Equatable {
    public var name: String
    public var summary: String
    public var wantsPaddock: Bool
    public var folder: String?
    public var context: [HerdText]
    public var terminals: [HerdDocTerminal]
    public var panels: [HerdPanel]
    public var leashes: [[String]]
    public init(name: String, summary: String = "", wantsPaddock: Bool = false, folder: String? = nil, context: [HerdText] = [],
                terminals: [HerdDocTerminal] = [], panels: [HerdPanel] = [], leashes: [[String]] = []) {
        self.name = name; self.summary = summary; self.wantsPaddock = wantsPaddock; self.folder = folder
        self.context = context; self.terminals = terminals; self.panels = panels; self.leashes = leashes
    }

    /// A resolved herd as a document: every text inline (a `.collieherd`, a factory one, a save of the canvas).
    public init(_ h: Herd) {
        func texts(_ s: String?) -> [HerdText] { s.map { [.inline($0)] } ?? [] }
        self.init(name: h.name, summary: h.summary, wantsPaddock: h.wantsPaddock, folder: h.folder, context: texts(h.context),
                  terminals: h.terminals.map { t in
                      HerdDocTerminal(key: t.key, preset: t.preset, command: t.command, isShepherd: t.isShepherd, rules: texts(t.rules),
                                      context: texts(t.context), prompt: t.role, frame: t.frame)
                  }, panels: h.panels, leashes: h.leashes)
    }

    public var usesFiles: Bool {
        (context + terminals.flatMap { $0.rules + $0.context }).contains { if case .file = $0 { true } else { false } }
    }

    public func yaml() -> String { Self.block(tree, indent: "") }
    public func json() -> String { Self.flow(tree, indent: "") + "\n" }
}

extension HerdDoc {
    // MARK: comments

    /// Whether a YAML (or JSON) text has a comment: a `#` at the start of a line or after a blank, outside quoted scalars
    /// and `|`/`>` blocks. Yams drops comments, so it cannot tell.
    public static func hasComment(_ text: String) -> Bool {
        var quote: Character?
        var blockIndent: Int?
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let indent = line.prefix { $0 == " " }.count
            if let b = blockIndent {
                if indent > b || indent == line.count { continue }
                blockIndent = nil
            }
            var previous: Character?          // the last character that is not a blank
            var blank = true                  // the line start, or the character before is a blank
            var escaped = false
            for c in line {
                if let q = quote {
                    if escaped { escaped = false }
                    else if q == "\"", c == "\\" { escaped = true }
                    else if c == q { quote = nil; previous = c }   // `''` closes and opens again
                    blank = false
                    continue
                }
                if c == " " || c == "\t" { blank = true; continue }
                if c == "#", blank { return true }
                if c == "\"" || c == "'", previous.map({ ":-[{,?'".contains($0) }) ?? true { quote = c }
                else if c == "|" || c == ">", blank, previous == ":" || previous == "-" {
                    // the block's lines are indented past its key (past the dash when it has none)
                    var column = indent, rest = line.dropFirst(indent)
                    while rest.hasPrefix("- "), let first = rest.dropFirst(2).first, first != "|", first != ">" {
                        rest = rest.dropFirst(2); column += 2
                    }
                    blockIndent = column
                }
                previous = c
                blank = false
            }
        }
        return false
    }
}

// MARK: - writer

extension HerdDoc {
    /// The document in key order, shared by both writers.
    private indirect enum Node {
        case literal(String)            // number, bool or null, the same in YAML and JSON
        case word(String)               // a key-like value, bare in YAML when no reader would take it for another type
        case text(String)
        case list([Node], inline: Bool)
        case map([(String, Node)], inline: Bool)
    }

    private var tree: Node {
        var root: [(String, Node)] = [("name", .text(name))]
        if !summary.isEmpty { root.append(("summary", .text(summary))) }
        if wantsPaddock { root.append(("paddock", .literal("true"))) }
        if let folder { root.append(("folder", .text(folder))) }
        if !context.isEmpty { root.append(("context", Self.texts(context))) }
        if !terminals.isEmpty { root.append(("terminals", .map(terminals.map { ($0.key, Self.node($0)) }, inline: false))) }
        if !panels.isEmpty { root.append(("panels", .map(panels.map { ($0.key, Self.node($0)) }, inline: false))) }
        if !leashes.isEmpty {
            root.append(("leashes", .list(leashes.map { .list($0.map(Node.word), inline: true) }, inline: true)))
        }
        return .map(root, inline: false)
    }

    private static func node(_ t: HerdDocTerminal) -> Node {
        var m: [(String, Node)] = [("agent", .word(t.preset.rawValue))]
        if let c = t.command { m.append(("command", .text(c))) }
        if t.isShepherd { m.append(("shepherd", .literal("true"))) }
        if !t.rules.isEmpty { m.append(("rules", texts(t.rules))) }
        if !t.context.isEmpty { m.append(("context", texts(t.context))) }
        if let p = t.prompt { m.append(("prompt", .text(p))) }
        if let f = t.frame { m.append(("frame", node(f))) }
        return .map(m, inline: false)
    }

    private static func node(_ p: HerdPanel) -> Node {
        var m: [(String, Node)] = [("plugin", .text(p.pluginId)), ("placement", .word(p.placement.rawValue))]
        if !p.state.isEmpty { m.append(("state", node(JSONValue.object(p.state)))) }
        if let f = p.frame { m.append(("frame", node(f))) }
        return .map(m, inline: false)
    }

    private static func node(_ f: HerdFrame) -> Node {
        .map([("x", number(f.x)), ("y", number(f.y)), ("w", number(f.w)), ("h", number(f.h))], inline: true)
    }

    private static func node(_ v: JSONValue) -> Node {
        switch v {
        case .null: .literal("null")
        case .bool(let b): .literal(b ? "true" : "false")
        case .number(let n): number(n)
        case .string(let s): .text(s)
        case .array(let a): .list(a.map { node($0) }, inline: true)
        case .object(let o): .map(o.sorted { $0.key < $1.key }.map { ($0.key, node($0.value)) }, inline: true)
        }
    }

    private static func number(_ v: Double) -> Node {
        guard v.isFinite else { return .literal("null") }
        return .literal(Int(exactly: v).map(String.init) ?? String(v))
    }

    /// One item goes without a list.
    private static func texts(_ t: [HerdText]) -> Node {
        let nodes: [Node] = t.map {
            switch $0 {
            case .inline(let s): .text(s)
            case .file(let path): .map([("file", .text(path))], inline: true)
            }
        }
        return nodes.count == 1 ? nodes[0] : .list(nodes, inline: false)
    }

    // MARK: YAML

    /// The lines of a block map or list, each ending in a newline.
    private static func block(_ n: Node, indent: String) -> String {
        switch n {
        case .map(let m, _):
            m.map { indent + yamlKey($0.0) + ":" + value($0.1, indent: indent) }.joined()
        case .list(let l, _):
            l.map { indent + "-" + value($0, indent: indent) }.joined()
        default:
            indent + flow(n) + "\n"
        }
    }

    /// What follows `key:` or `-`, newline included.
    private static func value(_ n: Node, indent: String) -> String {
        let inner = indent + "  "
        switch n {
        case .map(_, inline: false), .list(_, inline: false):
            return "\n" + block(n, indent: inner)
        case .text(let s) where fitsBlock(s):
            let lines = s.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "\n" : inner + $0 + "\n" }
            return " |-\n" + lines.joined()
        default:
            return " " + flow(n) + "\n"
        }
    }

    private static func flow(_ n: Node) -> String {
        switch n {
        case .literal(let s): s
        case .word(let s): isBare(s) ? s : quoted(s)
        case .text(let s): quoted(s)
        case .list(let l, _): "[" + l.map { flow($0) }.joined(separator: ", ") + "]"
        case .map(let m, _): "{" + m.map { yamlKey($0.0) + ": " + flow($0.1) }.joined(separator: ", ") + "}"
        }
    }

    /// Inside `state` any string can be a key, so those are quoted like the rest of the flow value.
    private static func yamlKey(_ s: String) -> String { isBare(s) ? s : quoted(s) }

    private static func isBare(_ s: String) -> Bool {
        guard let first = s.utf8.first, (97...122).contains(first) else { return false }
        return s.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            && !["true", "false", "yes", "no", "on", "off", "null"].contains(s)
    }

    /// Whether a `|-` block gives back exactly `s`: several lines, no trailing newline or blank last line, no leading
    /// blank that would be taken for indentation, no leading tab and nothing that has to be escaped.
    private static func fitsBlock(_ s: String) -> Bool {
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 1, let first = lines.first, let last = lines.last else { return false }
        return !first.isEmpty && first.unicodeScalars.first != " " && !last.allSatisfy { $0 == " " }
            && !lines.contains { $0.first == "\t" }
            && s.unicodeScalars.allSatisfy { $0 == "\n" || $0 == "\t" || !needsEscape($0) }
    }

    // MARK: JSON and quoted strings

    /// Line breaks and non-printables a YAML reader would fold or refuse (more than JSON asks to escape).
    private static func needsEscape(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0..<0x20, 0x7F...0x9F, 0x2028, 0x2029, 0xFEFF, 0xFFFE, 0xFFFF: true
        default: false
        }
    }

    /// A string literal that is valid JSON and a YAML double-quoted scalar.
    private static func quoted(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if needsEscape(u) { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }

    /// Indented JSON; the nodes YAML writes inline stay on one line.
    private static func flow(_ n: Node, indent: String) -> String {
        let inner = indent + "  "
        func wrap(_ open: String, _ items: [String], _ close: String) -> String {
            open + "\n" + items.map { inner + $0 }.joined(separator: ",\n") + "\n" + indent + close
        }
        switch n {
        case .map(let m, inline: false): return wrap("{", m.map { quoted($0.0) + ": " + flow($0.1, indent: inner) }, "}")
        case .list(let l, inline: false): return wrap("[", l.map { flow($0, indent: inner) }, "]")
        case .map(let m, _): return "{" + m.map { quoted($0.0) + ": " + flow($0.1, indent: inner) }.joined(separator: ", ") + "}"
        case .list(let l, _): return "[" + l.map { flow($0, indent: inner) }.joined(separator: ", ") + "]"
        case .literal(let s): return s
        case .word(let s), .text(let s): return quoted(s)
        }
    }
}
