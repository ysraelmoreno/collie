import Foundation
import CryptoKit
import CollieCore
import CollieProtocol

/// hc4 (docs/superpowers/specs/harness3/hc4.md): `protect` watches the result, not only the command's form. The lexical
/// net (`HarnessMatcher`) misses writers it cannot read (`git reset --hard`, `stash pop`, `merge`, `python -c open(…)`…);
/// at the end of the turn and in `harness.check` the files the harness protects are compared, by content (git's blob
/// hash), with the harness base: the commit of the paddock's pin (`HarnessPin`), never the start of the turn.
/// Without a `protect` in the harness nothing is read. The built-in protect (`collie-work.json`, `.collie/**`) stays out:
/// the file is read at the committed base anyway and `.collie/` is the daemon's own state.
/// ponytail: a base commit that is gone (gc) or a repository git cannot read accuses nothing (the lexical net still runs)
enum HarnessProtect {
    /// Runs git in the project root and gives its stdout, or nil when it fails.
    typealias Git = @Sendable (_ args: [String]) async -> String?

    static let changedPrefix = "arquivo protegido alterado: "

    static func git(in root: URL) -> Git {
        { args in
            guard let r = try? await GitRunner.run(args, in: root, timeout: .seconds(20)), r.status == 0 else { return nil }
            return r.stdout
        }
    }

    /// The files under `config.protect` whose content differs from `base`'s (changed, gone, or new), sorted.
    static func changed(base: String, config h: HarnessConfig, root: URL, git: Git? = nil) async -> [String] {
        guard !h.protect.isEmpty else { return [] }   // custo zero: no git, no file read
        let git = git ?? Self.git(in: root)
        guard let b = await blobs(at: base, config: h, git: git) else { return [] }
        return await outcome(baseline: b, accepted: [], config: h, root: root, git: git).changed
    }

    /// hc13: path → blob id of the files under `config.protect` at commit `rev`; nil when git cannot read it.
    static func blobs(at rev: String, config h: HarnessConfig, git: Git) async -> [String: String]? {
        // `ls-tree` from the root: the paths under it, relative to it (like `protect`)
        guard let tree = await git(["ls-tree", "-r", "-z", rev]) else { return nil }
        var out: [String: String] = [:]
        for entry in tree.split(separator: "\0") {
            guard let tab = entry.firstIndex(of: "\t") else { continue }
            let meta = entry[..<tab].split(separator: " "), path = String(entry[entry.index(after: tab)...])
            guard meta.count == 3, meta[1] == "blob", HarnessMatcher.userProtect(path, h) != nil else { continue }
            out[path] = (meta[0] == "120000" ? linkPrefix : "") + String(meta[2])   // hc14: a symlink is its target, by type
        }
        return out
    }

    /// hc13: the protected files against the pin's blobs (`baseline`). `changed`: the ones that differ (changed, gone, or
    /// new); `baseMoved`: the ones that differ from the pin but equal one of the `accepted` maps (hc15: the tip of the
    /// paddock's base and its merge-base with HEAD, see `accepted(baseBranch:config:git:)`): the owner changed the base,
    /// so they only warn.
    struct Outcome: Equatable, Sendable {
        var changed: [String] = [], baseMoved: [String] = []
    }

    static func outcome(baseline inBase: [String: String], accepted: [[String: String]], config h: HarnessConfig, root: URL,
                        git: Git) async -> Outcome {
        guard !h.protect.isEmpty else { return Outcome() }
        var paths = Set(inBase.keys)
        // new files the base does not have (tracked or not ignored)
        if let listed = await git(["ls-files", "-z", "-co", "--exclude-standard"]) {
            for p in listed.split(separator: "\0").map(String.init) where HarnessMatcher.userProtect(p, h) != nil { paths.insert(p) }
        }
        // the content now: absent (lstat fails), "!" (not a regular readable file, or its hash failed) or the blob id.
        // hc10: hashed one by one: git never opens a FIFO, a device, a folder or a symlink (a FIFO would hang the batch)
        var now: [String: String] = [:]
        var present: [String] = []
        for p in paths.sorted() {
            var st = stat()
            let path = root.appendingPathComponent(p).path
            guard lstat(path, &st) == 0 else { continue }
            if (st.st_mode & S_IFMT) == S_IFLNK { now[p] = linkBlob(path, like: inBase[p]) ?? "!" }
            else if plainFile(path) { present.append(p) } else { now[p] = "!" }
        }
        if !present.isEmpty {
            // hc10: `--no-filters`: the raw content, never what a planted `filter.*.clean` makes of it
            let hashes = await git(["hash-object", "--no-filters", "--"] + present)?.split(separator: "\n").map(String.init)
            // hc10: a failed (or short) batch is fail-closed: every file it owed counts as changed
            let ok = hashes?.count == present.count
            for (i, p) in present.enumerated() { now[p] = ok ? hashes![i] : "!" }
        }
        let differ = paths.filter { now[$0] != inBase[$0] }
        let moved = differ.filter { p in now[p] != "!" && accepted.contains { $0[p] == now[p] } }
        return Outcome(changed: differ.subtracting(moved).sorted(), baseMoved: moved.sorted())
    }

