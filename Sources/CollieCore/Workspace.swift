import Foundation

public enum Preset: String, Codable, Sendable, CaseIterable {
    case shell, claude, codex, cursor, custom
    /// An unknown value (a newer build's preset) is `custom`: that terminal keeps its command, the workspace loads.
    public init(from d: Decoder) throws { self = Preset(rawValue: try d.singleValueContainer().decode(String.self)) ?? .custom }
}

/// `free`: "Terminal livre (sem sandbox)", created only by the user in the app; unreachable by any leash.
public enum TerminalSandbox: String, Codable, Sendable {
    case sandboxed, free
    public init(from d: Decoder) throws {   // fail closed: an unknown value is sandboxed
        self = TerminalSandbox(rawValue: try d.singleValueContainer().decode(String.self)) ?? .sandboxed
    }
}

/// The sandbox of terminals started from now on (user decision 2026-10-25): `open` (the default) lets an agent read and
/// write everything in the account but Collie's own internals; `strict` is the closed profile (project writes, secrets
/// closed, access cards). Set only by the app (`admin.sandbox`).
public enum SandboxMode: String, Codable, Sendable, CaseIterable {
    case open, strict
    public init(from d: Decoder) throws {   // fail closed: an unknown value is strict
        self = SandboxMode(rawValue: try d.singleValueContainer().decode(String.self)) ?? .strict
    }
}

public struct TerminalRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var preset: Preset
    public var command: String?
    public var cwd: String
    public var isShepherd: Bool
    public var paddockId: UUID?   // nil = pasture
    public var sandbox: TerminalSandbox
    /// Resolved project folder (git toplevel of the cwd, the paddock's worktree, else the folder); nil = not computed yet.
    public var projectRoot: String?
    /// The sandbox mode its last sandboxed start ran with (its profile, cards, cwd bounds); nil: none yet (strict rules).
    public var startMode: SandboxMode?
    /// Claude's model: `summon --model`, `collie model`, or the transcript's last assistant message; passed as `--model`
    /// at its next launch. nil: unknown (Claude's default).
    public var model: String?
    /// The Shepherd that summoned it (`summon`, the loop); nil: made by the app, or a record from before this field.
    /// A sub-Shepherd is a Shepherd with this set: its depth and its ceiling are counted along it.
    public var summonedBy: UUID?
    /// Fields: the agent's own worktree (`summon --field`); nil: none, or a record from before fields.
    public var field: FieldRef?
    /// Bays (a2): the bay it works in (`summon --bay`); nil: none, or a record from before bays.
    public var bayId: UUID?
    /// n3 (network): `summon --net` (or `network.attach --target term:<id>` before it starts): it is launched with the
    /// capture proxy and CA in its environment (session `term:<id>`). nil: no, or a record from before this field.
    public var net: Bool?
    /// Rules.md: the terminal also gets its project's rules (the paddock's and the repo's `.collie/rules.md`). nil: yes. Its
    /// own text is a file (`RulesStore`), never in this record.
    public var rulesInheritProject: Bool?
    /// The conversation its agent is in, as the agent's own hook last told: reopened with it after a daemon restart.
    public var session: AgentSession?
    /// Its process was alive when the daemon last knew of it: an update or a crash brings it back; an exit does not.
    public var running: Bool?
    public init(id: UUID, name: String, preset: Preset, command: String?, cwd: String, isShepherd: Bool, paddockId: UUID? = nil,
                sandbox: TerminalSandbox = .sandboxed, projectRoot: String? = nil) {
        self.id = id; self.name = name; self.preset = preset; self.command = command
        self.cwd = cwd; self.isShepherd = isShepherd; self.paddockId = paddockId
        self.sandbox = sandbox; self.projectRoot = projectRoot
    }
    private enum CodingKeys: String, CodingKey { case id, name, preset, command, cwd, isShepherd, paddockId, sandbox, projectRoot, startMode, model, summonedBy, field, bayId, net, rulesInheritProject, session, running }
    private enum Legacy: String, CodingKey { case isMaestro, floorId }   // before the herding vocabulary
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self), l = try d.container(keyedBy: Legacy.self)
        id = try c.decode(UUID.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        preset = try c.decode(Preset.self, forKey: .preset); command = try c.decodeIfPresent(String.self, forKey: .command)
        cwd = try c.decode(String.self, forKey: .cwd)
        isShepherd = try c.decodeIfPresent(Bool.self, forKey: .isShepherd) ?? l.decode(Bool.self, forKey: .isMaestro)
        paddockId = try c.decodeIfPresent(UUID.self, forKey: .paddockId) ?? l.decodeIfPresent(UUID.self, forKey: .floorId)
        sandbox = (try? c.decodeIfPresent(TerminalSandbox.self, forKey: .sandbox)) ?? .sandboxed   // records before the sandbox
        projectRoot = try c.decodeIfPresent(String.self, forKey: .projectRoot)
        startMode = try? c.decodeIfPresent(SandboxMode.self, forKey: .startMode)
        model = try? c.decodeIfPresent(String.self, forKey: .model)
        summonedBy = try? c.decodeIfPresent(UUID.self, forKey: .summonedBy)
        field = try? c.decodeIfPresent(FieldRef.self, forKey: .field)
        bayId = BayLegacy.decode(UUID.self, c, .bayId, d)   // b1: or the old key
        net = try? c.decodeIfPresent(Bool.self, forKey: .net)
        rulesInheritProject = try? c.decodeIfPresent(Bool.self, forKey: .rulesInheritProject)
        session = try? c.decodeIfPresent(AgentSession.self, forKey: .session)
        running = try? c.decodeIfPresent(Bool.self, forKey: .running)
    }
}

