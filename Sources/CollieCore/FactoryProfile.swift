import Foundation
import CryptoKit

/// U1: the factory profile, the `factory` key of `collie-work.json` (spec 2026-11-23-fabrica-para-usuarios-design.md).
/// Pure and strict, stricter than `ProjectWorkConfig`: an unknown field at any level of `factory` is an error with its path,
/// never a warning. The old fields (gate, precheck, smoke, areas) stay at the top of the file; the profile does not repeat them.
public struct FactoryProfile: Sendable, Equatable {
    public static let maxArchitecture = 50, maxRatchets = 50, maxScenarios = 100, maxPersonas = 20
    public static let maxDestructive = 50, maxDestructiveText = 200, maxTraps = 200, maxBaseline = 200
    public static let budgetRange = 60...86400, triesRange = 1...10, autoLandPerDayRange = 1...20
    /// r5-1: `factory.land.auto`'s limits. Never defaulted: a missing limit is an error, not "unlimited".
    public static let autoMaxFilesRange = 1...500, autoMaxLinesRange = 1...20000, maxDenyPaths = 40, maxGlob = 200

    public struct Ratchet: Sendable, Equatable {
        public var name: String, measure: String, baseline: String?
        public init(name: String, measure: String, baseline: String? = nil) { self.name = name; self.measure = measure; self.baseline = baseline }
    }
    /// i2: a scenario is a project command that exercises an `area` at runtime (brings the service up, opens the screen, runs
    /// the flow) and exits 0 when the behavior holds, non-zero when it does not. `collie factory verify` runs it (sandboxed,
    /// bounded by `timeout` seconds) and records the result in `FactoryVerification.resultsPath`; the doctor only reads that file.
    public struct Scenario: Sendable, Equatable {
        public static let defaultTimeout = 120, timeoutRange = 1...600
        public var area: String, command: String, timeout: Int
        public init(area: String, command: String, timeout: Int = Scenario.defaultTimeout) { self.area = area; self.command = command; self.timeout = timeout }
    }
    public enum Threshold: String, Sendable, Equatable, CaseIterable { case blocker, major }
    public enum Land: String, Sendable, Equatable, CaseIterable { case manual, factoryPaddock = "factory-paddock" }

    public var version = 1
    // static
    public var architecture: [String] = [], ratchets: [Ratchet] = []
    // verification
    public var scenarios: [Scenario] = []
    // review
    public var personas: [String] = [], threshold: Threshold = .major, callOwner = false
    // guardrails: nil = the engine's default
    public var budgetSeconds: Int?, maxTries: Int?
    public var destructive: [String] = [], land: Land = .manual
    /// A5: how many auto-lands the paddock may make in 24 h (nil: the engine's 3).
    public var autoLandPerDay: Int?
    // A4, `autoland`: the local CI the auto-land runs (nil: `scripts/ci/run-tests.sh`) and its timeout (nil: 1800 s)
    public var autolandCI: String?, autolandTimeout: Int?
    // prose
    public var traps: [String] = []
    /// l4-2: `factory.land`, the validated landing of an andar into its paddock's base (distinct from `land`, the
    /// paddock's auto-land of `guardrails.land`). nil: the key is absent, validated landing is off (opt-in).
    public var landing: LandRules?

    public init() {}

    public enum ProfileError: Error, Sendable, Equatable {
        case unknownField(String)
        case missingField(String)
        case wrongType(path: String, expected: String)
        case unsupportedVersion(String)
        /// A command broke the same rules as the top-level commands; the key inside is the path.
        case badCommand(ProjectWorkConfig.ConfigError)
        case badName(path: String, name: String)
        case duplicate(path: String, value: String)
        case tooMany(path: String, count: Int, limit: Int)
        case badBaseline(path: String)
        case badChoice(path: String, value: String, allowed: [String])
        case outOfRange(path: String, value: Int, range: ClosedRange<Int>)
        case badText(path: String)
        case badTrap(path: String, value: String)
        /// r5-1: a `factory.land.auto.denyPaths` glob outside the rule of `confinedGlob`.
        case badGlob(path: String, value: String)
        /// r5-10: a `factory.land.auto.allowPaths` glob that is not a confined allow (`LandAuto.allowable`).
        case badAllow(path: String, value: String)

