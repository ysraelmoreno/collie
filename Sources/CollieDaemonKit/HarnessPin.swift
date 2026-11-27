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
    }

    static let looser = "aviso: a harness do HEAD é mais frouxa que a em vigor; ignorada"

    /// The paddock's id; a terminal outside any paddock: its project root (hashed, a file name).
    static func key(_ t: TerminalRecord, root: URL) -> String {
        t.paddockId?.uuidString ?? SHA256.hash(data: Data(SignedAppCheck.realPath(root).utf8)).map { String(format: "%02x", $0) }.joined()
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

    /// Pure: what applies given HEAD's read (`loaded`, its commit `sha` and the file's bytes `data`) and the paddock's
    /// `pin`. Returns the commit the applied config came from and the new base to save (nil: unchanged).
    static func effective(_ loaded: HarnessHook.Loaded, sha: String?, data: Data?, pin: Pin?) -> (loaded: HarnessHook.Loaded, sha: String?, save: Pin?) {
        let read: Pin? = if case .file(let c?) = loaded, c.harness != nil, let sha, let data { Pin(head: sha, data: data) } else { nil }
        guard let pin, let base = config(pin) else { return (loaded, sha, read) }   // no base yet: the first harness read is it
        if let read, let c = loaded.config, c.isAtLeastAsStrict(as: base) { return (loaded, sha, read.data == pin.data ? nil : read) }
        return (.pinned(base, warning: looser), pin.head, nil)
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

    /// hb1: the harness `t`'s paddock applies (the hooks, `harness explain`, `work config`): its base, or HEAD's read when
    /// at least as strict (which then becomes the base). Every terminal of the paddock (a summoned worker too) shares it.
    func harnessLoaded(_ t: TerminalRecord, root: URL) async -> (loaded: HarnessHook.Loaded, sha: String?) {
        let head = await Self.harnessHead(root: root)
        let f = HarnessPin.file(HarnessPin.key(t, root: root), daemonRoot: config.paths.root)
        let e = HarnessPin.effective(head.loaded, sha: head.sha, data: head.data, pin: HarnessPin.load(f))
        if let p = e.save { HarnessPin.save(p, to: f) }
        return (e.loaded, e.sha)
    }

    /// hb1 `harness.adopt` (the app alone): the paddock's base becomes HEAD's harness now, looser or not. HEAD without
    /// a harness clears the base (the next harness read becomes it); an unreadable one changes nothing.
    func harnessAdopt(_ r: Request) async throws(ProtocolError) -> JSONValue {
        let root: URL, key: String
        if let id = str(r, "paddock") {
            guard let p = ws.paddocks.first(where: { $0.id.uuidString == id }) else { throw ProtocolError(code: .notFound, message: "cercado \(id) não existe") }
            root = ProjectRoot.resolve(cwd: p.path, paddock: p); key = p.id.uuidString
        } else if let id = str(r, "terminal"), let t = ws.terminals.first(where: { $0.id.uuidString == id }) {
            root = (try? await projectRoot(of: t)) ?? ProjectRoot.resolve(cwd: t.cwd, paddock: nil); key = HarnessPin.key(t, root: root)
        } else { throw ProtocolError(code: .invalidArgs, message: "harness.adopt pede paddock ou terminal") }
        let head = await Self.harnessHead(root: root)
        let f = HarnessPin.file(key, daemonRoot: config.paths.root)
        let out: String
        switch head.loaded {
        case .unreadable(let why):
            throw ProtocolError(code: .invalidArgs, message: "a harness do HEAD não pôde ser lida (\(HarnessHook.clean(why, 300))); a linha de base não mudou")
        case .file(let c?) where c.harness != nil:
            guard let sha = head.sha, let data = head.data else { throw ProtocolError(code: .internal, message: "HEAD sem conteúdo") }
            HarnessPin.save(HarnessPin.Pin(head: sha, data: data), to: f)
            out = "linha de base da harness: a de \(sha.prefix(7))"
        default:
            try? FileManager.default.removeItem(at: f)
            out = "HEAD sem harness: a linha de base foi apagada; a próxima harness lida vira a base"
        }
        return .object(["output": .string(out)])
    }
}
