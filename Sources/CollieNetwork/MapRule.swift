import Foundation

/// A map-local rule: a request matching `match` gets a fabricated response (or its connection cut) without reaching the
/// server. Rules are applied by the mitmdump addon (`AddonScript`), which reads the enabled ones, in order, from the
/// rules file `{"v":1,"rules":[…]}`; the first enabled match wins.
public struct MapRule: Codable, Equatable, Sendable {
    public var id: String
    public var name: String?
    public var enabled: Bool
    public var match: Match
    public var action: Action
    /// Applied before the action (with `drop`, a timeout).
    public var delayMs: Int
    /// n3: the terminal whose agent made it (`network.rule-*` from that terminal); it alone lists, changes and removes
    /// it, and it goes when that terminal closes. nil: the app's, or a rule from before owners.
    public var owner: UUID?
    /// n3/n4: the session it applies to (a `NetTarget` id); nil: every session but `host` (n10: `host` reads only its own).
    public var target: String?
    /// n10: the terminal whose agent made an untargeted rule through a panel (no `owner`: it stays visible to the app and
    /// other leashed agents). Such a rule never applies to another terminal's `term:` nor to `host`. nil: the app's.
    public var creator: UUID?
    /// n15: the session whose real flow a terminal copied (`rule-add --from`) when it is not that terminal's own `term:`;
    /// its secrets were masked at creation (n19: only its shape kept; n20: an older one is reduced to it on a `term:`,
    /// `isShapeOnly`). Such a rule never applies on its creator's `term:`. nil: not copied, or the app's.
    public var copiedFrom: String?

    /// Empty fields match anything; an empty `Match` matches every request.
    public struct Match: Codable, Equatable, Sendable {
        /// Upper-cased.
        public var method: String?
        /// fnmatch globs; `path` has no query.
        public var host: String?
        public var path: String?
        /// Pairs the request query must contain (any order, other pairs allowed).
        public var query: [String: String]

        public init(method: String? = nil, host: String? = nil, path: String? = nil, query: [String: String] = [:]) {
            self.method = method?.uppercased(); self.host = host; self.path = path; self.query = query
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(method: try c.decodeIfPresent(String.self, forKey: .method),
                      host: try c.decodeIfPresent(String.self, forKey: .host),
                      path: try c.decodeIfPresent(String.self, forKey: .path),
                      query: try c.decodeIfPresent([String: String].self, forKey: .query) ?? [:])
        }

        public var isEmpty: Bool { method == nil && host == nil && path == nil && query.isEmpty }
    }

    /// JSON: `{"local":{"status":…,"headers":[…],"bodyB64":…}}`, `{"drop":{}}` or `{"remote":{"scheme":…,"host":…,"port":…,
    /// "pathPrefix":…}}` (the addon reads this shape). n4: `remote` sends the request, method, body and headers as they
    /// are, to another destination (nil fields keep the request's), still verified by `UpstreamTrust`.
    public enum Action: Equatable, Sendable {
        case local(status: Int, headers: [Header], bodyB64: String?)
        case drop
        case remote(scheme: String?, host: String?, port: Int?, pathPrefix: String?)
        /// A kind from a newer build: decoded, never applied (the addon skips it), listed as `unknown`.
        /// ponytail: its fields are not kept; saved again as `{"<kind>":{}}`, still inert. Keep the raw JSON if a
        /// downgrade-then-upgrade ever needs the rule back intact.
        case unknown(String)

        public var kind: String {
            switch self {
            case .local: "local"
            case .drop: "drop"
            case .remote: "remote"
            case .unknown: "unknown"
            }
        }
    }

    public init(id: String, name: String?, enabled: Bool, match: Match, action: Action, delayMs: Int = 0,
                owner: UUID? = nil, target: String? = nil, creator: UUID? = nil, copiedFrom: String? = nil) {
        self.id = id; self.name = name; self.enabled = enabled; self.match = match; self.action = action; self.delayMs = delayMs
        self.owner = owner; self.target = target; self.creator = creator; self.copiedFrom = copiedFrom
    }

