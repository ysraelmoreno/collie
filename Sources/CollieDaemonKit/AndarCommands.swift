import Foundation
import Synchronization
import CollieCore
import CollieProtocol

/// Andares, wave 1 (a1): `andar.new|list|get|drop` for a Shepherd, on the andares of its own paddock. An andar is a
/// second worktree of the paddock (`andar-<name>`, branch `collie/andar/<name>`), made and removed by the daemon's own
/// git, as a field (`fieldGit`).
extension CommandRouter {
    private func andarError(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }

    /// `<root>/andares`: the andares' patches (as `<root>/fields`).
    var andarPatches: URL { config.paths.root.appendingPathComponent("andares") }

    static func andarLane(_ a: Andar, paddock p: Paddock) -> Lane {
        Lane(repoRoot: URL(fileURLWithPath: p.repoRoot), path: URL(fileURLWithPath: a.path), branch: a.branch, base: a.base)
    }

    /// The terminals standing in the andar `a`: summoned into it (`andarId`, a2), or their folder is its worktree or
    /// inside it (one put there another way).
    func andarTerminals(_ a: Andar) -> [TerminalRecord] {
        let root = SignedAppCheck.realPath(URL(fileURLWithPath: a.path))
        return ws.terminals.filter { t in
            if t.andarId == a.id { return true }
            let cwd = SignedAppCheck.realPath(URL(fileURLWithPath: t.cwd))
            return cwd == root || cwd.hasPrefix(root + "/")
        }
    }

    /// l4-5: a block reason as the app and the CLI show it.
    static func blockedJSON(_ b: AndarBlock) -> JSONValue {
        .object(["kind": .string(b.kind.rawValue), "detail": .array(b.detail.map { .string($0) }), "message": .string(b.message)])
    }

