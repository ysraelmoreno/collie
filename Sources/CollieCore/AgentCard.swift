import Foundation
import CollieProtocol

// cd1-1: the pure core of the cards agents generate (schema v1). Text → value or one stable error with the field's
// path. The JSON is hostile input (CLI, daemon and app all read it): this is the only door, the value that leaves it is
// already cleaned and limited, and it carries no authority (buttons name an action of a closed list).

/// A validated card. Built only by `parse` and `applying(update:)`.
public struct AgentCardSpec: Sendable, Equatable {
    public enum Kind: String, Sendable { case card, process }
    public let kind: Kind
    /// Already cleaned (≤ 120 characters, one line).
    public let title: String
    /// Empty in `.process`.
    public let nodes: [AgentCardNode]
    /// Only in `.process`.
    public let process: AgentCardProcess?

    public static let maxBytes = 65536
    public static let maxUpdateBytes = 16384
    public static let maxDepth = 8
    public static let maxNodes = 32

    public static func parse(_ data: Data) -> Result<AgentCardSpec, AgentCardError> {
        do throws(AgentCardError) { return .success(try AgentCardParser.spec(data)) } catch { return .failure(error) }
    }

    /// `{ "v": 1, "nodes": { "<id>": { <data fields> } } }`: atomic (one bad node refuses all of it).
    public func applying(update data: Data) -> Result<AgentCardSpec, AgentCardError> {
        do throws(AgentCardError) { return .success(try AgentCardParser.update(self, data)) } catch { return .failure(error) }
    }

    init(kind: Kind, title: String, nodes: [AgentCardNode], process: AgentCardProcess?) {
        self.kind = kind; self.title = title; self.nodes = nodes; self.process = process
    }
}

public struct AgentCardNode: Sendable, Equatable {
    public let id: String
    public let body: Body
    /// The node's JSON as received: an update replaces fields here and validates the whole node again.
    let raw: [String: JSONValue]

    public enum TextStyle: String, Sendable, CaseIterable { case body, caption, heading }
    public enum StatusState: String, Sendable, CaseIterable { case idle, running, ok, warn, fail }
    public enum ChartStyle: String, Sendable, CaseIterable { case line, bar }
    public struct Series: Sendable, Equatable {
        public let name: String
        public let points: [Double]
        public init(name: String, points: [Double]) { self.name = name; self.points = points }
    }
    public struct FormField: Sendable, Equatable {
        public enum Kind: String, Sendable, CaseIterable { case text, multiline, number, bool, choice }
        public let id: String
        public let label: String
        public let kind: Kind
        public let required: Bool
        /// Only (and never empty) in `.choice`.
        public let options: [String]
        public let placeholder: String?
        public init(id: String, label: String, kind: Kind, required: Bool = false, options: [String] = [], placeholder: String? = nil) {
            self.id = id; self.label = label; self.kind = kind; self.required = required; self.options = options
            self.placeholder = placeholder
        }
    }
    public struct Button: Sendable, Equatable {
        public let id: String
        public let label: String
        public let action: AgentCardAction
        public init(id: String, label: String, action: AgentCardAction) { self.id = id; self.label = label; self.action = action }
    }
    public struct CheckItem: Sendable, Equatable {
        public let id: String
        public let label: String
        public let checked: Bool
        public init(id: String, label: String, checked: Bool = false) { self.id = id; self.label = label; self.checked = checked }
    }

    public enum Body: Sendable, Equatable {
        case text(String, style: TextStyle)
        case status(label: String, state: StatusState, detail: String?)
        case list(items: [String], ordered: Bool)
        case table(columns: [String], rows: [[String]])
        case code(String, language: String?)
        case progress(label: String, value: Double, total: Double)
        case chart(style: ChartStyle, series: [Series], labels: [String])
        /// Submitting is always `notify-agent` with the values as data.
        case form(fields: [FormField], submit: String)
        case buttons([Button])
        /// Checking or unchecking is `notify-agent`.
        case checklist([CheckItem])
    }

    public static func == (a: AgentCardNode, b: AgentCardNode) -> Bool { a.id == b.id && a.body == b.body }
}

public struct AgentCardProcess: Sendable, Equatable {
    public enum Show: String, Sendable, CaseIterable { case state, port, health, log }
    /// The App id (`.collie/apps/<id>/`); its existence and approval are checked by slice 4.
    public let app: String
    public let show: [Show]
    public let logLines: Int
    public let actions: [AgentCardAction]
}

