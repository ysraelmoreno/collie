import Foundation

/// b1 (rename andar → bay, decision a934b0b2, 2026-11-28): the one file of the production code with the old names.
/// Everything is written with the new name; what was saved with the old one (the owner's live bays: `workspace.json`,
/// the daemon's folders, git branches and folders, `collie-work.json`) is still read. Everywhere else names only the
/// constants and helpers here (the b3 sweep fails on the old word outside this file and the `BayLegacy*Tests` suites).
public enum BayLegacy {
    /// Each renamed JSON key of a persisted type → the old one it replaced (`Workspace.bays`, `TerminalRecord.bayId`,
    /// `Work.bayId`, `BayPrecheck.bayHead`, `BayDecision.bayHead`, `BayOrphanWarning.bayId`, the landing marker's `bay`
    /// and `bayHead`, `WorkspaceSnapshot.bays`/`bayWarnings`).
    public static let legacyKeys: [String: String] = [
        "bays": "andares", "bayId": "andarId", "bayHead": "andarHead", "bayWarnings": "andarWarnings", "bay": "andar",
    ]
    /// `WorkspaceEvent`'s old `t` values → the new ones.
    public static let legacyFrames: [String: String] = [
        "andar": "bay", "andarRemoved": "bayRemoved", "andarWarning": "bayWarning", "andarWarningRemoved": "bayWarningRemoved",
    ]
    /// The daemon root's folders: new → old (`bays/` the drop's patches, `bay-warnings/`, `bay-landing/`).
    public static let legacyDirs: [String: String] = [
        "bays": "andares", "bay-warnings": "andar-warnings", "bay-landing": "andar-landing",
    ]
    /// A bay made before the rename keeps its branch and folder (the record's `branch` and `path`, never recomputed).
    public static let legacyBranchPrefix = "collie/andar/"
    public static let legacyDirPrefix = "andar-"
    /// The old word, still a reserved paddock name (`andar`, `andar-*`): it would block the old refs or look like a bay.
    public static let legacyReservedName = "andar"
    /// `collie-work.json`'s old key for `bays` (`maxChecks`), still accepted as an alias.
    public static let legacyConfigKey = "andares"

    /// Any key by its string (the old names are not in the types' `CodingKeys`).
    public struct Key: CodingKey {
        public var stringValue: String
        public var intValue: Int? { nil }
        public init(_ s: String) { stringValue = s }
        public init?(stringValue: String) { self.stringValue = stringValue }
        public init?(intValue: Int) { nil }
    }

    /// The key to read for `key` in `d`: the new one when present (both present: the new one wins), else the old one,
    /// else the new one (absent: the type's default).
    public static func present<K: CodingKey>(_ key: K, in d: Decoder) -> Key {
        guard let c = try? d.container(keyedBy: Key.self), !c.contains(Key(key.stringValue)),
              let old = legacyKeys[key.stringValue], c.contains(Key(old)) else { return Key(key.stringValue) }
        return Key(old)
    }

    /// The value under `key` in `c`, else under its old name in `d`; nil when neither is there or decodes. Never throws:
    /// a required field ends with its own `c.decode(…)` after this, an optional one keeps its default.
    public static func decode<T: Decodable, K: CodingKey>(_ t: T.Type, _ c: KeyedDecodingContainer<K>, _ key: K, _ d: Decoder) -> T? {
        if let v = (try? c.decodeIfPresent(t, forKey: key)) ?? nil { return v }
        guard let old = legacyKeys[key.stringValue], let l = try? d.container(keyedBy: Key.self) else { return nil }
        return (try? l.decodeIfPresent(t, forKey: Key(old))) ?? nil
    }

    /// The event tag `t`, with an old one mapped to the new.
    public static func frame(_ t: String) -> String { legacyFrames[t] ?? t }

    /// The daemon folder `name` under `root`, new first, then its old twin (when it has one): read both, write the first.
    public static func dirs(_ root: URL, _ name: String) -> [URL] {
        [root.appendingPathComponent(name)] + (legacyDirs[name].map { [root.appendingPathComponent($0)] } ?? [])
    }
}
