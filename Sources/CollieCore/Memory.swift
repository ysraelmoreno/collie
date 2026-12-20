import Foundation
import CollieProtocol

/// `feedback`: a rule the user gave (from a correction); agents never save one. `procedure`: a named how-to (body
/// `Quando: <trigger>` then numbered steps), stated by the user.
public enum MemoryKind: String, Codable, Sendable { case feedback, decision, map, pitfall, procedure }
public enum MemoryScope: String, Codable, Sendable { case project, paddock, global, lot }
/// `proposed`: captured, not yet reviewed — never injected until approved.
public enum MemoryStatus: String, Codable, Sendable { case active, superseded, archived, discarded, proposed }

/// A link the agent declared on save (memory active recall §4.2): to another memory, of a type, with a short reason.
public struct MemoryLink: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case relacionada, substitui, contradiz, cita }
    public static let reasonMax = 160
    public var id: UUID
    public var type: Kind
    public var reason: String
    public init(id: UUID, type: Kind, reason: String) { self.id = id; self.type = type; self.reason = reason }
    private enum CodingKeys: String, CodingKey { case id, type, reason }
    /// The id lowercase, as every other id in a memory file.
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(id.uuidString.lowercased(), forKey: .id); try c.encode(type, forKey: .type); try c.encode(reason, forKey: .reason)
    }
}