        /// One line, in Portuguese, with the path. Values come from the file: the renderer cleans them.
        public var message: String {
            switch self {
            case .unknownField(let p): tr("campo desconhecido '\(p)' no perfil de fábrica", "unknown field '\(p)' in the factory profile")
            case .missingField(let p): tr("falta o campo obrigatório '\(p)' no perfil de fábrica", "required field '\(p)' is missing from the factory profile")
            case .wrongType(let p, let e): tr("'\(p)' precisa ser \(e)", "'\(p)' must be \(e)")
            case .unsupportedVersion(let v): tr("factory.version é \(v); só a version 1 é aceita", "factory.version is \(v); only version 1 is accepted")
            case .badCommand(let e): e.message
            case .badName(let p, let n): tr("nome inválido '\(n)' em '\(p)': use a-z, 0-9 e '-', de 1 a \(ProjectWorkConfig.maxAreaName) caracteres", "invalid name '\(n)' in '\(p)': use a-z, 0-9 and '-', 1 to \(ProjectWorkConfig.maxAreaName) characters")
            case .duplicate(let p, let v): tr("'\(v)' aparece repetido em '\(p)'", "'\(v)' appears twice in '\(p)'")
            case .tooMany(let p, let n, let l): tr("'\(p)' tem \(n) itens; o limite é \(l)", "'\(p)' has \(n) items; the limit is \(l)")
            case .badBaseline(let p): tr("'\(p)' precisa ser caminho relativo ao repositório (sem '..', '.', parte vazia, '.git', '.collie' ou 'collie-work.json', sem '/' inicial, sem controle, até \(maxBaseline) caracteres)", "'\(p)' must be a path relative to the repository (no '..', '.', empty part, '.git', '.collie' or 'collie-work.json', no leading '/', no control characters, up to \(maxBaseline) characters)")
            case .badChoice(let p, let v, let a):
                tr("'\(p)' é '\(v)'; use \(a.map { "'\($0)'" }.joined(separator: " ou "))", "'\(p)' is '\(v)'; use \(a.map { "'\($0)'" }.joined(separator: " or "))")
                    + (p == "factory.land.mode" && v == "pr" ? tr(" ('pr' é o botão \"Abrir PR\", não um modo de landing)", " ('pr' is the \"Open PR\" button, not a landing mode)") : "")
            case .outOfRange(let p, let v, let r): tr("'\(p)' é \(v); precisa ser inteiro de \(r.lowerBound) a \(r.upperBound)", "'\(p)' is \(v); must be an integer from \(r.lowerBound) to \(r.upperBound)")
            case .badText(let p): tr("'\(p)' precisa ser texto não vazio de até \(maxDestructiveText) caracteres, sem controle", "'\(p)' must be non-empty text of up to \(maxDestructiveText) characters, no control characters")
            case .badTrap(let p, let v): tr("id de armadilha inválido '\(v)' em '\(p)': use 8 caracteres hexadecimais minúsculos", "invalid pitfall id '\(v)' in '\(p)': use 8 lowercase hexadecimal characters")
            case .badGlob(let p, let v): tr("glob inválido '\(v)' em '\(p)': precisa ser texto não vazio de até \(maxGlob) caracteres, relativo ao repositório (sem '/', '~' ou '$' inicial, sem componente '..', sem '\\', sem controle)", "invalid glob '\(v)' in '\(p)': must be non-empty text of up to \(maxGlob) characters, relative to the repository (no leading '/', '~' or '$', no '..' component, no '\\', no control characters)")
            case .badAllow(let p, let v): tr("'\(v)' em '\(p)' não pode valer como allowPaths: a primeira parte precisa de um caractere literal e não pode ter '**' (nunca '**', '*', '*/**', a raiz inteira, '.collie', '.git' ou 'collie-work.json')", "'\(v)' in '\(p)' cannot be an allowPaths entry: its first part needs a literal character and no '**' (never '**', '*', '*/**', the whole root, '.collie', '.git' or 'collie-work.json')")
            }
        }
    }

