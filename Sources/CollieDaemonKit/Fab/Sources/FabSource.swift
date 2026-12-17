import Foundation
import CollieCore
import CollieProtocol

struct FabItem: Codable, Sendable, Equatable {
    var id: String
    var title: String
    var body: String
    var labels: [String]
    var url: String?
    var author: String?
    var version: String?
    var fields: [String: String]

    init(id: String, title: String = "", body: String = "", labels: [String] = [], url: String? = nil,
         author: String? = nil, version: String? = nil, fields: [String: String] = [:]) {
        self.id = id; self.title = title; self.body = body; self.labels = labels; self.url = url
        self.author = author; self.version = version; self.fields = fields
    }

    private enum Keys: String, CodingKey { case id, title, body, labels, url, author, version, fields }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        guard let id = try Self.scalar(c, .id), !id.isEmpty else {
            throw DecodingError.keyNotFound(Keys.id, .init(codingPath: c.codingPath, debugDescription: "id"))
        }
        self.id = id
        title = try Self.scalar(c, .title) ?? ""
        body = try Self.scalar(c, .body) ?? ""
        labels = ((try? c.decode([FabScalar].self, forKey: .labels)) ?? []).compactMap(\.text)
        url = try Self.scalar(c, .url)
        author = try Self.scalar(c, .author)
        version = try Self.scalar(c, .version)
        var fields: [String: String] = [:]
        for (k, v) in (try? c.decode([String: FabScalar].self, forKey: .fields)) ?? [:] { if let t = v.text { fields[k] = t } }
        self.fields = fields
    }

    private static func scalar(_ c: KeyedDecodingContainer<Keys>, _ key: Keys) throws -> String? {
        try? c.decodeIfPresent(FabScalar.self, forKey: key)?.text
    }
}

struct FabScalar: Decodable, Sendable {
    let text: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { text = s }
        else if let i = try? c.decode(Int.self) { text = String(i) }
        else if let d = try? c.decode(Double.self) { text = String(d) }
        else if let b = try? c.decode(Bool.self) { text = b ? "true" : "false" }
        else { text = nil }
    }
}

struct FabDiscovery: Codable, Sendable, Equatable {
    var statuses: [String] = []
    var labels: [String] = []
    var fields: [String] = []
    var capabilities: [String] = []

    init(statuses: [String] = [], labels: [String] = [], fields: [String] = [], capabilities: [String] = []) {
        self.statuses = statuses; self.labels = labels; self.fields = fields; self.capabilities = capabilities
    }

    private enum Keys: String, CodingKey { case statuses, labels, fields, capabilities }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func list(_ k: Keys) -> [String] {
            let raw = ((try? c.decode([FabScalar].self, forKey: k)) ?? []).compactMap(\.text)
            return raw.prefix(FabLimits.discovered).map { FabIntake.clean($0, max: FabLimits.discoveredText) }.filter { !$0.isEmpty }
        }
        statuses = list(.statuses); labels = list(.labels); fields = list(.fields); capabilities = list(.capabilities)
    }
}

protocol FabSource: Sendable {
    func discover() async throws -> FabDiscovery
    func list(query: String) async throws -> [FabItem]
    func claim(_ item: FabItem) async throws
    func report(_ item: FabItem, _ event: FabStatusEvent) async throws
    func report(_ item: FabItem, _ event: FabStatusEvent, word: String?) async throws
    func report(_ item: FabItem, _ event: FabStatusEvent, word: String?, note: String) async throws
    func close(_ item: FabItem, _ result: FabCloseResult) async throws
    func relabel(_ item: FabItem, add: [String], remove: [String]) async throws
}

extension FabSource {
    func relabel(_ item: FabItem, add: [String], remove: [String]) async throws {}

    func report(_ item: FabItem, _ event: FabStatusEvent, word: String?) async throws {
        try await report(item, event)
    }

    func report(_ item: FabItem, _ event: FabStatusEvent, word: String?, note: String) async throws {}
}

enum FabLimits {
    static let id = 200, title = 200, body = 64 * 1024, labels = 50, label = 100, url = 2048, author = 100
    static let fields = 50, fieldKey = 100, fieldValue = 1000, discovered = 100, discoveredText = 100
    static let items = 500, output = 16 << 20, note = 300
}