/// An agent's conversation: `agent` (claude|codex|cursor) says which CLI `id` belongs to.
public struct AgentSession: Codable, Sendable, Equatable {
    public var agent: String, id: String
    public init(agent: String, id: String) { self.agent = agent; self.id = id }
}

/// Fields: a summoned agent's own worktree, `<repo>/.collie/paddocks/field-<name>` on `collie/field/<name>`, cut from
/// the paddock's HEAD `base`. Kept in the workspace so a field outlives a daemon restart; its worktree is found by `path`.
public struct FieldRef: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case working, ready, landing, landed, conflict, behind }
    public var name: String, branch: String, base: String, path: String, state: State
    public init(name: String, branch: String, base: String, path: String, state: State = .working) {
        self.name = name; self.branch = branch; self.base = base; self.path = path; self.state = state
    }
}

/// Bays: a long work context inside a paddock, its own worktree `<repo>/.collie/paddocks/bay-<name>` on
/// `collie/bay/<name>`, cut from the commit `base`. Kept in the workspace so it outlives a daemon restart.
public struct Bay: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable, CaseIterable {
        case ativo, pronto, verificando, bloqueado, aguardandoPR, aterrissado, descartado
        /// An unknown value (a newer build's state) is `ativo`: the bay stays, the workspace loads.
        public init(from d: Decoder) throws { self = State(rawValue: try d.singleValueContainer().decode(String.self)) ?? .ativo }
        /// l4-1: the allowed moves; `aterrissado` and `descartado` are final, every live state may be dropped.
        public func canGo(to next: State) -> Bool {
            if next == .descartado { return self != .aterrissado && self != .descartado }
            switch self {
            case .ativo: return next == .pronto
            case .pronto: return next == .ativo || next == .verificando
            case .verificando: return [.pronto, .bloqueado, .aterrissado, .aguardandoPR].contains(next)
            case .bloqueado: return [.ativo, .pronto, .verificando].contains(next)
            case .aguardandoPR: return [.aterrissado, .pronto, .bloqueado].contains(next)
            case .aterrissado, .descartado: return false
            }
        }
        /// The chip's text (moved here from the app's `BayActions.swift`).
        public var label: String {
            switch self {
            case .ativo: tr("ativa", "active")
            case .pronto: tr("pronta", "ready")
            case .verificando: tr("verificando", "checking")
            case .bloqueado: tr("bloqueada", "blocked")
            case .aguardandoPR: tr("aguardando PR", "awaiting PR")
            case .aterrissado: tr("aterrissada", "landed")
            case .descartado: tr("descartada", "discarded")
            }
        }
    }
    public var id: UUID, name: String, paddockId: UUID, branch: String, base: String, path: String, createdAt: Date, state: State
    /// x4: the worktree's own git dir (`<common>/worktrees/bay-<name>`) as git made it; nil on a record older than x4.
    public var gitDir: String? = nil
    /// l4-1: why it is `bloqueado`; set only with that state (`go`), nil otherwise or on a record from before l4-1.
    /// l4-15: also on a final bay (`descartado`, `aterrissado`), the start repair's warning about its landing marker.
    public var blockedReason: BayBlock? = nil
    /// l4-1: the last green pre-check; kept across states (only a new pre-check replaces it), nil when none.
    public var precheck: BayPrecheck? = nil
    /// r5-4: the card of the last landing that asked the owner; nil when none (or unreadable).
    public var decision: BayDecision? = nil
    /// p6-3: what the owner's `admin.bay.pr` last published (the pushed commit, for p6-4 to check); nil when never.
    public var pr: BayPR? = nil
    public init(id: UUID = UUID(), name: String, paddockId: UUID, branch: String, base: String, path: String,
                createdAt: Date, state: State = .ativo, gitDir: String? = nil) {
        self.id = id; self.name = name; self.paddockId = paddockId; self.branch = branch; self.base = base
        self.path = path; self.createdAt = createdAt; self.state = state; self.gitDir = gitDir
    }
    private enum CodingKeys: String, CodingKey { case id, name, paddockId, branch, base, path, createdAt, state, gitDir, blockedReason, precheck, decision, pr }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        paddockId = try c.decode(UUID.self, forKey: .paddockId); branch = try c.decode(String.self, forKey: .branch)
        base = try c.decode(String.self, forKey: .base); path = try c.decode(String.self, forKey: .path)
        createdAt = try c.decode(Date.self, forKey: .createdAt); state = try c.decode(State.self, forKey: .state)
        gitDir = try c.decodeIfPresent(String.self, forKey: .gitDir)
        // unreadable: nil, never the bay lost for one field
        blockedReason = try? c.decodeIfPresent(BayBlock.self, forKey: .blockedReason)
        precheck = try? c.decodeIfPresent(BayPrecheck.self, forKey: .precheck)
        decision = try? c.decodeIfPresent(BayDecision.self, forKey: .decision)
        pr = try? c.decodeIfPresent(BayPR.self, forKey: .pr)
    }
    /// l4-1: moves to `next` when `canGo` allows it; `bloqueado` needs a `block`. Leaving `bloqueado` clears the reason;
    /// `precheck` is never touched here. false: refused, nothing changed. r5-4: `aterrissado`, `bloqueado` and
    /// `descartado` take the card with them.
    public mutating func go(_ next: State, block: BayBlock? = nil) -> Bool {
        guard state.canGo(to: next), next != .bloqueado || block != nil else { return false }
        state = next
        blockedReason = next == .bloqueado ? block : nil
        if [.aterrissado, .bloqueado, .descartado].contains(next) { decision = nil }
        return true
    }
}