    /// Strict parse of the already decoded value of `factory`.
    public static func parse(_ factory: Any) -> Result<FactoryProfile, ProfileError> {
        do { return .success(try read(factory)) } catch let e as ProfileError { return .failure(e) } catch { return .failure(.wrongType(path: "factory", expected: tr("objeto", "an object"))) }
    }

    private static func read(_ factory: Any) throws -> FactoryProfile {
        var p = FactoryProfile()
        let f = try object(factory, "factory", known: ["version", "static", "verification", "review", "guardrails", "prose", "autoland", "land"])
        guard let v = f["version"] else { throw ProfileError.missingField("factory.version") }
        guard let n = v as? NSNumber, !isBool(n) else { throw ProfileError.wrongType(path: "factory.version", expected: tr("número", "a number")) }
        guard n.doubleValue == 1 else { throw ProfileError.unsupportedVersion(n.stringValue) }

        if let s = f["static"] {
            let s = try object(s, "factory.static", known: ["architecture", "ratchets"])
            if let a = s["architecture"] {
                p.architecture = try list(a, "factory.static.architecture", limit: maxArchitecture).enumerated().map { i, c in
                    try command(c, "factory.static.architecture[\(i)]")
                }
            }
            if let r = s["ratchets"] {
                let path = "factory.static.ratchets"
                var seen: Set<String> = []
                for (i, item) in try list(r, path, limit: maxRatchets).enumerated() {
                    let ip = "\(path)[\(i)]"
                    let o = try object(item, ip, known: ["name", "measure", "baseline"])
                    let name = try areaName(try required(o, "name", ip), "\(ip).name")
                    guard seen.insert(name).inserted else { throw ProfileError.duplicate(path: "\(path)[].name", value: name) }
                    let measure = try command(try required(o, "measure", ip), "\(ip).measure")
                    p.ratchets.append(Ratchet(name: name, measure: measure, baseline: try o["baseline"].map { try baseline($0, "\(ip).baseline") }))
                }
            }
        }
        if let v = f["verification"] {
            let v = try object(v, "factory.verification", known: ["scenarios"])
            if let s = v["scenarios"] {
                for (i, item) in try list(s, "factory.verification.scenarios", limit: maxScenarios).enumerated() {
                    let ip = "factory.verification.scenarios[\(i)]"
                    let o = try object(item, ip, known: ["area", "command", "timeout"])
                    p.scenarios.append(Scenario(area: try areaName(try required(o, "area", ip), "\(ip).area"),
                                                command: try command(try required(o, "command", ip), "\(ip).command"),
                                                timeout: try o["timeout"].map { try integer($0, "\(ip).timeout", Scenario.timeoutRange) } ?? Scenario.defaultTimeout))
                }
            }
        }
        if let r = f["review"] {
            let r = try object(r, "factory.review", known: ["personas", "threshold", "callOwner"])
            if let ps = r["personas"] {
                let path = "factory.review.personas"
                for (i, x) in try list(ps, path, limit: maxPersonas).enumerated() {
                    let n = try areaName(x, "\(path)[\(i)]")
                    guard !p.personas.contains(n) else { throw ProfileError.duplicate(path: path, value: n) }
                    p.personas.append(n)
                }
            }
            if let t = r["threshold"] { p.threshold = try choice(t, "factory.review.threshold") }
            if let c = r["callOwner"] {
                guard let b = c as? NSNumber, isBool(b) else { throw ProfileError.wrongType(path: "factory.review.callOwner", expected: tr("booleano", "a boolean")) }
                p.callOwner = b.boolValue
            }
        }
        if let g = f["guardrails"] {
            let g = try object(g, "factory.guardrails", known: ["budgetSeconds", "maxTries", "destructive", "land", "autoLandPerDay"])
            if let b = g["budgetSeconds"] { p.budgetSeconds = try integer(b, "factory.guardrails.budgetSeconds", budgetRange) }
            if let t = g["maxTries"] { p.maxTries = try integer(t, "factory.guardrails.maxTries", triesRange) }
            if let d = g["destructive"] {
                p.destructive = try list(d, "factory.guardrails.destructive", limit: maxDestructive).enumerated().map { i, x in
                    let ip = "factory.guardrails.destructive[\(i)]"
                    guard let s = x as? String else { throw ProfileError.wrongType(path: ip, expected: tr("texto", "text")) }
                    // ponytail: empty refused too, an empty pattern would match every command
                    guard !s.isEmpty, s.count <= maxDestructiveText, !hasControl(s) else { throw ProfileError.badText(path: ip) }
                    return s
                }
            }
            if let l = g["land"] { p.land = try choice(l, "factory.guardrails.land") }
            if let n = g["autoLandPerDay"] { p.autoLandPerDay = try integer(n, "factory.guardrails.autoLandPerDay", autoLandPerDayRange) }
        }
        if let a = f["autoland"] {
            let a = try object(a, "factory.autoland", known: ["ci", "timeoutSeconds"])
            if let c = a["ci"] { p.autolandCI = try command(c, "factory.autoland.ci") }
            if let t = a["timeoutSeconds"] { p.autolandTimeout = try integer(t, "factory.autoland.timeoutSeconds", budgetRange) }
        }
        if let l = f["land"] { p.landing = try landRules(l) }
        if let pr = f["prose"] {
            let pr = try object(pr, "factory.prose", known: ["traps"])
            if let t = pr["traps"] {
                let path = "factory.prose.traps"
                for (i, x) in try list(t, path, limit: maxTraps).enumerated() {
                    guard let s = x as? String else { throw ProfileError.wrongType(path: "\(path)[\(i)]", expected: tr("texto", "text")) }
                    guard s.unicodeScalars.count == 8, s.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) })
                    else { throw ProfileError.badTrap(path: "\(path)[\(i)]", value: s) }
                    guard !p.traps.contains(s) else { throw ProfileError.duplicate(path: path, value: s) }
                    p.traps.append(s)
                }
            }
        }
        return p
    }

    /// `factory.land`: `tests`, `mode`, `base` and, only when `tests` is `"areas"`, `areas`. Whether `smoke` and the named
    /// areas exist is `ProjectWorkConfig.parse`'s check: this parser sees only `factory`.
    private static func landRules(_ v: Any) throws -> LandRules {
        let path = "factory.land"
        let o = try object(v, path, known: ["tests", "mode", "base", "areas", "auto", "curator"])
        var r = LandRules()
        if let t = o["tests"] {
            let tp = "\(path).tests"
            if let s = t as? String {
                switch s {
                case "smoke": r.tests = .smoke
                case "areas": r.tests = .areas
                default: throw ProfileError.badChoice(path: tp, value: s, allowed: ["smoke", "areas"])
                }
            } else if t is [String: Any] {
                let c = try object(t, tp, known: ["command"])
                r.tests = .command(try command(try required(c, "command", tp), "\(tp).command"))
            } else { throw ProfileError.wrongType(path: tp, expected: tr("'smoke', 'areas' ou {\"command\": \"...\"}", "'smoke', 'areas' or {\"command\": \"...\"}")) }
        }
        if let m = o["mode"] {
            guard let s = m as? String else { throw ProfileError.wrongType(path: "\(path).mode", expected: tr("texto", "text")) }
            guard let mode = LandMode(rawValue: s), mode != .pr else { throw ProfileError.badChoice(path: "\(path).mode", value: s, allowed: ["merge", "squash", "rebase"]) }
            r.mode = mode
        }
        if let b = o["base"] { r.base = try choice(b, "\(path).base") }
        if r.tests == .areas, let a = o["areas"] {
            let ap = "\(path).areas"
            var names: [String] = []
            for (i, x) in try list(a, ap, limit: maxPersonas).enumerated() {
                let n = try areaName(x, "\(ap)[\(i)]")
                guard !names.contains(n) else { throw ProfileError.duplicate(path: ap, value: n) }
                names.append(n)
            }
            r.areas = names
        }
        // r5-1: absent is off; null, false or [] are not a way to say "off".
        if let a = o["auto"] { r.auto = try landAuto(a, "\(path).auto") }
        if let c = o["curator"] {
            // ponytail: valid without `auto` (owner sets them in any order); it has no effect there
            guard let b = c as? NSNumber, isBool(b) else { throw ProfileError.wrongType(path: "\(path).curator", expected: tr("booleano", "a boolean")) }
            r.curator = b.boolValue
        }
        return r
    }

    /// r5-1: `factory.land.auto`. `maxFiles` and `maxLines` are required: an `auto: {}` must never mean an unlimited auto-land.
    private static func landAuto(_ v: Any, _ path: String) throws -> LandAuto {
        let o = try object(v, path, known: ["maxFiles", "maxLines", "denyPaths", "allowPaths"])
        let files = try integer(try required(o, "maxFiles", path), "\(path).maxFiles", autoMaxFilesRange)
        let lines = try integer(try required(o, "maxLines", path), "\(path).maxLines", autoMaxLinesRange)
        func globs(_ key: String, allow: Bool) throws -> [String] {
            guard let d = o[key] else { return [] }
            let dp = "\(path).\(key)"
            var out: [String] = []
            for (i, x) in try list(d, dp, limit: maxDenyPaths).enumerated() {
                let ip = "\(dp)[\(i)]"
                guard let s = x as? String else { throw ProfileError.wrongType(path: ip, expected: tr("texto", "text")) }
                guard confinedGlob(s) else { throw ProfileError.badGlob(path: ip, value: s) }
                guard !allow || LandAuto.allowable(s) else { throw ProfileError.badAllow(path: ip, value: s) }
                guard !out.contains(s) else { throw ProfileError.duplicate(path: ip, value: s) }
                out.append(s)
            }
            return out
        }
        return LandAuto(maxFiles: files, maxLines: lines, denyPaths: try globs("denyPaths", allow: false), allowPaths: try globs("allowPaths", allow: true))
    }

    /// r5-1: a `denyPaths` glob, matched with `PersonaRouter.matches(glob:path:)` (`**` crosses '/', `*` and `?` do not): not empty,
    /// at most `maxGlob` characters, no control, no leading '/', '~' or '$', no '..' component, no backslash.
    public static func confinedGlob(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= maxGlob, !hasControl(s), !s.hasPrefix("/"), !s.hasPrefix("~"), !s.hasPrefix("$"), !s.contains("\\") else { return false }
        return !s.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    private static func object(_ v: Any, _ path: String, known: Set<String>) throws -> [String: Any] {
        guard let o = v as? [String: Any] else { throw ProfileError.wrongType(path: path, expected: tr("objeto", "an object")) }
        if let k = o.keys.filter({ !known.contains($0) }).sorted().first { throw ProfileError.unknownField("\(path).\(k)") }
        return o
    }

    private static func list(_ v: Any, _ path: String, limit: Int) throws -> [Any] {
        guard let a = v as? [Any] else { throw ProfileError.wrongType(path: path, expected: tr("lista", "a list")) }
        guard a.count <= limit else { throw ProfileError.tooMany(path: path, count: a.count, limit: limit) }
        return a
    }

    private static func required(_ o: [String: Any], _ key: String, _ path: String) throws -> Any {
        guard let v = o[key] else { throw ProfileError.missingField("\(path).\(key)") }
        return v
    }

    private static func command(_ v: Any, _ path: String) throws -> String {
        do { return try ProjectWorkConfig.command(v, key: path) }
        catch let e as ProjectWorkConfig.ConfigError { throw ProfileError.badCommand(e) }
        catch { throw ProfileError.wrongType(path: path, expected: tr("texto", "text")) }
    }

    private static func areaName(_ v: Any, _ path: String) throws -> String {
        guard let s = v as? String else { throw ProfileError.wrongType(path: path, expected: tr("texto", "text")) }
        guard ProjectWorkConfig.validAreaName(s) else { throw ProfileError.badName(path: path, name: s) }
        return s
    }

    private static func baseline(_ v: Any, _ path: String) throws -> String {
        guard let s = v as? String else { throw ProfileError.wrongType(path: path, expected: tr("texto", "text")) }
        guard confinedPath(s) else { throw ProfileError.badBaseline(path: path) }
        return s
    }

    /// A repository-relative path: not empty, at most `maxBaseline` characters, no leading '/', '~' or '$', no control, and no component
    /// that is empty, `.`, `..`, `.git` or ends in `.git` (a nested repo's config runs `core.fsmonitor` outside the sandbox),
    /// `.collie` or `collie-work.json` (the daemon writes there unsandboxed). Case-insensitive: the default macOS volume is.
    /// U4's bait catalog and `FactoryRatchet.target` use the same rule.
    public static func confinedPath(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= maxBaseline, !s.hasPrefix("/"), !s.hasPrefix("~"), !s.hasPrefix("$"), !hasControl(s) else { return false }
        return s.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { c in
            let l = c.lowercased()
            return !l.isEmpty && l != "." && l != ".." && !l.hasSuffix(".git") && l != ".collie" && l != "collie-work.json"
        }
    }

    private static func choice<T: RawRepresentable & CaseIterable>(_ v: Any, _ path: String) throws -> T where T.RawValue == String {
        guard let s = v as? String else { throw ProfileError.wrongType(path: path, expected: tr("texto", "text")) }
        guard let c = T(rawValue: s) else { throw ProfileError.badChoice(path: path, value: s, allowed: T.allCases.map(\.rawValue)) }
        return c
    }

    private static func integer(_ v: Any, _ path: String, _ range: ClosedRange<Int>) throws -> Int {
        guard let n = v as? NSNumber, !isBool(n), let i = Int(exactly: n.doubleValue) else { throw ProfileError.wrongType(path: path, expected: tr("número inteiro", "an integer")) }
        guard range.contains(i) else { throw ProfileError.outOfRange(path: path, value: i, range: range) }
        return i
    }

    private static func hasControl(_ s: String) -> Bool { s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }
    private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
}