public struct AgentCardError: Error, Sendable, Equatable {
    /// Stable (`card.too_large` …): tests and the agent match on it.
    public let code: String
    /// `nodes[3].items[0].label`; `""` for the top (and for the byte checks, made before any path exists).
    public let path: String
    public var message: String

    init(_ code: String, _ path: String, _ pt: String, _ en: String) {
        self.code = code; self.path = path; self.message = tr(pt, en)
    }

    /// cd2-1: an error the daemon's card registry raises (`card.too_many_cards`), in the same shape as the parser's.
    public init(code: String, path: String = "", pt: String, en: String) { self.init(code, path, pt, en) }

    static func tooLarge(_ n: Int, _ max: Int) -> Self {
        let kib = max / 1024
        return .init("card.too_large", "", "card: a spec tem \(n) bytes; o máximo é \(max) (\(kib) KiB)",
                     "card: the spec is \(n) bytes; the maximum is \(max) (\(kib) KiB)")
    }
    static func badJSON(_ n: Int) -> Self {
        .init("card.bad_json", "", "card: JSON inválido perto do byte \(n)", "card: invalid JSON near byte \(n)")
    }
    static func tooDeep(_ p: String) -> Self {
        let at = p.isEmpty ? "/" : p
        return .init("card.too_deep", p, "card: aninhamento maior que 8 em \(at)", "card: nesting deeper than 8 at \(at)")
    }
    static func notObject(_ p: String) -> Self {
        let at = p.isEmpty ? "/" : p
        return .init("card.not_object", p, "card: \(at) deve ser um objeto", "card: \(at) must be an object")
    }
    static func badVersion(_ p: String, _ v: String) -> Self {
        .init("card.bad_version", p, "card: \(p): versão \(v) não suportada; use 1", "card: \(p): version \(v) is not supported; use 1")
    }
    static func unknownKind(_ k: String) -> Self {
        .init("card.unknown_kind", "kind", "card: kind: \"\(k)\" não existe; use \"card\" ou \"process\"",
              "card: kind: \"\(k)\" does not exist; use \"card\" or \"process\"")
    }
    static func missing(_ p: String) -> Self {
        .init("card.missing_field", p, "card: falta o campo obrigatório \(p)", "card: the required field \(p) is missing")
    }
    static func unknownField(_ p: String) -> Self {
        .init("card.unknown_field", p, "card: \(p): campo desconhecido", "card: \(p): unknown field")
    }
    static func notAllowed(_ p: String, _ k: String) -> Self {
        .init("card.field_not_allowed", p, "card: \(p) não vale em kind \"\(k)\"", "card: \(p) is not allowed in kind \"\(k)\"")
    }
    static func badType(_ p: String, _ t: (pt: String, en: String)) -> Self {
        .init("card.bad_type", p, "card: \(p) deve ser \(t.pt)", "card: \(p) must be \(t.en)")
    }
    static func badValue(_ p: String, _ x: String, _ list: String) -> Self {
        .init("card.bad_value", p, "card: \(p): valor \"\(x)\" fora dos permitidos (\(list))",
              "card: \(p): value \"\(x)\" is not one of (\(list))")
    }
    static func unknownNode(_ p: String, _ t: String) -> Self {
        if t == "process" {
            return .init("card.unknown_node", p, "card: \(p): tipo de nó \"process\" não existe; use \"kind\": \"process\" no topo",
                         "card: \(p): node type \"process\" does not exist; use \"kind\": \"process\" at the top")
        }
        return .init("card.unknown_node", p, "card: \(p): tipo de nó \"\(t)\" não existe", "card: \(p): node type \"\(t)\" does not exist")
    }
    static func badID(_ p: String) -> Self {
        .init("card.bad_id", p, "card: \(p): id inválido (use [a-z0-9_-], até 32, começando por letra ou dígito)",
              "card: \(p): invalid id (use [a-z0-9_-], up to 32, starting with a letter or digit)")
    }
    static func duplicateID(_ p: String, _ i: String) -> Self {
        .init("card.duplicate_id", p, "card: \(p): o id \"\(i)\" já existe neste card", "card: \(p): the id \"\(i)\" already exists in this card")
    }
    static func tooManyNodes(_ n: Int) -> Self {
        .init("card.too_many_nodes", "nodes", "card: nodes tem \(n) nós; o máximo é 32", "card: nodes has \(n) nodes; the maximum is 32")
    }
    static func tooManyItems(_ p: String, _ n: Int, _ m: Int) -> Self {
        .init("card.too_many_items", p, "card: \(p) tem \(n) itens; o máximo é \(m)", "card: \(p) has \(n) items; the maximum is \(m)")
    }
    static func tooLong(_ p: String, _ m: Int) -> Self {
        .init("card.field_too_long", p, "card: \(p) passa de \(m) caracteres", "card: \(p) is longer than \(m) characters")
    }
    static func badShape(_ p: String, _ n: Int, _ m: Int) -> Self {
        .init("card.bad_shape", p, "card: \(p) tem \(n) células; a tabela tem \(m) colunas", "card: \(p) has \(n) cells; the table has \(m) columns")
    }
    static func unknownAction(_ p: String, _ a: String) -> Self {
        .init("card.unknown_action", p, "card: \(p): a ação \"\(a)\" não existe", "card: \(p): the action \"\(a)\" does not exist")
    }
    static func actionNotAllowed(_ p: String, _ a: String) -> Self {
        .init("card.action_not_allowed", p, "card: \(p): a ação \"\(a)\" só vale em kind \"process\"",
              "card: \(p): the action \"\(a)\" is only allowed in kind \"process\"")
    }
    static func badURL(_ p: String) -> Self {
        .init("card.bad_url", p, "card: \(p) não é uma URL", "card: \(p) is not a URL")
    }
    static func notLoopback(_ p: String) -> Self {
        .init("card.url_not_loopback", p, "card: \(p): só http(s) para 127.0.0.1, localhost ou ::1, sem usuário, porta 1–65535",
              "card: \(p): only http(s) to 127.0.0.1, localhost or ::1, no user, port 1–65535")
    }
    static func badUpdate(_ p: String) -> Self {
        .init("card.bad_update", p, "card: update: \(p) não pode mudar", "card: update: \(p) cannot change")
    }
    static func unknownID(_ p: String) -> Self {
        .init("card.unknown_id", p, "card: update: \(p): não há nó com esse id", "card: update: \(p): there is no node with this id")
    }
}