public struct MemoryRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: MemoryKind
    public var scope: MemoryScope
    public var paddock: String?          // paddock name when scope == .paddock
    public var lotId: UUID?              // when scope == .lot (the record lives in that lot's store)
    /// A scope this Collie doesn't know, kept verbatim (rewrites keep it): such a record is archived, visible to no agent,
    /// and can't be restored — it must never widen to project scope.
    public var unknownScope: String?
    public var subject: String         // supersession-chain key (normalized: lowercase, collapsed spaces)
    public var title: String
    public var body: String
    public var path: String?           // .map only: relative to repo root
    public var status: MemoryStatus
    public var reviewed: Bool
    public var pinned: Bool
    /// A pitfall class (one memory per kind of mistake): how many times it happened. nil: not a class.
    public var hits: Int?
    public var supersedes: UUID?
    public var supersededBy: UUID?
    /// pitfall/decision only: the check (a lint, a test, a rule file; relative to the repo root) that enforces it. Set:
    /// the memory is out of the prompt hook and the checklist (still searchable). nil in records from before it.
    public var enforcedBy: String?
    public var origin: String          // "<terminal> (<preset>)" or "app"
    /// Who curated it (created, activated or merged it); nil: the user, an agent or the daemon's own rules.
    public var curatedBy: CuratedBy?
    public var createdAt: Date
    public var updatedAt: Date
    /// Search keywords the curator adds (FTS only, never injected): normalized like `subject`, ≤ 8 of ≤ 40 characters.
    public var aliases: [String] { get { _aliases ?? [] } set { let n = Self.normalizeAliases(newValue); _aliases = n.isEmpty ? nil : n } }
    private var _aliases: [String]?   // nil when none: Codable omits it (rows and entries from before aliases decode)
    /// The links the agent declared on save; none in records from before them (the key is optional, like `aliases`).
    public var links: [MemoryLink] { get { _links ?? [] } set { _links = newValue.isEmpty ? nil : newValue } }
    private var _links: [MemoryLink]?
    /// When to recall it (§4.3): the situation, error pattern or code it should come back on; ≤ 400 characters. nil: none.
    public var quando: String?
    public static let quandoMax = 400
    private enum CodingKeys: String, CodingKey {
        case id, kind, scope, paddock, lotId, unknownScope, subject, title, body, path, status, reviewed, pinned, hits, supersedes,
             supersededBy, enforcedBy, origin, curatedBy, createdAt, updatedAt, _aliases = "aliases", _links = "links", quando
    }
    public init(id: UUID = UUID(), kind: MemoryKind, scope: MemoryScope = .project, paddock: String? = nil, lotId: UUID? = nil, subject: String,
                title: String, body: String = "", path: String? = nil, status: MemoryStatus = .active,
                reviewed: Bool = false, pinned: Bool = false, hits: Int? = nil, supersedes: UUID? = nil, supersededBy: UUID? = nil,
                origin: String = "app", createdAt: Date = Date(), updatedAt: Date? = nil, aliases: [String] = []) {
        self.id = id; self.kind = kind; self.scope = scope; self.paddock = paddock; self.lotId = lotId
        self.subject = MemoryRecord.normalize(subject); self.title = title; self.body = body; self.path = path
        self.status = status; self.reviewed = reviewed; self.pinned = pinned; self.hits = hits
        self.supersedes = supersedes; self.supersededBy = supersededBy; self.origin = origin
        // ms precision: matches the on-disk format so a reloaded record == the in-memory one.
        func ms(_ d: Date) -> Date { Date(timeIntervalSince1970: (d.timeIntervalSince1970 * 1000).rounded() / 1000) }
        self.createdAt = ms(createdAt); self.updatedAt = ms(updatedAt ?? createdAt)
        self.aliases = aliases
    }
    static let aliasesMax = 8, aliasMax = 40
    /// Each `normalize`d with quotes, control and format characters gone, cut to 40 characters; empties and repeats
    /// dropped (first kept); at most 8.
    public static func normalizeAliases(_ xs: [String]) -> [String] {
        var out: [String] = []
        for x in xs {
            let kept = String(String.UnicodeScalarView(x.unicodeScalars.filter {
                $0 != "\"" && ($0.properties.generalCategory != .control || $0 == "\n" || $0 == "\t") && $0.properties.generalCategory != .format
            }))
            let a = String(normalize(kept).prefix(aliasMax)).trimmingCharacters(in: .whitespaces)
            if !a.isEmpty, !out.contains(a) { out.append(a) }
            if out.count == aliasesMax { break }
        }
        return out
    }
    /// Lowercase, whitespace runs collapsed to one space, trimmed.
    public static func normalize(_ s: String) -> String {
        s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

public enum MemoryFile {
    // Fixed key order: git diffs stay minimal.
    public static func render(_ r: MemoryRecord) -> String {
        var l = ["id: \(r.id.uuidString.lowercased())", "kind: \(r.kind.rawValue)", "scope: \(r.unknownScope ?? r.scope.rawValue)"]
        if let f = r.paddock { l.append("paddock: \(str(f))") }
        if let lot = r.lotId { l.append("lot: \(lot.uuidString.lowercased())") }
        l.append("subject: \(str(r.subject))"); l.append("title: \(str(r.title))")
        if !r.aliases.isEmpty { l.append("aliases: \(json(r.aliases))") }
        if let p = r.path { l.append("path: \(str(p))") }
        l.append("status: \(r.status.rawValue)"); l.append("reviewed: \(r.reviewed)"); l.append("pinned: \(r.pinned)")
        if let h = r.hits { l.append("hits: \(h)") }
        if let s = r.supersedes { l.append("supersedes: \(s.uuidString.lowercased())") }
        if let s = r.supersededBy { l.append("superseded_by: \(s.uuidString.lowercased())") }
        if let p = r.enforcedBy { l.append("enforced_by: \(str(p))") }
        if !r.links.isEmpty, let d = try? sorted.encode(r.links), let t = String(data: d, encoding: .utf8) { l.append("links: \(t)") }
        if let q = r.quando { l.append("quando: \(str(q))") }
        l.append("origin: \(str(r.origin))")
        if let c = r.curatedBy, let d = try? sorted.encode(c), let t = String(data: d, encoding: .utf8) { l.append("curated_by: \(t)") }
        l.append("created: \(iso(r.createdAt))"); l.append("updated: \(iso(r.updatedAt))")
        return "---\n" + l.joined(separator: "\n") + "\n---\n\n" + r.body + "\n"
    }

    public static func parse(_ text: String) throws(ProtocolError) -> MemoryRecord {
        func bad(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: "memory file: \(m)") }
        let lines = text.components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { throw bad("missing frontmatter") }
        func marker(_ ls: ArraySlice<String>) -> Bool { ls.contains { $0.hasPrefix("<<<<<<<") || $0.hasPrefix(">>>>>>>") } }
        // Frontmatter: any marker. Body: only the full <<<<<<< ... ======= ... >>>>>>> triple (a body may quote one line).
        let bodyLines = lines[(end + 1)...]
        if marker(lines[1..<end]) { throw bad("merge conflict markers") }
        if let a = bodyLines.firstIndex(where: { $0.hasPrefix("<<<<<<<") }),
           let m = bodyLines[a...].firstIndex(where: { $0.hasPrefix("=======") }),
           bodyLines[m...].contains(where: { $0.hasPrefix(">>>>>>>") }) { throw bad("merge conflict markers") }
        var kv: [String: String] = [:]
        for line in lines[1..<end] where !line.isEmpty {
            guard let c = line.firstIndex(of: ":") else { throw bad("bad line '\(line)'") }
            kv[String(line[..<c])] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        // a file written before the herding vocabulary: `scope: floor` and `floor: <name>` (read, never rewritten here)
        if kv["scope"] == "floor" { kv["scope"] = MemoryScope.paddock.rawValue }
        if kv["paddock"] == nil, let f = kv["floor"] { kv["paddock"] = f }
        func req(_ k: String) throws(ProtocolError) -> String {
            guard let v = kv[k] else { throw bad("missing '\(k)'") }
            return v
        }
        func field(_ k: String) throws(ProtocolError) -> String { try unstr(try req(k), k) }
        func unstr(_ v: String, _ k: String) throws(ProtocolError) -> String {
            guard v.hasPrefix("\"") else { return v }
            guard let d = v.data(using: .utf8), let s = try? JSONDecoder().decode(String.self, from: d) else { throw bad("bad string '\(k)'") }
            return s
        }
        func uuid(_ v: String, _ k: String) throws(ProtocolError) -> UUID {
            guard let u = UUID(uuidString: v) else { throw bad("bad uuid '\(k)'") }
            return u
        }
        func enm<T: RawRepresentable>(_ k: String, _ d: T? = nil) throws(ProtocolError) -> T where T.RawValue == String {
            guard let v = kv[k] else { if let d { return d }; throw bad("missing '\(k)'") }
            guard let e = T(rawValue: v) else { throw bad("bad '\(k)'") }
            return e
        }
        func flag(_ k: String) throws(ProtocolError) -> Bool {
            switch kv[k] { case nil, "false": return false; case "true": return true; default: throw bad("bad '\(k)'") }
        }
        func date(_ k: String) throws(ProtocolError) -> Date {
            guard let d = isoDate(try req(k)) else { throw bad("bad date '\(k)'") }
            return d
        }
        var body = lines[(end + 1)...].joined(separator: "\n")
        if body.hasPrefix("\n") { body.removeFirst() }
        if body.hasSuffix("\n") { body.removeLast() }
        let created = try date("created")
        var paddock: String?, path: String?, supersedes: UUID?, supersededBy: UUID?, hits: Int?
        if let v = kv["hits"] { guard let n = Int(v), n >= 0 else { throw bad("bad 'hits'") }; hits = n }
        if let v = kv["paddock"] { paddock = try unstr(v, "paddock") }
        if let v = kv["path"] { path = try unstr(v, "path") }
        if let v = kv["supersedes"] { supersedes = try uuid(v, "supersedes") }
        if let v = kv["superseded_by"] { supersededBy = try uuid(v, "superseded_by") }
        // R2: an unknown scope/status (a newer Collie, a hand edit) keeps the file readable but out of every injection:
        // archived is never auto-injected, cleaned up or purged; the user can restore it.
        var scope = MemoryScope.project, status = MemoryStatus.active, unknownScope: String?
        if let v = kv["scope"] { if let e = MemoryScope(rawValue: v) { scope = e } else { status = .archived; unknownScope = v } }
        if let v = kv["status"], status == .active { status = MemoryStatus(rawValue: v) ?? .archived }
        let lotId = kv["lot"].flatMap { UUID(uuidString: $0) }   // malformed: nil (a lot record without its lot is visible to no one)
        var rec = MemoryRecord(
            id: try uuid(try req("id"), "id"), kind: try enm("kind"), scope: scope,
            paddock: paddock, lotId: lotId, subject: try field("subject"), title: try field("title"),
            body: body, path: path, status: status,
            reviewed: try flag("reviewed"), pinned: try flag("pinned"), hits: hits,
            supersedes: supersedes,
            supersededBy: supersededBy,
            origin: try field("origin"), createdAt: created, updatedAt: try date("updated"))
        rec.unknownScope = unknownScope
        // malformed: not curated (never a parse error: the file stays readable)
        rec.curatedBy = kv["curated_by"].flatMap { try? JSONDecoder().decode(CuratedBy.self, from: Data($0.utf8)) }
        if let v = kv["enforced_by"] { rec.enforcedBy = try unstr(v, "enforced_by") }
        if let v = kv["aliases"] {
            guard let a = try? JSONDecoder().decode([String].self, from: Data(v.utf8)) else { throw bad("bad 'aliases'") }
            rec.aliases = a
        }
        // a hand edit never breaks the file: a malformed line or entry (bad id, unknown type) is dropped
        if let v = kv["links"], let raw = try? JSONDecoder().decode([Lenient].self, from: Data(v.utf8)) {
            rec.links = raw.compactMap(\.link)
        }
        if let v = kv["quando"] { rec.quando = try unstr(v, "quando") }
        return rec
    }

    /// One entry of `links:` as a hand may have left it.
    private struct Lenient: Decodable {
        var link: MemoryLink?
        init(from d: Decoder) throws { link = try? MemoryLink(from: d) }
    }

    /// "<kind>/<slug(subject) up to 48>-<id 8 hex>.md"; slug is [a-z0-9-] only.
    public static func fileName(_ r: MemoryRecord) -> String {
        "\(r.kind.rawValue)/\(slug(r.subject))-\(r.id.uuidString.lowercased().prefix(8)).md"
    }

    /// `[a-z0-9-]`, at most 48, no leading/trailing `-`; "memory" when nothing is left.
    public static func slug(_ s: String) -> String {
        var slug = ""
        for ch in s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() {
            if ch.isASCII, ch.isLetter || ch.isNumber { slug.append(ch) } else if slug.last != "-" { slug.append("-") }
        }
        slug = String(slug.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? "memory" : slug
    }

    // Plain when safe, otherwise a JSON string.
    private static func str(_ s: String) -> String {
        let plain = !s.isEmpty && s == s.trimmingCharacters(in: .whitespaces)
            && !s.contains(where: { ":#\"\\".contains($0) || $0.isNewline })
        if plain { return s }
        let e = JSONEncoder(); e.outputFormatting = .withoutEscapingSlashes
        return (try? e.encode(s)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
    }
    private static let sorted: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }()
    private static func json(_ v: [String]) -> String {
        let e = JSONEncoder(); e.outputFormatting = .withoutEscapingSlashes
        return (try? e.encode(v)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
    private static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }
    private static func isoDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
