import Foundation
import CollieCore
import CollieProtocol

/// r5-2: what a landing really brings in: the pre-check's tree against the base's tree (`git diff --numstat -z
/// --no-renames`), the same in every mode (`merge`, `squash`, `rebase`). Not `base..branch`, which counts what the base
/// already has. Renames do not exist here: the old and the new path are both entries.
struct AndarDiffStats: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        var path: String, added: Int, deleted: Int, binary: Bool
    }
    var entries: [Entry]
    /// r5-6: paths whose old or new mode is `120000` (a symlink), from `git diff --raw` of the same diff: the numstat
    /// does not show modes. Defaulted, so every `AndarDiffStats(entries:)` stays as it was.
    var symlinks: [String] = []
    /// r5-7: paths whose old or new mode is `160000` (a gitlink: a submodule's commit), from the same raw diff. The numstat
    /// counts a bump as one line while it brings another repository's whole commit.
    var submodules: [String] = []
    var files: Int { entries.count }
    var lines: Int { entries.reduce(0) { $0 + $1.added + $1.deleted } }

    /// nil (the caller asks the owner): git failed, its output was cut, or a line could not be read (numstat or raw).
    static func read(base: String, tree: String, dir: URL, host: some LoopHost) async -> AndarDiffStats? {
        // r5-8: a `submodule.<n>.ignore = all` (`.gitmodules`) or `diff.ignoreSubmodules=all` (config) would hide the gitlink
        let diff = ["-c", "diff.ignoreSubmodules=none", "diff", "--ignore-submodules=none"]
        guard let r = try? await host.laneGit(diff + ["--numstat", "-z", "--no-renames", "\(base)^{tree}", tree], in: dir),
              var stats = parse(r),
              let raw = try? await host.laneGit(diff + ["--raw", "-z", "--no-renames", "\(base)^{tree}", tree], in: dir),
              let modes = parseRaw(raw) else { return nil }
        stats.symlinks = modes.symlinks
        stats.submodules = modes.submodules
        return stats
    }

    /// r5-6: `:oldmode newmode oldsha newsha status\0path\0` per file; the paths with a `120000` mode on either side.
    static func parseSymlinks(_ r: ProcessResult) -> [String]? { parseRaw(r)?.symlinks }

    /// r5-7: the raw diff's special modes, either side: `120000` (symlink) and `160000` (gitlink).
    static func parseRaw(_ r: ProcessResult) -> (symlinks: [String], submodules: [String])? {
        guard r.status == 0, !r.truncated else { return nil }
        let f = r.stdout.split(separator: "\0", omittingEmptySubsequences: true)
        guard f.count % 2 == 0 else { return nil }
        var links: [String] = [], subs: [String] = []
        for i in stride(from: 0, to: f.count, by: 2) {
            let h = f[i].split(separator: " ")
            guard h.count == 5, h[0].hasPrefix(":"), !f[i + 1].isEmpty else { return nil }
            let old = h[0].dropFirst(), new = h[1]
            if old == "120000" || new == "120000" { links.append(String(f[i + 1])) }
            if old == "160000" || new == "160000" { subs.append(String(f[i + 1])) }
        }
        return (links, subs)
    }

    /// `added\tdeleted\tpath\0` per file (`-\t-` for a binary one).
    static func parse(_ r: ProcessResult) -> AndarDiffStats? {
        guard r.status == 0, !r.truncated else { return nil }
        var entries: [Entry] = []
        for record in r.stdout.split(separator: "\0", omittingEmptySubsequences: true) {
            let f = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard f.count == 3, !f[2].isEmpty else { return nil }
            if f[0] == "-", f[1] == "-" {
                entries.append(Entry(path: String(f[2]), added: 0, deleted: 0, binary: true))
            } else {
                guard let a = Int(f[0]), let d = Int(f[1]), a >= 0, d >= 0 else { return nil }
                entries.append(Entry(path: String(f[2]), added: a, deleted: d, binary: false))
            }
        }
        return AndarDiffStats(entries: entries)
    }
}

/// r5-2: the deterministic risk rule of a landing. Pure: the curator cannot get around it, and `combine` only raises it.
enum AndarRisk {
    enum Decision: Sendable, Equatable, Codable {
        case auto
        case ask([Reason])
    }