// MARK: - Parser

private typealias E = AgentCardError
private let tString = (pt: "uma string", en: "a string")
private let tNumber = (pt: "um número", en: "a number")
private let tInteger = (pt: "um número inteiro", en: "an integer")
private let tBool = (pt: "um booleano", en: "a boolean")
private let tArray = (pt: "uma lista", en: "an array")

/// One JSON object read at a path. Keys are visited in a fixed order (JSON objects have none), so the first error is
/// always the same one.
private struct Fields {
    let o: [String: JSONValue]
    let path: String

    func p(_ k: String) -> String { path.isEmpty ? k : "\(path).\(k)" }
    func has(_ k: String) -> Bool { o[k] != nil }

    func only(_ allowed: [String]) throws(E) {
        for k in o.keys.sorted() where !allowed.contains(k) { throw .unknownField(p(k)) }
    }
    func string(_ k: String) throws(E) -> String? {
        guard let v = o[k] else { return nil }
        guard case .string(let s) = v else { throw .badType(p(k), tString) }
        return s
    }
    /// Absent or `""` is `card.missing_field`.
    func required(_ k: String) throws(E) -> String {
        guard let s = try string(k), !s.isEmpty else { throw .missing(p(k)) }
        return s
    }
    func bool(_ k: String) throws(E) -> Bool? {
        guard let v = o[k] else { return nil }
        guard case .bool(let b) = v else { throw .badType(p(k), tBool) }
        return b
    }
    func number(_ k: String) throws(E) -> Double? {
        guard let v = o[k] else { return nil }
        guard case .number(let d) = v else { throw .badType(p(k), tNumber) }
        guard d.isFinite else { throw .badValue(p(k), "\(d)", "finito") }
        return d
    }
    /// `3.0` is 3; `3.5` is not an integer.
    func int(_ k: String) throws(E) -> Int? {
        guard let d = try number(k) else { return nil }
        guard d == d.rounded(), abs(d) < 1e15 else { throw .badType(p(k), tInteger) }
        return Int(d)
    }
    func array(_ k: String) throws(E) -> [JSONValue]? {
        guard let v = o[k] else { return nil }
        guard case .array(let a) = v else { throw .badType(p(k), tArray) }
        return a
    }
    func object(_ k: String) throws(E) -> Fields? {
        guard let v = o[k] else { return nil }
        return try Self.at(v, p(k))
    }
    /// One case of `T`, by its raw value; the error lists `T.allCases` in declaration order.
    func oneOf<T: RawRepresentable & CaseIterable>(_ k: String, default d: T?) throws(E) -> T where T.RawValue == String {
        guard let s = try string(k) else {
            if let d { return d }
            throw .missing(p(k))
        }
        guard let v = T(rawValue: s) else {
            throw .badValue(p(k), AgentCardText.clean(s, limit: 40, lines: 1), T.allCases.map(\.rawValue).joined(separator: ", "))
        }
        return v
    }

