import Foundation

/// h1: the `harness` key of `collie-work.json` (docs/superpowers/specs/harness/h1.md): the checks and guardrails of
/// development outside a loop. Pure and strict like `FactoryProfile`: an unknown field at any level of `harness` is an
/// error with its path, never a warning (a guardrail with a typo would silently not guard). Every mode starts `advisory`.
/// Values come from the repository (an agent may write the file): whoever shows one cleans it.
public struct HarnessConfig: Sendable, Equatable {
    public static let maxEditRules = 10, maxGlobs = 10, maxDeny = 40, maxProtect = 40, maxRequireBefore = 40, maxPattern = 200
    public static let timeoutRange = 1...600
    /// Named per-layer defaults, in seconds.
    public static let defaultEditTimeout = 5, defaultTurnEndTimeout = 120
    /// The special values of `turnEnd.run`, `commit.run` and `requireBefore.check`.
    public static let areasRun = "areas", gateRun = "gate", smokeCheck = "smoke"

    public enum Mode: String, Sendable, Equatable, CaseIterable { case advisory, ask, block }

    public struct EditRule: Sendable, Equatable {
        public var paths: [String], run: String, mode: Mode, timeout: Int
        public init(paths: [String], run: String, mode: Mode = .advisory, timeout: Int = HarnessConfig.defaultEditTimeout) {
            self.paths = paths; self.run = run; self.mode = mode; self.timeout = timeout
        }
    }
    /// `run` is a command or `"areas"` (the areas of the changed files).
    public struct TurnEnd: Sendable, Equatable {
        public var run: String, mode: Mode, timeout: Int
        public init(run: String, mode: Mode = .advisory, timeout: Int = HarnessConfig.defaultTurnEndTimeout) { self.run = run; self.mode = mode; self.timeout = timeout }
    }
    /// `run` is a command or `"gate"` (the file's `gate`); applied by the git hook.
    /// hc7 m2: `timeout` (seconds) bounds the git hook's run; default the range's top (what pre-commit always waited).
    public struct Commit: Sendable, Equatable {
        public var run: String, mode: Mode, timeout: Int
        public init(run: String, mode: Mode = .advisory, timeout: Int = HarnessConfig.timeoutRange.upperBound) { self.run = run; self.mode = mode; self.timeout = timeout }
    }
    public struct Deny: Sendable, Equatable {
        public var match: String, mode: Mode, message: String?
        public init(match: String, mode: Mode = .advisory, message: String? = nil) { self.match = match; self.mode = mode; self.message = message }
    }
    /// `check` is `"gate"`, `"smoke"` or the name of an area of the file.
    public struct RequireBefore: Sendable, Equatable {
        public var match: String, check: String
        public init(match: String, check: String) { self.match = match; self.check = check }
    }

    public var precheck: String?
    public var edit: [EditRule] = []
    public var turnEnd: TurnEnd?
    public var commit: Commit?
    public var deny: [Deny] = [], protect: [String] = [], requireBefore: [RequireBefore] = []
    /// hc4: what a hit of `protect` is (`guardrails.protectMode`, default `block`): the write refused before it runs, and a
    /// protected file changed against the harness base at the end of the turn and in `harness.check`.
    /// The built-in protect (`collie-work.json`, `.collie/**`) is always `block`.
    public var protectMode: Mode = .block

    public init() {}

    public enum HarnessError: Error, Sendable, Equatable {
        case unknownField(String)
        case missingField(String)
        case wrongType(path: String, expected: String)
        /// A command broke the rules of the file's other commands; the key inside is the path.
        case badCommand(ProjectWorkConfig.ConfigError)
        case badMode(path: String, value: String)
        case badTimeout(path: String)
        case tooMany(path: String, count: Int, limit: Int)
        case emptyList(String)
        /// A `match`, glob or `message`: empty, longer than `maxPattern` or with a control character.
        case badPattern(path: String)
        case unknownCheck(path: String, name: String, areas: [String])

        /// One line, in Portuguese, with the path. Values come from the file: the renderer cleans them.
        public var message: String {
            switch self {
            case .unknownField(let p): "campo desconhecido '\(p)' na harness"
            case .missingField(let p): "falta o campo obrigatório '\(p)' na harness"
            case .wrongType(let p, let e): "'\(p)' precisa ser \(e)"
            case .badCommand(let e): e.message
            case .badMode(let p, let v): "'\(p)' é '\(v)'; use " + Mode.allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ")
            case .badTimeout(let p): "'\(p)' precisa ser inteiro de \(timeoutRange.lowerBound) a \(timeoutRange.upperBound) (segundos)"
            case .tooMany(let p, let n, let l): "'\(p)' tem \(n) itens; o limite é \(l)"
            case .emptyList(let p): "'\(p)' precisa ter pelo menos um item"
            case .badPattern(let p): "'\(p)' precisa ser texto não vazio de até \(maxPattern) caracteres, sem controle"
            case .unknownCheck(let p, let n, let all):
                "'\(p)' é '\(n)', que não é 'gate', 'smoke' nem área de collie-work.json; "
                    + (all.isEmpty ? "o arquivo não define nenhuma área" : "existem: \(all.joined(separator: ", "))")
            }
        }
    }

