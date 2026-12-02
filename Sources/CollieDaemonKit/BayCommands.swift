import Foundation
import Synchronization
import CollieCore
import CollieProtocol

/// Bays, wave 1 (a1): `bay.new|list|get|drop` for a Shepherd, on the bays of its own paddock. A bay is a
/// second worktree of the paddock (`bay-<name>`, branch `collie/bay/<name>`), made and removed by the daemon's own
/// git, as a field (`fieldGit`).
extension CommandRouter {
    private func bayError(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }

    /// `<root>/bays`: the bays' patches (as `<root>/fields`).
    var bayPatches: URL { config.paths.root.appendingPathComponent("bays") }

    static func bayLane(_ a: Bay, paddock p: Paddock) -> Lane {
        Lane(repoRoot: URL(fileURLWithPath: p.repoRoot), path: URL(fileURLWithPath: a.path), branch: a.branch, base: a.base)
    }

    /// The terminals standing in the bay `a`: summoned into it (`bayId`, a2), or their folder is its worktree or
    /// inside it (one put there another way).
    func bayTerminals(_ a: Bay) -> [TerminalRecord] {
        let root = SignedAppCheck.realPath(URL(fileURLWithPath: a.path))
        return ws.terminals.filter { t in
            if t.bayId == a.id { return true }
            let cwd = SignedAppCheck.realPath(URL(fileURLWithPath: t.cwd))
            return cwd == root || cwd.hasPrefix(root + "/")
        }
    }

    /// l4-5: a block reason as the app and the CLI show it.
    static func blockedJSON(_ b: BayBlock) -> JSONValue {
        .object(["kind": .string(b.kind.rawValue), "detail": .array(b.detail.map { .string($0) }), "message": .string(b.message)])
    }

