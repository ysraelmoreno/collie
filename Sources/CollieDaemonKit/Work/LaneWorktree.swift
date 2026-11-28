import Foundation
import CollieCore
import CollieProtocol

// M3.2. Reused, not reinvented (from `PaddockManager.create`/`delete`, the paddocks' own worktree code):
// - where a worktree lives: `<repoRoot>/<LegacyOrq.repoDirName>/paddocks/<name>` (the repository's root, never the
//   daemon root), kept out of the main tree's `git status` by the same `GitRunner.exclude("<dir>/paddocks/", …)`;
// - how it is born: refuse an existing path, refuse an existing branch (`show-ref --verify --quiet`), then
//   `git worktree add -b <branch> <path> <base>`;
// - how it dies: `git worktree remove --force`, `git worktree prune`, `git branch -D`.
// What differs: git runs through `LoopHost.laneGit` (`loopGit`: the repo's own filters off), never a loose `Process`;
// and a lane is not a paddock (no record, no app, no status).
// M3b.1: like the paddocks' worktrees, a lane is made and removed by the daemon's own git, outside the loop's profile
// (the paddock's strict profile writes neither `<paddocks>/lane-*` nor `<common>/worktrees/lane-*`). So every path
// handed to git here is one this file built (`validate`d task, under the repository's paddocks folder) or checked
// (`ownsPath`); none comes from an agent or a task unchecked.

/// A lane: a temporary worktree of the loop, one per task running in parallel. `base` is the sha it was cut from
/// ("" for a lane found by `orphans`: git does not keep it, and an orphan is only ever removed).
struct Lane: Codable, Sendable, Equatable {
    var repoRoot: URL
    var path: URL
    var branch: String
    var base: String

    /// F2: a field, the worktree of one summoned agent: a `field-…` folder on a `collie/field/…` branch. Both, never
    /// one: a `field-…` folder on a lane branch (or the other way) is neither shape's.
    var isField: Bool {
        path.lastPathComponent.hasPrefix(LaneWorktree.fieldDirPrefix) && branch.hasPrefix(LaneWorktree.fieldBranchPrefix)
    }
    /// Bays: a `bay-…` folder on a `collie/bay/…` branch, both (as `isField`); b1: or the pair from before the rename.
    var isBay: Bool {
        LaneWorktree.bayPrefixes.contains { path.lastPathComponent.hasPrefix($0.dir) && branch.hasPrefix($0.branch) }
    }
    /// l4-3: a bay's pre-check, a `precheck-…` folder with no branch (detached), both (as `isField`).
    var isPrecheck: Bool { path.lastPathComponent.hasPrefix(LaneWorktree.precheckDirPrefix) && branch.isEmpty }
}

/// M3c.1: one worktree operation at a time per repository (`create`, `remove` and its `prune`). `git worktree add -b`
/// reads every other worktree's `commondir`; one written halfway by a concurrent `add` kills it ("failed to read
/// …/commondir"). The calls are short; a waiter takes the lock straight from the one releasing it (FIFO).
/// w3-3: every `git worktree add|remove|prune` of the daemon goes through it (`LaneWorktree.serialWorktree`): the
/// lanes, fields and bays here and the paddocks' own (`PaddockManager.create`/`delete`). The key is the repository
/// (its real root), never the whole daemon: two repositories never wait on each other.
actor LaneGitQueue {
    static let shared = LaneGitQueue()
    private var busy: Set<String> = [], waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Not cancellable on purpose: `dropLane` removes a lane even from a cancelled task.
    func acquire(_ key: String) async {
        if busy.insert(key).inserted { return }
        await withCheckedContinuation { waiting[key, default: []].append($0) }
    }
    func release(_ key: String) {
        guard var q = waiting[key], !q.isEmpty else { busy.remove(key); return }
        let next = q.removeFirst()
        waiting[key] = q.isEmpty ? nil : q
        next.resume()   // `busy` stays: the lock goes to `next`
    }
    /// The tests' window: how many wait on `key` (to order arrivals without a clock).
    func waitingCount(_ key: String) -> Int { waiting[key]?.count ?? 0 }
}