/// l4-2: what `factory.land.tests` runs in the landing pre-check: `smoke`, the changed files' areas plus `smoke`
/// (`HarnessHook.turnEndCommand`'s rule, or `LandRules.areas` when listed), or one command run on its own (not chained).
public enum LandTests: Sendable, Equatable, Codable {
    case smoke, areas, command(String)

    /// r5-9: as the file writes it (`"smoke"`, `"areas"`, `{"command": "..."}`), so `admin.paddock.auto-pin --show` reads.
    private enum K: String, CodingKey { case command }
    public init(from d: Decoder) throws {
        if let s = try? d.singleValueContainer().decode(String.self) {
            switch s {
            case "smoke": self = .smoke
            case "areas": self = .areas
            default: throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "tests '\(s)'"))
            }
        } else { self = .command(try d.container(keyedBy: K.self).decode(String.self, forKey: .command)) }
    }
    public func encode(to e: Encoder) throws {
        switch self {
        case .smoke: var c = e.singleValueContainer(); try c.encode("smoke")
        case .areas: var c = e.singleValueContainer(); try c.encode("areas")
        case .command(let x): var c = e.container(keyedBy: K.self); try c.encode(x, forKey: .command)
        }
    }
}

/// l4-2: `factory.land.base`. `protected`: the base takes no direct landing (the block is l4-5's).
public enum LandBase: String, Sendable, Equatable, CaseIterable, Codable { case open, protected }

