import Foundation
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
        // `ls-tree` from the root: the paths under it, relative to it (like `protect`)
        guard let tree = await git(["ls-tree", "-r", "-z", base]) else { return [] }
        var inBase: [String: String] = [:]   // path → blob
        for entry in tree.split(separator: "\0") {
            guard let tab = entry.firstIndex(of: "\t") else { continue }
            let meta = entry[..<tab].split(separator: " "), path = String(entry[entry.index(after: tab)...])
            guard meta.count == 3, meta[1] == "blob", HarnessMatcher.userProtect(path, h) != nil else { continue }
            inBase[path] = String(meta[2])
        }
        var out = Set<String>()
        let fm = FileManager.default
        let present = inBase.keys.sorted().filter { p in
            var dir: ObjCBool = false
            let there = fm.fileExists(atPath: root.appendingPathComponent(p).path, isDirectory: &dir) && !dir.boolValue
            if !there { out.insert(p) }   // removed
            return there
        }
        if !present.isEmpty {
            // ponytail: a symlink in the tree is hashed by its target's content, so it reads as changed (over-accuses)
            guard let hashes = await git(["hash-object", "--"] + present) else { return [] }
            for (p, h) in zip(present, hashes.split(separator: "\n")) where inBase[p] != String(h) { out.insert(p) }
        }
        // new files the base does not have (tracked or not ignored)
        if let listed = await git(["ls-files", "-z", "-co", "--exclude-standard"]) {
            for p in listed.split(separator: "\0").map(String.init) where inBase[p] == nil && HarnessMatcher.userProtect(p, h) != nil {
                if fm.fileExists(atPath: root.appendingPathComponent(p).path) { out.insert(p) }
            }
        }
        return out.sorted()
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
    func harnessProtectChanged(_ t: TerminalRecord, root: URL, loaded: HarnessHook.Loaded, loopRunning: Bool) async -> [String] {
        guard !loopRunning, let h = loaded.config?.harness, !h.protect.isEmpty,
              let base = HarnessPin.load(HarnessPin.file(HarnessPin.key(t, root: root), daemonRoot: config.paths.root))?.head
        else { return [] }
        return await HarnessProtect.changed(base: base, config: h, root: root)
    }
}