/// p6-3: a bay's branch as the owner's `admin.bay.pr` pushed it: the remote's name (never its URL, which may hold a
/// token), the pushed commit, the PR's target, and where the PR is opened (`url`, nil for an unknown provider).
public struct BayPR: Codable, Sendable, Equatable {
    public enum Provider: String, Codable, Sendable { case github, gitlab, azure, unknown }
    public var remote: String, branch: String, pushedHead: String, target: String
    public var url: String?
    public var provider: Provider
    public var pushedAt: Date
    public init(remote: String, branch: String, pushedHead: String, target: String, url: String?, provider: Provider, pushedAt: Date) {
        self.remote = remote; self.branch = branch; self.pushedHead = pushedHead; self.target = target
        self.url = url; self.provider = provider; self.pushedAt = pushedAt
    }
}

/// r5-4: the card of a landing that asked the owner, bound to the pair it judged (`bayHead` on `baseCommit`, its
/// `treeHash`): a "yes" counts for that pair only. One per bay; a new one replaces it.
public struct BayDecision: Codable, Sendable, Equatable {
    public struct Stats: Codable, Sendable, Equatable {
        public var files: Int, lines: Int
        public init(files: Int, lines: Int) { self.files = files; self.lines = lines }
    }
    /// r5-7: the card's one cut (no other limit on reasons): past it, the last line is `more(n)`, `n` the ones left out.
    public static let maxReasons = 12
    public static func more(_ n: Int) -> String { tr("e mais \(n)", "and \(n) more") }
    public var id: UUID, bayHead: String, baseCommit: String, treeHash: String
    /// One line each, already cleaned (`BayRisk.Reason.message`), strongest first, at most `maxReasons`.
    public var reasons: [String]
    public var stats: Stats?
    /// The curator's notes when it raised the risk; empty otherwise.
    public var curator: [String]
    public var createdAt: Date
    public init(id: UUID = UUID(), bayHead: String, baseCommit: String, treeHash: String, reasons: [String], stats: Stats? = nil,
                curator: [String] = [], createdAt: Date) {
        self.id = id; self.bayHead = bayHead; self.baseCommit = baseCommit; self.treeHash = treeHash
        self.reasons = reasons.count > Self.maxReasons ? Array(reasons.prefix(Self.maxReasons - 1)) + [Self.more(reasons.count - Self.maxReasons + 1)] : reasons; self.stats = stats; self.curator = curator; self.createdAt = createdAt
    }
    private enum CodingKeys: String, CodingKey { case id, bayHead, baseCommit, treeHash, reasons, stats, curator, createdAt }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        bayHead = try BayLegacy.decode(String.self, c, .bayHead, d) ?? c.decode(String.self, forKey: .bayHead)   // b1: or the old key
        baseCommit = try c.decode(String.self, forKey: .baseCommit); treeHash = try c.decode(String.self, forKey: .treeHash)
        reasons = try c.decode([String].self, forKey: .reasons); stats = try c.decodeIfPresent(Stats.self, forKey: .stats)
        curator = try c.decode([String].self, forKey: .curator); createdAt = try c.decode(Date.self, forKey: .createdAt)
    }
    /// Still the bay's card for its branch's head now: the bay `pronto` with this card, and no commit since.
    public func isCurrent(for bay: Bay, headNow: String) -> Bool {
        bay.state == .pronto && bay.decision == self && headNow == bayHead
    }
}

