import Foundation
import CryptoKit
import CollieCore
import CollieProtocol

/// hb1 (docs/superpowers/specs/harness2/hb1.md, B1 of rev-h): the agent moves HEAD, so "whatever HEAD says now" is not
/// the rule. Each paddock keeps a base, outside the worktree (`<daemon root>/harness-pins/<paddock>.json`): the first
/// readable harness seen there and the commit it came from. A HEAD read at least as strict (`isAtLeastAsStrict`) replaces
/// it by itself; a looser one (rule gone, mode lowered, no harness, no file, unreadable, no commit) does not count: the
/// base applies, with `looser`. Only the owner loosens it, by `harness.adopt` (the app's admin channel).
enum HarnessPin {
    struct Pin: Codable, Equatable {
        /// The commit the base was read from.
        var head: String
        /// `collie-work.json` as committed there (the bytes: the commit may later be gone).
        var data: Data
        /// hc9: the creator's paddock this base was inherited from (said in the warning); nil: read here or adopted.
        var from: String? = nil
        /// hc13: path → blob id of the protected files when the base was set (`harness.adopt`, or the first `protect`
        /// read): what `protect` compares with. A stricter HEAD that moves `head` keeps them; only `harness.adopt` moves them.
        var blobs: [String: String]? = nil
    }

    /// hc7 m5: `harness.adopt` of a commit with no harness.
    static let noHarness = "o commit não tem harness; use `--clear` para apagar o pin"

    static let looser = "aviso: a harness do HEAD é mais frouxa que a em vigor; ignorada (só o dono troca a base: harness.adopt)"

