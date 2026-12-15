import Foundation
// CYaml is a target of Yams, not a declared product: it imports only because SwiftPM lets transitive modules through.
// Review on every Yams upgrade (the version is pinned in Package.swift).
import CYaml
import Yams
import CollieCore
import CollieProtocol

/// A herd as YAML or JSON (untrusted text) to a `HerdDoc`. Walks Yams' nodes rather than `Decodable`, so every error
/// names its line and nothing unknown is dropped; every scalar is text unless its field says otherwise.
enum HerdYAML {
    /// Deeper than any herd: Yams composes (and hashes keys) recursively.
    static let maxDepth = 32

    static func parse(_ text: String) throws(ProtocolError) -> HerdDoc {
        guard text.utf8.count <= HerdFormat.maxBytes else {
            throw ProtocolError(code: .invalidArgs, message: tr("rebanho: arquivo grande demais (máximo \(HerdFormat.maxBytes / 1024) KiB)",
                                                                "herd: file too large (max \(HerdFormat.maxBytes / 1024) KiB)"))
        }
        var s = text.replacingOccurrences(of: "\r\n", with: "\n")
        if s.unicodeScalars.first == "\u{FEFF}" { s.unicodeScalars.removeFirst() }
        try scan(s)
        let root: Node?
        do { root = try Yams.compose(yaml: s) } catch { throw syntax(error) }
        guard let root else { throw bad(1, tr("documento vazio", "empty document")) }
        return try document(root)
    }

    // MARK: before composing

    /// Over libyaml's events, so nothing is built yet: refuses anchors and aliases (an alias expands, exponentially when
    /// nested), explicit tags, too deep a nesting and a second document.
    private static func scan(_ text: String) throws(ProtocolError) {
        let bytes = Array(text.utf8)
        let problem: (line: Int, what: String)? = bytes.withUnsafeBufferPointer { buffer in
            var parser = yaml_parser_t()
            guard yaml_parser_initialize(&parser) == 1 else { return (1, tr("sem memória", "out of memory")) }
            defer { yaml_parser_delete(&parser) }
            yaml_parser_set_encoding(&parser, YAML_UTF8_ENCODING)
            yaml_parser_set_input_string(&parser, buffer.baseAddress, buffer.count)
            var depth = 0, documents = 0
            while true {
                var event = yaml_event_t()
                guard yaml_parser_parse(&parser, &event) == 1 else {
                    return (parser.problem_mark.line + 1, parser.problem.map { String(cString: $0) } ?? "YAML")
                }
                defer { yaml_event_delete(&event) }
                var anchored = false, tagged = false
                switch event.type {
                case YAML_STREAM_END_EVENT: return nil
                case YAML_DOCUMENT_START_EVENT: documents += 1
                case YAML_ALIAS_EVENT: anchored = true
                case YAML_SCALAR_EVENT: anchored = event.data.scalar.anchor != nil; tagged = event.data.scalar.tag != nil
                case YAML_SEQUENCE_START_EVENT:
                    anchored = event.data.sequence_start.anchor != nil; tagged = event.data.sequence_start.tag != nil; depth += 1
                case YAML_MAPPING_START_EVENT:
                    anchored = event.data.mapping_start.anchor != nil; tagged = event.data.mapping_start.tag != nil; depth += 1
                case YAML_SEQUENCE_END_EVENT, YAML_MAPPING_END_EVENT: depth -= 1
                default: break
                }
                let line = event.start_mark.line + 1
                if anchored { return (line, tr("âncoras e apelidos (& e *) não são aceitos", "anchors and aliases (& and *) are not accepted")) }
                if tagged { return (line, tr("tags (! e !!) não são aceitas", "tags (! and !!) are not accepted")) }
                if depth > maxDepth { return (line, tr("aninhamento fundo demais", "nested too deep")) }
                if documents > 1 { return (line, tr("um documento só", "a single document only")) }
            }
        }
        if let problem { throw bad(problem.line, problem.what) }
    }

    // MARK: errors

    private static func bad(_ line: Int, _ what: String) -> ProtocolError {
        ProtocolError(code: .invalidArgs, message: HerdFormat.printable(tr("rebanho: linha \(line): \(what)", "herd: line \(line): \(what)")))
    }
    private static func bad(_ node: Node, _ what: String) -> ProtocolError { bad(node.mark?.line ?? 1, what) }