    static func at(_ v: JSONValue, _ path: String) throws(E) -> Fields {
        guard case .object(let o) = v else { throw .notObject(path) }
        return Fields(o: o, path: path)
    }
}

private func elementString(_ v: JSONValue, _ path: String) throws(E) -> String {
    guard case .string(let s) = v else { throw .badType(path, tString) }
    return s
}

/// A label or identifier text: over the limit is an error (the agent must know).
private func label(_ raw: String, _ path: String, max: Int) throws(E) -> String {
    let s = AgentCardText.clean(raw, lines: 1)
    guard !s.isEmpty else { throw .missing(path) }
    guard s.count <= max else { throw .tooLong(path, max) }
    return s
}

/// A required body text (cut at `limit`, not refused): empty **after** cleaning (only zero-width, bidi or control
/// scalars) is `card.missing_field`, as in `label`.
private func bodyText(_ raw: String, _ path: String, limit: Int = .max, lines: Int) throws(E) -> String {
    let s = AgentCardText.clean(raw, limit: limit, lines: lines)
    guard !s.isEmpty else { throw .missing(path) }
    return s
}

/// `^[a-z0-9][a-z0-9_-]{0,31}$`, on the raw text (an invisible scalar makes it invalid, it is not cleaned away).
private func validID(_ s: String) -> Bool {
    let u = Array(s.unicodeScalars)
    guard (1...32).contains(u.count) else { return false }
    func ok(_ c: Unicode.Scalar, first: Bool) -> Bool {
        ("a"..."z").contains(c) || ("0"..."9").contains(c) || (!first && (c == "_" || c == "-"))
    }
    return ok(u[0], first: true) && u.dropFirst().allSatisfy { ok($0, first: false) }
}

private func readID(_ f: Fields) throws(E) -> String {
    guard let s = try f.string("id") else { throw .missing(f.p("id")) }
    guard validID(s) else { throw .badID(f.p("id")) }
    return s
}

/// `^[a-z0-9][a-z0-9-]{0,62}$`: the id of `.collie/apps/<id>/`.
private func validAppID(_ s: String) -> Bool {
    let u = Array(s.unicodeScalars)
    guard (1...63).contains(u.count) else { return false }
    func ok(_ c: Unicode.Scalar, first: Bool) -> Bool { ("a"..."z").contains(c) || ("0"..."9").contains(c) || (!first && c == "-") }
    return ok(u[0], first: true) && u.dropFirst().allSatisfy { ok($0, first: false) }
}

private func validLanguage(_ s: String) -> Bool {
    let u = Array(s.unicodeScalars)
    return (1...20).contains(u.count) && u.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || "+#-".unicodeScalars.contains($0) }
}