/// l4-1: why a bay is `bloqueado`. `kind` is written raw; a value this build does not know is `desconhecido`, its
/// text kept in `detail[0]`, never a decode error.
public struct BayBlock: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// detail: the conflicting files · the short failure summary · the harness rule
        case conflito, testes, baseMudou = "base-mudou", integradorOcupado = "integrador-ocupado", baseSuja = "base-suja"
        case baseProtegida = "base-protegida", harness, desconhecido
        /// l4-11: a landing cut off with its commit already on the base, which the start repair could not undo.
        case landInterrompido = "land-interrompido"
    }
    public var kind: Kind, detail: [String]
    public init(_ kind: Kind, detail: [String] = []) { self.kind = kind; self.detail = detail }
    private enum CodingKeys: String, CodingKey { case kind, detail }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let raw = try c.decode(String.self, forKey: .kind)
        let rest = (try? c.decodeIfPresent([String].self, forKey: .detail)) ?? []
        if let k = Kind(rawValue: raw) { kind = k; detail = rest } else { kind = .desconhecido; detail = [raw] + rest }
    }
}

/// l4-5: the line the owner reads on the chip: what happened and what to do. Values from the repository (file names,
/// the test summary, the harness rule) come out on one line, with no control or format (bidi, zero-width) characters.
extension BayBlock {
    public static let maxMessage = 300

