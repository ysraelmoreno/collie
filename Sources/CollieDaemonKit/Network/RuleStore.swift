import Foundation
import CollieNetwork
import CollieProtocol
import CollieCore

/// The map rules (`network.rule-*`), global to the Mac: `file` (`<root>/network/rules.json`) keeps them all; `active`
/// (`<runDir>/network/rules.json`) is what every mitmdump's addon reads: the enabled ones, in order (`MapRule.activeFile`).
/// Both are rewritten on every change, atomically (rename) and 0600. A daemon start loads them all **disabled**: a mock
/// never stays on by surprise, and a terminal's rules (`owner`) are gone: they die with their terminal.
/// n3: a session with rules of its own (`target`, a `term:` agent's) reads `active(for:)`, `rules-<target>.json` next to
/// `active`: its rules plus the untargeted ones; the shared file never holds a targeted rule.
actor RuleStore {
    nonisolated let file: URL, active: URL
    private var rules: [MapRule]
    /// The targets whose own active file exists: rewritten on every change.
    private var targets: Set<String> = []

    init(file: URL, active: URL) {
        self.file = file; self.active = active
        var saved: [MapRule] = []
        if let data = try? Data(contentsOf: file) {
            if let rules = try? JSONDecoder().decode([MapRule].self, from: data), (try? MapRule.validate(rules)) != nil { saved = rules }
            else {   // unreadable (another version, a hand edit): kept aside, never overwritten
                try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("bad-\(Int(Date().timeIntervalSince1970))"))
            }
        }
        rules = saved.filter { $0.owner == nil }.map { var r = $0; r.enabled = false; return r }
        try? Self.write(MapRule.activeFile([]), to: active)
        try? Self.write((try? JSONEncoder().encode(rules)) ?? Data("[]".utf8), to: file)
    }

    func all() -> [MapRule] { rules }

    /// The addon's file for `target`'s session: the shared one, unless `target` has a file of its own (`term:`, and n10
    /// `host`: only the owner's `--target host` rules, never the shared file).
    func active(for target: String) -> URL {
        guard NetTarget(id: target)?.kind == "terminal" || target == NetTarget.host.id else { return active }
        let url = Self.activeURL(active, target)
        if targets.insert(target).inserted { try? Self.write(MapRule.activeFile(rules, target: target), to: url) }
        return url
    }

    static func activeURL(_ active: URL, _ target: String) -> URL {
        active.deletingLastPathComponent().appendingPathComponent("rules-" + target.replacingOccurrences(of: ":", with: "-") + ".json")
    }

    /// Appended (last in order); a clashing id gets a new one. Returns the rule as stored. An owned rule counts against
    /// its terminal's `maxRulesPerTerminal`.
    func add(_ r: MapRule) throws(ProtocolError) -> MapRule {
        var r = r
        if let o = r.owner, rules.filter({ $0.owner == o }).count >= MapRule.maxRulesPerTerminal {
            throw ProtocolError(code: .invalidArgs, message: tr(
                "no máximo \(MapRule.maxRulesPerTerminal) regras por terminal; remova uma (network.rule-remove)",
                "at most \(MapRule.maxRulesPerTerminal) rules per terminal; remove one (network.rule-remove)"))
        }
        while rules.contains(where: { $0.id == r.id }) { r.id = MapRule.makeID() }
        try save(rules + [r])
        return r
    }

    /// Every rule `owner` made (its terminal closed); its own active file goes too.
    func removeOwned(by owner: UUID) {
        let t = "term:" + owner.uuidString
        if rules.contains(where: { $0.owner == owner }) { try? save(rules.filter { $0.owner != owner }) }
        if targets.remove(t) != nil { try? FileManager.default.removeItem(at: Self.activeURL(active, t)) }
    }

    /// Only these ids (a terminal's `rule-clear`: the rules it sees).
    func remove(ids: Set<String>) { try? save(rules.filter { !ids.contains($0.id) }) }

    func remove(_ id: String) throws(ProtocolError) {
        let i = try index(id)
        var next = rules; next.remove(at: i)
        try save(next)
    }

    func setEnabled(_ id: String, _ on: Bool) throws(ProtocolError) {
        let i = try index(id)
        var next = rules; next[i].enabled = on
        try save(next)
    }

    func clear() { try? save([]) }

    func rule(_ id: String) throws(ProtocolError) -> MapRule { rules[try index(id)] }

    private func index(_ id: String) throws(ProtocolError) -> Int {
        guard let i = rules.firstIndex(where: { $0.id == id }) else { throw ProtocolError(code: .notFound, message: "No rule '\(id)'") }
        return i
    }

    /// Validates, writes both files, then keeps `next`; a refused or failed change leaves everything as it was.
    private func save(_ next: [MapRule]) throws(ProtocolError) {
        do throws(MapRuleError) { try MapRule.validate(next) } catch { throw ProtocolError(code: .invalidArgs, message: error.message) }
        do {
            try Self.write(try JSONEncoder().encode(next), to: file)
            try Self.write(MapRule.activeFile(next), to: active)
            for t in targets { try Self.write(MapRule.activeFile(next, target: t), to: Self.activeURL(active, t)) }
        } catch { throw ProtocolError(code: .internal, message: "cannot save the rules: \(error.localizedDescription)") }
        rules = next
    }

    /// A 0600 temp file renamed over `url`: a reader sees the old file or the new one, never half of one.
    static func write(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString.prefix(8))")
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(tmp.path, url.path) == 0 else {
            let e = errno; try? FileManager.default.removeItem(at: tmp)
            throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EIO)
        }
    }
}