    /// The new fields are lenient: an unreadable owner or target (another build's) is nil, never the rule file lost.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); name = try c.decodeIfPresent(String.self, forKey: .name)
        enabled = try c.decode(Bool.self, forKey: .enabled); match = try c.decode(Match.self, forKey: .match)
        action = try c.decode(Action.self, forKey: .action); delayMs = try c.decode(Int.self, forKey: .delayMs)
        owner = try? c.decodeIfPresent(UUID.self, forKey: .owner)
        target = try? c.decodeIfPresent(String.self, forKey: .target)
        creator = try? c.decodeIfPresent(UUID.self, forKey: .creator)
        copiedFrom = try? c.decodeIfPresent(String.self, forKey: .copiedFrom)
    }

    public static let maxRules = 100
    /// n3: the rules one terminal's agent may keep.
    public static let maxRulesPerTerminal = 20
    public static let maxBody = 5 << 20
    public static let maxFile = 20 << 20
    public static let maxDelayMs = 60_000

    /// The addon's rules file: `{"v":1,"rules":[…]}`, the enabled rules only, in order. `target`: the file of that
    /// session; nil: the shared file, read by emulators and simulators (untargeted rules and those of an emulator or
    /// simulator: each addon skips another target's, `collie_target`). A `term:` or `host` rule is never in the shared file.
    /// A `term:` file: its own rules and the untargeted ones, but never an untargeted rule another agent made (`creator`).
    /// n15: nor its creator's own untargeted rule copied from another session's real flow (`copiedFrom`).
    /// n10: the `host` file holds only the owner's rules aimed at `host` (no `owner`, no `creator`): an untargeted rule,
    /// a terminal's or an agent's never reaches the whole Mac.
    public static func activeFile(_ rules: [MapRule], target: String? = nil) -> Data {
        struct File: Encodable { var v = 1; var rules: [MapRule] }
        let host = "host"
        let on = rules.filter { r in
            guard r.enabled else { return false }
            if target == host { return r.target == host && r.owner == nil && r.creator == nil }
            guard let t = r.target else {
                guard let target, let c = r.creator else { return true }
                return target == "term:" + c.uuidString && r.copiedFrom == nil
            }
            return target == nil ? !t.hasPrefix("term:") && t != host : t == target
        }
        // n20: a copied rule n15 saved with real values reaches a `term:` only as its shape
        let out = target?.hasPrefix("term:") == true ? on.map(\.shaped) : on
        return (try? JSONEncoder().encode(File(rules: out))) ?? Data(#"{"v":1,"rules":[]}"#.utf8)
    }

    /// n15: what a secret header's value became when copied (`NetworkService.hideSecrets`); not a real value.
    public static let maskedValue = "••• (masked; --reveal on your own term:)"
    /// n19: the only response headers a rule copied from another session's flow keeps (allowlist; status kept apart).
    public static let shapeHeaders: Set<String> = ["content-type", "content-encoding", "cache-control", "content-language", "vary"]
    public static func isShapeHeader(_ name: String) -> Bool {
        let n = name.lowercased()
        return shapeHeaders.contains(n) || n.hasPrefix("access-control-")
    }
    public static let omittedValue = "<omitido>"

    /// n20: an object key kept as is in `shapeOnly`: an identifier, not a token, uuid, e-mail or long hex
    /// (or a `<chave-N>` a previous pass gave). ponytail: a pattern list; a real secret named like an identifier
    /// (`csrf_abc123`) stays, its value never does.
    public static func isPlainKey(_ k: String) -> Bool {
        if k.range(of: #"^<chave-[0-9]+>$"#, options: .regularExpression) != nil { return true }
        return k.range(of: #"^[A-Za-z_][A-Za-z0-9_.-]{0,40}$"#, options: .regularExpression) != nil && !k.hasPrefix("eyJ")
            && k.range(of: #"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-"#, options: .regularExpression) == nil
            && k.range(of: #"^[0-9A-Fa-f]{16,}$"#, options: .regularExpression) == nil
    }

    /// n19: a copied body with only its shape: JSON keeps arrays, nesting and identifier keys (n20: any other key is
    /// `<chave-N>`, numbered in sorted-key order), every string becomes `<omitido>`, every number `0`, booleans and
    /// nulls kept. Anything else (HTML, text, binary, form): empty. No value leaves the flow. Idempotent.
    public static func shapeOnly(_ d: Data) -> Data {
        guard let j = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) else { return Data() }
        var n = 0
        func walk(_ v: Any) -> Any {
            if let o = v as? [String: Any] {
                var out: [String: Any] = [:]
                for k in o.keys.sorted() {
                    var key = k
                    if !isPlainKey(k) { n += 1; key = "<chave-\(n)>" }
                    if out[key] == nil { out[key] = walk(o[k]!) }
                }
                return out
            }
            if let a = v as? [Any] { return a.map(walk) }
            if let n = v as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? n : NSNumber(value: 0) }
            if v is String { return omittedValue }
            return v   // NSNull
        }
        return (try? JSONSerialization.data(withJSONObject: walk(j), options: [.fragmentsAllowed, .sortedKeys])) ?? Data()
    }

    /// n20: a rule copied from another session (`copiedFrom`) holds only a shape: every header allowlisted (or
    /// already masked) and its body its own `shapeOnly`. False: a rule n15 saved with the real body.
    public var isShapeOnly: Bool {
        guard case .local(_, let headers, _) = action else { return true }
        let body = self.body ?? Data()
        return headers.allSatisfy { Self.isShapeHeader($0.name) || $0.value == Self.maskedValue } && Self.shapeOnly(body) == body
    }

    /// n20: the rule reduced to its shape (`isShapeOnly` holds after): no-op on anything not copied.
    public var shaped: MapRule {
        guard copiedFrom != nil, case .local(let status, let headers, let b64) = action else { return self }
        var r = self
        r.action = .local(status: status, headers: headers.filter { Self.isShapeHeader($0.name) || $0.value == Self.maskedValue },
                          bodyB64: b64.map { _ in Self.shapeOnly(body ?? Data()).base64EncodedString() })
        return r
    }

    /// 6 characters of `a-z0-9`.
    public static func makeID() -> String {
        String((0..<6).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
    }

    /// The body as decoded bytes (nil: no body).
    public var body: Data? {
        guard case .local(_, _, let b64?) = action else { return nil }
        return Data(base64Encoded: b64)
    }

    public static func validate(_ rules: [MapRule]) throws(MapRuleError) {
        guard rules.count <= maxRules else { throw .tooMany(rules.count) }
        for r in rules {
            for g in [r.match.host, r.match.path].compactMap({ $0 }) where !(1...200).contains(g.count) { throw .glob(g) }
            guard (0...maxDelayMs).contains(r.delayMs) else { throw .delay(r.delayMs) }
            if case .remote(let scheme, let host, let port, let prefix) = r.action {
                try validateRemote(scheme: scheme, host: host, port: port, pathPrefix: prefix)
            }
            guard case .local(let status, let headers, let b64) = r.action else { continue }
            guard (100...599).contains(status) else { throw .status(status) }
            if let h = headers.first(where: { ["content-encoding", "content-length"].contains($0.name.lowercased()) }) {
                throw .forbiddenHeader(h.name)
            }
            if let b64 {
                guard let body = Data(base64Encoded: b64) else { throw .badBody }
                guard body.count <= maxBody else { throw .bodyTooLarge(body.count) }
            }
        }
        // ponytail: encodes once more just to measure; fine at ≤ 100 rules
        let size = (try? JSONEncoder().encode(rules).count) ?? 0
        guard size <= maxFile else { throw .fileTooLarge(size) }
    }

    /// At least one field; `http`/`https`; a bare host (no scheme, path, port or space); a port 1-65535; a prefix that
    /// starts with `/` and has no query or fragment.
    public static func validateRemote(scheme: String?, host: String?, port: Int?, pathPrefix: String?) throws(MapRuleError) {
        guard scheme != nil || host != nil || port != nil || pathPrefix != nil else { throw .remote("give at least one of scheme, host, port, path prefix") }
        if let scheme, !["http", "https"].contains(scheme) { throw .remote("scheme must be http or https (got '\(scheme)')") }
        if let host, !(1...253).contains(host.count) || host.contains(where: { " /:?#@\\".contains($0) || $0.isWhitespace || !$0.isASCII }) {
            throw .remote("host must be a bare host name or IPv4 address (got '\(host)')")
        }
        if let port, !(1...65535).contains(port) { throw .remote("port must be 1 to 65535 (got \(port))") }
        if let p = pathPrefix, !p.hasPrefix("/") || p.count > 200 || p.contains(where: { "?# ".contains($0) || $0.isNewline }) {
            throw .remote("path prefix must start with / and have no query, fragment or space (got '\(p)')")
        }
    }

    /// The default `Content-Type` for a body with none given.
    public static func guessedContentType(_ body: Data) -> String {
        if (try? JSONSerialization.jsonObject(with: body)) != nil { return "application/json" }
        if let s = String(data: body, encoding: .utf8),
           !s.unicodeScalars.contains(where: { $0.value < 0x20 && !"\t\n\r".unicodeScalars.contains($0) }) {
            return "text/plain"
        }
        return "application/octet-stream"
    }
}

public enum MapRuleError: Error, Equatable, Sendable {
    case tooMany(Int), glob(String), delay(Int), status(Int), forbiddenHeader(String), badBody, bodyTooLarge(Int)
    case fileTooLarge(Int), remote(String)

    public var message: String {
        switch self {
        case .tooMany(let n): "Too many rules (\(n)); at most \(MapRule.maxRules)"
        case .glob(let g): "Host and path globs must have 1 to 200 characters (got \(g.count))"
        case .delay(let d): "Delay must be 0 to \(MapRule.maxDelayMs) ms (got \(d))"
        case .status(let s): "Status must be 100 to 599 (got \(s))"
        case .forbiddenHeader(let h): "Header '\(h)' is not allowed: the body is sent as is and its length is computed"
        case .badBody: "Body is not valid base64"
        case .bodyTooLarge(let n): "Body is \(n) bytes; at most \(MapRule.maxBody) (5 MiB)"
        case .fileTooLarge(let n): "Rules take \(n) bytes; at most \(MapRule.maxFile) (20 MiB)"
        case .remote(let why): "Map remote: " + why
        }
    }
}

extension MapRule.Action: Codable {
    private struct Key: CodingKey {
        var stringValue: String
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.init(stringValue) }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }
    private struct Local: Codable { var status: Int; var headers: [Header]; var bodyB64: String? }
    private struct Remote: Codable { var scheme: String?; var host: String?; var port: Int?; var pathPrefix: String? }
    private struct Empty: Codable {}

    /// The shapes Swift synthesized before n4 (`{"local":{…}}`, `{"drop":{}}`) plus `remote`; any other key: `unknown`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        if c.contains(Key("local")) {
            let l = try c.decode(Local.self, forKey: Key("local")); self = .local(status: l.status, headers: l.headers, bodyB64: l.bodyB64)
        } else if c.contains(Key("drop")) {
            self = .drop
        } else if c.contains(Key("remote")) {
            let r = try c.decode(Remote.self, forKey: Key("remote"))
            self = .remote(scheme: r.scheme, host: r.host, port: r.port, pathPrefix: r.pathPrefix)
        } else {
            self = .unknown(c.allKeys.first?.stringValue ?? "")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .local(let status, let headers, let b64): try c.encode(Local(status: status, headers: headers, bodyB64: b64), forKey: Key("local"))
        case .drop: try c.encode(Empty(), forKey: Key("drop"))
        case .remote(let scheme, let host, let port, let prefix):
            try c.encode(Remote(scheme: scheme, host: host, port: port, pathPrefix: prefix), forKey: Key("remote"))
        case .unknown(let k): try c.encode(Empty(), forKey: Key(k.isEmpty ? "unknown" : k))
        }
    }
}