    public var message: String {
        let d = detail.map { Self.plain($0, max: 80) }
        let first = d.first ?? ""
        let s: String
        switch kind {
        case .conflito:
            let shown = d.prefix(3).joined(separator: ", "), more = d.count - min(d.count, 3)
            let rest = more > 0 ? tr(" (e mais \(more))", " (and \(more) more)") : ""
            s = tr("conflito em \(d.count) arquivo(s): \(shown)\(rest). Refaça o merge da base na baia e peça de novo; o Collie não resolve conflito.",
                   "conflict in \(d.count) file(s): \(shown)\(rest). Merge the base into the bay again and ask again; Collie does not resolve conflicts.")
        case .testes:
            s = tr("os testes do landing falharam: \(first). Corrija na baia e peça de novo.",
                   "the landing's tests failed: \(first). Fix it in the bay and ask again.")
        case .baseMudou:
            s = tr("a base mudou várias vezes durante o landing; peça de novo.", "the base changed several times during the landing; ask again.")
        case .integradorOcupado:
            s = tr("\(first.isEmpty ? "o cercado está ocupado" : first); o landing esperou e foi adiado. Peça de novo quando acabar.",
                   "\(first.isEmpty ? "the paddock is busy" : first); the landing waited and was put off. Ask again when it is done.")
        case .baseSuja:
            s = tr("a árvore do cercado tem mudança não commitada; o Collie não mexe nela. Commite ou descarte e peça de novo.",
                   "the paddock's tree has uncommitted changes; Collie does not touch them. Commit or discard them and ask again.")
        case .baseProtegida:
            s = tr("esta base exige PR: use Abrir PR (onda 6).", "this base requires a PR: use Open PR (wave 6).")
        case .harness:
            s = tr("a harness do cercado recusa o land: \(first)", "the paddock's harness refuses the land: \(first)")
        case .landInterrompido:
            s = tr("um landing foi interrompido com o commit dele já na base e o Collie não pôde desfazê-lo: \(first). Veja `git log` no cercado, desfaça ou mantenha o commit e peça de novo.",
                   "a landing was cut off with its commit already on the base and Collie could not undo it: \(first). See `git log` in the paddock, undo or keep the commit and ask again.")
        case .desconhecido:
            s = tr("bloqueado por um motivo que esta versão não conhece: \(first)", "blocked for a reason this version does not know: \(first)")
        }
        return Self.plain(s, max: Self.maxMessage)
    }

    /// One line: control, format and line/paragraph separator scalars become a space; at most `max` characters.
    static func plain(_ s: String, max: Int) -> String {
        var u = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            switch c.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: u.append(" ")
            default: u.append(c)
            }
        }
        let t = String(u)
        return t.count > max ? String(t.prefix(max - 1)) + "…" : t
    }
}

/// l4-18: the owner's warning about a landing marker whose bay is gone (`bay drop` removes the record). It is not
/// an `Bay`: it never goes into `Workspace.bays` nor the snapshot's bays, only into its own field and event.
/// One per marker (`bayId`): each start replaces it, it never adds a second one.
public struct BayOrphanWarning: Codable, Sendable, Equatable, Identifiable {
    public var bayId: UUID
    public var paddockPath: String
    /// `operacao-alheia`, `cercado-indisponivel`, `arvore-suja`, `checkout-falhou`, `reset-falhou` (marker kept, the
    /// next start tries again), `base-andou`, `cercado-removido`, `base-desfeita` (marker gone).
    public var motivo: String
    public var baseCommit: String
    /// The landing marker is still on disk: the next start runs the repair again.
    public var markerKept: Bool
    /// The line the owner reads: what happened and what to do (one line, at most `BayBlock.maxMessage`).
    public var message: String
    public var id: UUID { bayId }
    public init(bayId: UUID, paddockPath: String, motivo: String, baseCommit: String, markerKept: Bool, message: String) {
        self.bayId = bayId; self.paddockPath = paddockPath; self.motivo = motivo; self.baseCommit = baseCommit
        self.markerKept = markerKept; self.message = BayBlock.plain(message, max: BayBlock.maxMessage)
    }
    private enum CodingKeys: String, CodingKey { case bayId, paddockPath, motivo, baseCommit, markerKept, message }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        bayId = try BayLegacy.decode(UUID.self, c, .bayId, d) ?? c.decode(UUID.self, forKey: .bayId)   // b1: or the old key
        paddockPath = try c.decode(String.self, forKey: .paddockPath); motivo = try c.decode(String.self, forKey: .motivo)
        baseCommit = try c.decode(String.self, forKey: .baseCommit); markerKept = try c.decode(Bool.self, forKey: .markerKept)
        message = try c.decode(String.self, forKey: .message)
    }
}