    /// Strict parse of the already decoded value of `harness`; `areas` are the file's area names (for `requireBefore.check`).
    public static func parse(_ harness: Any, areas: Set<String>) -> Result<HarnessConfig, HarnessError> {
        do { return .success(try read(harness, areas: areas)) } catch let e as HarnessError { return .failure(e) } catch { return .failure(.wrongType(path: "harness", expected: "objeto")) }
    }

    private static func read(_ harness: Any, areas: Set<String>) throws -> HarnessConfig {
        var h = HarnessConfig()
        let o = try object(harness, "harness", known: ["precheck", "edit", "turnEnd", "commit", "guardrails"])
        if let v = o["precheck"] { h.precheck = try command(v, "harness.precheck") }
        if let v = o["edit"] {
            for (i, item) in try list(v, "harness.edit", limit: maxEditRules).enumerated() {
                let ip = "harness.edit[\(i)]"
                let r = try object(item, ip, known: ["paths", "run", "mode", "timeout"])
                let paths = try list(try required(r, "paths", ip), "\(ip).paths", limit: maxGlobs)
                guard !paths.isEmpty else { throw HarnessError.emptyList("\(ip).paths") }
                h.edit.append(EditRule(paths: try paths.enumerated().map { j, g in try pattern(g, "\(ip).paths[\(j)]") },
                                       run: try command(try required(r, "run", ip), "\(ip).run"),
                                       mode: try mode(r["mode"], "\(ip).mode"),
                                       timeout: try timeout(r["timeout"], "\(ip).timeout", default: defaultEditTimeout)))
            }
        }
        if let v = o["turnEnd"] {
            let t = try object(v, "harness.turnEnd", known: ["run", "mode", "timeout"])
            h.turnEnd = TurnEnd(run: try command(try required(t, "run", "harness.turnEnd"), "harness.turnEnd.run"),
                                mode: try mode(t["mode"], "harness.turnEnd.mode"),
                                timeout: try timeout(t["timeout"], "harness.turnEnd.timeout", default: defaultTurnEndTimeout))
        }
        if let v = o["commit"] {
            let c = try object(v, "harness.commit", known: ["run", "mode", "timeout"])
            h.commit = Commit(run: try command(try required(c, "run", "harness.commit"), "harness.commit.run"), mode: try mode(c["mode"], "harness.commit.mode"),
                              timeout: try timeout(c["timeout"], "harness.commit.timeout", default: timeoutRange.upperBound))
        }
        if let v = o["guardrails"] {
            let g = try object(v, "harness.guardrails", known: ["deny", "protect", "protectMode", "requireBefore"])
            if let d = g["deny"] {
                for (i, item) in try list(d, "harness.guardrails.deny", limit: maxDeny).enumerated() {
                    let ip = "harness.guardrails.deny[\(i)]"
                    let r = try object(item, ip, known: ["match", "mode", "message"])
                    h.deny.append(Deny(match: try pattern(try required(r, "match", ip), "\(ip).match"), mode: try mode(r["mode"], "\(ip).mode"),
                                       message: try r["message"].map { try pattern($0, "\(ip).message") }))
                }
            }
            if let p = g["protect"] {
                h.protect = try list(p, "harness.guardrails.protect", limit: maxProtect).enumerated().map { i, x in try pattern(x, "harness.guardrails.protect[\(i)]") }
            }
            if g["protectMode"] != nil { h.protectMode = try mode(g["protectMode"], "harness.guardrails.protectMode") }
            if let r = g["requireBefore"] {
                for (i, item) in try list(r, "harness.guardrails.requireBefore", limit: maxRequireBefore).enumerated() {
                    let ip = "harness.guardrails.requireBefore[\(i)]"
                    let o = try object(item, ip, known: ["match", "check"])
                    let check = try required(o, "check", ip)
                    guard let name = check as? String else { throw HarnessError.wrongType(path: "\(ip).check", expected: "texto") }
                    guard name == gateRun || name == smokeCheck || areas.contains(name) else {
                        throw HarnessError.unknownCheck(path: "\(ip).check", name: name, areas: areas.sorted())
                    }
                    h.requireBefore.append(RequireBefore(match: try pattern(try required(o, "match", ip), "\(ip).match"), check: name))
                }
            }
        }
        return h
    }