    /// The reply row of `a`: commits past its base, open terminals, and `missing` when its worktree is gone from disk.
    /// bl-2: `rule` (the paddock's `landRuleState`) adds `landBlock`, why the land is off now (absent: free).
    private func bayRow(_ a: Bay, git: FieldLandHost, paddock p: Paddock? = nil, rule: (hasRule: Bool, branch: String)? = nil) async -> JSONValue {
        let range = a.base.isEmpty ? "HEAD..\(a.branch)" : "\(a.base)..\(a.branch)"
        let n = (try? await git.laneGit(["rev-list", "--count", range], in: git.dir)).flatMap { $0.status == 0 ? Int($0.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) : nil }
        var o: [String: JSONValue] = [
            "name": .string(a.name), "branch": .string(a.branch), "base": .string(a.base), "path": .string(a.path),
            "state": .string(a.state.rawValue), "commits": n.map { .number(Double($0)) } ?? .null,
            "terminals": .array(bayTerminals(a).map { .string($0.name) }),
        ]
        // bl-4: computed at each read (never stored); a final bay is not asked
        var contained = false, base = BayContained.baseTip
        if a.state != .aterrissado, a.state != .descartado {
            contained = await BayContained.check(bay: a, git: BayContained.git(git))
            o["contained"] = .bool(contained)
            if contained { base = await BayContained.branch(git: BayContained.git(git)) }   // bl-5: the land reason names it
        }
        // bl-2: only a bay that could land (a final or PR-waiting one has no land button)
        if let p, let rule, [.ativo, .pronto, .verificando, .bloqueado].contains(a.state),
           let b = BayLandBlock.reason(state: a.state, hasRule: rule.hasRule, checking: bayLandTasks[a.id] != nil,
                                       failed: a.blockedReason?.message, commits: n, contained: contained, base: base) {
            o["landBlock"] = .object(["kind": .string(b.kind), "short": .string(b.short),
                                      "message": .string(b.message(paddockPath: p.path, branch: rule.branch))])
        }
        if let b = a.blockedReason { o["blocked"] = Self.blockedJSON(b) }   // l4-15: also a final bay's repair warning
        if let p = a.precheck {
            o["precheck"] = .object(["baseCommit": .string(String(p.baseCommit.prefix(12))), "bayHead": .string(String(p.bayHead.prefix(12))),
                                     "treeHash": .string(String(p.treeHash.prefix(12))), "mode": .string(p.mode.rawValue),
                                     "at": .string(ISO8601DateFormatter().string(from: p.at))])
        }
        // r5-4: the card only while it is the pair's (no commit on the bay since)
        if let d = a.decision {
            let head = (try? await git.laneGit(["rev-parse", "--verify", "\(a.branch)^{commit}"], in: git.dir))
                .flatMap { $0.status == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
            if let head, d.isCurrent(for: a, headNow: head) {
                o["decision"] = .object(["id": .string(d.id.uuidString), "reasons": .array(d.reasons.map { .string($0) }),
                                         "createdAt": .string(ISO8601DateFormatter().string(from: d.createdAt))])
            }
        }
        if let pr = a.pr { o["pr"] = Self.prJSON(pr) }
        if !FileManager.default.fileExists(atPath: a.path) { o["missing"] = .bool(true) }
        else if !LaneWorktree.bayIntact(a) { o["invalid"] = .bool(true) }   // x2: swapped (a symlink, renamed)
        return .object(o)
    }

    /// a2: `summon --bay <name>`: the bay of the Shepherd's paddock to summon into, or nil without the flag.
    /// Refused with `--field`/`--no-field`, `--paddock`, `--cwd` or `--shepherd`, without the terminals' sandbox, for
    /// a bay of another paddock, and (`notFound`) for one that does not exist: `summon` never makes a bay.
    func bayWanted(_ r: Request, by me: TerminalRecord, asShepherd: Bool) throws(ProtocolError) -> (bay: Bay, paddock: Paddock, path: String)? {
        guard let name = str(r, "bay") else { return nil }
        if flag(r, "field") || flag(r, "no-field") { throw bayError("--bay e --field juntos: a baia já é a worktree do terminal") }
        if str(r, "paddock") != nil || str(r, "cwd") != nil { throw bayError("--bay não aceita --paddock nem --cwd: o terminal nasce na worktree da baia") }
        if asShepherd { throw bayError("--bay não aceita --shepherd: um sub-Pastor fica no cercado") }
        guard sandboxed(me) else { throw bayError("--bay só com o sandbox de terminais: o terminal da baia roda no sandbox estrito dela") }
        try LaneWorktree.validate(bay: name)
        guard let p = ws.paddocks.first(where: { $0.id == me.paddockId }), !p.isFolder else {
            throw bayError("--bay precisa de um cercado com worktree git: você não está num")
        }
        guard let a = ws.bays.first(where: { $0.paddockId == p.id && $0.name == name }) else {
            if let other = ws.bays.first(where: { $0.name == name }) {
                let where_ = ws.paddocks.first { $0.id == other.paddockId }?.name ?? "?"
                throw bayError("a baia '\(name)' é do cercado '\(where_)', não do seu ('\(p.name)')")
            }
            throw ProtocolError(code: .notFound, message: "baia \(name) não existe; crie com `bay new`")
        }
        try claimForSummon(a)
        return (a, p, a.path)
    }

    /// w3-1: the bay of a loop's agent: the starter's paddock's, claimed as `bayWanted` claims (the caller unmarks).
    func loopBayPick(_ a: Bay, by me: TerminalRecord) throws(ProtocolError) -> (bay: Bay, paddock: Paddock, path: String) {
        guard let p = ws.paddocks.first(where: { $0.id == me.paddockId }), !p.isFolder, a.paddockId == p.id else {
            throw bayError("a baia '\(a.name)' não é do cercado do laço")
        }
        try claimForSummon(a)
        return (a, p, a.path)
    }

    /// A bay a new terminal goes into: not being dropped, still its own worktree, then marked as summoning
    /// (x4: before the caller's first await; the caller unmarks it at its end): `bay drop` refused meanwhile.
    private func claimForSummon(_ a: Bay) throws(ProtocolError) {
        if bayDropping.contains(a.id) { throw bayError("a baia '\(a.name)' está sendo descartada: a worktree dela vai sumir") }
        guard LaneWorktree.bayIntact(a, head: true) else {   // x5: the HEAD only here
            throw bayError("a baia '\(a.name)' é inválida: \(a.path) não é mais a worktree dela (um symlink, trocada, ou o .git/HEAD dela aponta para outra worktree ou branch); descarte com `bay drop`")
        }
        baySummoning[a.id, default: 0] += 1
    }

    /// w2-1: `admin.spawn --bay <name>`: the bay the owner's new terminal goes into, or nil without the flag. As
    /// `summon --bay`, but `--shepherd` is allowed (the owner makes the bay's Shepherd). w2-7: `--paddock <id>` only
    /// tells apart two bays of one name (one per repository): the bay is then (that paddock, name); without it the
    /// name alone, any paddock. Refused with `--cwd`, `--field`/`--no-field`, a free sandbox or no terminals' sandbox.
    /// Marked summoning (the caller unmarks it).
    func adminBayWanted(_ r: Request) throws(ProtocolError) -> (bay: Bay, paddock: Paddock)? {
        guard let name = str(r, "bay") else { return nil }
        if flag(r, "field") || flag(r, "no-field") { throw bayError("--bay e --field juntos: a baia já é a worktree do terminal") }
        if str(r, "cwd") != nil { throw bayError("--bay não aceita --cwd: o terminal nasce na worktree da baia") }
        guard r.args["sandbox"] != .string("free"), config.sandboxHome != nil else {
            throw bayError("--bay só com o sandbox de terminais: o terminal da baia roda no sandbox estrito dela")
        }
        try LaneWorktree.validate(bay: name)
        var hits = ws.bays.filter { $0.name == name }
        if let key = str(r, "paddock") {
            let id: UUID
            if let u = UUID(uuidString: key) { id = u } else { id = try findPaddock(key).id }
            hits = hits.filter { $0.paddockId == id }
            guard !hits.isEmpty else { throw ProtocolError(code: .notFound, message: "baia \(name) não existe no cercado \(key)") }
        }
        guard hits.count <= 1 else {
            throw ProtocolError(code: .ambiguous, message: "há \(hits.count) baias '\(name)' (de repositórios diferentes): passe --paddock <id> com o cercado da baia")
        }
        guard let a = hits.first else { throw ProtocolError(code: .notFound, message: "baia \(name) não existe") }
        guard let p = ws.paddocks.first(where: { $0.id == a.paddockId }), !p.isFolder else {
            throw ProtocolError(code: .notFound, message: "o cercado da baia '\(name)' não existe mais")
        }
        try claimForSummon(a)
        return (a, p)
    }

    func bayCommand(_ r: Request, by me: TerminalRecord) async throws -> JSONValue {
        guard let p = ws.paddocks.first(where: { $0.id == me.paddockId }), !p.isFolder else {
            throw bayError("baias vivem num cercado com worktree git: você não está num")
        }
        return try await bayCommand(r, paddock: p, by: me.id)
    }

    /// w2-1: `admin.bay.list|new|drop --paddock <id>`: the app's `bay.*` on the paddock it names (an id; a name too).
    func adminBayCommand(_ r: Request) async throws -> JSONValue {
        let key = try need(r, "paddock")
        let p: Paddock
        if let id = UUID(uuidString: key) {
            guard let hit = ws.paddocks.first(where: { $0.id == id }) else { throw ProtocolError(code: .notFound, message: "cercado \(key) não existe") }
            p = hit
        } else { p = try findPaddock(key) }
        guard !p.isFolder else { throw bayError("o cercado '\(p.name)' é uma pasta, não uma worktree git: baias vivem num cercado com worktree") }
        let out = try await bayCommand(r, paddock: p)
        // the app's new bay: also its record (id, createdAt), the one the `bay` event carries
        guard r.command == "admin.bay.new", case .object(var o) = out, let name = str(r, "name"),
              let a = ws.bays.first(where: { $0.paddockId == p.id && $0.name == name }) else { return out }
        o["record"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(a))
        return .object(o)
    }

    /// `bay.*` on the paddock `p` (a worktree one): the Shepherd's (its own paddock, `shepherd` its id) and the app's
    /// (`admin.bay.*`, `shepherd` nil).
    func bayCommand(_ r: Request, paddock p: Paddock, by shepherd: UUID? = nil) async throws -> JSONValue {
        let git = fieldGit(p)
        let op = r.command.hasPrefix("admin.") ? String(r.command.dropFirst("admin.".count)) : r.command
        if op == "bay.list" {
            var rows: [JSONValue] = []
            let rule = await landRuleState(p)
            for a in ws.bays where a.paddockId == p.id { rows.append(await bayRow(a, git: git, paddock: p, rule: rule)) }
            return .object(["bays": .array(rows)])
        }
        let name = try need(r, "name")
        try LaneWorktree.validate(bay: name)
        switch op {
        case "bay.new":
            // x4: marked before the first await: a `paddock.delete` arriving meanwhile refuses (after its claim)
            if paddockDeleting.contains(p.id) { throw bayError("o cercado '\(p.name)' está sendo apagado: nenhuma baia criada") }
            bayCreating[p.id, default: 0] += 1
            defer { Self.unmark(&bayCreating, p.id) }
            return try await newBay(name, from: str(r, "from"), paddock: p, git: git)
        case "bay.get":
            guard let a = ws.bays.first(where: { $0.paddockId == p.id && $0.name == name }) else {
                throw ProtocolError(code: .notFound, message: "nenhuma baia '\(name)' neste cercado")
            }
            return .object(["bay": await bayRow(a, git: git, paddock: p, rule: await landRuleState(p))])
        case "bay.drop":
            guard let a = ws.bays.first(where: { $0.paddockId == p.id && $0.name == name }) else {
                throw ProtocolError(code: .notFound, message: "nenhuma baia '\(name)' neste cercado")
            }
            // x1: marked before the first await (the actor is reentrant): a second drop and `summon --bay` refused
            guard !bayDropping.contains(a.id) else { throw bayError("a baia '\(name)' já está sendo descartada") }
            guard !bayPushing.contains(a.id) else { throw Self.bayPushBusy(a) }
            // x4: a summon into it in flight would put its agent in a worktree about to go
            guard baySummoning[a.id] == nil else { throw bayError("a baia '\(name)' não foi descartada: há um summon em andamento nela; tente de novo quando terminar") }
            bayDropping.insert(a.id)
            defer { bayDropping.remove(a.id) }
            await cancelBayLand(a.id)   // l4-6: a `verificando` one is cancelled first (its pre-check worktree gone)
            return try await dropBay(a, paddock: p, git: git, keepBranch: flag(r, "keep-branch"))
        case "bay.ready", "bay.land", "bay.cancel":
            guard let a = ws.bays.first(where: { $0.paddockId == p.id && $0.name == name }) else {
                throw ProtocolError(code: .notFound, message: "nenhuma baia '\(name)' neste cercado")
            }
            return try await bayLandCommand(op, a, paddock: p, by: shepherd, owner: r.command.hasPrefix("admin."))
        case "bay.answer" where r.command == "admin.bay.answer":   // r5-5: the owner's alone
            guard let a = ws.bays.first(where: { $0.paddockId == p.id && $0.name == name }) else {
                throw ProtocolError(code: .notFound, message: "nenhuma baia '\(name)' neste cercado")
            }
            return try await answerBayCard(r, a, paddock: p)
        case "bay.pr" where r.command == "admin.bay.pr":   // p6-3: the owner's alone; no terminal command pushes
            guard let a = ws.bays.first(where: { $0.paddockId == p.id && $0.name == name }) else {
                throw ProtocolError(code: .notFound, message: "nenhuma baia '\(name)' neste cercado")
            }
            return try await bayPR(a, paddock: p)
        case "bay.pr-check" where r.command == "admin.bay.pr-check", "bay.merged" where r.command == "admin.bay.merged":   // p6-4: the owner's alone
            guard let a = ws.bays.first(where: { $0.paddockId == p.id && $0.name == name }) else {
                throw ProtocolError(code: .notFound, message: "nenhuma baia '\(name)' neste cercado")
            }
            return op == "bay.merged" ? try await bayMerged(a) : try await bayPRCheck(a, paddock: p)
        default: throw ProtocolError(code: .internal, message: "'\(r.command)' not implemented yet")
        }
    }

    /// `bay new`: refused for a name another bay of the repository, a field or a lane already holds, before any git.
    private func newBay(_ name: String, from: String?, paddock p: Paddock, git: FieldLandHost) async throws -> JSONValue {
        let repo = URL(fileURLWithPath: p.repoRoot), realRepo = SignedAppCheck.realPath(repo)
        // the paddocks folder is the repository's: one `bay-<name>` per repository, whatever the paddock
        if let other = ws.bays.first(where: { a in
            a.name == name && ws.paddocks.first(where: { $0.id == a.paddockId }).map { SignedAppCheck.realPath(URL(fileURLWithPath: $0.repoRoot)) == realRepo } ?? false
        }) {
            let where_ = ws.paddocks.first { $0.id == other.paddockId }?.name ?? "?"
            throw bayError("já existe uma baia '\(name)' (cercado '\(where_)'): escolha outro nome")
        }
        func branch(_ b: String) async -> Bool { (try? await git.laneGit(["show-ref", "--verify", "--quiet", "refs/heads/\(b)"], in: repo))?.status == 0 }
        let paddocks = LaneWorktree.paddocksDir(repo)
        let fieldBranch = await branch(LaneWorktree.fieldBranchPrefix + name), laneBranch = await branch(LaneWorktree.branchPrefix + name)
        if ws.terminals.contains(where: { $0.field?.name == name }) || fieldBranch
            || FileManager.default.fileExists(atPath: paddocks.appendingPathComponent(LaneWorktree.fieldDirPrefix + name).path) {
            throw bayError("'\(name)' já é o nome de um field deste repositório: escolha outro nome")
        }
        if laneBranch
            || FileManager.default.fileExists(atPath: paddocks.appendingPathComponent(LaneWorktree.dirPrefix + name).path) {
            throw bayError("'\(name)' já é o nome de uma faixa (lane) deste repositório: escolha outro nome")
        }
        let base: String
        if let from {
            // a ref, never an option: git reads a leading '-' as one
            guard !from.hasPrefix("-"), let sha = await Self.rev(from, in: git.dir) else {
                throw bayError("--from '\(from)' não resolve para um commit neste cercado")
            }
            base = sha
        } else {
            guard let h = await Self.rev("HEAD", in: git.dir) else { throw bayError("o HEAD do cercado '\(p.name)' não se lê: nenhuma baia criada") }
            base = h
        }
        let lane = try await LaneWorktree.createBay(repoRoot: repo, base: base, name: name, host: git)
        // x4: the git dir git made for it, kept: `bayIntact` compares the worktree's `.git` with it
        let a = Bay(name: name, paddockId: p.id, branch: lane.branch, base: base, path: SignedAppCheck.realPath(lane.path), createdAt: Date(),
                      gitDir: SandboxInput.gitDirs(of: lane.path).worktree?.path)
        // x4: the paddock gone or going during the git (belt and braces with `bayCreating`): undone, never an orphan
        if paddockDeleting.contains(p.id) || !ws.paddocks.contains(where: { $0.id == p.id }) {
            try? await LaneWorktree.remove(lane, host: git)
            _ = try? await git.laneGit(["branch", "-D", lane.branch], in: repo)
            throw bayError("o cercado '\(p.name)' foi apagado durante o `bay new`: baia '\(name)' desfeita")
        }
        ws.bays.append(a)
        do { try await persist() } catch {
            // not on file: undone, as a failed summon's field (`unfield`)
            ws.bays.removeAll { $0.id == a.id }; bayHomes.set(ws)
            try? await LaneWorktree.remove(lane, host: git)
            _ = try? await git.laneGit(["branch", "-D", lane.branch], in: repo)
            throw error
        }
        await hub.emit(.bay(a))   // w2-1: once on file, never before
        return .object(["bay": await bayRow(a, git: git)])
    }

    /// `bay drop`: its terminals go, the uncommitted as `<root>/bays/<name>-wip.patch` (a failed one keeps the
    /// worktree and the bay), then (unless `keepBranch`) its commits as `<name>-<n>.patch`, the worktree, the branch,
    /// and the record. Two drops of one bay at once: the second refused (`bayDropping`).
    private func dropBay(_ a: Bay, paddock p: Paddock, git: FieldLandHost, keepBranch: Bool) async throws -> JSONValue {
        let lane = Self.bayLane(a, paddock: p)
        await fieldProbe?("bay.drop")
        var dismissed: [JSONValue] = []
        for t in bayTerminals(a) {
            for d in summonedTree(of: t.id) { try await remove(d) }
            try await remove(t)
            dismissed.append(.string(t.name))
        }
        let wip = await Self.wipPatch(lane, name: a.name, host: git, into: bayPatches, cap: fieldWipCap)
        if case .failed(let why) = wip {
            throw bayError("baia '\(a.name)': worktree mantida em \(a.path), o patch do não commitado falhou (\(why)); commite ou salve à mão e tente de novo")
        }
        var o: [String: JSONValue] = ["branch": .string(a.branch), "dismissed": .array(dismissed)]
        if let u = wip.url { o["wip"] = .string(u.path) }
        if !keepBranch {
            // x1: commits never left unsaved: a patch that does not come out keeps the branch, the worktree and the bay
            let commits = await commitsPatch(lane, name: a.name, git: git, into: bayPatches)
            if case .failed(let why) = commits {
                throw bayError("baia '\(a.name)': drop recusado, branch \(a.branch) e worktree mantidas em \(a.path): \(why); integre, salve à mão ou use --keep-branch")
            }
            if let u = commits.url { o["patch"] = .string(u.path) }
        }
        try await LaneWorktree.remove(lane, host: git)
        if !keepBranch {
            let d = try await git.laneGit(["branch", "-D", lane.branch], in: lane.repoRoot)
            // a branch already gone (deleted by hand) is not an error: the bay leaves either way
            if d.status != 0, (try? await git.laneGit(["show-ref", "--verify", "--quiet", "refs/heads/\(lane.branch)"], in: lane.repoRoot))?.status == 0 {
                throw bayError("git branch -D \(lane.branch): \(d.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }
        o["kept"] = .bool(keepBranch)
        ws.bays.removeAll { $0.id == a.id }
        try await persist()
        await hub.emit(.bayRemoved(a.id))   // w2-1: once on file
        await memory.evict(under: a.path)   // a3: its cwds no longer map to the paddock's store
        return .object(o)
    }
}

/// a3: each bay's worktree (real path) → its paddock's worktree, read by `MemoryService.bayHome` off the router actor.
/// Only bays: a field or a lane is never here, so its memory stays its own.
final class BayHomes: Sendable {
    private let map = Mutex<[String: String]>([:])
    init(_ ws: Workspace) { set(ws) }
    func set(_ ws: Workspace) {
        var m: [String: String] = [:]
        // x2: a bay whose folder is no longer its own (a symlink to a field) maps nothing: that field's memory stays its own
        for a in ws.bays where LaneWorktree.bayIntact(a) {
            guard let p = ws.paddocks.first(where: { $0.id == a.paddockId }) else { continue }
            m[a.path] = SignedAppCheck.realPath(URL(fileURLWithPath: p.path))
        }
        map.withLock { $0 = m }
    }
    func home(of toplevel: String) -> String? {
        let k = SignedAppCheck.realPath(URL(fileURLWithPath: toplevel))
        return map.withLock { $0[k] }
    }
}