    /// Yams' own description quotes the file; only the line and the problem are kept.
    private static func syntax(_ error: any Error) -> ProtocolError {
        switch error as? YamlError {
        case .duplicatedKeysInMapping(_, let context): bad(context.mark.line, tr("chave repetida", "duplicate key"))
        case .scanner(_, let problem, let mark, _), .parser(_, let problem, let mark, _), .composer(_, let problem, let mark, _):
            bad(mark.line, problem)
        default: bad(1, tr("YAML inválido", "invalid YAML"))
        }
    }

    private static func unknown(_ key: String, _ node: Node) -> ProtocolError {
        bad(node, tr("chave desconhecida '\(key.prefix(40))'", "unknown key '\(key.prefix(40))'"))
    }

    // MARK: nodes

    /// A key with nothing after it is the same as no key.
    private static func absent(_ n: Node) -> Bool { n.scalar.map { $0.style == .plain && $0.string.isEmpty } ?? false }

    /// The pairs of a mapping in document order; keys are unique text (`1` and `"1"` are the same key).
    private static func pairs(_ n: Node) throws(ProtocolError) -> [(key: String, at: Node, value: Node)] {
        if absent(n) { return [] }
        guard let mapping = n.mapping else { throw bad(n, tr("esperava chaves e valores", "expected keys and values")) }
        var seen = Set<String>(), out: [(String, Node, Node)] = []
        for (k, v) in mapping {
            let key = try text(k)
            guard seen.insert(key).inserted else { throw bad(k, tr("chave repetida '\(key.prefix(40))'", "duplicate key '\(key.prefix(40))'")) }
            out.append((key, k, v))
        }
        return out
    }

    private static func items(_ n: Node) throws(ProtocolError) -> [Node] {
        if absent(n) { return [] }
        guard let sequence = n.sequence else { throw bad(n, tr("esperava uma lista", "expected a list")) }
        return Array(sequence)
    }

    private static func text(_ n: Node) throws(ProtocolError) -> String {
        guard let s = n.scalar else { throw bad(n, tr("esperava um texto", "expected a text")) }
        return s.string
    }