    /// hc1: the repository's base (`repo-<hash of the canonical git common dir>.json`, same folder, same rules): a new
    /// paddock's first base comes from it, never from the branch its creator is on. nil: not a git repository.
    static func repoFile(root: URL, daemonRoot: URL) async -> URL? {
        guard let r = try? await GitRunner.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: root, timeout: .seconds(10)),
              r.status == 0 else { return nil }
        let common = SignedAppCheck.realPath(URL(fileURLWithPath: r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)))
        return file("repo-" + SHA256.hash(data: Data(common.utf8)).map { String(format: "%02x", $0) }.joined(), daemonRoot: daemonRoot)
    }

    /// hc1: a paddock with no base of its own takes the repository's (written to its file: later adopts of the repository
    /// do not move it). Returns the paddock's base. ponytail: the repository's base is written only when it has none yet
    /// (the first harness read anywhere in it) and by `harness.adopt`; a stricter read stays the paddock's.
    static func seeded(_ f: URL, repo: URL?) -> Pin? {
        if let own = load(f) { return own }
        guard let repo, let p = load(repo) else { return nil }
        save(p, to: f)
        return p
    }

    /// w3-6: the bay's id (its own base, copied from the paddock's at `bay new`); else the paddock's id; a terminal
    /// outside any paddock: its project root (hashed, a file name).
    static func key(_ t: TerminalRecord, root: URL) -> String {
        t.bayId?.uuidString ?? t.paddockId?.uuidString ?? SHA256.hash(data: Data(SignedAppCheck.realPath(root).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func file(_ key: String, daemonRoot: URL) -> URL {
        daemonRoot.appendingPathComponent("harness-pins").appendingPathComponent("\(key).json")
    }

    /// ponytail: a missing or corrupt file is no base (the daemon's own folder, out of the agent's sandbox)
    static func load(_ f: URL) -> Pin? { (try? Data(contentsOf: f)).flatMap { try? JSONDecoder().decode(Pin.self, from: $0) } }

    static func save(_ p: Pin, to f: URL) {
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(p).write(to: f, options: .atomic)
    }

    /// The base's config, when it has a harness.
    static func config(_ p: Pin) -> ProjectWorkConfig? {
        guard case .success(let ok) = ProjectWorkConfig.parse(p.data), ok.config.harness != nil else { return nil }
        return ok.config
    }

    /// ha-2 (docs/superpowers/specs/harness-adopt/ha-2.md): what applies is HEAD's read, always; the pin is no longer
    /// consulted (a looser HEAD applies at once) and nothing is saved. ponytail: the signature stays until ha-3 deletes the pins.
    static func effective(_ loaded: HarnessHook.Loaded, sha: String?, data: Data?, pin: Pin?) -> (loaded: HarnessHook.Loaded, sha: String?, save: Pin?) {
        (loaded, sha, nil)
    }
}

extension CommandRouter {
    /// HEAD's `collie-work.json` (the committed one): its read, the commit and the file's bytes. No repository or no
    /// HEAD is no file.
    static func harnessHead(root: URL) async -> (loaded: HarnessHook.Loaded, sha: String?, data: Data?) {
        guard let h = try? await GitRunner.run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: root, timeout: .seconds(10)),
              h.status == 0 else { return (.file(nil), nil, nil) }
        let sha = h.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let file = await WorkConfigFile.read(base: sha, dir: root)
        let data: Data? = if case .loaded(let d) = file { d } else { nil }
        switch WorkConfigFile.parsed(file) {
        case .success(let c): return (.file(c), sha, data)
        case .failure(let e): return (.unreadable(e.message), sha, nil)
        }
    }

    /// ha-2: the harness `t` applies (the hooks, `harness explain`, `work config`): the `collie-work.json` committed at the
    /// HEAD of the terminal's worktree (`root`: the bay's for a bay's terminal, the paddock's otherwise), read at every
    /// check. No pin is read, seeded or written; a HEAD with no harness is no harness.
    func harnessLoaded(_ t: TerminalRecord, root: URL) async -> (loaded: HarnessHook.Loaded, sha: String?) {
        let head = await Self.harnessHead(root: root)
        return (head.loaded, head.sha)
    }

    /// w3-6: `bay drop` (and an `bay new` undone): the bay's base goes with it.
    func dropBayPin(_ a: Bay) {
        try? FileManager.default.removeItem(at: HarnessPin.file(a.id.uuidString, daemonRoot: config.paths.root))
    }

    /// hb1 `harness.adopt` (the app alone): the paddock's base becomes HEAD's harness now, looser or not, and so does the
    /// repository's (hc1). hc1: HEAD without a harness never clears a base (refused, hc7: pointing at `clear`, which deletes
    /// both); with no base anywhere, nothing to do.
    /// An unreadable one changes nothing.
    func harnessAdopt(_ r: Request) async throws(ProtocolError) -> JSONValue {
        let root: URL, key: String, bay: Bool
        if let id = str(r, "bay") {   // w3-6: the bay's base alone
            guard let a = ws.bays.first(where: { $0.id.uuidString == id }) else { throw ProtocolError(code: .notFound, message: "baia \(id) não existe") }
            root = URL(fileURLWithPath: a.path); key = a.id.uuidString; bay = true
        } else if let id = str(r, "paddock") {
            guard let p = ws.paddocks.first(where: { $0.id.uuidString == id }) else { throw ProtocolError(code: .notFound, message: "cercado \(id) não existe") }
            root = ProjectRoot.resolve(cwd: p.path, paddock: p); key = p.id.uuidString; bay = false
        } else if let id = str(r, "terminal"), let t = ws.terminals.first(where: { $0.id.uuidString == id }) {
            root = (try? await projectRoot(of: t)) ?? ProjectRoot.resolve(cwd: t.cwd, paddock: nil); key = HarnessPin.key(t, root: root)
            bay = t.bayId != nil
        } else { throw ProtocolError(code: .invalidArgs, message: "harness.adopt pede paddock ou terminal") }
        let f = HarnessPin.file(key, daemonRoot: config.paths.root)
        // w3-6: a bay's adopt (or clear) never touches the repository's base; a cleared bay reseeds from its paddock
        let repo = bay ? nil : await HarnessPin.repoFile(root: root, daemonRoot: config.paths.root)
        if flag(r, "clear") {   // hc7 m5: the explicit way to drop a base; the repository's too, or the next read reseeds it
            for g in [f, repo].compactMap({ $0 }) { try? FileManager.default.removeItem(at: g) }
            return .object(["output": .string("linha de base da harness apagada; a próxima leitura fixa a do HEAD")])
        }
        let head = await Self.harnessHead(root: root)
        let out: String
        switch head.loaded {
        case .unreadable(let why):
            throw ProtocolError(code: .invalidArgs, message: "a harness do HEAD não pôde ser lida (\(HarnessHook.clean(why, 300))); a linha de base não mudou")
        case .file(let c?) where c.harness != nil:
            guard let sha = head.sha, let data = head.data else { throw ProtocolError(code: .internal, message: "HEAD sem conteúdo") }
            // hc13: the protected files' blobs move here only (none without a `protect`: read at the first check)
            let blobs = c.harness?.protect.isEmpty == false ? await HarnessProtect.blobs(at: sha, config: c.harness!, git: HarnessProtect.git(in: root)) : nil
            for g in [f, repo].compactMap({ $0 }) { HarnessPin.save(HarnessPin.Pin(head: sha, data: data, blobs: blobs), to: g) }
            out = "linha de base da harness: a de \(sha.prefix(7))"
        default:
            if HarnessPin.load(f) != nil || repo.flatMap(HarnessPin.load) != nil {
                throw ProtocolError(code: .invalidArgs, message: "harness.adopt: \(HarnessPin.noHarness)")
            }
            out = "HEAD sem harness: não há linha de base"
        }
        return .object(["output": .string(out)])
    }
}