    /// hc15: the blob maps a protected file may equal and only warn: the tip of the base (`refs/heads/<baseBranch>`, or,
    /// with no base branch, the current branch's `@{upstream}`; never HEAD, which would accept the agent's own commit) and
    /// the file at `merge-base HEAD <tip>` (what the paddock inherited from the base; the agent's own commit is never an
    /// ancestor of the tip). No tip: none. A failed merge-base: the tip only.
    static func accepted(baseBranch: String, config h: HarnessConfig, git: Git) async -> [[String: String]] {
        let tip: String?
        if !baseBranch.isEmpty { tip = "refs/heads/" + baseBranch }
        else { tip = await git(["rev-parse", "--verify", "-q", "@{upstream}"])?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let tip, !tip.isEmpty, let t = await blobs(at: tip, config: h, git: git) else { return [] }
        guard let mb = await git(["merge-base", "HEAD", tip])?.trimmingCharacters(in: .whitespacesAndNewlines), !mb.isEmpty,
              let m = await blobs(at: mb, config: h, git: git) else { return [t] }
        return [t, m]
    }

    /// hc13: the warning for files the owner changed in the base (never "restore": the base already has them).
    static func baseMovedMessage(_ files: [String]) -> String? {
        guard !files.isEmpty else { return nil }
        let names = files.prefix(10).map { HarnessHook.clean($0, 200) }.joined(separator: ", ")
        return "aviso: a base mudou (" + names + (files.count > 10 ? " e mais \(files.count - 10)" : "")
            + " igual ao da base atual do cercado, não ao da linha de base da harness); peça `harness.adopt` ao dono"
    }

    /// hc14: a symlink's entry is `l:` and the blob id of its target (git keeps a link as a blob of its target, mode 120000),
    /// so a committed link is compared by type and target, never by `lstat` of what it points to.
    static let linkPrefix = "l:"

    /// hc14: `l:` and git's blob id of the link's target (SHA-256 when the base's id is 64 long), nil when unreadable.
    static func linkBlob(_ path: String, like base: String?) -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let n = readlink(path, &buf, buf.count - 1)
        guard n >= 0 else { return nil }
        let target = Data(buf[0..<n].map { UInt8(bitPattern: $0) })
        let object = Data("blob \(target.count)\0".utf8) + target
        let hex: String = base.map { $0.count - linkPrefix.count == 64 } == true
            ? SHA256.hash(data: object).map { String(format: "%02x", $0) }.joined()
            : Insecure.SHA1.hash(data: object).map { String(format: "%02x", $0) }.joined()
        return linkPrefix + hex
    }

    /// hc10: a regular file (not followed through a link) the daemon can read.
    static func plainFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG && access(path, R_OK) == 0
    }

    /// "arquivo protegido alterado: <arquivo>, …" (at most 10 names), or nil for none.
    static func message(_ files: [String]) -> String? {
        guard !files.isEmpty else { return nil }
        let names = files.prefix(10).map { HarnessHook.clean($0, 200) }.joined(separator: ", ")
        return changedPrefix + names + (files.count > 10 ? " (e mais \(files.count - 10))" : "")
            + " (difere da base da harness; restaure-o com `git checkout <base> -- <arquivo>` ou peça ao dono)"
    }
}

extension CommandRouter {
    /// hc4: the protected files `t` changed against its paddock's harness base. Nothing (and no read) without `protect`
    /// or while a loop runs the terminal (the loop has its own gate).
    /// hc13: against the pin's blobs (read once from its commit when the pin has none; then only `harness.adopt` moves
    /// them); a file equal to the tip of the paddock's base branch is `baseMoved` (a warning).
    /// hc15: a pasture (empty `baseBranch`) takes its `@{upstream}` as the tip; the merge-base with the tip also counts.
    /// Limit (sandbox): the agent that moves its base branch's ref moves the tip; the harness does not watch refs.
    func harnessProtectChanged(_ t: TerminalRecord, root: URL, loaded: HarnessHook.Loaded, loopRunning: Bool) async -> HarnessProtect.Outcome {
        guard !loopRunning, let h = loaded.config?.harness, !h.protect.isEmpty else { return .init() }
        let f = HarnessPin.file(HarnessPin.key(t, root: root), daemonRoot: config.paths.root)
        guard var pin = HarnessPin.load(f) else { return .init() }
        let git = HarnessProtect.git(in: root)
        if pin.blobs == nil {   // a pin from before hc13 (or adopted with no protect): its commit's, once
            guard let b = await HarnessProtect.blobs(at: pin.head, config: h, git: git) else { return .init() }
            pin.blobs = b
            HarnessPin.save(pin, to: f)
        }
        let base = ws.paddocks.first(where: { $0.id == t.paddockId })?.baseBranch ?? ""
        let accepted = await HarnessProtect.accepted(baseBranch: base, config: h, git: git)
        return await HarnessProtect.outcome(baseline: pin.blobs ?? [:], accepted: accepted, config: h, root: root, git: git)
    }
}
