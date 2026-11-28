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
    var files: Int { entries.count }
    var lines: Int { entries.reduce(0) { $0 + $1.added + $1.deleted } }

    /// nil (the caller asks the owner): git failed, its output was cut, or a line could not be read.
    static func read(base: String, tree: String, dir: URL, host: some LoopHost) async -> AndarDiffStats? {
        guard let r = try? await host.laneGit(["diff", "--numstat", "-z", "--no-renames", "\(base)^{tree}", tree], in: dir) else { return nil }
        return parse(r)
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
        /// `collie-work.json` at the root or anything under `.collie/`: always asks, without any `denyPaths`.
        case builtInPath(String)
        /// Counts as going past `maxLines`: its size is unknown.
        case binaryFile(String)
        case statsUnavailable
        /// More file reasons than `maxShown`: how many were left out.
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
            case .builtInPath(let p): tr("\(Self.safe(p)) é do Collie: sempre pergunta", "\(Self.safe(p)) belongs to Collie: always asks")
            case .binaryFile(let p): tr("\(Self.safe(p)) é binário", "\(Self.safe(p)) is binary")
            case .statsUnavailable: tr("o diff do resultado não pôde ser lido", "the result's diff could not be read")
            case .moreFiles(let n): tr("e mais \(n)", "and \(n) more")
            case .curator(let s):
                s.isEmpty ? tr("o curador pediu o dono", "the curator asked the owner") : tr("curador: \(Self.safe(s))", "curator: \(Self.safe(s))")
            }
        }

        static func safe(_ s: String, max: Int = 200) -> String {
            let one = String(String.UnicodeScalarView(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? "?" : $0 }))
            return one.count > max ? String(one.prefix(max)) + "…" : one
        }
    }

    /// Path reasons shown on the card; the rest is one `moreFiles`.
    static let maxShown = 50

    /// Collie's own files: the root `collie-work.json` and the root `.collie/` (APFS: any case). `docs/collie-work.json` is not.
    static func builtIn(_ path: String) -> Bool {
        let p = path.lowercased()
        return p == "collie-work.json" || p.hasPrefix(".collie/")
    }

    /// Every reason that applies (the card shows them all), in a stable order: limits, then each path by name.
    static func decide(stats: AndarDiffStats?, rules: LandRules) -> Decision {
        guard let auto = rules.auto else { return .ask([.noAutoRule]) }
        guard let stats else { return .ask([.statsUnavailable]) }
        var reasons: [Reason] = []
        if stats.files > auto.maxFiles { reasons.append(.tooManyFiles(stats.files, auto.maxFiles)) }
        if stats.lines > auto.maxLines { reasons.append(.tooManyLines(stats.lines, auto.maxLines)) }
        let globs = auto.denyPaths.map { ($0, $0.lowercased()) }
        var paths: [Reason] = []
        for e in stats.entries.sorted(by: { $0.path < $1.path }) {
            let lower = e.path.lowercased()
            if builtIn(e.path) { paths.append(.builtInPath(e.path)) }
            else if let g = globs.first(where: { PersonaRouter.matches(glob: $0.1, path: lower) }) { paths.append(.deniedPath(e.path, g.0)) }
            if e.binary { paths.append(.binaryFile(e.path)) }
        }
        reasons += paths.prefix(maxShown)
        if paths.count > maxShown { reasons.append(.moreFiles(paths.count - maxShown)) }
        return reasons.isEmpty ? .auto : .ask(reasons)
    }

    /// `.ask` absorbs: no curator turns the rule's `.ask` into `.auto`. Reasons in the order rule, then curator.
    static func combine(_ risk: Decision, _ curator: AndarCurator.Verdict?) -> Decision {
        var asked: [Reason]? = nil
        if case .ask(let c)? = curator { asked = c.isEmpty ? [.curator("")] : c.map(Reason.curator) }
        switch (risk, asked) {
        case (.auto, nil): return .auto
        case (.auto, let c?): return .ask(c)
        case (.ask(let r), let c): return .ask(r + (c ?? []))
        }
    }
}