    private static func object(_ v: Any, _ path: String, known: Set<String>) throws -> [String: Any] {
        guard let o = v as? [String: Any] else { throw HarnessError.wrongType(path: path, expected: "objeto") }
        if let k = o.keys.filter({ !known.contains($0) }).sorted().first { throw HarnessError.unknownField("\(path).\(k)") }
        return o
    }

    private static func list(_ v: Any, _ path: String, limit: Int) throws -> [Any] {
        guard let a = v as? [Any] else { throw HarnessError.wrongType(path: path, expected: "lista") }
        guard a.count <= limit else { throw HarnessError.tooMany(path: path, count: a.count, limit: limit) }
        return a
    }

    private static func required(_ o: [String: Any], _ key: String, _ path: String) throws -> Any {
        guard let v = o[key] else { throw HarnessError.missingField("\(path).\(key)") }
        return v
    }

    private static func command(_ v: Any, _ path: String) throws -> String {
        do { return try ProjectWorkConfig.command(v, key: path) }
        catch let e as ProjectWorkConfig.ConfigError { throw HarnessError.badCommand(e) }
        catch { throw HarnessError.wrongType(path: path, expected: "texto") }
    }

    private static func pattern(_ v: Any, _ path: String) throws -> String {
        guard let s = v as? String else { throw HarnessError.wrongType(path: path, expected: "texto") }
        // ponytail: empty refused too, an empty pattern would match everything
        guard !s.isEmpty, s.count <= maxPattern,
              !s.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format })
        else { throw HarnessError.badPattern(path: path) }
        return s
    }

    /// Absent: `advisory` (nothing blocks by default).
    private static func mode(_ v: Any?, _ path: String) throws -> Mode {
        guard let v else { return .advisory }
        guard let s = v as? String else { throw HarnessError.wrongType(path: path, expected: "texto") }
        guard let m = Mode(rawValue: s) else { throw HarnessError.badMode(path: path, value: s) }
        return m
    }

    private static func timeout(_ v: Any?, _ path: String, default d: Int) throws -> Int {
        guard let v else { return d }
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue == n.doubleValue.rounded(),
              abs(n.doubleValue) < 1e9, timeoutRange.contains(n.intValue)
        else { throw HarnessError.badTimeout(path: path) }
        return n.intValue
    }
}

extension HarnessConfig.Mode {
    /// `advisory` < `ask` < `block`.
    public var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

extension ProjectWorkConfig {
    /// hb1: `self` (read at HEAD) keeps every rule of `base`'s harness at the same or a stricter mode, the `protect`,
    /// `deny` and `requireBefore` of the base among its own, and unchanged the commands those rules name (`gate`, `smoke`,
    /// the areas). Only such a read replaces the paddock's base without the owner; anything else is looser.
    /// ponytail: a changed `run`, `timeout` or `precheck` counts as looser (no "stricter command" ordering exists)
    public func isAtLeastAsStrict(as base: ProjectWorkConfig) -> Bool {
        guard let b = base.harness else { return true }
        guard let h = harness else { return false }
        typealias M = HarnessConfig.Mode
        func ge(_ a: M, _ b: M) -> Bool { a.rank >= b.rank }
        guard b.precheck == nil || h.precheck == b.precheck,
              b.edit.allSatisfy({ e in h.edit.contains { $0.paths == e.paths && $0.run == e.run && $0.timeout == e.timeout && ge($0.mode, e.mode) } }),
              b.turnEnd.map({ t in h.turnEnd.map { $0.run == t.run && $0.timeout == t.timeout && ge($0.mode, t.mode) } ?? false }) ?? true,
              b.commit.map({ c in h.commit.map { $0.run == c.run && $0.timeout <= c.timeout && ge($0.mode, c.mode) } ?? false }) ?? true,
              b.deny.allSatisfy({ d in h.deny.contains { $0.match == d.match && ge($0.mode, d.mode) } }),
              Set(b.protect).isSubset(of: h.protect), ge(h.protectMode, b.protectMode),
              b.requireBefore.allSatisfy(h.requireBefore.contains)
        else { return false }
        // the rules that name a check of the file: those commands are part of the rule
        let named = b.requireBefore.map(\.check) + [b.commit?.run, b.turnEnd?.run].compactMap { $0 }
        let special: Set<String> = Set([HarnessConfig.gateRun, HarnessConfig.smokeCheck, HarnessConfig.areasRun]).union(base.areas.keys)
        if named.contains(where: special.contains), gate != base.gate || smoke != base.smoke || areas != base.areas { return false }
        return true
    }
}