/// l4-2: `factory.land`, always read from the commit at the paddock's HEAD (`AndarLandConfig`), never from the andar.
public struct LandRules: Sendable, Equatable, Codable {
    public var tests: LandTests, mode: LandMode, base: LandBase
    /// Only read when `tests` is `.areas`; nil there: the areas come from the changed files.
    public var areas: [String]?
    /// r5-1: nil, the landing always asks the owner; the curator is only called with `auto`.
    public var auto: LandAuto?
    public var curator: Bool
    public init(tests: LandTests = .smoke, mode: LandMode = .merge, base: LandBase = .open, areas: [String]? = nil, auto: LandAuto? = nil, curator: Bool = false) {
        self.tests = tests; self.mode = mode; self.base = base; self.areas = areas; self.auto = auto; self.curator = curator
    }
}

/// r5-1: `factory.land.auto`, the owner's limits for an automatic landing. No field has an "unlimited" default.
/// r5-10: `allowPaths`, the owner's allow list: an andar lands on its own only when every path its diff brings in matches
/// one (`AndarRisk.decide`); empty, it always asks. The pre-check runs the andar's own files (scripts, `Package.swift`,
/// tests), so list only paths that are NOT tests, scripts, build or configuration (`docs/**`, `Sources/Feature/**` of
/// content): listing `Package.swift`, `Tests/**` or `scripts/**` accepts that an andar rewrites its own check.
public struct LandAuto: Sendable, Equatable, Codable {
    public var maxFiles: Int, maxLines: Int, denyPaths: [String], allowPaths: [String]
    public init(maxFiles: Int, maxLines: Int, denyPaths: [String] = [], allowPaths: [String] = []) {
        self.maxFiles = maxFiles; self.maxLines = maxLines; self.denyPaths = denyPaths; self.allowPaths = allowPaths
    }