/// l4-1: a green pre-check of the pair (base commit, bay head) under `mode`; a red one is an `BayBlock`, not this.
public struct BayPrecheck: Codable, Sendable, Equatable {
    public enum Verdict: String, Codable, Sendable { case verde }
    public var baseCommit: String, bayHead: String
    /// The tree the simulated merge produced: a sha of 40 or 64 hex (decode refuses anything else).
    public var treeHash: String
    public var mode: LandMode
    /// The effective test command that passed, shown on the card.
    public var tests: String
    public var at: Date
    public var verdict: Verdict = .verde
    public init(baseCommit: String, bayHead: String, treeHash: String, mode: LandMode, tests: String, at: Date) {
        self.baseCommit = baseCommit; self.bayHead = bayHead; self.treeHash = treeHash
        self.mode = mode; self.tests = tests; self.at = at
    }
    private enum CodingKeys: String, CodingKey { case baseCommit, bayHead, treeHash, mode, tests, at, verdict }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        baseCommit = try c.decode(String.self, forKey: .baseCommit)
        bayHead = try BayLegacy.decode(String.self, c, .bayHead, d) ?? c.decode(String.self, forKey: .bayHead)   // b1: or the old key
        treeHash = try c.decode(String.self, forKey: .treeHash)
        guard [40, 64].contains(treeHash.count), treeHash.allSatisfy(\.isHexDigit) else {
            throw DecodingError.dataCorruptedError(forKey: .treeHash, in: c, debugDescription: "not a 40/64 hex sha")
        }
        mode = try c.decode(LandMode.self, forKey: .mode); tests = try c.decode(String.self, forKey: .tests)
        at = try c.decode(Date.self, forKey: .at); verdict = try c.decode(Verdict.self, forKey: .verdict)
    }
    /// The green holds only for this exact pair and mode.
    public func matches(base: String, head: String, mode: LandMode) -> Bool {
        baseCommit == base && bayHead == head && self.mode == mode
    }
}

/// `idle`: every agent stopped and nothing to land (computed only; see PaddockAutoStatus in the daemon).
public enum PaddockStatus: String, Codable, Sendable { case working, blocked, review, done, idle }
public enum LandMode: String, Codable, Sendable { case merge, squash, rebase, pr }

/// `worktree`: a git worktree on its own branch of the pasture. `folder`: an existing folder (git or not), worked in place:
/// no branch, no land, and its delete never touches the folder.
public enum PaddockKind: String, Codable, Sendable { case worktree, folder }

