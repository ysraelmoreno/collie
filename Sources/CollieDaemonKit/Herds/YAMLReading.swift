import Foundation
import CYaml
import Yams
import CollieCore
import CollieProtocol

protocol YAMLReading {
    static var noun: (pt: String, en: String) { get }
}

extension YAMLReading {
    static func scan(_ text: String) throws(ProtocolError) {
        let bytes = Array(text.utf8)
        let maxDepth = 32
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

    static func bad(_ line: Int, _ what: String) -> ProtocolError {
        ProtocolError(code: .invalidArgs, message: HerdFormat.printable(tr("\(noun.pt): linha \(line): \(what)", "\(noun.en): line \(line): \(what)")))
    }
    static func bad(_ node: Node, _ what: String) -> ProtocolError { bad(node.mark?.line ?? 1, what) }

    static func syntax(_ error: any Error) -> ProtocolError {
        switch error as? YamlError {
        case .duplicatedKeysInMapping(_, let context): bad(context.mark.line, tr("chave repetida", "duplicate key"))
        case .scanner(_, let problem, let mark, _), .parser(_, let problem, let mark, _), .composer(_, let problem, let mark, _):
            bad(mark.line, problem)
        default: bad(1, tr("YAML inválido", "invalid YAML"))
        }
    }

    static func unknown(_ key: String, _ node: Node) -> ProtocolError {
        bad(node, tr("chave desconhecida '\(key.prefix(40))'", "unknown key '\(key.prefix(40))'"))
    }

    static func absent(_ n: Node) -> Bool { n.scalar.map { $0.style == .plain && $0.string.isEmpty } ?? false }

    static func pairs(_ n: Node) throws(ProtocolError) -> [(key: String, at: Node, value: Node)] {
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

    static func items(_ n: Node) throws(ProtocolError) -> [Node] {
        if absent(n) { return [] }
        guard let sequence = n.sequence else { throw bad(n, tr("esperava uma lista", "expected a list")) }
        return Array(sequence)
    }

    static func text(_ n: Node) throws(ProtocolError) -> String {
        guard let s = n.scalar else { throw bad(n, tr("esperava um texto", "expected a text")) }
        return s.string
    }

    static func isBool(_ s: Node.Scalar) -> Bool { s.style == .plain && (s.string == "true" || s.string == "false") }
    static func number(_ s: Node.Scalar) -> Double? {
        guard s.style == .plain, s.string.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/) != nil,
              let v = Double(s.string), v.isFinite else { return nil }
        return v
    }

    static func bool(_ n: Node) throws(ProtocolError) -> Bool {
        if absent(n) { return false }
        guard let s = n.scalar, isBool(s) else { throw bad(n, tr("esperava true ou false", "expected true or false")) }
        return s.string == "true"
    }
}