    enum Reason: Sendable, Equatable, Codable {
        case noAutoRule
        case tooManyFiles(Int, Int)
        case tooManyLines(Int, Int)
        case deniedPath(String, String)
        /// r5-10: a path the diff brings in that matches no `allowPaths` of the owner.
        case notAllowed(String)
        /// r5-10: `auto` without `allowPaths`: the owner has not listed where it counts.
        case noAllowList
        /// `collie-work.json` at the root or anything under `.collie/`: always asks, without any `denyPaths`.
        case builtInPath(String)
        /// Counts as going past `maxLines`: its size is unknown.
        case binaryFile(String)
        /// r5-6: a symlink brought in (mode `120000`): what reads it follows it out of the repository.
        case symlink(String)
        /// r5-7: a submodule moved (mode `160000`) or `.gitmodules` changed: another repository's code comes in.
        case submodule(String)
        case statsUnavailable
        /// r5-8: the HEAD's `factory.land.auto` is not the one the owner pinned (`changed`: a pin exists, the file moved since).
        case autoNotPinned(changed: Bool)
        /// The card's last line when reasons past `AndarDecision.maxReasons` were left out: how many.
        case moreFiles(Int)
        /// One line of the curator's `ask`.
        case curator(String)

        /// One line, no control character; paths from the repository are cleaned and capped.
        var message: String {
            switch self {
            case .noAutoRule: tr("a regra do cercado não permite aterrissar sozinho: aguarde o dono", "the paddock's rule does not allow landing on its own: wait for the owner")
            case .tooManyFiles(let n, let m): tr("\(n) arquivos, o limite é \(m)", "\(n) files, the limit is \(m)")
            case .tooManyLines(let n, let m): tr("\(n) linhas, o limite é \(m)", "\(n) lines, the limit is \(m)")
            case .deniedPath(let p, let g): tr("\(Self.safe(p)) casa \(Self.safe(g)) (denyPaths)", "\(Self.safe(p)) matches \(Self.safe(g)) (denyPaths)")
            case .notAllowed(let p): tr("\(Self.safe(p)) está fora de allowPaths", "\(Self.safe(p)) is outside allowPaths")
            case .noAllowList: tr("a regra auto não lista allowPaths: o dono precisa listar onde o auto vale", "the auto rule lists no allowPaths: the owner must list where auto counts")
            case .builtInPath(let p): tr("\(Self.safe(p)) é do Collie: sempre pergunta", "\(Self.safe(p)) belongs to Collie: always asks")
            case .binaryFile(let p): tr("\(Self.safe(p)) é binário", "\(Self.safe(p)) is binary")
            case .symlink(let p): tr("\(Self.safe(p)) é um symlink: sempre pergunta", "\(Self.safe(p)) is a symlink: always asks")
            case .submodule(let p): tr("\(Self.safe(p)) é um submódulo: sempre pergunta", "\(Self.safe(p)) is a submodule: always asks")
            case .statsUnavailable: tr("o diff do resultado não pôde ser lido", "the result's diff could not be read")
            case .autoNotPinned(let changed):
                changed ? tr("a regra auto do collie-work.json mudou depois de fixada pelo dono", "the collie-work.json auto rule changed after the owner pinned it")
                        : tr("a regra auto do collie-work.json não foi fixada pelo dono", "the collie-work.json auto rule was not pinned by the owner")
            case .moreFiles(let n): AndarDecision.more(n)
            case .curator(let s):
                s.isEmpty ? tr("o curador pediu o dono", "the curator asked the owner") : tr("curador: \(Self.safe(s))", "curator: \(Self.safe(s))")
            }
        }

        static func safe(_ s: String, max: Int = 200) -> String {
            let one = String(String.UnicodeScalarView(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? "?" : $0 }))
            return one.count > max ? String(one.prefix(max)) + "…" : one
        }