public struct Paddock: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var kind: PaddockKind = .worktree   // missing (records before folder paddocks) = worktree
    public var repoRoot: String      // toplevel of the main repo (pasture); a folder paddock's folder
    public var path: String          // <repoRoot>/.collie/paddocks/<name>; a folder paddock's folder
    public var branch: String        // "collie/<name>"; "" for a folder paddock
    public var baseBranch: String    // pasture's branch at creation; "" for a folder paddock
    public var status: PaddockStatus
    public var createdBy: UUID?      // creating Shepherd terminal; nil = app
    public var landedAt: Date?
    public var designSystem: UUID?   // the paddock's own active design system; nil = the workspace's
    /// Apps do cercado the user approved here: id → SHA-256 of the manifest (+ its `ui/`) at approval. A changed app
    /// asks again; the paddock's removal takes its approvals with it.
    public var apps: [String: String]?
    /// "Sempre neste cercado": the owner trusts loops here, so `work.run` starts without its card (every other check of
    /// the run still holds). Only the app sets it (`admin.paddock.trust-loops`); it goes with the paddock.
    public var trustLoops: Bool?
    /// r5-8/r5-9: `LandPinInput.hash` of what the landing reads from the file the owner pinned (`factory.land` whole, `smoke`,
    /// `areas`): the HEAD's `auto` lets a bay land on its own only while its hash is this one (the repository proposes,
    /// the owner pins). A pin of r5-8 (only `auto` hashed) no longer matches: the land asks until the owner pins again. Only the app sets it
    /// (`admin.paddock.auto-pin`); missing or unreadable = no pin.
    public var autoPin: String?
    /// A2 "cercado fábrica": the owner marked it for auto-land (A4 reads it). Only the owner sets it (`paddock.factory`,
    /// `paddock.create --factory`: the app or the owner's CLI, never an agent nor MCP); missing = false, nothing migrates.
    public var factory: Bool = false
    /// C3a: when the engine auto-landed this paddock (the daily cap counts them), written by the daemon at the land
    /// and kept apart from any work or loop (a new run, a reopen or the pruning of closed works never clears it);
    /// entries older than a day are dropped as new ones come.
    public var autoLands: [Date]?
    public init(id: UUID, name: String, repoRoot: String, path: String, branch: String, baseBranch: String,
                status: PaddockStatus = .working, createdBy: UUID? = nil, landedAt: Date? = nil, designSystem: UUID? = nil) {
        self.id = id; self.name = name; self.repoRoot = repoRoot; self.path = path; self.branch = branch
        self.baseBranch = baseBranch; self.status = status; self.createdBy = createdBy; self.landedAt = landedAt
        self.designSystem = designSystem
    }
    /// A folder paddock: `path` is the folder, no git.
    public static func folder(id: UUID = UUID(), name: String, path: String, createdBy: UUID? = nil) -> Paddock {
        var f = Paddock(id: id, name: name, repoRoot: path, path: path, branch: "", baseBranch: "", createdBy: createdBy)
        f.kind = .folder
        return f
    }
    public var isFolder: Bool { kind == .folder }
    /// The branch, nil for a folder paddock.
    public var gitBranch: String? { isFolder ? nil : branch }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(PaddockKind.self, forKey: .kind) ?? .worktree
        repoRoot = try c.decode(String.self, forKey: .repoRoot); path = try c.decode(String.self, forKey: .path)
        branch = try c.decode(String.self, forKey: .branch); baseBranch = try c.decode(String.self, forKey: .baseBranch)
        status = try c.decode(PaddockStatus.self, forKey: .status); createdBy = try c.decodeIfPresent(UUID.self, forKey: .createdBy)
        landedAt = try c.decodeIfPresent(Date.self, forKey: .landedAt); designSystem = try c.decodeIfPresent(UUID.self, forKey: .designSystem)
        apps = try? c.decodeIfPresent([String: String].self, forKey: .apps)   // unreadable: none approved, never the workspace lost
        trustLoops = try? c.decodeIfPresent(Bool.self, forKey: .trustLoops)   // missing or unreadable: not trusted, the card shows
        autoPin = (try? c.decodeIfPresent(String.self, forKey: .autoPin)) ?? nil   // missing or unreadable: no pin, the land asks
        factory = (try? c.decodeIfPresent(Bool.self, forKey: .factory)) ?? false   // missing or unreadable: not a factory
        autoLands = (try? c.decodeIfPresent([Date].self, forKey: .autoLands)) ?? nil
    }
}

public struct Connection: Codable, Sendable, Equatable {
    public var a: UUID
    public var b: UUID
    public init(a: UUID, b: UUID) { self.a = a; self.b = b }
}

/// "Onde desenhar": where the Shepherd has UI work designed first: a Prévia page (`artifact`, the default), FigCraft, or ask
/// the user. (Before: "design primeiro" ask|always|never; `always` is now `figcraft`, `never` `artifact`.)
public enum DesignFirst: String, Codable, Sendable, CaseIterable {
    case artifact, figcraft, ask
    /// A value, or one from before "Onde desenhar"; nil when unknown.
    public static func parse(_ s: String) -> DesignFirst? { DesignFirst(rawValue: s) ?? ["always": .figcraft, "never": .artifact][s] }
    /// Unknown (or not a string): the default, never an error.
    public init(from decoder: Decoder) throws {
        self = ((try? decoder.singleValueContainer().decode(String.self)).flatMap(Self.parse)) ?? .artifact
    }
}