fileprivate enum AgentCardParser {
    static let nodeTypes = ["text", "status", "list", "table", "code", "progress", "chart", "form", "buttons", "checklist"]
    static let topFields = ["v", "kind", "title", "nodes", "app", "show", "logLines", "actions"]
    static let processFields = ["app", "show", "logLines", "actions"]

    // MARK: bytes

    /// The deepest `{`/`[` outside strings is ≤ `max`, by one linear pass: refused before any recursive decoder.
    static func depthOK(_ d: Data, max: Int) -> Bool {
        var depth = 0, inString = false, escaped = false
        for b in d {
            if inString {
                if escaped { escaped = false } else if b == 0x5C { escaped = true } else if b == 0x22 { inString = false }
                continue
            }
            switch b {
            case 0x22: inString = true
            case 0x7B, 0x5B:
                depth += 1
                if depth > max { return false }
            case 0x7D, 0x5D: depth -= 1
            default: break
            }
        }
        return true
    }

    static func json(_ d: Data, max: Int) throws(AgentCardError) -> JSONValue {
        guard d.count <= max else { throw .tooLarge(d.count, max) }
        guard depthOK(d, max: AgentCardSpec.maxDepth) else { throw .tooDeep("") }
        let any: Any
        do { any = try JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) } catch {
            let n = (error as NSError).userInfo["NSJSONSerializationErrorIndex"] as? Int ?? 0
            throw AgentCardError.badJSON(n)
        }
        guard let v = value(any) else { throw .badJSON(0) }
        return v
    }

    /// `JSONSerialization` output → `JSONValue` (depth already ≤ 8, so the recursion is bounded). A JSON boolean is a
    /// `CFBoolean`, never a number.
    static func value(_ a: Any) -> JSONValue? {
        if a is NSNull { return .null }
        if let s = a as? String { return .string(s) }
        if let n = a as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        }
        if let arr = a as? [Any] {
            var out: [JSONValue] = []
            out.reserveCapacity(arr.count)
            for e in arr { guard let v = value(e) else { return nil }; out.append(v) }
            return .array(out)
        }
        if let obj = a as? [String: Any] {
            var out: [String: JSONValue] = [:]
            for (k, e) in obj { guard let v = value(e) else { return nil }; out[k] = v }
            return .object(out)
        }
        return nil
    }

    static func version(_ f: Fields) throws(AgentCardError) {
        guard let v = f.o["v"] else { throw .missing(f.p("v")) }
        guard case .number(let n) = v else { throw .badType(f.p("v"), tNumber) }
        guard n == 1 else { throw .badVersion(f.p("v"), n == n.rounded() && abs(n) < 1e15 ? "\(Int(n))" : "\(n)") }
    }

    // MARK: spec

    static func spec(_ data: Data) throws(AgentCardError) -> AgentCardSpec {
        let top = try Fields.at(try json(data, max: AgentCardSpec.maxBytes), "")
        try version(top)
        try top.only(topFields)
        let kindText = try top.required("kind")
        guard let kind = AgentCardSpec.Kind(rawValue: kindText) else {
            throw .unknownKind(AgentCardText.clean(kindText, limit: 40, lines: 1))
        }
        let title = try label(try top.required("title"), "title", max: 120)
        switch kind {
        case .card:
            for k in processFields where top.has(k) { throw .notAllowed(k, "card") }
            guard let list = try top.array("nodes"), !list.isEmpty else { throw .missing("nodes") }
            guard list.count <= AgentCardSpec.maxNodes else { throw .tooManyNodes(list.count) }
            var nodes: [AgentCardNode] = [], seen = Set<String>()
            for (i, v) in list.enumerated() {
                let f = try Fields.at(v, "nodes[\(i)]")
                let n = try node(f)
                guard seen.insert(n.id).inserted else { throw .duplicateID(f.p("id"), n.id) }
                nodes.append(n)
            }
            return AgentCardSpec(kind: .card, title: title, nodes: nodes, process: nil)
        case .process:
            if top.has("nodes") { throw .notAllowed("nodes", "process") }
            return AgentCardSpec(kind: .process, title: title, nodes: [], process: try process(top))
        }
    }

    static func process(_ top: Fields) throws(AgentCardError) -> AgentCardProcess {
        let app = try top.required("app")
        guard validAppID(app) else { throw .badValue("app", AgentCardText.clean(app, limit: 70, lines: 1), "^[a-z0-9][a-z0-9-]{0,62}$") }
        var show = AgentCardProcess.Show.allCases
        if let list = try top.array("show") {
            show = []
            for (i, v) in list.enumerated() {
                let p = "show[\(i)]"
                let s = try elementString(v, p)
                guard let item = AgentCardProcess.Show(rawValue: s) else {
                    throw .badValue(p, AgentCardText.clean(s, limit: 40, lines: 1), "state, port, health, log")
                }
                guard !show.contains(item) else { throw .duplicateID(p, s) }
                show.append(item)
            }
        }
        let logLines = try top.int("logLines") ?? 20
        guard (0...200).contains(logLines) else { throw .badValue("logLines", "\(logLines)", "0–200") }
        let allowed = AgentCardAction.table.compactMap { e in e.inProcess.map { (e.name, $0) } }
        var actions = allowed.map(\.1)
        if let list = try top.array("actions") {
            actions = []
            for (i, v) in list.enumerated() {
                let p = "actions[\(i)]"
                let s = try elementString(v, p)
                guard let a = allowed.first(where: { $0.0 == s })?.1 else {
                    let shown = AgentCardText.clean(s, limit: 40, lines: 1)
                    if AgentCardAction.names.contains(s) { throw .badValue(p, shown, allowed.map(\.0).joined(separator: ", ")) }
                    throw .unknownAction(p, shown)
                }
                guard !actions.contains(a) else { throw .duplicateID(p, s) }
                actions.append(a)
            }
        }
        return AgentCardProcess(app: app, show: show, logLines: logLines, actions: actions)
    }

    // MARK: nodes

    static func node(_ f: Fields) throws(AgentCardError) -> AgentCardNode {
        let id = try readID(f)
        guard let type = try f.string("type") else { throw .missing(f.p("type")) }
        guard nodeTypes.contains(type) else { throw .unknownNode(f.p("type"), AgentCardText.clean(type, limit: 40, lines: 1)) }
        let body: AgentCardNode.Body
        switch type {
        case "text":
            try f.only(["id", "type", "text", "style"])
            let text = try bodyText(try f.required("text"), f.p("text"), limit: 2000, lines: 40)
            let style: AgentCardNode.TextStyle = try f.oneOf("style", default: .body)
            body = .text(text, style: style)
        case "status":
            try f.only(["id", "type", "label", "state", "detail"])
            let l = try label(try f.required("label"), f.p("label"), max: 120)
            let state: AgentCardNode.StatusState = try f.oneOf("state", default: nil)
            let detail = try f.string("detail").map { AgentCardText.clean($0, limit: 300, lines: 3) }
            body = .status(label: l, state: state, detail: detail)
        case "list":
            try f.only(["id", "type", "items", "ordered"])
            guard let list = try f.array("items") else { throw .missing(f.p("items")) }
            guard list.count <= 100 else { throw .tooManyItems(f.p("items"), list.count, 100) }
            var items: [String] = []
            for (i, v) in list.enumerated() {
                let p = f.p("items[\(i)]")
                items.append(try bodyText(try elementString(v, p), p, limit: 300, lines: 3))
            }
            body = .list(items: items, ordered: try f.bool("ordered") ?? false)
        case "table": body = try table(f)
        case "code": body = try code(f)
        case "progress":
            try f.only(["id", "type", "label", "value", "total"])
            let l = try label(try f.required("label"), f.p("label"), max: 120)
            guard let value = try f.number("value") else { throw .missing(f.p("value")) }
            let total = try f.number("total") ?? 1
            guard total > 0, total <= 1e9 else { throw .badValue(f.p("total"), "\(total)", "0 < total ≤ 1e9") }
            guard value >= 0, value <= total else { throw .badValue(f.p("value"), "\(value)", "0…\(total)") }
            body = .progress(label: l, value: value, total: total)
        case "chart": body = try chart(f)
        case "form": body = try form(f)
        case "buttons": body = try buttons(f)
        default: body = try checklist(f)
        }
        return AgentCardNode(id: id, body: body, raw: f.o)
    }

    static func table(_ f: Fields) throws(AgentCardError) -> AgentCardNode.Body {
        try f.only(["id", "type", "columns", "rows"])
        guard let cols = try f.array("columns"), !cols.isEmpty else { throw .missing(f.p("columns")) }
        guard cols.count <= 8 else { throw .tooManyItems(f.p("columns"), cols.count, 8) }
        var columns: [String] = []
        for (i, v) in cols.enumerated() {
            let p = f.p("columns[\(i)]")
            columns.append(try label(try elementString(v, p), p, max: 60))
        }
        guard let list = try f.array("rows") else { throw .missing(f.p("rows")) }
        guard list.count <= 50 else { throw .tooManyItems(f.p("rows"), list.count, 50) }
        var rows: [[String]] = []
        for (i, v) in list.enumerated() {
            let p = f.p("rows[\(i)]")
            guard case .array(let cells) = v else { throw .badType(p, tArray) }
            guard cells.count == columns.count else { throw .badShape(p, cells.count, columns.count) }
            var row: [String] = []
            for (j, c) in cells.enumerated() {
                row.append(AgentCardText.clean(try elementString(c, "\(p)[\(j)]"), limit: 200, lines: 1))
            }
            rows.append(row)
        }
        return .table(columns: columns, rows: rows)
    }

    static func code(_ f: Fields) throws(AgentCardError) -> AgentCardNode.Body {
        try f.only(["id", "type", "code", "language"])
        let raw = try f.required("code")
        guard raw.utf8.count <= 16384 else { throw .tooLong(f.p("code"), 16384) }
        let unified = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard AgentCardText.lineCount(unified) <= 200 else { throw .tooLong(f.p("code"), 200) }
        let cleaned = AgentCardText.clean(unified, lines: 200, collapseBlank: false)
        guard !cleaned.isEmpty else { throw .missing(f.p("code")) }
        let lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.count > 400 ? String(line.prefix(399)) + String(AgentCardText.ellipsis) : String(line)
        }
        var language: String?
        if let l = try f.string("language") {
            guard validLanguage(l) else { throw .badValue(f.p("language"), AgentCardText.clean(l, limit: 40, lines: 1), "^[a-z0-9+#-]{1,20}$") }
            language = l
        }
        return .code(lines.joined(separator: "\n"), language: language)
    }

    static func chart(_ f: Fields) throws(AgentCardError) -> AgentCardNode.Body {
        try f.only(["id", "type", "style", "series", "labels"])
        let style: AgentCardNode.ChartStyle = try f.oneOf("style", default: nil)
        guard let list = try f.array("series"), !list.isEmpty else { throw .missing(f.p("series")) }
        guard list.count <= 4 else { throw .tooManyItems(f.p("series"), list.count, 4) }
        var series: [AgentCardNode.Series] = [], total = 0
        for (i, v) in list.enumerated() {
            let s = try Fields.at(v, f.p("series[\(i)]"))
            try s.only(["name", "points"])
            let name = try label(try s.required("name"), s.p("name"), max: 60)
            guard let pts = try s.array("points"), !pts.isEmpty else { throw .missing(s.p("points")) }
            guard pts.count <= 200 else { throw .tooManyItems(s.p("points"), pts.count, 200) }
            var points: [Double] = []
            for (j, pv) in pts.enumerated() {
                guard case .number(let d) = pv else { throw .badType(s.p("points[\(j)]"), tNumber) }
                guard d.isFinite else { throw .badValue(s.p("points[\(j)]"), "\(d)", "finito") }
                points.append(d)
            }
            total += points.count
            series.append(.init(name: name, points: points))
        }
        guard total <= 400 else { throw .tooManyItems(f.p("series"), total, 400) }
        var labels: [String] = []
        if let ls = try f.array("labels") {
            guard ls.count <= 200 else { throw .tooManyItems(f.p("labels"), ls.count, 200) }
            for (i, v) in ls.enumerated() {
                labels.append(AgentCardText.clean(try elementString(v, f.p("labels[\(i)]")), limit: 30, lines: 1))
            }
        }
        return .chart(style: style, series: series, labels: labels)
    }

    static func form(_ f: Fields) throws(AgentCardError) -> AgentCardNode.Body {
        try f.only(["id", "type", "fields", "submit"])
        guard let list = try f.array("fields"), !list.isEmpty else { throw .missing(f.p("fields")) }
        guard list.count <= 12 else { throw .tooManyItems(f.p("fields"), list.count, 12) }
        var fields: [AgentCardNode.FormField] = [], seen = Set<String>()
        for (i, v) in list.enumerated() {
            let ff = try Fields.at(v, f.p("fields[\(i)]"))
            try ff.only(["id", "label", "kind", "required", "options", "placeholder"])
            let id = try readID(ff)
            guard seen.insert(id).inserted else { throw .duplicateID(ff.p("id"), id) }
            let l = try label(try ff.required("label"), ff.p("label"), max: 120)
            let kind: AgentCardNode.FormField.Kind = try ff.oneOf("kind", default: nil)
            let required = try ff.bool("required") ?? false
            var options: [String] = []
            if kind == .choice {
                guard let os = try ff.array("options"), !os.isEmpty else { throw .missing(ff.p("options")) }
                guard os.count <= 20 else { throw .tooManyItems(ff.p("options"), os.count, 20) }
                for (j, ov) in os.enumerated() {
                    let p = ff.p("options[\(j)]")
                    let o = try label(try elementString(ov, p), p, max: 120)
                    guard !options.contains(o) else { throw .duplicateID(p, o) }
                    options.append(o)
                }
            } else if ff.has("options") {
                throw .notAllowed(ff.p("options"), kind.rawValue)
            }
            let placeholder = try ff.string("placeholder").map { AgentCardText.clean($0, limit: 120, lines: 1) }
            fields.append(.init(id: id, label: l, kind: kind, required: required, options: options, placeholder: placeholder))
        }
        guard let submit = try f.object("submit") else { throw .missing(f.p("submit")) }
        try submit.only(["label"])
        let s = try label(try submit.required("label"), submit.p("label"), max: 40)
        return .form(fields: fields, submit: s)
    }

    static func buttons(_ f: Fields) throws(AgentCardError) -> AgentCardNode.Body {
        try f.only(["id", "type", "actions"])
        guard let list = try f.array("actions"), !list.isEmpty else { throw .missing(f.p("actions")) }
        guard list.count <= 6 else { throw .tooManyItems(f.p("actions"), list.count, 6) }
        var out: [AgentCardNode.Button] = [], seen = Set<String>()
        for (i, v) in list.enumerated() {
            let b = try Fields.at(v, f.p("actions[\(i)]"))
            try b.only(["id", "label", "do", "url", "text"])
            let id = try readID(b)
            guard seen.insert(id).inserted else { throw .duplicateID(b.p("id"), id) }
            let l = try label(try b.required("label"), b.p("label"), max: 40)
            let name = try b.required("do")
            let shown = AgentCardText.clean(name, limit: 40, lines: 1)
            guard let entry = AgentCardAction.table.first(where: { $0.name == name }) else { throw .unknownAction(b.p("do"), shown) }
            guard entry.inCard else { throw .actionNotAllowed(b.p("do"), shown) }
            if name != "open-url", b.has("url") { throw .unknownField(b.p("url")) }
            if name != "copy", b.has("text") { throw .unknownField(b.p("text")) }
            let action: AgentCardAction
            switch name {
            case "open-url":
                let raw = try b.required("url")
                guard let url = AgentCardAction.loopbackURL(raw) else {
                    throw AgentCardAction.looksLikeURL(raw) ? AgentCardError.notLoopback(b.p("url")) : AgentCardError.badURL(b.p("url"))
                }
                action = .openURL(url)
            case "copy":
                let t = try bodyText(try b.required("text"), b.p("text"), lines: Int.max)
                guard t.count <= 4096 else { throw .tooLong(b.p("text"), 4096) }
                guard AgentCardText.lineCount(t) <= 100 else { throw .tooLong(b.p("text"), 100) }
                action = .copy(t)
            case "dismiss": action = .dismiss
            default: action = .notifyAgent
            }
            out.append(.init(id: id, label: l, action: action))
        }
        return .buttons(out)
    }

    static func checklist(_ f: Fields) throws(AgentCardError) -> AgentCardNode.Body {
        try f.only(["id", "type", "items"])
        guard let list = try f.array("items"), !list.isEmpty else { throw .missing(f.p("items")) }
        guard list.count <= 50 else { throw .tooManyItems(f.p("items"), list.count, 50) }
        var items: [AgentCardNode.CheckItem] = [], seen = Set<String>()
        for (i, v) in list.enumerated() {
            let c = try Fields.at(v, f.p("items[\(i)]"))
            try c.only(["id", "label", "checked"])
            let id = try readID(c)
            guard seen.insert(id).inserted else { throw .duplicateID(c.p("id"), id) }
            let l = try bodyText(try c.required("label"), c.p("label"), limit: 300, lines: 2)
            items.append(.init(id: id, label: l, checked: try c.bool("checked") ?? false))
        }
        return .checklist(items)
    }

    // MARK: update

    static func update(_ spec: AgentCardSpec, _ data: Data) throws(AgentCardError) -> AgentCardSpec {
        let top = try Fields.at(try json(data, max: AgentCardSpec.maxUpdateBytes), "update")
        for k in top.o.keys.sorted() where k != "v" && k != "nodes" { throw .badUpdate(top.p(k)) }
        try version(top)
        guard spec.kind == .card else { throw .badUpdate("update") }
        guard let changes = try top.object("nodes") else { throw .missing(top.p("nodes")) }
        var nodes = spec.nodes
        for (id, value) in changes.o.sorted(by: { $0.key < $1.key }) {
            let p = changes.p(id)
            guard let i = nodes.firstIndex(where: { $0.id == id }) else {
                throw .unknownID(validID(id) ? p : changes.p(AgentCardText.clean(id, limit: 40, lines: 1)))
            }
            let change = try Fields.at(value, p)
            for k in ["id", "type"] where change.has(k) { throw .badUpdate(change.p(k)) }
            var raw = nodes[i].raw
            for (k, v) in change.o { raw[k] = v }
            let n = try node(Fields(o: raw, path: p))
            nodes[i] = n
        }
        return AgentCardSpec(kind: spec.kind, title: spec.title, nodes: nodes, process: spec.process)
    }
}