    /// r5-10: an `allowPaths` glob that cannot reach the whole root nor Collie's files: a `confinedGlob` whose first part
    /// has a literal character and no `**` (that crosses '/'): never `**`, `*`, `*/**`, `**.swift`; `*.md` and `docs/**` are
    /// fine. The first part is never `.collie`, `.git` nor `collie-work.json` (`AndarRisk.builtIn` still wins on top).
    public static func allowable(_ s: String) -> Bool {
        guard FactoryProfile.confinedGlob(s), let first = s.split(separator: "/", omittingEmptySubsequences: false).first else { return false }
        let f = first.lowercased()
        return f.contains { $0 != "*" && $0 != "?" } && !f.contains("**") && ![".collie", ".git", "collie-work.json"].contains(f)
    }
}

/// r5-9: everything the landing reads from the `collie-work.json` at the paddock's HEAD to decide an automatic landing
/// and to run its pre-check: the one source of the hash `Paddock.autoPin` holds and of what `AndarRisk.decide` uses.
/// Enumerated from the code (a field the landing reads and this type leaves out is a bug):
/// - `land`, all of `factory.land` (`LandRules`): `base` (`AndarLand.gates`), `tests`, `areas` and `mode`
///   (`AndarPrecheckRunner`, `AndarMergeSim`), `mode` (`AndarLand.land`), `auto` (`AndarRisk.decide`), `curator`
///   (`AndarLandFlow.afterGreen`). Encoded by `Codable`, so a new `LandRules` field enters the hash by itself.
/// - `smoke` (top level): `AndarPrecheckRunner.command` for `.smoke`, for `.areas` with no area touched, and the tail of
///   `ProjectWorkConfig.composeCheck`.
/// - `areas` (top level, area → command): `AndarPrecheckRunner.command` with `.areas` (`composeCheck`).
/// Not read by the landing: `gate` and `fields` (the field land's), `precheck` and `full` (the harness hook's), `harness`
/// (pinned apart, `HarnessPin`), `andares` (the machine's check slots), the rest of `factory` (the loop's). The curator's
/// persona is built in (`AndarCurator.persona`), never the file's.
public struct LandPinInput: Sendable, Equatable, Codable {
    public var land: LandRules
    public var smoke: String?
    public var areas: [String: String]
    public init(land: LandRules, smoke: String? = nil, areas: [String: String] = [:]) { self.land = land; self.smoke = smoke; self.areas = areas }

    /// The parsed file's input; nil: no `factory.land` (validated landing off).
    public init?(_ c: ProjectWorkConfig) {
        guard let l = c.factory?.landing else { return nil }
        self.init(land: l, smoke: c.smoke, areas: c.areas)
    }

    /// SHA-256 hex of the canonical form: JSON with sorted keys, `auto.denyPaths` and `auto.allowPaths` lowercased and sorted (`AndarRisk`
    /// matches them lowercased, so order and case do not change what the rule allows). Key order, spaces and fields the
    /// landing does not read never change it.
    public var hash: String {
        var c = self
        c.land.auto?.denyPaths = (land.auto?.denyPaths ?? []).map { $0.lowercased() }.sorted()
        c.land.auto?.allowPaths = (land.auto?.allowPaths ?? []).map { $0.lowercased() }.sorted()
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? enc.encode(c)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