struct FabAccept: Sendable, Equatable {
    var authors: [String]
    var unverified: Bool
    init(authors: [String] = [], unverified: Bool = false) { self.authors = authors; self.unverified = unverified }
}

actor FabIntake {
    private let authors: Set<String>
    private let unverified: Bool
    private var seen: [String: String]
    private var claimed: Set<String> = []
    private var claiming: Set<String> = []

    init(accept: FabAccept, seen: [String: String] = [:]) throws(ProtocolError) {
        let authors = Set(accept.authors.map { Self.fold($0) }.filter { !$0.isEmpty })
        guard !authors.isEmpty || accept.unverified else {
            throw ProtocolError(code: .invalidArgs, message: tr(
                "fonte sem filtro de autores: informe accept.authors ou accept.unverified",
                "source without an author filter: set accept.authors or accept.unverified"))
        }
        self.authors = authors; self.unverified = accept.unverified; self.seen = seen
    }

    var seenVersions: [String: String] { seen }

    func admit(_ raw: [FabItem]) -> [FabItem] {
        var out: [FabItem] = []
        var batch: Set<String> = []
        for item in raw.prefix(FabLimits.items) {
            guard allowed(item.author) else { continue }
            let clean = Self.normalize(item)
            guard !clean.id.isEmpty else { continue }
            let version = clean.version ?? ""
            guard seen[clean.id] != version, batch.insert(clean.id).inserted else { continue }
            seen[clean.id] = version
            out.append(clean)
        }
        return out
    }

    func forget(_ id: String) { seen[id] = nil; claimed = claimed.filter { !$0.hasPrefix(id + "\u{0}") } }

    func claim(_ item: FabItem, via source: any FabSource) async throws {
        let key = item.id + "\u{0}" + (item.version ?? "")
        guard !claimed.contains(key), claiming.insert(key).inserted else { return }
        defer { claiming.remove(key) }
        try await source.claim(item)
        claimed.insert(key)
    }

    private func allowed(_ author: String?) -> Bool {
        if unverified { return true }
        guard let author else { return false }
        return authors.contains(Self.fold(author))
    }

    private static func fold(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasPrefix("@") { t.removeFirst() }
        return t
    }

    static func normalize(_ item: FabItem) -> FabItem {
        var out = FabItem(id: clean(item.id, max: FabLimits.id))
        out.title = clean(item.title, max: FabLimits.title)
        out.body = cleanBody(item.body)
        out.labels = Array(item.labels.prefix(FabLimits.labels)).map { clean($0, max: FabLimits.label) }.filter { !$0.isEmpty }
        out.url = item.url.map { clean($0, max: FabLimits.url) }.flatMap { $0.hasPrefix("https://") || $0.hasPrefix("http://") ? $0 : nil }
        out.author = item.author.map { clean($0, max: FabLimits.author) }.flatMap { $0.isEmpty ? nil : $0 }
        out.version = item.version.map { clean($0, max: FabLimits.id) }
        for (k, v) in item.fields.sorted(by: { $0.key < $1.key }).prefix(FabLimits.fields) {
            let key = clean(k, max: FabLimits.fieldKey)
            if !key.isEmpty { out.fields[key] = clean(v, max: FabLimits.fieldValue) }
        }
        return out
    }

    static func clean(_ s: String, max: Int) -> String {
        var out = ""
        var count = 0
        var cut = false
        for scalar in s.unicodeScalars {
            let piece = isUnsafe(scalar) ? " " : String(scalar)
            if count >= max { cut = true; break }
            if piece == " ", out.last == " " || out.isEmpty { continue }
            out += piece; count += 1
        }
        var text = out.trimmingCharacters(in: .whitespaces)
        if cut, !text.isEmpty { text = String(text.prefix(max - 1)) + "…" }
        return text
    }

    static func cleanBody(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var bytes = 0
        let limit = FabLimits.body - 4
        var cut = false
        for scalar in s.unicodeScalars {
            let keep: Unicode.Scalar = (scalar == "\n" || scalar == "\t") ? scalar : (scalar == "\r" ? "\u{0}" : (isUnsafe(scalar) ? " " : scalar))
            if keep == "\u{0}" { continue }
            let size = String(keep).utf8.count
            if bytes + size > limit { cut = true; break }
            out.append(keep); bytes += size
        }
        return String(out) + (cut ? "\n…" : "")
    }

    private static func isUnsafe(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: true
        default: false
        }
    }
}