public struct Workspace: Codable, Sendable, Equatable {
    public var schemaVersion: Int = 3
    public var id: UUID
    public var name: String
    public var terminals: [TerminalRecord]
    public var connections: [Connection]
    public var paddocks: [Paddock]
    public var panels: [Panel]
    public var designSystem: UUID?   // active design system of pasture and of paddocks without their own
    public var designFirst: DesignFirst = .artifact   // set only by `design.prefer` / Preferences
    public var lots: [Lot] = []
    public var bays: [Bay] = []
    /// x3: the `bays` entries that could not be read on load, by name (or `#index` when even that is unreadable).
    /// Never written: the next save drops them, so whoever loads the workspace says so (the daemon logs them).
    public var unreadableBays: [String] = []
    /// Before the mode became one Collie-wide preference (`<root>/preferences.json`): read once and moved there.
    public var terminalSandbox: SandboxMode?
    public init(id: UUID, name: String, terminals: [TerminalRecord] = [], connections: [Connection] = [], paddocks: [Paddock] = [], panels: [Panel] = []) {
        self.id = id; self.name = name; self.terminals = terminals; self.connections = connections; self.paddocks = paddocks; self.panels = panels
    }
    private enum K: String, CodingKey { case schemaVersion, id, name, terminals, connections, paddocks, panels, designSystem, designFirst, lots, terminalSandbox, bays }
    private enum Legacy: String, CodingKey { case floors }
    private struct BayName: Decodable { let name: String }   // before the herding vocabulary
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        id = try c.decode(UUID.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        terminals = try c.decode([TerminalRecord].self, forKey: .terminals)
        connections = try c.decode([Connection].self, forKey: .connections)
        paddocks = try c.decodeIfPresent([Paddock].self, forKey: .paddocks)
            ?? decoder.container(keyedBy: Legacy.self).decodeIfPresent([Paddock].self, forKey: .floors) ?? []   // v1 files have none
        panels = try c.decodeIfPresent([Panel].self, forKey: .panels) ?? []   // v1/v2 files have none
        designSystem = try c.decodeIfPresent(UUID.self, forKey: .designSystem)
        designFirst = (try? c.decodeIfPresent(DesignFirst.self, forKey: .designFirst)) ?? .artifact   // an unknown value must never discard the workspace
        terminalSandbox = c.contains(.terminalSandbox)   // present but unreadable: strict (fail closed), never the workspace lost
            ? (try? c.decodeIfPresent(SandboxMode.self, forKey: .terminalSandbox)) ?? .strict : nil
        lots = ((try? c.decodeIfPresent([Lossy<Lot>].self, forKey: .lots)) ?? []).compactMap(\.value)   // a bad entry is dropped, never the workspace
        // x3: a bad entry is dropped alone, named in `unreadableBays`; the key unreadable as a whole: none, never the workspace
        // b1: the old key when the new one is absent (both: the new one)
        let bk = BayLegacy.present(K.bays, in: decoder), b = try decoder.container(keyedBy: BayLegacy.Key.self)
        let entries = (try? b.decodeIfPresent([Lossy<Bay>].self, forKey: bk)) ?? []
        bays = entries.compactMap(\.value)
        if entries.contains(where: { $0.value == nil }) {
            let names = (try? b.decodeIfPresent([Lossy<BayName>].self, forKey: bk)) ?? []
            unreadableBays = entries.indices.filter { entries[$0].value == nil }
                .map { i in (i < names.count ? names[i].value?.name : nil) ?? "#\(i)" }
        }
    }
    /// l4-1: a pre-check does not outlive the daemon: a bay left `verificando` goes back to `pronto` on load,
    /// everything else (its `precheck` included) untouched.
    public mutating func recoverBays() {
        for i in bays.indices where bays[i].state == .verificando { bays[i].state = .pronto }
    }
    // schemaVersion always writes the current version (a decoded v1 file is re-saved as 3).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(schemaVersion, forKey: .schemaVersion); try c.encode(id, forKey: .id); try c.encode(name, forKey: .name)
        try c.encode(terminals, forKey: .terminals); try c.encode(connections, forKey: .connections); try c.encode(paddocks, forKey: .paddocks)
        try c.encode(panels, forKey: .panels); try c.encodeIfPresent(designSystem, forKey: .designSystem)
        if !lots.isEmpty { try c.encode(lots, forKey: .lots) }
        if !bays.isEmpty { try c.encode(bays, forKey: .bays) }
        try c.encodeIfPresent(terminalSandbox, forKey: .terminalSandbox)
        if designFirst != .artifact { try c.encode(designFirst, forKey: .designFirst) }   // ponytail: the default is never written
    }
}