enum LaneWorktree {
    /// w3-3: `body` with the repository's worktree lock held (key: `realPath(repoRoot)`), the one door for every
    /// `git worktree add|remove|prune` of the daemon. Released on a throw too. Keep `body` to the short git only (no
    /// hook, build or long `await`).
    /// NOT reentrant: calling `serialWorktree` (or anything that does: `LaneWorktree.create`/`createField`/
    /// `createBay`/`remove`/`rebased`, `PaddockManager.create`/`delete`) from inside a `body` of the same key waits
    /// on itself forever. Inside, call only the `…Locked` functions and plain git.
    static func serialWorktree<T>(_ repoRoot: URL, _ body: () async throws(ProtocolError) -> T) async throws(ProtocolError) -> T {
        let key = SignedAppCheck.realPath(repoRoot)
        await LaneGitQueue.shared.acquire(key)
        do {
            let v = try await body()
            await LaneGitQueue.shared.release(key)
            return v
        } catch {
            await LaneGitQueue.shared.release(key)
            throw error
        }
    }

    /// M3c.1: the error of an `add` that met another worktree halfway made (see `LaneGitQueue`).
    static func isCommondirRace(_ e: ProtocolError) -> Bool { e.message.contains("failed to read") && e.message.contains("commondir") }

    /// Every lane's branch starts with this; nothing without it is ever removed here. A paddock's branch is
    /// `collie/<name>` with no second slash, so it never matches.
    static let branchPrefix = "collie/lane/"
    /// ponytail: a paddock may legally be named `lane-…`; then `create` refuses the taken path, it never overwrites.
    static let dirPrefix = "lane-"
    /// F2: a field's branch and folder (`collie/field/<name>`, `field-<name>`). `orphans`/`sweep` never touch one: a
    /// field leaves only by `field drop` or its agent's dismissal.
    static let fieldBranchPrefix = "collie/field/"
    static let fieldDirPrefix = "field-"
    /// Bays: a bay's branch and folder (`collie/bay/<name>`, `bay-<name>`). As a field's, never swept; it
    /// leaves only by `bay drop`.
    static let bayBranchPrefix = "collie/bay/"
    static let bayDirPrefix = "bay-"
    /// b1: every (folder, branch) prefix pair a bay may have: the new one (the only one a new bay gets), then the one of a
    /// bay made before the rename (`BayLegacy`), which keeps its recorded `branch` and `path`.
    static let bayPrefixes: [(dir: String, branch: String)] = [(bayDirPrefix, bayBranchPrefix), (BayLegacy.legacyDirPrefix, BayLegacy.legacyBranchPrefix)]
    /// b1: `name` starts with a bay's folder prefix, new or old.
    static func hasBayDirPrefix(_ name: String) -> Bool { bayPrefixes.contains { name.hasPrefix($0.dir) } }
    /// b1: `branch` starts with a bay's branch prefix, new or old.
    static func hasBayBranchPrefix(_ branch: String) -> Bool { bayPrefixes.contains { branch.hasPrefix($0.branch) } }
    /// l4-3: a bay's pre-check, a detached worktree of the daemon (`precheck-<bayId8>`, no branch), gone once
    /// the pre-check ends; one left by a crash goes in the start sweep (`prechecks`).
    static let precheckDirPrefix = "precheck-"

    /// A folder name with a lane's, a field's or a bay's prefix.
    private static func hasWorktreePrefix(_ name: String) -> Bool {
        name.hasPrefix(dirPrefix) || name.hasPrefix(fieldDirPrefix) || hasBayDirPrefix(name) || name.hasPrefix(precheckDirPrefix)
    }

    /// M3.3: `path` has a lane's (or, F2, a field's; or a bay's) shape: a `lane-*`/`field-*`/`bay-*` folder of a `paddocks` folder. By name
    /// only (no file is read): the same answer for a lane already removed.
    static func isLane(_ path: URL) -> Bool {
        hasWorktreePrefix(path.lastPathComponent) && path.deletingLastPathComponent().lastPathComponent == "paddocks"
    }

    private static func fail(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }

    static func validate(task: String) throws(ProtocolError) {
        guard task.range(of: "^[A-Za-z0-9._-]{1,40}$", options: .regularExpression) != nil, !task.contains("..") else {
            throw fail("invalid lane task '\(task)' (use A-Z, a-z, 0-9, '.', '_', '-', max 40, no '..')")
        }
    }

    /// F2: a field's name is its agent's name; it lands in a path and a branch, so it is checked before any git.
    static func validate(field name: String) throws(ProtocolError) {
        guard name.range(of: "^[a-z0-9][a-z0-9-]{0,39}$", options: .regularExpression) != nil else {
            throw fail(tr("nome de field inválido '\(name)' (use a-z, 0-9 e '-', começando por letra ou dígito, até 40)",
                       "invalid field name '\(name)' (use a-z, 0-9 and '-', starting with a letter or digit, up to 40)"))
        }
    }

    /// Bays: the name lands in a path and a branch, so it is checked before any git (the field's rule).
    static func validate(bay name: String) throws(ProtocolError) {
        guard name.range(of: "^[a-z0-9][a-z0-9-]{0,39}$", options: .regularExpression) != nil else {
            throw fail("nome de baia inválido '\(name)' (use a-z, 0-9 e '-', começando por letra ou dígito, até 40)")
        }
    }

    static func work8(_ work: UUID) -> String { String(work.uuidString.lowercased().prefix(8)) }

    /// x2: the bay `a` is still the worktree it was made as: its folder is not a symlink (`lstat`), is its own real
    /// path, and is named `bay-<name>`. An agent of the paddock writes the paddocks folder's `bay-x` (the profile
    /// opens `subpath(project)`): one swapped for a link to a field or lane of the repository would pass `vetLane` and
    /// put the next `summon --bay` (and the bay's memory) in that other worktree.
    /// x5: `head` (the summon alone, `bayWanted`) also checks the HEAD (`gitIdentity`'s `branch`). `BayHomes` and
    /// `bay list` check only the folder and the git dir: a `git rebase` stopped on a conflict or a `git checkout <sha>`
    /// must not drop the bay from the memory map (its `.collie`, ignored by git, would go with `bay drop`).
    static func bayIntact(_ a: Bay, head: Bool = false) -> Bool {
        let u = URL(fileURLWithPath: a.path)
        let type = (try? FileManager.default.attributesOfItem(atPath: a.path))?[.type] as? FileAttributeType
        // b1: folder and branch as recorded (a bay from before the rename keeps the old pair), never recomputed from the name
        return type != .typeSymbolicLink && SignedAppCheck.realPath(u) == a.path
            && bayPrefixes.contains { u.lastPathComponent == $0.dir + a.name && a.branch == $0.branch + a.name }
            && (!lexists(u.appendingPathComponent(".git")) || gitIdentity(u, branch: head ? a.branch : nil, recorded: a.gitDir))
    }