        /// r5-7: the card's order before `AndarDecision.init` cuts: the strong reasons first, so a weak one is the cut one.
        var rank: Int {
            switch self {
            case .symlink: 0
            case .submodule: 1
            case .builtInPath: 2
            case .deniedPath, .notAllowed: 3
            case .noAutoRule, .statsUnavailable, .autoNotPinned, .noAllowList: 4
            case .tooManyFiles, .tooManyLines: 5
            case .binaryFile: 6
            case .curator: 7
            case .moreFiles: 8
            }
        }
        var path: String {
            switch self {
            case .symlink(let p), .submodule(let p), .builtInPath(let p), .deniedPath(let p, _), .notAllowed(let p), .binaryFile(let p): p
            default: ""
            }
        }
    }

    /// Stable by `rank`, then path (`combine` keeps the curator last: its rank is the lowest).
    static func prioritized(_ rs: [Reason]) -> [Reason] {
        rs.enumerated().sorted { ($0.element.rank, $0.element.path, $0.offset) < ($1.element.rank, $1.element.path, $1.offset) }.map(\.element)
    }

    /// Collie's own files: the root `collie-work.json`, the root `.collie` itself (a file or symlink there) and anything
    /// under it (APFS: any case). `docs/collie-work.json` and `docs/.collie` are not.
    static func builtIn(_ path: String) -> Bool {
        let p = path.lowercased()
        return p == "collie-work.json" || p == ".collie" || p.hasPrefix(".collie/")
    }

    /// r5-6: `denyPaths` as `PersonaRouter.matches`, plus `dir/**` matching `dir` itself (a file or symlink named as the
    /// directory). Only here: the router's other uses keep their meaning.
    static func denied(glob: String, path: String) -> Bool {
        PersonaRouter.matches(glob: glob, path: path) || (glob.hasSuffix("/**") && path == glob.dropLast(3))
    }

    /// Every reason that applies, strongest first (`prioritized`); the card's one cut is `AndarDecision.init`'s.
    /// r5-10: `auto` only counts on the owner's `allowPaths` (an allow list: a list of what to block never closes): every
    /// path the diff brings in (removals and both sides of a rename are entries: `--no-renames`) must match one; the
    /// built-in paths, `denyPaths`, symlinks, submodules and binaries still ask on top. An entry that is not `allowable`
    /// (the parser already refuses it) is ignored: the list can only shrink.
    static func decide(stats: AndarDiffStats?, rules: LandRules) -> Decision {
        guard let auto = rules.auto else { return .ask([.noAutoRule]) }
        let allow = auto.allowPaths.filter(LandAuto.allowable).map { $0.lowercased() }
        guard !allow.isEmpty else { return .ask([.noAllowList]) }
        guard let stats else { return .ask([.statsUnavailable]) }
        var reasons: [Reason] = []
        if stats.files > auto.maxFiles { reasons.append(.tooManyFiles(stats.files, auto.maxFiles)) }
        if stats.lines > auto.maxLines { reasons.append(.tooManyLines(stats.lines, auto.maxLines)) }
        let globs = auto.denyPaths.map { ($0, $0.lowercased()) }
        let links = Set(stats.symlinks), subs = Set(stats.submodules)
        var paths: [Reason] = []
        for e in stats.entries.sorted(by: { $0.path < $1.path }) {
            let lower = e.path.lowercased()
            if builtIn(e.path) { paths.append(.builtInPath(e.path)) }
            else if let g = globs.first(where: { denied(glob: $0.1, path: lower) }) { paths.append(.deniedPath(e.path, g.0)) }
            else if !allow.contains(where: { denied(glob: $0, path: lower) }) { paths.append(.notAllowed(e.path)) }
            if e.binary { paths.append(.binaryFile(e.path)) }
            if links.contains(e.path) { paths.append(.symlink(e.path)) }
            if subs.contains(e.path) || lower == ".gitmodules" { paths.append(.submodule(e.path)) }
        }
        // ponytail: raw and numstat read the same diff; a symlink or gitlink missing from the numstat still asks
        let listed = Set(stats.entries.map(\.path))
        paths += stats.symlinks.filter { !listed.contains($0) }.map(Reason.symlink)
        paths += stats.submodules.filter { !listed.contains($0) }.map(Reason.submodule)
        paths += Set(stats.symlinks + stats.submodules).subtracting(listed).sorted()
            .filter { p in !allow.contains { denied(glob: $0, path: p.lowercased()) } }.map(Reason.notAllowed)
        reasons += paths
        return reasons.isEmpty ? .auto : .ask(prioritized(reasons))
    }

    /// r5-8: the landing's one decision: the file's rule (`decide(stats:rules:)`), and its `auto` only counts when the
    /// input's `hash` is the owner's `pin` (`Paddock.autoPin`). r5-9: the hash covers everything the landing reads from the
    /// file (`LandPinInput`), so a changed `curator`, `tests`, `smoke`, `areas` or `base` is a changed rule too. Unpinned or
    /// changed: `.ask` with `autoNotPinned` plus the file's own reasons (its `denyPaths` still deny: the file can only
    /// restrict), so the curator is never called.
    static func decide(stats: AndarDiffStats?, input: LandPinInput, pin: String?) -> Decision {
        let file = decide(stats: stats, rules: input.land)
        guard input.land.auto != nil, input.hash != pin else { return file }
        var reasons: [Reason] = [.autoNotPinned(changed: pin != nil)]
        if case .ask(let r) = file { reasons += r }
        return .ask(prioritized(reasons))
    }

    /// `.ask` absorbs: no curator turns the rule's `.ask` into `.auto`. Reasons in the order rule, then curator.
    static func combine(_ risk: Decision, _ curator: AndarCurator.Verdict?) -> Decision {
        var asked: [Reason]? = nil
        if case .ask(let c)? = curator { asked = c.isEmpty ? [.curator("")] : c.map(Reason.curator) }
        switch (risk, asked) {
        case (.auto, nil): return .auto
        case (.auto, let c?): return .ask(c)
        case (.ask(let r), let c): return .ask(prioritized(r + (c ?? [])))
        }
    }
}