    private static func isBool(_ s: Node.Scalar) -> Bool { s.style == .plain && (s.string == "true" || s.string == "false") }
    private static func number(_ s: Node.Scalar) -> Double? {
        guard s.style == .plain, s.string.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/) != nil,
              let v = Double(s.string), v.isFinite else { return nil }
        return v
    }

    private static func bool(_ n: Node) throws(ProtocolError) -> Bool {
        if absent(n) { return false }
        guard let s = n.scalar, isBool(s) else { throw bad(n, tr("esperava true ou false", "expected true or false")) }
        return s.string == "true"
    }

    /// A text, a `{file}`, or a list of both.
    private static func texts(_ n: Node) throws(ProtocolError) -> [HerdText] {
        if absent(n) { return [] }
        guard let sequence = n.sequence else { return [try piece(n)] }
        var out: [HerdText] = []
        for item in sequence { out.append(try piece(item)) }
        return out
    }

    private static func piece(_ n: Node) throws(ProtocolError) -> HerdText {
        if let s = n.scalar { return .inline(s.string) }
        let p = try pairs(n)
        guard p.count == 1, p[0].key == "file" else { throw bad(n, tr("esperava um texto ou {file: caminho}", "expected a text or {file: path}")) }
        let path = try text(p[0].value)
        guard HerdFormat.printable(path) == path else {   // the same `clean` as a command or a name
            throw bad(p[0].value, tr("caminho de {file} com caracteres de controle ou invisíveis", "{file} path has control or invisible characters"))
        }
        return .file(path)
    }

    // MARK: document

    private static func document(_ root: Node) throws(ProtocolError) -> HerdDoc {
        var doc = HerdDoc(name: ""), named = false
        for (key, at, value) in try pairs(root) {
            switch key {
            case "name": if !absent(value) { doc.name = try text(value); named = true }
            case "summary": doc.summary = try text(value)
            case "paddock": doc.wantsPaddock = try bool(value)
            case "folder": if !absent(value) { doc.folder = try text(value) }
            case "context": doc.context = try texts(value)
            case "terminals": for t in try pairs(value) { doc.terminals.append(try terminal(t.key, t.at, t.value)) }
            case "panels": for p in try pairs(value) { doc.panels.append(try panel(p.key, p.at, p.value)) }
            case "leashes":
                for leash in try items(value) {
                    var ends: [String] = []
                    for end in try items(leash) { ends.append(try text(end)) }
                    doc.leashes.append(ends)
                }
            default: throw unknown(key, at)
            }
        }
        guard named else { throw bad(root, tr("falta 'name'", "missing 'name'")) }
        return doc
    }

    private static func terminal(_ name: String, _ at: Node, _ node: Node) throws(ProtocolError) -> HerdDocTerminal {
        var t = HerdDocTerminal(key: name, preset: .shell), agent = false, promptKey: String?
        for (key, keyNode, value) in try pairs(node) {
            switch key {
            case "agent":
                guard let preset = Preset(rawValue: try text(value)) else {
                    throw bad(value, tr("agente desconhecido (shell, claude, codex, cursor ou custom)", "unknown agent (shell, claude, codex, cursor or custom)"))
                }
                t.preset = preset; agent = true
            case "command": if !absent(value) { t.command = try text(value) }
            case "shepherd": t.isShepherd = try bool(value)
            case "rules": t.rules = try texts(value)
            case "context": t.context = try texts(value)
            case "prompt", "role":
                if let promptKey { throw bad(keyNode, tr("'\(promptKey)' e '\(key)' são o mesmo campo", "'\(promptKey)' and '\(key)' are the same field")) }
                promptKey = key
                if !absent(value) { t.prompt = try text(value) }
            case "frame": t.frame = try frame(value)
            default: throw unknown(key, keyNode)
            }
        }
        guard agent else { throw bad(at, tr("'\(name.prefix(40))': falta 'agent'", "'\(name.prefix(40))': missing 'agent'")) }
        return t
    }

    private static func panel(_ name: String, _ at: Node, _ node: Node) throws(ProtocolError) -> HerdPanel {
        var p = HerdPanel(key: name, pluginId: "")
        for (key, keyNode, value) in try pairs(node) {
            switch key {
            case "plugin": p.pluginId = try text(value)
            case "placement":
                guard let placement = PanelPlacement(rawValue: try text(value)) else { throw bad(value, tr("placement desconhecido", "unknown placement")) }
                p.placement = placement
            case "state": for s in try pairs(value) { p.state[s.key] = try json(s.value) }
            case "frame": p.frame = try frame(value)
            default: throw unknown(key, keyNode)
            }
        }
        guard !p.pluginId.isEmpty else { throw bad(at, tr("'\(name.prefix(40))': falta 'plugin'", "'\(name.prefix(40))': missing 'plugin'")) }
        return p
    }

    private static func frame(_ node: Node) throws(ProtocolError) -> HerdFrame? {
        if absent(node) { return nil }
        var v: [String: Double] = [:]
        for (key, keyNode, value) in try pairs(node) {
            guard ["x", "y", "w", "h"].contains(key) else { throw unknown(key, keyNode) }
            guard let n = value.scalar.flatMap(number) else { throw bad(value, tr("esperava um número", "expected a number")) }
            v[key] = n
        }
        guard let x = v["x"], let y = v["y"], let w = v["w"], let h = v["h"] else {
            throw bad(node, tr("frame precisa de x, y, w e h", "frame needs x, y, w and h"))
        }
        return HerdFrame(x: x, y: y, w: w, h: h)
    }

    /// A panel's `state` is free-form, so here the plain scalars have JSON's types.
    private static func json(_ node: Node) throws(ProtocolError) -> JSONValue {
        if let s = node.scalar {
            if s.style == .plain, ["", "~", "null"].contains(s.string) { return .null }
            if isBool(s) { return .bool(s.string == "true") }
            return number(s).map(JSONValue.number) ?? .string(s.string)
        }
        if node.sequence != nil {
            var out: [JSONValue] = []
            for item in try items(node) { out.append(try json(item)) }
            return .array(out)
        }
        var out: [String: JSONValue] = [:]
        for p in try pairs(node) { out[p.key] = try json(p.value) }
        return .object(out)
    }
}