    /// x4: the git identity of the worktree `path`: its `.git` points at a git dir of the repository's `worktrees` named
    /// as the folder (`bay-x` → `<common>/worktrees/bay-x`), the one `recorded` at its birth when known, and (with
    /// `branch`) that git dir's HEAD is `refs/heads/<branch>`, detached, or mid-rebase (x5). An agent rewrites its own `.git`; one pointing it at
    /// another field's or lane's git dir would get write access to that git dir through `SandboxInput.gitDirs`.
    /// `bayIntact` checks it only when a `.git` is there: without one no git dir is granted, and `vetLane` refuses the summon.
    static func gitIdentity(_ path: URL, branch: String?, recorded: String?) -> Bool {
        guard let wt = SandboxInput.gitDirs(of: path).worktree, wt.lastPathComponent == path.lastPathComponent else { return false }
        if let recorded, SignedAppCheck.realPath(URL(fileURLWithPath: recorded)) != wt.path { return false }
        guard let branch else { return true }
        guard let head = (try? String(contentsOf: wt.appendingPathComponent("HEAD"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        // x5: a detached HEAD (a sha: `checkout <sha>`, a rebase) and a rebase in progress are the bay's own work, accepted
        let rebasing = ["rebase-merge", "rebase-apply"].contains { lexists(wt.appendingPathComponent($0)) }
        return head == "ref: refs/heads/\(branch)" || !head.hasPrefix("ref:") || rebasing
    }

    static func paddocksDir(_ repoRoot: URL) -> URL {
        repoRoot.appendingPathComponent("\(LegacyOrq.repoDirName(repoRoot: repoRoot))/paddocks")
    }

    /// `path` is a `lane-*` (or `field-*`) folder directly in the repository's own paddocks folder, and not a symlink.
    /// M3c.3 (finding 4 of the 3b review): a lane that put a symlink to another lane in its own place resolved to that
    /// lane and passed. Decision: the folder itself must be its own real path (`realPath(path)` is `realPath(parent)/name`);
    /// links above the paddocks folder (`/var` → `/private/var`) stay allowed, `create` already keeps that folder in
    /// the repository.
    static func ownsPath(_ path: URL, repoRoot: URL) -> Bool {
        let real = URL(fileURLWithPath: SignedAppCheck.realPath(path))
        let parent = SignedAppCheck.realPath(path.deletingLastPathComponent())
        return hasWorktreePrefix(real.lastPathComponent)
            && real.path == URL(fileURLWithPath: parent).appendingPathComponent(path.lastPathComponent).path
            && real.deletingLastPathComponent().path == SignedAppCheck.realPath(paddocksDir(repoRoot))
    }

    /// Something (a link included, followed or not) is at `u`.
    private static func lexists(_ u: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: u.path)) != nil }

    /// The daemon's git through the host (`laneGit`), throwing with stderr on a non-zero exit.
    @discardableResult
    private static func git(_ args: [String], in dir: URL, _ host: some LoopHost) async throws(ProtocolError) -> String {
        let r = try await host.laneGit(args, in: dir)
        guard r.status == 0, !r.truncated else {
            let msg = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            throw fail("git \(args.prefix(2).joined(separator: " ")) failed: \(msg)")
        }
        return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasBranch(_ branch: String, in repoRoot: URL, _ host: some LoopHost) async throws(ProtocolError) -> Bool {
        try await host.laneGit(["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"], in: repoRoot).status == 0
    }

    /// The repository's worktrees that sit on a branch: (path as git prints it, short branch name). l4-3: a detached
    /// one too, with branch "" (no lane's, field's or bay's branch is ever "").
    private static func worktrees(_ repoRoot: URL, _ host: some LoopHost) async throws(ProtocolError) -> [(path: String, branch: String)] {
        var out: [(path: String, branch: String)] = [], path: String?
        for line in try await git(["worktree", "list", "--porcelain"], in: repoRoot, host).split(separator: "\n") {
            if line.hasPrefix("worktree ") { path = String(line.dropFirst(9)) }
            else if line.hasPrefix("branch refs/heads/"), let p = path { out.append((p, String(line.dropFirst(18)))) }
            else if line == "detached", let p = path { out.append((p, "")) }
        }
        return out
    }

    /// A new worktree on the new branch `collie/lane/<work8>-<task>`, cut from the sha `base`. An existing branch or
    /// path is an error: nothing is ever overwritten.
    static func create(repoRoot: URL, base: String, work: UUID, task: String, host: some LoopHost) async throws(ProtocolError) -> Lane {
        try await serialWorktree(repoRoot) { () async throws(ProtocolError) -> Lane in
            try await createLocked(repoRoot: repoRoot, base: base, work: work, task: task, host: host)
        }
    }

    private static func createLocked(repoRoot: URL, base: String, work: UUID, task: String, host: some LoopHost) async throws(ProtocolError) -> Lane {
        try validate(task: task)
        let name = "\(work8(work))-\(task)"
        let owner = await host.laneOwner()
        guard owner.range(of: "^[A-Za-z0-9._-]{1,64}$", options: .regularExpression) != nil else { throw fail("no daemon id to mark lane \(name) with") }
        return try await addLocked(repoRoot: repoRoot, base: base, dir: dirPrefix + name, branch: branchPrefix + name,
                                   mark: "\(owner) \(work.uuidString.lowercased())", host: host)
    }

    /// F2: the field `name` (its agent's name) on the new branch `collie/field/<name>`, in `field-<name>`, cut from the
    /// sha `base`, marked `field <owner>` (the agent's terminal). Same birth as a lane's; no warm copy (F0: a cloned
    /// `.build` fails on the PCH's absolute paths), so a field's first build is cold.
    static func createField(repoRoot: URL, base: String, name: String, owner: UUID, host: some LoopHost) async throws(ProtocolError) -> Lane {
        try validate(field: name)
        return try await serialWorktree(repoRoot) { () async throws(ProtocolError) -> Lane in
            try await addLocked(repoRoot: repoRoot, base: base, dir: fieldDirPrefix + name, branch: fieldBranchPrefix + name,
                                mark: "field \(owner.uuidString.lowercased())", host: host)
        }
    }

    /// Bays: the bay `name` on the new branch `collie/bay/<name>`, in `bay-<name>`, cut from the sha `base`,
    /// marked `bay <name>`. The field's birth; no warm copy, so its first build is cold.
    static func createBay(repoRoot: URL, base: String, name: String, host: some LoopHost) async throws(ProtocolError) -> Lane {
        try validate(bay: name)
        return try await serialWorktree(repoRoot) { () async throws(ProtocolError) -> Lane in
            try await addLocked(repoRoot: repoRoot, base: base, dir: bayDirPrefix + name, branch: bayBranchPrefix + name,
                                mark: "bay \(name)", host: host)
        }
    }

    /// l4-3: the bay's pre-check worktree, detached at the sha `base`, in `precheck-<bayId8>`, marked
    /// `precheck <owner>` (this daemon's id). An existing path is refused.
    static func createPrecheck(repoRoot: URL, base: String, bay: UUID, host: some LoopHost) async throws(ProtocolError) -> Lane {
        let owner = await host.laneOwner()
        guard owner.range(of: "^[A-Za-z0-9._-]{1,64}$", options: .regularExpression) != nil else { throw fail("no daemon id to mark the pre-check with") }
        return try await serialWorktree(repoRoot) { () async throws(ProtocolError) -> Lane in
            try await addLocked(repoRoot: repoRoot, base: base, dir: precheckDirPrefix + work8(bay), branch: nil,
                                mark: "precheck \(owner)", host: host)
        }
    }

    /// l4-3: the pre-check worktrees git lists (detached, `precheck-…` folder of the paddocks folder), for the sweep.
    static func prechecks(repoRoot: URL, host: some LoopHost) async -> [Lane] {
        ((try? await worktrees(repoRoot, host)) ?? []).compactMap { wt in
            let name = URL(fileURLWithPath: wt.path).lastPathComponent
            guard wt.branch.isEmpty, name.hasPrefix(precheckDirPrefix) else { return nil }
            return Lane(repoRoot: repoRoot, path: paddocksDir(repoRoot).appendingPathComponent(name), branch: "", base: "")
        }
    }

    /// F2: the field `name` as git has it (by its branch; the folder may be gone), `base` "" like an orphan's. Nil for
    /// an invalid name or no `collie/field/<name>` branch. For a daemon back up with a field alive (`TerminalRecord.field`).
    static func field(named name: String, repoRoot: URL, host: some LoopHost) async -> Lane? {
        guard (try? validate(field: name)) != nil,
              (try? await hasBranch(fieldBranchPrefix + name, in: repoRoot, host)) == true else { return nil }
        let branch = fieldBranchPrefix + name
        var path = paddocksDir(repoRoot).appendingPathComponent(fieldDirPrefix + name)
        if let wt = ((try? await worktrees(repoRoot, host)) ?? []).first(where: { $0.branch == branch }).map({ URL(fileURLWithPath: $0.path) }),
           SignedAppCheck.realPath(wt) != SignedAppCheck.realPath(path) { path = wt }
        return Lane(repoRoot: repoRoot, path: path, branch: branch, base: "")
    }

    /// F5 (answer 9): `tip`'s commits not in `head` rebased onto it in a detached scratch worktree under `scratch`
    /// (the daemon's own git), so no worktree anyone works in is ever mid-rebase. The new tip's sha, or nil (a conflict,
    /// or git could not): nothing moved. The scratch worktree goes either way.
    static func rebased(_ tip: String, onto head: String, repoRoot: URL, scratch: URL, host: some LoopHost) async -> String? {
        guard validBase(tip), validBase(head),
              (try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil
        else { return nil }
        let tmp = scratch.appendingPathComponent(".rebase-\(UUID().uuidString.prefix(8).lowercased())")
        guard (try? await serialWorktree(repoRoot, { () async throws(ProtocolError) in try await git(["worktree", "add", "-q", "--detach", tmp.path, tip], in: repoRoot, host) })) != nil else {
            try? FileManager.default.removeItem(at: tmp)
            return nil
        }
        var out: String?
        if (try? await host.laneGit(["rebase", "-q", "--no-autostash", head], in: tmp))?.status == 0 {
            out = try? await git(["rev-parse", "HEAD"], in: tmp, host)
        } else { _ = try? await host.laneGit(["rebase", "--abort"], in: tmp) }
        _ = try? await serialWorktree(repoRoot) { () async throws(ProtocolError) in
            try await git(["worktree", "remove", "--force", tmp.path], in: repoRoot, host)
            try await git(["worktree", "prune"], in: repoRoot, host)
        }
        return out
    }

    private static func validBase(_ base: String) -> Bool { base.range(of: "^[0-9a-f]{7,64}$", options: .regularExpression) != nil }

    /// The birth both shapes share, lock held: refuse a bad base, an existing path or branch, then `worktree add -b`
    /// and the daemon's `mark` in the new worktree's own git dir. l4-3: `branch` nil, `worktree add --detach`.
    private static func addLocked(repoRoot: URL, base: String, dir name: String, branch: String?, mark: String,
                                  host: some LoopHost) async throws(ProtocolError) -> Lane {
        guard validBase(base) else { throw fail("lane base '\(base)' is not a commit sha") }
        let dir = paddocksDir(repoRoot), path = dir.appendingPathComponent(name)
        // no lane is born outside the repository, even through a symlinked paddocks folder
        guard SignedAppCheck.realPath(dir).hasPrefix(SignedAppCheck.realPath(repoRoot) + "/") else {
            throw fail("lane folder \(dir.path) is outside the repository")
        }
        if FileManager.default.fileExists(atPath: path.path) { throw fail("lane path \(path.path) already exists") }
        if let branch, try await hasBranch(branch, in: repoRoot, host) { throw fail("branch \(branch) already exists") }
        let common = URL(fileURLWithPath: try await git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: repoRoot, host))
        try GitRunner.exclude("\(LegacyOrq.repoDirName(repoRoot: repoRoot))/paddocks/", commonDir: common)
        let lane = Lane(repoRoot: repoRoot, path: path, branch: branch ?? "", base: base)
        let add = ["worktree", "add"] + (branch.map { ["-b", $0] } ?? ["--detach"]) + [path.path, base]
        do { try await git(add, in: repoRoot, host) } catch where isCommondirRace(error) {
            // M3c.1: once more, after undoing what the failed `add` left (its branch, folder, admin dir: none existed
            // before it, checked above under the lock). Another error, or this one twice, is the caller's.
            try? await removeLocked(lane, host: host)
            try await git(add, in: repoRoot, host)
        }
        // M3b.5: the daemon's mark, before anything runs in the lane: without it, no sweep ever removes the lane
        do {
            guard let admin = adminDir(of: path, common: common) else { throw fail("git made no worktree dir for \(path.path)") }
            try Data("\(mark)\n".utf8).write(to: admin.appendingPathComponent(markerName))
        } catch {
            try? await removeLocked(lane, host: host)
            throw fail("cannot mark lane \(name): \(error)")
        }
        return lane
    }

    /// M3b.5: the file in a lane's own git dir (`<common>/worktrees/<dir>/`) that says which daemon made it and for
    /// which work: "<owner> <work uuid>". Written only here, by the daemon; the lane's profile closes it like `gitdir`.
    static let markerName = "collie-lane"

    /// The git dir in `common/worktrees` whose `gitdir` points at `path/.git` (both closed to the lane), never what the
    /// lane's own `.git` file says (the lane writes that).
    static func adminDir(of path: URL, common: URL) -> URL? {
        let dir = common.appendingPathComponent("worktrees"), want = SignedAppCheck.realPath(path.appendingPathComponent(".git"))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.sorted().map { dir.appendingPathComponent($0) }.first { d in
            guard let s = try? String(contentsOf: d.appendingPathComponent("gitdir"), encoding: .utf8) else { return false }
            return SignedAppCheck.realPath(URL(fileURLWithPath: s.trimmingCharacters(in: .whitespacesAndNewlines))) == want
        }
    }

    /// The lane carries this daemon's mark (`owner`) for the work its branch names, and that work (the whole id the
    /// mark keeps, M3c.3: two works may share the branch's 8 characters) is one `work` takes.
    /// F2: a field's mark is `field <terminal uuid>`; `owner` is not asked and `work` takes the terminal's id.
    static func isMarked(_ lane: Lane, owner: String, common: URL, work: (UUID) -> Bool) -> Bool {
        guard let admin = adminDir(of: lane.path, common: common),
              let s = try? String(contentsOf: admin.appendingPathComponent(markerName), encoding: .utf8) else { return false }
        let f = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
        if lane.isField {
            guard f.count == 2, f[0] == "field", let id = UUID(uuidString: f[1]) else { return false }
            return work(id)
        }
        if lane.isPrecheck { return f == ["precheck", owner] }
        let w8 = String(lane.branch.dropFirst(branchPrefix.count).prefix(8))
        guard f.count == 2, f[0] == owner, let id = UUID(uuidString: f[1]), work8(id) == w8 else { return false }
        return work(id)
    }

    /// Removes the lane's worktree, its leftover directory and its branch. Idempotent: what is already gone is skipped.
    /// M3b.5: only for a lane the caller made (the loop's own `dropLane`) or found marked (`sweep`): it checks no mark.
    /// F2: a field's branch stays (no `branch -D`; spec "Dispensa": its work is never lost by removing the worktree).
    static func remove(_ lane: Lane, host: some LoopHost) async throws(ProtocolError) {
        try await serialWorktree(lane.repoRoot) { () async throws(ProtocolError) in try await removeLocked(lane, host: host) }
    }

    private static func removeLocked(_ lane: Lane, host: some LoopHost) async throws(ProtocolError) {
        // a field's and a bay's branch stay: their callers decide (`field drop`, `bay drop`)
        let field = lane.branch.hasPrefix(fieldBranchPrefix), bay = lane.isBay, precheck = lane.isPrecheck
        guard lane.branch.hasPrefix(branchPrefix) || lane.isField || bay || precheck else { throw fail("'\(lane.branch)' is not a lane branch") }
        let root = lane.repoRoot
        // M3c.3: a lane folder swapped for a symlink (or moved out) is never removed, whatever it points at
        if lexists(lane.path), !ownsPath(lane.path, repoRoot: root) { throw fail("lane folder \(lane.path.path) is not the lane's own (a symlink, or moved)") }
        // by branch, not by path: a worktree on any other branch is never this lane's (l4-3: a pre-check's, detached, by path)
        let real = SignedAppCheck.realPath(lane.path)
        if let wt = try await worktrees(root, host).first(where: {
            $0.branch == lane.branch && (!precheck || SignedAppCheck.realPath(URL(fileURLWithPath: $0.path)) == real)
        }) {
            // M3b.1: this git runs outside any profile, with --force: never on a path that is not a lane's
            // (a lane's worktree moved elsewhere, or a gitdir pointer rewritten from inside the lane)
            guard ownsPath(URL(fileURLWithPath: wt.path), repoRoot: root) else { throw fail("lane worktree \(wt.path) is not in the paddocks folder") }
            try await git(["worktree", "remove", "--force", wt.path], in: root, host)
        }
        // what is left on disk: only a `lane-…` (a field's: `field-…`) folder of the paddocks folder that no worktree owns
        let leaf = lane.path.lastPathComponent
        let ours = (bay ? hasBayDirPrefix(leaf) : leaf.hasPrefix(field ? fieldDirPrefix : precheck ? precheckDirPrefix : dirPrefix))
            && lane.path.deletingLastPathComponent().standardizedFileURL.path == paddocksDir(root).standardizedFileURL.path
        if ours, FileManager.default.fileExists(atPath: lane.path.path),
           !(try await worktrees(root, host)).contains(where: { SignedAppCheck.realPath(URL(fileURLWithPath: $0.path)) == real }) {
            do { try FileManager.default.removeItem(at: lane.path) } catch { throw fail("cannot delete lane folder \(lane.path.path): \(error)") }
        }
        try await git(["worktree", "prune"], in: root, host)
        if !field, !bay, !precheck, try await hasBranch(lane.branch, in: root, host) { try await git(["branch", "-D", lane.branch], in: root, host) }
    }

    /// The lanes (branches under `collie/lane/`) whose work's short id `pick` takes. Empty when git cannot answer.
    static func lanes(repoRoot: URL, host: some LoopHost, _ pick: (String) -> Bool) async -> [Lane] {
        guard let refs = try? await git(["for-each-ref", "--format=%(refname:short)", "refs/heads/\(branchPrefix)"], in: repoRoot, host) else { return [] }
        let listed = (try? await worktrees(repoRoot, host)) ?? []
        return refs.split(separator: "\n").map(String.init).filter { $0.hasPrefix(branchPrefix) }.sorted().compactMap { branch in
            let name = branch.dropFirst(branchPrefix.count)
            guard pick(String(name.prefix(8))) else { return nil }
            // the path `create` gave it (git prints the symlink-free one: /private/var for /var); git's only if it was moved
            var path = paddocksDir(repoRoot).appendingPathComponent(dirPrefix + name)
            if let wt = listed.first(where: { $0.branch == branch }).map({ URL(fileURLWithPath: $0.path) }),
               SignedAppCheck.realPath(wt) != SignedAppCheck.realPath(path) { path = wt }
            return Lane(repoRoot: repoRoot, path: path, branch: branch, base: "")
        }
    }

    /// The lanes whose work is not in `knownWork`.
    static func orphans(repoRoot: URL, knownWork: Set<UUID>, host: some LoopHost) async -> [Lane] {
        let known = Set(knownWork.map(work8))
        return await lanes(repoRoot: repoRoot, host: host) { !known.contains($0) }
    }

    /// The lanes of `work`.
    static func lanes(of work: UUID, repoRoot: URL, host: some LoopHost) async -> [Lane] {
        await lanes(repoRoot: repoRoot, host: host) { $0 == work8(work) }
    }

    /// What a sweep did: `removed`, and `spared` (no mark of this daemon: another daemon's, or the owner's own
    /// `collie/lane/…` branch or worktree; never touched, not even `branch -D`). M3c.3: `refused`, a marked lane
    /// `remove` would not touch (its folder moved out of the paddocks folder, or swapped for a symlink).
    struct Swept: Equatable { var removed: [Lane] = [], spared: [Lane] = [], refused: [Lane] = [] }

    /// M3b.5: removes each of `lanes` (all of one repository) that this daemon marked for a work `work` takes
    /// (`isMarked`); the rest is spared. The default takes any work (the branch's 8 characters still have to match).
    static func sweep(_ lanes: [Lane], host: some LoopHost, work: (UUID) -> Bool = { _ in true }) async -> Swept {
        var out = Swept()
        guard let root = lanes.first?.repoRoot,
              let c = try? await git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: root, host) else { return out }
        let owner = await host.laneOwner(), common = URL(fileURLWithPath: c)
        for lane in lanes {
            // F2: a field leaves only by `field drop` or its agent's dismissal, never by a sweep
            if lane.isField || lane.branch.hasPrefix(fieldBranchPrefix) || lane.path.lastPathComponent.hasPrefix(fieldDirPrefix)
                || hasBayBranchPrefix(lane.branch) || hasBayDirPrefix(lane.path.lastPathComponent) {
                out.spared.append(lane); continue
            }
            // M3c.3: a folder that is not the lane's own (a symlink: its mark would be read through the link) is refused first
            if lexists(lane.path), !ownsPath(lane.path, repoRoot: root) { out.refused.append(lane); continue }
            guard !owner.isEmpty, isMarked(lane, owner: owner, common: common, work: work) else { out.spared.append(lane); continue }
            if (try? await remove(lane, host: host)) != nil { out.removed.append(lane) } else { out.refused.append(lane) }
        }
        return out
    }
}