    /// The reply row of `a`: commits past its base, open terminals, and `missing` when its worktree is gone from disk.
    private func andarRow(_ a: Andar, git: FieldLandHost) async -> JSONValue {
        let range = a.base.isEmpty ? "HEAD..\(a.branch)" : "\(a.base)..\(a.branch)"
        let n = (try? await git.laneGit(["rev-list", "--count", range], in: git.dir)).flatMap { $0.status == 0 ? Int($0.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) : nil }
        var o: [String: JSONValue] = [
            "name": .string(a.name), "branch": .string(a.branch), "base": .string(a.base), "path": .string(a.path),
            "state": .string(a.state.rawValue), "commits": n.map { .number(Double($0)) } ?? .null,
            "terminals": .array(andarTerminals(a).map { .string($0.name) }),
        ]
        if let b = a.blockedReason { o["blocked"] = Self.blockedJSON(b) }   // l4-15: also a final andar's repair warning
        if let p = a.precheck {
            o["precheck"] = .object(["baseCommit": .string(String(p.baseCommit.prefix(12))), "andarHead": .string(String(p.andarHead.prefix(12))),
                                     "treeHash": .string(String(p.treeHash.prefix(12))), "mode": .string(p.mode.rawValue),
                                     "at": .string(ISO8601DateFormatter().string(from: p.at))])
        }
        // r5-4: the card only while it is the pair's (no commit on the andar since)
        if let d = a.decision {
            let head = (try? await git.laneGit(["rev-parse", "--verify", "\(a.branch)^{commit}"], in: git.dir))
                .flatMap { $0.status == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
            if let head, d.isCurrent(for: a, headNow: head) {
                o["decision"] = .object(["id": .string(d.id.uuidString), "reasons": .array(d.reasons.map { .string($0) }),
                                         "createdAt": .string(ISO8601DateFormatter().string(from: d.createdAt))])
            }
        }
        if !FileManager.default.fileExists(atPath: a.path) { o["missing"] = .bool(true) }
        else if !LaneWorktree.andarIntact(a) { o["invalid"] = .bool(true) }   // x2: swapped (a symlink, renamed)
        return .object(o)
    }

    /// a2: `summon --andar <name>`: the andar of the Shepherd's paddock to summon into, or nil without the flag.
    /// Refused with `--field`/`--no-field`, `--paddock`, `--cwd` or `--shepherd`, without the terminals' sandbox, for
    /// an andar of another paddock, and (`notFound`) for one that does not exist: `summon` never makes an andar.
    func andarWanted(_ r: Request, by me: TerminalRecord, asShepherd: Bool) throws(ProtocolError) -> (andar: Andar, paddock: Paddock, path: String)? {
        guard let name = str(r, "andar") else { return nil }
        if flag(r, "field") || flag(r, "no-field") { throw andarError("--andar e --field juntos: o andar já é a worktree do terminal") }
        if str(r, "paddock") != nil || str(r, "cwd") != nil { throw andarError("--andar não aceita --paddock nem --cwd: o terminal nasce na worktree do andar") }
        if asShepherd { throw andarError("--andar não aceita --shepherd: um sub-Pastor fica no cercado") }
        guard sandboxed(me) else { throw andarError("--andar só com o sandbox de terminais: o terminal do andar roda no sandbox estrito dele") }
        try LaneWorktree.validate(andar: name)
        guard let p = ws.paddocks.first(where: { $0.id == me.paddockId }), !p.isFolder else {
            throw andarError("--andar precisa de um cercado com worktree git: você não está num")
        }
        guard let a = ws.andares.first(where: { $0.paddockId == p.id && $0.name == name }) else {
            if let other = ws.andares.first(where: { $0.name == name }) {
                let where_ = ws.paddocks.first { $0.id == other.paddockId }?.name ?? "?"
                throw andarError("o andar '\(name)' é do cercado '\(where_)', não do seu ('\(p.name)')")
            }
            throw ProtocolError(code: .notFound, message: "andar \(name) não existe; crie com `andar new`")
        }
        try claimForSummon(a)
        return (a, p, a.path)
    }

    /// w3-1: the andar of a loop's agent: the starter's paddock's, claimed as `andarWanted` claims (the caller unmarks).
    func loopAndarPick(_ a: Andar, by me: TerminalRecord) throws(ProtocolError) -> (andar: Andar, paddock: Paddock, path: String) {
        guard let p = ws.paddocks.first(where: { $0.id == me.paddockId }), !p.isFolder, a.paddockId == p.id else {
            throw andarError("o andar '\(a.name)' não é do cercado do laço")
        }
        try claimForSummon(a)
        return (a, p, a.path)
    }

    /// An andar a new terminal goes into: not being dropped, still its own worktree, then marked as summoning
    /// (x4: before the caller's first await; the caller unmarks it at its end): `andar drop` refused meanwhile.
    private func claimForSummon(_ a: Andar) throws(ProtocolError) {
        if andarDropping.contains(a.id) { throw andarError("o andar '\(a.name)' está sendo descartado: a worktree dele vai sumir") }
        guard LaneWorktree.andarIntact(a, head: true) else {   // x5: the HEAD only here
            throw andarError("o andar '\(a.name)' é inválido: \(a.path) não é mais a worktree dele (um symlink, trocada, ou o .git/HEAD dela aponta para outra worktree ou branch); descarte com `andar drop`")
        }
        andarSummoning[a.id, default: 0] += 1
    }

    /// w2-1: `admin.spawn --andar <name>`: the andar the owner's new terminal goes into, or nil without the flag. As
    /// `summon --andar`, but `--shepherd` is allowed (the owner makes the andar's Shepherd). w2-7: `--paddock <id>` only
    /// tells apart two andares of one name (one per repository): the andar is then (that paddock, name); without it the
    /// name alone, any paddock. Refused with `--cwd`, `--field`/`--no-field`, a free sandbox or no terminals' sandbox.
    /// Marked summoning (the caller unmarks it).
    func adminAndarWanted(_ r: Request) throws(ProtocolError) -> (andar: Andar, paddock: Paddock)? {
        guard let name = str(r, "andar") else { return nil }
        if flag(r, "field") || flag(r, "no-field") { throw andarError("--andar e --field juntos: o andar já é a worktree do terminal") }
        if str(r, "cwd") != nil { throw andarError("--andar não aceita --cwd: o terminal nasce na worktree do andar") }
        guard r.args["sandbox"] != .string("free"), config.sandboxHome != nil else {
            throw andarError("--andar só com o sandbox de terminais: o terminal do andar roda no sandbox estrito dele")
        }
        try LaneWorktree.validate(andar: name)
        var hits = ws.andares.filter { $0.name == name }
        if let key = str(r, "paddock") {
            let id: UUID
            if let u = UUID(uuidString: key) { id = u } else { id = try findPaddock(key).id }
            hits = hits.filter { $0.paddockId == id }
            guard !hits.isEmpty else { throw ProtocolError(code: .notFound, message: "andar \(name) não existe no cercado \(key)") }
        }
        guard hits.count <= 1 else {
            throw ProtocolError(code: .ambiguous, message: "há \(hits.count) andares '\(name)' (de repositórios diferentes): passe --paddock <id> com o cercado do andar")
        }
        guard let a = hits.first else { throw ProtocolError(code: .notFound, message: "andar \(name) não existe") }
        guard let p = ws.paddocks.first(where: { $0.id == a.paddockId }), !p.isFolder else {
            throw ProtocolError(code: .notFound, message: "o cercado do andar '\(name)' não existe mais")
        }
        try claimForSummon(a)
        return (a, p)
    }

    func andarCommand(_ r: Request, by me: TerminalRecord) async throws -> JSONValue {
        guard let p = ws.paddocks.first(where: { $0.id == me.paddockId }), !p.isFolder else {
            throw andarError("andares vivem num cercado com worktree git: você não está num")
        }
        return try await andarCommand(r, paddock: p, by: me.id)
    }

    /// w2-1: `admin.andar.list|new|drop --paddock <id>`: the app's `andar.*` on the paddock it names (an id; a name too).
    func adminAndarCommand(_ r: Request) async throws -> JSONValue {
        let key = try need(r, "paddock")
        let p: Paddock
        if let id = UUID(uuidString: key) {
            guard let hit = ws.paddocks.first(where: { $0.id == id }) else { throw ProtocolError(code: .notFound, message: "cercado \(key) não existe") }
            p = hit
        } else { p = try findPaddock(key) }
        guard !p.isFolder else { throw andarError("o cercado '\(p.name)' é uma pasta, não uma worktree git: andares vivem num cercado com worktree") }
        let out = try await andarCommand(r, paddock: p)
        // the app's new andar: also its record (id, createdAt), the one the `andar` event carries
        guard r.command == "admin.andar.new", case .object(var o) = out, let name = str(r, "name"),
              let a = ws.andares.first(where: { $0.paddockId == p.id && $0.name == name }) else { return out }
        o["record"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(a))
        return .object(o)
    }

    /// `andar.*` on the paddock `p` (a worktree one): the Shepherd's (its own paddock, `shepherd` its id) and the app's
    /// (`admin.andar.*`, `shepherd` nil).
    func andarCommand(_ r: Request, paddock p: Paddock, by shepherd: UUID? = nil) async throws -> JSONValue {
        let git = fieldGit(p)
        let op = r.command.hasPrefix("admin.") ? String(r.command.dropFirst("admin.".count)) : r.command
        if op == "andar.list" {
            var rows: [JSONValue] = []
            for a in ws.andares where a.paddockId == p.id { rows.append(await andarRow(a, git: git)) }
            return .object(["andares": .array(rows)])
        }
        let name = try need(r, "name")
        try LaneWorktree.validate(andar: name)
        switch op {
        case "andar.new":
            // x4: marked before the first await: a `paddock.delete` arriving meanwhile refuses (after its claim)
            if paddockDeleting.contains(p.id) { throw andarError("o cercado '\(p.name)' está sendo apagado: nenhum andar criado") }
            andarCreating[p.id, default: 0] += 1
            defer { Self.unmark(&andarCreating, p.id) }
            return try await newAndar(name, from: str(r, "from"), paddock: p, git: git)
        case "andar.get":
            guard let a = ws.andares.first(where: { $0.paddockId == p.id && $0.name == name }) else {
                throw ProtocolError(code: .notFound, message: "nenhum andar '\(name)' neste cercado")
            }
            return .object(["andar": await andarRow(a, git: git)])
        case "andar.drop":
            guard let a = ws.andares.first(where: { $0.paddockId == p.id && $0.name == name }) else {
                throw ProtocolError(code: .notFound, message: "nenhum andar '\(name)' neste cercado")
            }
            // x1: marked before the first await (the actor is reentrant): a second drop and `summon --andar` refused
            guard !andarDropping.contains(a.id) else { throw andarError("o andar '\(name)' já está sendo descartado") }
            // x4: a summon into it in flight would put its agent in a worktree about to go
            guard andarSummoning[a.id] == nil else { throw andarError("o andar '\(name)' não foi descartado: há um summon em andamento nele; tente de novo quando terminar") }
            andarDropping.insert(a.id)
            defer { andarDropping.remove(a.id) }
            await cancelAndarLand(a.id)   // l4-6: a `verificando` one is cancelled first (its pre-check worktree gone)
            return try await dropAndar(a, paddock: p, git: git, keepBranch: flag(r, "keep-branch"))
        case "andar.ready", "andar.land", "andar.cancel":
            guard let a = ws.andares.first(where: { $0.paddockId == p.id && $0.name == name }) else {
                throw ProtocolError(code: .notFound, message: "nenhum andar '\(name)' neste cercado")
            }
            return try await andarLandCommand(op, a, paddock: p, by: shepherd, owner: r.command.hasPrefix("admin."))
        case "andar.answer" where r.command == "admin.andar.answer":   // r5-5: the owner's alone
            guard let a = ws.andares.first(where: { $0.paddockId == p.id && $0.name == name }) else {
                throw ProtocolError(code: .notFound, message: "nenhum andar '\(name)' neste cercado")
            }
            return try await answerAndarCard(r, a, paddock: p)
        default: throw ProtocolError(code: .internal, message: "'\(r.command)' not implemented yet")
        }
    }

    /// `andar new`: refused for a name another andar of the repository, a field or a lane already holds, before any git.
    private func newAndar(_ name: String, from: String?, paddock p: Paddock, git: FieldLandHost) async throws -> JSONValue {
        let repo = URL(fileURLWithPath: p.repoRoot), realRepo = SignedAppCheck.realPath(repo)
        // the paddocks folder is the repository's: one `andar-<name>` per repository, whatever the paddock
        if let other = ws.andares.first(where: { a in
            a.name == name && ws.paddocks.first(where: { $0.id == a.paddockId }).map { SignedAppCheck.realPath(URL(fileURLWithPath: $0.repoRoot)) == realRepo } ?? false
        }) {
            let where_ = ws.paddocks.first { $0.id == other.paddockId }?.name ?? "?"
            throw andarError("já existe um andar '\(name)' (cercado '\(where_)'): escolha outro nome")
        }
        func branch(_ b: String) async -> Bool { (try? await git.laneGit(["show-ref", "--verify", "--quiet", "refs/heads/\(b)"], in: repo))?.status == 0 }
        let paddocks = LaneWorktree.paddocksDir(repo)
        let fieldBranch = await branch(LaneWorktree.fieldBranchPrefix + name), laneBranch = await branch(LaneWorktree.branchPrefix + name)
        if ws.terminals.contains(where: { $0.field?.name == name }) || fieldBranch
            || FileManager.default.fileExists(atPath: paddocks.appendingPathComponent(LaneWorktree.fieldDirPrefix + name).path) {
            throw andarError("'\(name)' já é o nome de um field deste repositório: escolha outro nome")
        }
        if laneBranch
            || FileManager.default.fileExists(atPath: paddocks.appendingPathComponent(LaneWorktree.dirPrefix + name).path) {
            throw andarError("'\(name)' já é o nome de uma faixa (lane) deste repositório: escolha outro nome")
        }
        let base: String
        if let from {
            // a ref, never an option: git reads a leading '-' as one
            guard !from.hasPrefix("-"), let sha = await Self.rev(from, in: git.dir) else {
                throw andarError("--from '\(from)' não resolve para um commit neste cercado")
            }
            base = sha
        } else {
            guard let h = await Self.rev("HEAD", in: git.dir) else { throw andarError("o HEAD do cercado '\(p.name)' não se lê: nenhum andar criado") }
            base = h
        }
        let lane = try await LaneWorktree.createAndar(repoRoot: repo, base: base, name: name, host: git)
        // x4: the git dir git made for it, kept: `andarIntact` compares the worktree's `.git` with it
        let a = Andar(name: name, paddockId: p.id, branch: lane.branch, base: base, path: SignedAppCheck.realPath(lane.path), createdAt: Date(),
                      gitDir: SandboxInput.gitDirs(of: lane.path).worktree?.path)
        await seedAndarPin(a)   // w3-6: before any terminal of it and before its event
        // x4: the paddock gone or going during the git (belt and braces with `andarCreating`): undone, never an orphan
        if paddockDeleting.contains(p.id) || !ws.paddocks.contains(where: { $0.id == p.id }) {
            dropAndarPin(a)
            try? await LaneWorktree.remove(lane, host: git)
            _ = try? await git.laneGit(["branch", "-D", lane.branch], in: repo)
            throw andarError("o cercado '\(p.name)' foi apagado durante o andar new: andar '\(name)' desfeito")
        }
        ws.andares.append(a)
        do { try await persist() } catch {
            // not on file: undone, as a failed summon's field (`unfield`)
            ws.andares.removeAll { $0.id == a.id }; andarHomes.set(ws)
            dropAndarPin(a)
            try? await LaneWorktree.remove(lane, host: git)
            _ = try? await git.laneGit(["branch", "-D", lane.branch], in: repo)
            throw error
        }
        await hub.emit(.andar(a))   // w2-1: once on file, never before
        return .object(["andar": await andarRow(a, git: git)])
    }

    /// `andar drop`: its terminals go, the uncommitted as `<root>/andares/<name>-wip.patch` (a failed one keeps the
    /// worktree and the andar), then (unless `keepBranch`) its commits as `<name>-<n>.patch`, the worktree, the branch,
    /// and the record. Two drops of one andar at once: the second refused (`andarDropping`).
    private func dropAndar(_ a: Andar, paddock p: Paddock, git: FieldLandHost, keepBranch: Bool) async throws -> JSONValue {
        let lane = Self.andarLane(a, paddock: p)
        await fieldProbe?("andar.drop")
        var dismissed: [JSONValue] = []
        for t in andarTerminals(a) {
            for d in summonedTree(of: t.id) { try await remove(d) }
            try await remove(t)
            dismissed.append(.string(t.name))
        }
        let wip = await Self.wipPatch(lane, name: a.name, host: git, into: andarPatches, cap: fieldWipCap)
        if case .failed(let why) = wip {
            throw andarError("andar '\(a.name)': worktree mantida em \(a.path), o patch do não commitado falhou (\(why)); commite ou salve à mão e tente de novo")
        }
        var o: [String: JSONValue] = ["branch": .string(a.branch), "dismissed": .array(dismissed)]
        if let u = wip.url { o["wip"] = .string(u.path) }
        if !keepBranch {
            // x1: commits never left unsaved: a patch that does not come out keeps the branch, the worktree and the andar
            let commits = await commitsPatch(lane, name: a.name, git: git, into: andarPatches)
            if case .failed(let why) = commits {
                throw andarError("andar '\(a.name)': drop recusado, branch \(a.branch) e worktree mantidas em \(a.path): \(why); integre, salve à mão ou use --keep-branch")
            }
            if let u = commits.url { o["patch"] = .string(u.path) }
        }
        try await LaneWorktree.remove(lane, host: git)
        if !keepBranch {
            let d = try await git.laneGit(["branch", "-D", lane.branch], in: lane.repoRoot)
            // a branch already gone (deleted by hand) is not an error: the andar leaves either way
            if d.status != 0, (try? await git.laneGit(["show-ref", "--verify", "--quiet", "refs/heads/\(lane.branch)"], in: lane.repoRoot))?.status == 0 {
                throw andarError("git branch -D \(lane.branch): \(d.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }
        o["kept"] = .bool(keepBranch)
        ws.andares.removeAll { $0.id == a.id }
        dropAndarPin(a)   // w3-6: no orphan base
        try await persist()
        await hub.emit(.andarRemoved(a.id))   // w2-1: once on file
        await memory.evict(under: a.path)   // a3: its cwds no longer map to the paddock's store
        return .object(o)
    }
}

/// a3: each andar's worktree (real path) → its paddock's worktree, read by `MemoryService.andarHome` off the router actor.
/// Only andares: a field or a lane is never here, so its memory stays its own.
final class AndarHomes: Sendable {
    private let map = Mutex<[String: String]>([:])
    init(_ ws: Workspace) { set(ws) }
    func set(_ ws: Workspace) {
        var m: [String: String] = [:]
        // x2: an andar whose folder is no longer its own (a symlink to a field) maps nothing: that field's memory stays its own
        for a in ws.andares where LaneWorktree.andarIntact(a) {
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
