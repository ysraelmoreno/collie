import Foundation
import CYaml
import Yams
import CollieCore
import CollieProtocol

enum HerdYAML: YAMLReading {
    static var noun: (pt: String, en: String) { ("rebanho", "herd") }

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
        guard HerdFormat.printable(path) == path else {
            throw bad(p[0].value, tr("caminho de {file} com caracteres de controle ou invisíveis", "{file} path has control or invisible characters"))
        }
        return .file(path)
    }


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
