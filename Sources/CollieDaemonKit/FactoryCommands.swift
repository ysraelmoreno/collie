import Foundation
import CollieCore
import CollieProtocol

/// U3: what `factory doctor` reads of a project. Files only, under `WorkConfigFile`'s rules (regular file, never through a
/// symlink, bounded, no `..`, inside the root once resolved); nothing is ever run.
enum FactoryDoctorReader {
    static let maxScripts = 20, maxScriptBytes = 64 * 1024, maxDepth = 4, maxPaths = 5000
    static let skippedDirs: Set<String> = [".git", ".build", "node_modules", ".collie", "DerivedData", ".swiftpm", "Pods"]

    /// The snapshot, or why `collie-work.json` is not used (the same refusals as `work.config`).
    static func snapshot(root: URL) -> Result<FactoryDoctor.Snapshot, ProtocolError> {
        let config: ProjectWorkConfig?
        switch WorkConfigFile.config(root: root) {
        case .failure(let e): return .failure(e)
        case .success(let c): config = c
        }
        let paths = Array(Set(listPaths(root) + personaPaths(root))).sorted()
        var s = FactoryDoctor.Snapshot(config: config, paths: paths, gitignore: text(root, ".gitignore") ?? "")
        let cmds = [config?.gate, config?.precheck, config?.smoke].compactMap { $0 } + (config?.areas.keys.sorted().compactMap { config?.areas[$0] } ?? [])
        var wanted = cmds.flatMap(FactoryDoctor.citedPaths).filter { !FactoryDoctor.outsideRepo($0) }
        wanted += paths.filter { ($0.split(separator: "/").last ?? "").hasPrefix("check-") && $0.hasSuffix(".sh") }
        var seen: Set<String> = []
        for p in wanted where seen.insert(p).inserted && s.scripts.count < maxScripts {
            if let t = text(root, p) { s.scripts[p] = t }
        }
        for p in paths where isCI(p) && s.ci.count < maxScripts {
            if let t = text(root, p) { s.ci[p] = t }
        }
        // U4: escaped baits lower their layer. A link or a big file is refused; an invalid file only marks the layers it hides
        // (minor nit: it no longer takes the whole report down)
        switch data(root, FactoryBait.resultsPath) {
        case .failure(let e): return .failure(e)
        case .success(nil): break
        case .success(let d?):
            switch BaitResults.parse(d) {
            case .success(let r): s.baits = r.doctorInput
            case .failure(let e):
                let m = "\(FactoryBait.resultsPath): \(e.message)"
                // N4 (round 2): the runs that parse alone still count their escapes; the layers of the invalid ones lose 1 by error
                s.baits = FactoryDoctor.BaitResults(escapedBaits: BaitResults.validRuns(d).escaped(),
                                                    errors: Dictionary(uniqueKeysWithValues: BaitResults.failingLayers(d).map { ($0.rawValue, m) }))
            }
        }
        // i2: the scenarios' results, under the same rules; an invalid file only lowers the `verification` layer
        switch data(root, FactoryVerification.resultsPath) {
        case .failure(let e): s.verificationError = e.message
        case .success(nil): break
        case .success(let d?):
            switch FactoryVerification.parse(d) {
            case .success(let r): s.verification = r
            case .failure(let e): s.verificationError = "\(FactoryVerification.resultsPath): \(e.message)"
            }
        }
        return .success(s)
    }

    /// A2: why `root` cannot be marked cercado fábrica, in one line (the layer and the next action); nil: it can. The
    /// doctor's core, read only: an invalid `collie-work.json`, or `static` or `judge` below 1, refuses.
    static func factoryRefusal(root: URL) -> String? { refusal(snapshot(root: root)) }

    /// C3a: `factoryRefusal` over the paddock's HEAD commit (`headSnapshot`), what the auto-land engine decides by.
    static func headRefusal(dir: URL) async -> String? { refusal(await headSnapshot(dir: dir)) }

    static var treeNotHead: String { tr("a árvore do cercado difere do commit HEAD nos arquivos que o doctor lê (o motor lê o HEAD); próxima ação: commite ou descarte a mudança",
        "the paddock's tree differs from the HEAD commit in the files the doctor reads (the engine reads HEAD); next action: commit or discard the change") }

    /// C3a: the doctor's snapshot of `dir`'s HEAD commit, never of the tree an agent edits: HEAD is exported (`git
    /// archive`) into a folder of its own and read there. Refused when the tree's profile is not HEAD's (`factoryDirty`)
    /// or when what the doctor reads in the tree (the profile, the scripts, the CI files, `.gitignore`, the baits'
    /// results) differs from HEAD's. The listing alone may differ: the tree's ignored files (`.claude/`, builds) are no
    /// part of HEAD, and HEAD's listing is the one scored.
    /// ponytail: the whole HEAD is exported on each read (a land, a chain step); a big repository wants `ls-tree` + `cat-file` of only those files
    static func headSnapshot(dir: URL) async -> Result<FactoryDoctor.Snapshot, ProtocolError> {
        // C2: a folder with no `.git` (a folder paddock, a subfolder) has no HEAD of its own: say so, not git's own error
        // (or a parent repository's HEAD read in its place)
        if !hasGit(dir) { return .failure(ProtocolError(code: .invalidArgs, message: noGitHead(dir))) }
        if let why = await CommandRouter.factoryDirty(dir) { return .failure(ProtocolError(code: .invalidArgs, message: why)) }
        let tmp = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory)).appendingPathComponent("collie-doctor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let tree = tmp.appendingPathComponent("head"), tar = tmp.appendingPathComponent("head.tar")
        do throws(ProtocolError) {
            do { try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true) }
            catch { throw ProtocolError(code: .internal, message: "\(error)") }
            let a = try await GitRunner.run(["archive", "--format=tar", "-o", tar.path, "HEAD"], in: dir, timeout: .seconds(120))
            guard a.status == 0 else { throw ProtocolError(code: .internal, message: tr("git archive HEAD falhou: \(a.stderr.prefix(200))", "git archive HEAD failed: \(a.stderr.prefix(200))")) }
            let x = try await GitRunner.run(["-xf", tar.path, "-C", tree.path], in: tmp, timeout: .seconds(120), executable: URL(fileURLWithPath: "/usr/bin/tar"))
            guard x.status == 0 else { throw ProtocolError(code: .internal, message: tr("o HEAD não pôde ser extraído: \(x.stderr.prefix(200))",
        "HEAD could not be extracted: \(x.stderr.prefix(200))")) }
        } catch { return .failure(ProtocolError(code: error.code, message: tr("o doctor não leu o commit HEAD (\(error.message))",
        "the doctor did not read the HEAD commit (\(error.message))"))) }
        let head = snapshot(root: tree)
        guard case .success(let h) = head else { return head }
        guard case .success(var t) = snapshot(root: dir) else { return .failure(ProtocolError(code: .invalidArgs, message: treeNotHead)) }
        t.paths = h.paths
        return t == h ? head : .failure(ProtocolError(code: .invalidArgs, message: treeNotHead))
    }

    /// C2: `dir` holds a `.git` entry of its own (a folder, or a worktree's file), by lstat.
    static func hasGit(_ dir: URL) -> Bool {
        var st = stat()
        return lstat(dir.appendingPathComponent(".git").path, &st) == 0
    }

    static func noGitHead(_ dir: URL) -> String {
        tr("\(dir.path) não é um repositório git (sem .git): o doctor do laço lê o commit HEAD, e aqui não há; use um cercado de worktree git",
        "\(dir.path) is not a git repository (no .git): the loop's doctor reads the HEAD commit, and there is none here; use a git worktree paddock")
    }

    /// C2: `factory doctor`'s line over a root with no `.git` (a folder paddock, or a folder outside any repository).
    static func noGitLine(_ root: URL, folder: Bool) -> String {
        tr("aviso: \(root.path) não tem .git (\(folder ? "cercado de pasta" : "pasta fora de um repositório git")): o doctor lê só os "
            + "arquivos desta pasta; o laço (work run) e o auto-land exigem um cercado de worktree git",
           "warning: \(root.path) has no .git (\(folder ? "folder paddock" : "folder outside a git repository")): the doctor reads only the "
            + "files in this folder; the loop (work run) and auto-land require a git worktree paddock")
    }

    private static func refusal(_ snapshot: Result<FactoryDoctor.Snapshot, ProtocolError>) -> String? {
        let snap: FactoryDoctor.Snapshot
        switch snapshot {
        case .failure(let e):
            return RerailText.clean(tr("perfil inválido (\(e.message)); próxima ação: corrija collie-work.json (collie work config mostra o erro)",
        "invalid profile (\(e.message)); next action: fix collie-work.json (collie work config shows the error)"), max: 400)
        case .success(let s): snap = s
        }
        guard let low = FactoryDoctor.score(snap).layers.first(where: { ($0.layer == .static || $0.layer == .judge) && $0.score < 1 }) else { return nil }
        let why = low.evidence.first.map { " (\($0))" } ?? ""
        let next = low.nextAction.first ?? tr("rode collie factory doctor", "run collie factory doctor")
        return RerailText.clean(tr("camada \(low.layer.rawValue) \(low.score)/3\(why); próxima ação: \(next)", "layer \(low.layer.rawValue) \(low.score)/3\(why); next action: \(next)"), max: 400)   // repository text
    }

    /// A2: `factory doctor`'s lines on the mark: "cercado fábrica: sim/não" and, when the profile asks for
    /// `land = factory-paddock` where there is no mark (or no paddock recognized), a warning; never an error.
    static func factoryPaddockLines(_ paddock: Paddock?, land: FactoryProfile.Land?) -> [String] {
        var out = [tr("cercado fábrica: \(paddock?.factory == true ? "sim" : "não")\(paddock == nil ? " (cercado não reconhecido)" : "")", "factory paddock: \(paddock?.factory == true ? "yes" : "no")\(paddock == nil ? " (paddock not recognized)" : "")")]
        if land == .factoryPaddock, paddock?.factory != true {
            out.append(paddock == nil
                ? tr("aviso: guardrails.land = factory-paddock, mas o cercado não foi reconhecido; o laço segue como 'manual'",
        "warning: guardrails.land = factory-paddock, but the paddock was not recognized; the loop stays 'manual'")
                : tr("aviso: guardrails.land = factory-paddock, mas o cercado '\(paddock!.name)' não tem a marca; o dono liga com `collie paddock factory \(paddock!.name) on`",
        "warning: guardrails.land = factory-paddock, but the paddock '\(paddock!.name)' has no mark; the owner turns it on with `collie paddock factory \(paddock!.name) on`"))
        }
        return out
    }

    static let maxBaitBytes = 1 << 20

    /// U4: `rel` as a regular file inside the root (no link, no `..`, at most 1 MB); nil when absent.
    static func data(_ root: URL, _ rel: String) -> Result<Data?, ProtocolError> {
        let path = root.appendingPathComponent(rel).path
        guard !FactoryDoctor.outsideRepo(rel), ProjectRoot.contains(path, root: root) else { return .failure(ProtocolError(code: .invalidArgs, message: "\(rel) fora do projeto")) }
        switch WorkConfigFile.regular(path, name: rel, max: maxBaitBytes, tooLarge: { "\(rel) passa de \($0) bytes" }) {
        case .absent: return .success(nil)
        case .loaded(let d): return .success(d)
        case .refused(let m): return .failure(ProtocolError(code: .invalidArgs, message: m))
        }
    }

    /// U4: `.collie/factory/bait-results.json`, strict; nil when absent.
    static func baitResults(root: URL) -> Result<BaitResults?, ProtocolError> {
        let rel = FactoryBait.resultsPath
        switch data(root, rel) {
        case .failure(let e): return .failure(e)
        case .success(nil): return .success(nil)
        case .success(let d?):
            switch BaitResults.parse(d) {
            case .failure(let e): return .failure(ProtocolError(code: .invalidArgs, message: "\(rel): \(e.message)"))
            case .success(let r): return .success(r)
            }
        }
    }

    static func isCI(_ p: String) -> Bool {
        p == "Makefile" || (p.hasPrefix(".github/workflows/") && p.split(separator: "/").count == 3 && (p.hasSuffix(".yml") || p.hasSuffix(".yaml")))
    }

    /// `rel`'s text, cut at 64 KB; nil when it is not a regular file inside the root (a link, a folder, `..`, absent).
    static func text(_ root: URL, _ rel: String) -> String? {
        guard !rel.isEmpty, !FactoryDoctor.outsideRepo(rel) else { return nil }
        let path = root.appendingPathComponent(rel).path
        // a symlinked folder on the way would lead out of the project: the resolved path must stay under the root
        guard ProjectRoot.contains(path, root: root) else { return nil }
        guard case .loaded(let d) = WorkConfigFile.regular(path, name: rel, max: maxScriptBytes, tooLarge: nil) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    /// Repository-relative paths up to `maxDepth`, sorted; symlinks are listed but never followed, build folders skipped.
    static func listPaths(_ root: URL) -> [String] {
        guard let e = FileManager.default.enumerator(atPath: root.path) else { return [] }   // relative paths; links not followed
        var out: [String] = []
        while let rel = e.nextObject() as? String, out.count < maxPaths {
            let name = (rel as NSString).lastPathComponent
            if skippedDirs.contains(name) { e.skipDescendants(); continue }
            if e.level >= maxDepth { e.skipDescendants() }
            out.append(rel)
        }
        return out.sorted()
    }

    /// C2: the persona folders the review layer looks for, read directly (never through the walk, which stops at
    /// `maxPaths`): `docs/fabrica/personas/` and `personas/`, their own entries only, links listed but never followed.
    static let personaDirs = ["docs/fabrica/personas", "personas"]
    static func personaPaths(_ root: URL) -> [String] {
        var out: [String] = []
        for d in personaDirs {
            let dir = root.appendingPathComponent(d)
            var st = stat()
            // the folder itself (and every folder on the way) must not be a link: one would lead out of the project
            guard lstat(dir.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, ProjectRoot.contains(dir.path, root: root),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { continue }
            out += names.prefix(maxScripts * 10).map { "\(d)/\($0)" }
        }
        return out.sorted()
    }
}

extension CommandRouter {
    /// `factory.doctor`: the terminal's project's factory, layer by layer (read only; nothing run). `passed` false when
    /// some layer is below `min` (default 1): the CLI exits 1, like any other failed check.
    func factoryDoctor(_ t: TerminalRecord, min: Int) throws(ProtocolError) -> JSONValue {
        let root = ProjectRoot.resolve(cwd: t.cwd, paddock: ws.paddocks.first { $0.id == t.paddockId })
        let snap: FactoryDoctor.Snapshot
        switch FactoryDoctorReader.snapshot(root: root) {
        case .failure(let e): throw e
        case .success(let s): snap = s
        }
        var r = FactoryDoctor.score(snap)
        for i in r.layers.indices {   // repository text: one line each, nothing hidden
            r.layers[i].evidence = r.layers[i].evidence.map { RerailText.clean($0, max: 300) }
            r.layers[i].nextAction = r.layers[i].nextAction.map { RerailText.clean($0, max: 300) }
        }
        let report = (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(r))) ?? .null
        let paddock = ws.paddocks.first { $0.id == t.paddockId }
        // C2: a root with no `.git` is no error: the doctor reads its files and says, in one clear line, what that means
        let git = FactoryDoctorReader.hasGit(root) ? [] : [RerailText.clean(FactoryDoctorReader.noGitLine(root, folder: paddock?.isFolder == true), max: 400)]
        // i3: how many baits ran (an invalid file: the runs that parse alone, as the score already does); no score changes
        let ran: BaitResults
        switch FactoryDoctorReader.baitResults(root: root) {
        case .success(let x): ran = x ?? BaitResults()
        case .failure: ran = (try? FactoryDoctorReader.data(root, FactoryBait.resultsPath).get()).flatMap { $0 }.map(BaitResults.validRuns) ?? BaitResults()
        }
        let baits = FactoryBaitRun.doctorSummary(ran)
        let mark = git + FactoryDoctorReader.factoryPaddockLines(paddock, land: snap.config?.factory?.land) + [baits.line]
        return .object(["output": .string(FactoryDoctor.text(r, min: min) + "\n" + mark.joined(separator: "\n")), "report": report,
                        "passed": .bool(r.passes(min: min)), "min": .number(Double(min)), "factoryPaddock": .bool(paddock?.factory == true),
                        "baits": baits.json])
    }
}

extension CommandRouter {
    /// `factory.bait.list` / `factory.bait.report` (U4): the project's catalog and its results file, read only; nothing run.
    func factoryBait(_ t: TerminalRecord, report: Bool) throws(ProtocolError) -> JSONValue {
        let root = ProjectRoot.resolve(cwd: t.cwd, paddock: ws.paddocks.first { $0.id == t.paddockId })
        func lines(_ x: String) -> String { x.split(separator: "\n").map { RerailText.clean(String($0), max: 400) + "\n" }.joined() }   // repository text
        func value<T: Encodable>(_ v: T) -> JSONValue { (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(v))) ?? .null }
        if report {
            let r: BaitResults
            switch FactoryDoctorReader.baitResults(root: root) {
            case .failure(let e): throw e
            case .success(let x): r = x ?? BaitResults()
            }
            let rep: [String: JSONValue] = ["byLayer": value(r.captureRateByLayer()), "byPersona": value(r.captureRateByPersona()),
                                            "escaped": value(r.runs.filter { !$0.caught }), "costSeconds": .number(Double(r.totalCost)),
                                            "runs": .number(Double(r.runs.count))]
            return .object(["output": .string(lines(r.report())), "report": .object(rep)])
        }
        let rel = FactoryBait.catalogPath
        let d: Data
        switch FactoryDoctorReader.data(root, rel) {
        case .failure(let e): throw e
        case .success(nil): throw ProtocolError(code: .notFound, message: tr("sem catálogo de iscas: \(rel) não existe no projeto",
        "no lure catalog: \(rel) does not exist in the project"))
        case .success(let x?): d = x
        }
        switch FactoryBait.parseCatalog(d) {
        case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "\(rel): \(e.message)")
        case .success(let c): return .object(["output": .string(lines(FactoryBait.text(c))), "catalog": value(c)])
        }
    }
}

/// U5: `collie factory ratchet <check|update|raise> <name>`: the profile's ratchet measured once and compared with its baseline
/// file, read confined to the project (no `..`, not absolute, never through a symlink). F6a: the daemon never writes it: for
/// `update`/`raise` it hands `root`, `rel` and `newBaseline` to the CLI, which writes in the agent's process (`BaselineWriter`), so
/// the agent's own sandbox decides (rounds 1 to 3 kept finding places the daemon wrote that the sandbox would deny).
enum FactoryRatchet {
    enum Action: String, Sendable { case check, update, raise }
    /// `newBaseline`: the whole file the CLI writes at `path` (nil: nothing to write); the daemon answers `wrote: false`.
    struct Outcome: Sendable, Equatable {
        var output: String, passed: Bool, newBaseline: String? = nil, root: String, rel: String
    }
    static let maxBaselineBytes = 1 << 20, maxLogLines = 100
    static let measureTimeout: Duration = .seconds(600)

    /// The baseline's path checked by `FactoryProfile.confinedPath` alone (the parser's rule, one function, N6): relative, no
    /// `..`, `.`, empty part, `~`/`$` start, `.git`/`*.git`, `.collie` nor `collie-work.json`. Its folder is opened by `openDir`.
    static func target(root: URL, rel: String) throws(ProtocolError) -> URL {
        guard FactoryProfile.confinedPath(rel)
        else { throw ProtocolError(code: .invalidArgs, message: tr("baseline '\(rel)' fora do projeto ou em lugar proibido (.git, .collie, collie-work.json)",
        "baseline '\(rel)' is outside the project or in a forbidden place (.git, .collie, collie-work.json)")) }
        return root.appendingPathComponent(rel)
    }

    /// N1 (round 2): extra defense for the read and the path handed back (the CLI's write is the agent sandbox's call): never
    /// a project root at the home or above it, nor a baseline where the strict profile denies a terminal's write
    /// (`SandboxGrantStore.mayWrite`). B (round 3): `mayWrite` gets the resolved path, compared without case.
    static func place(root: URL, rel: String, home: URL, collie: URL) throws(ProtocolError) {
        let r = URL(fileURLWithPath: SignedAppCheck.realPath(root))
        let h = URL(fileURLWithPath: SignedAppCheck.realPath(home)).pathComponents.map { $0.lowercased() }
        guard !h.starts(with: r.pathComponents.map { $0.lowercased() }) else {
            throw ProtocolError(code: .invalidArgs, message: tr("a raiz do projeto é a pasta pessoal ou fica acima dela: a catraca não usa baseline aí",
        "the project root is the home folder or above it: the ratchet uses no baseline there"))
        }
        let path = SignedAppCheck.realPath(r.appendingPathComponent(rel))
        guard SandboxGrantStore.mayWrite(path, root: r.path, grants: [], home: home, collie: collie, app: nil, closed: []) else {
            throw ProtocolError(code: .invalidArgs, message: tr("baseline '\(rel)' cai num caminho que o sandbox nunca deixa gravar (rc do shell, segredos, launchd, config)",
        "baseline '\(rel)' falls on a path the sandbox never lets be written (shell rc, secrets, launchd, config)"))
        }
    }

    /// The baseline's folder as a fd (`ConfinedDir`, shared with the CLI's writer): no link followed on the way, the root
    /// itself included (A round 3). The caller closes it.
    static func openDir(root: URL, rel: String) throws(ProtocolError) -> Int32 {
        do { return try ConfinedDir.openDir(root: root.path, rel: rel) } catch { throw ProtocolError(code: .invalidArgs, message: error.message) }
    }

    /// The file `name` in `dir`'s text; "" when absent (a first baseline). A link, a folder, a FIFO or a big file is refused.
    static func read(dir: Int32, _ name: String, rel: String) throws(ProtocolError) -> String {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return "" }
            throw ProtocolError(code: .invalidArgs, message: tr("\(rel) não é um arquivo regular", "\(rel) is not a regular file"))
        }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { throw ProtocolError(code: .invalidArgs, message: tr("\(rel) não é um arquivo regular", "\(rel) is not a regular file")) }
        guard st.st_size <= maxBaselineBytes else { throw ProtocolError(code: .invalidArgs, message: "\(rel) passa de \(maxBaselineBytes) bytes") }
        let d: Data
        do { d = try h.read(upToCount: maxBaselineBytes + 1) ?? Data() }   // N5: an I/O error is not an empty baseline
        catch { throw ProtocolError(code: .internal, message: tr("não consegui ler \(rel): \(error.localizedDescription)",
        "could not read \(rel): \(error.localizedDescription)")) }
        guard d.count <= maxBaselineBytes else { throw ProtocolError(code: .invalidArgs, message: "\(rel) passa de \(maxBaselineBytes) bytes") }
        return String(decoding: d, as: UTF8.self)
    }

    /// BLOCKER 1: `measure` is text an agent can write, so with terminal sandboxes on (`sandboxHome`) it runs under the calling
    /// terminal's own profile and sandbox env (HOME the sandbox's), as the loop's check does; no profile (a free terminal, or
    /// its file gone): refused, nothing run. No `sandboxHome` (tests, a daemon without sandbox): unsandboxed, as before.
    /// `run` is `RouterLoopHost.runCheck` (a test passes its own: `sandbox-exec` does not nest inside an agent).
    static func measure(_ command: String, in root: URL, sandboxHome: URL?, terminal: UUID, sandboxed: Bool, collieRoot: URL, shell: String,
                        user: [String: String],
                        run: (String, URL, URL?, [String: String]) async throws(ProtocolError) -> ProcessResult) async throws(ProtocolError) -> ProcessResult {
        guard let home = sandboxHome else { return try await run(command, root, nil, RouterLoopHost.checkEnv(user, sandbox: nil)) }
        let profile = SandboxLaunch.profileFile(terminal, root: collieRoot)
        guard sandboxed, FileManager.default.fileExists(atPath: profile.path) else {
            throw ProtocolError(code: .unavailable, message: tr("o measure só roda no sandbox do terminal, e este terminal não tem perfil de sandbox; nada foi executado",
        "the measure only runs in the terminal's sandbox, and this terminal has no sandbox profile; nothing was run"))
        }
        return try await run(command, root, profile, RouterLoopHost.checkEnv(user, sandbox: (terminal, collieRoot, shell, home)))
    }

    /// The decision on one measurement. `check`: 0 only when equal (improved exits 1 too, like scripts/ci/lint.sh: the lowered
    /// baseline must be committed); `update`: hands over only an improvement; `raise`: hands over with the reason logged.
    /// Nothing is written here (F6a): `newBaseline`, `root` (the resolved root) and `rel` go to the CLI, which checks them again (F7a).
    static func apply(_ action: Action, name: String, root: URL, baselinePath rel: String, measured: String,
                      reason: String?, now: Date, home: URL, collie: URL) throws(ProtocolError) -> Outcome {
        func bad(_ e: Ratchet.Refusal, _ what: String) -> ProtocolError {
            switch e {
            case .badLine(let n, let l): return ProtocolError(code: .invalidArgs, message: tr("\(what), linha \(n): '\(l)' não é '<chave> <n>'",
        "\(what), line \(n): '\(l)' is not '<key> <n>'"))
            case .duplicate(let k): return ProtocolError(code: .invalidArgs, message: "\(what): chave repetida '\(k)'")
            case .badReason: return ProtocolError(code: .invalidArgs, message: tr("--reason: texto de 1 a \(Ratchet.maxReason) caracteres, sem controle", "--reason: text of 1 to \(Ratchet.maxReason) characters, no control characters"))
            }
        }
        let file = try target(root: root, rel: rel).lastPathComponent
        // nit 6 (round 4): the root opened ONCE; `place` checks the path of that fd and the folder is walked from it
        let rootFd: Int32
        do { rootFd = try ConfinedDir.openRoot(SignedAppCheck.realPath(root)) } catch { throw ProtocolError(code: .invalidArgs, message: error.message) }
        defer { close(rootFd) }
        guard let realRoot = ConfinedDir.path(of: rootFd) else { throw ProtocolError(code: .internal, message: tr("não consegui ler o caminho da raiz do projeto",
        "could not read the project root path")) }
        let real = URL(fileURLWithPath: realRoot), path = real.path
        try place(root: real, rel: rel, home: home, collie: collie)
        let dir: Int32
        do { dir = try ConfinedDir.openDir(rootFd, rel: rel) } catch { throw ProtocolError(code: .invalidArgs, message: error.message) }
        defer { close(dir) }
        let old = try read(dir: dir, file, rel: rel)
        let base: Ratchet.Baseline, cur: Ratchet.Baseline
        do { base = try Ratchet.Baseline.parse(old) } catch { throw bad(error, rel) }
        do { cur = try Ratchet.Baseline.parse(measured) } catch { throw bad(error, tr("a medição de '\(name)'", "the measurement of '\(name)'")) }
        // the file's `#` lines (the raise log) stay on top, in order
        // nit 4 (round 4): a `#` line with a control character (the parser skips comments unchecked) is dropped
        let header = old.split(separator: "\n").filter {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") && !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) && $0 != "\t" }
        }.map(String.init)
        // nit: the log keeps its last `maxLogLines` lines, so it never grows past what `read` takes (1 MB)
        func log(_ ls: [String]) -> String { ls.suffix(maxLogLines).map { "\($0)\n" }.joined() }
        func list(_ cs: [Ratchet.Change]) -> String { cs.map { "  \($0.key): \($0.before) -> \($0.after)" }.joined(separator: "\n") }
        let verdict = Ratchet.compare(baseline: base, current: cur)
        // minor 6: a measure that exits 0 with no output would zero the baseline; refused in update, flagged in check
        let empty = cur.counts.isEmpty && !base.counts.isEmpty
        let emptyNote = tr("a medição de '\(name)' veio vazia (0 chaves) e \(rel) não está vazio: o measure pode ter quebrado",
        "the measurement of '\(name)' came back empty (0 keys) and \(rel) is not empty: the measure may have broken")

        switch action {
        case .check:
            switch verdict {
            case .same: return Outcome(output: tr("catraca \(name): igual ao baseline\n",
        "ratchet \(name): same as the baseline\n"), passed: true, root: path, rel: rel)
            case .improved(let cs):
                if empty { return Outcome(output: tr("catraca \(name): \(emptyNote)\n",
        "ratchet \(name): \(emptyNote)\n"), passed: false, root: path, rel: rel) }
                return Outcome(output: tr("catraca \(name): melhorou. Rode `collie factory ratchet update \(name)` e commite \(rel):\n\(list(cs))\n",
        "ratchet \(name): improved. Run `collie factory ratchet update \(name)` and commit \(rel):\n\(list(cs))\n"), passed: false, root: path, rel: rel)
            case .worse(let cs):
                return Outcome(output: tr("catraca \(name): piorou (passou de \(rel)):\n\(list(cs))\n",
        "ratchet \(name): got worse (over \(rel)):\n\(list(cs))\n"), passed: false, root: path, rel: rel)
            }
        case .update:
            guard !empty else { throw ProtocolError(code: .invalidArgs, message: tr("\(emptyNote); nada gravado", "\(emptyNote); nothing written")) }
            guard let low = Ratchet.lowered(baseline: base, current: cur) else {
                guard case .worse(let cs) = verdict else { preconditionFailure() }
                return Outcome(output: tr("catraca \(name): piorou; update só abaixa. Subir: `collie factory ratchet raise \(name) --reason`:\n\(list(cs))\n",
        "ratchet \(name): got worse; update only lowers. To raise: `collie factory ratchet raise \(name) --reason`:\n\(list(cs))\n"), passed: false, root: path, rel: rel)
            }
            guard verdict != .same else { return Outcome(output: tr("catraca \(name): igual ao baseline; nada a gravar\n",
        "ratchet \(name): same as the baseline; nothing to write\n"), passed: true, root: path, rel: rel) }
            return Outcome(output: tr("catraca \(name): baseline abaixado em \(rel)\n",
        "ratchet \(name): baseline lowered in \(rel)\n"), passed: true, newBaseline: log(header) + low.render(), root: path, rel: rel)
        case .raise:
            let up: Ratchet.Raised
            do { up = try Ratchet.raise(baseline: base, to: cur, reason: reason ?? "", date: now) } catch { throw bad(error, "") }
            return Outcome(output: "catraca \(name): baseline gravado em \(rel)\n" + up.log.map { "  \($0)\n" }.joined(), passed: true,
                           newBaseline: log(header + up.log) + up.baseline.render(), root: path, rel: rel)
        }
    }
}

extension CommandRouter {
    /// `factory.ratchet.<action>`: runs the ratchet's `measure` once (bash in the project, bounded and sandboxed like a loop
    /// check: `FactoryRatchet.measure`) and applies `FactoryRatchet.apply`. `passed` false: the CLI exits 1. F6a: writes
    /// nothing; `newBaseline` (or null), `root` and `rel` go back, and the CLI writes them in the agent's process.
    func factoryRatchet(_ t: TerminalRecord, _ action: FactoryRatchet.Action, name: String, reason: String?) async throws(ProtocolError) -> JSONValue {
        // nit E (round 3): the root as the rest of the daemon computes it (the terminal's project root, the sandbox's home)
        let root = URL(fileURLWithPath: t.projectRoot ?? ProjectRoot.resolve(cwd: t.cwd, paddock: ws.paddocks.first { $0.id == t.paddockId }, home: sandboxHomeDir).path)
        let work: ProjectWorkConfig?
        switch WorkConfigFile.config(root: root) {
        case .failure(let e): throw e
        case .success(let c): work = c
        }
        guard let r = work?.factory?.ratchets.first(where: { $0.name == name }) else {
            throw ProtocolError(code: .notFound, message: tr("catraca '\(name)' não está em factory.static.ratchets de collie-work.json",
        "ratchet '\(name)' is not in factory.static.ratchets of collie-work.json"))
        }
        guard let rel = r.baseline else { throw ProtocolError(code: .invalidArgs, message: tr("catraca '\(name)' sem baseline no perfil",
        "ratchet '\(name)' has no baseline in the profile")) }
        if action == .raise {   // refused before anything runs
            do { _ = try Ratchet.raise(baseline: .init(), to: .init(), reason: reason ?? "", date: Date()) }
            catch { throw ProtocolError(code: .invalidArgs, message: tr("--reason: texto de 1 a \(Ratchet.maxReason) caracteres, sem controle", "--reason: text of 1 to \(Ratchet.maxReason) characters, no control characters")) }
        }
        _ = try FactoryRatchet.target(root: root, rel: rel)   // refused before anything runs (N1)
        try FactoryRatchet.place(root: root, rel: rel, home: sandboxHomeDir, collie: config.paths.root)
        let res = try await FactoryRatchet.measure(r.measure, in: root, sandboxHome: config.sandboxHome, terminal: t.id, sandboxed: sandboxed(t),
                                                   collieRoot: config.paths.root, shell: config.shell, user: await loopUserEnv()) {
            (c, d, p, e) async throws(ProtocolError) in try await RouterLoopHost.runCheck(c, in: d, profile: p, env: e, timeout: FactoryRatchet.measureTimeout)
        }
        guard res.status == 0, !res.truncated else {
            throw ProtocolError(code: .invalidArgs, message: tr("measure de '\(name)' falhou (código \(res.status)\(res.truncated ? ", saída cortada" : "")): \(RerailText.clean(String(res.stderr.suffix(300)), max: 300))", "measure of '\(name)' failed (code \(res.status)\(res.truncated ? ", output cut" : "")): \(RerailText.clean(String(res.stderr.suffix(300)), max: 300))"))
        }
        let o = try FactoryRatchet.apply(action, name: name, root: root, baselinePath: rel, measured: res.stdout, reason: reason, now: Date(),
                                        home: sandboxHomeDir, collie: config.paths.root)
        return .object(["output": .string(o.output), "passed": .bool(o.passed), "wrote": .bool(false), "root": .string(o.root), "rel": .string(o.rel),
                        "newBaseline": o.newBaseline.map(JSONValue.string) ?? .null])
    }
}

/// F7a (round 4, major 1): the CLI's half of `collie factory ratchet`, pure enough to test without a process. The daemon's
/// `root` and `rel` are NOT trusted: `rel` passes `FactoryProfile.confinedPath` again, `root` must be the project root this
/// process computes from its own cwd (`ProjectRoot`'s rule), and the writer walks the folder by fd without following links.
/// `update`/`raise` with `--terminal` are refused: this process does not run inside the other terminal's sandbox, so it
/// would write where that sandbox may deny (`check` only reads and stays allowed).
public enum RatchetCLI {
    public static func refusal(_ command: String, _ args: [String: JSONValue]) -> String? {
        if command == "factory.verify", args["terminal"] != nil {
            return tr("factory verify com --terminal recusado: o arquivo de resultados é gravado por este processo, fora do sandbox daquele terminal. Rode o comando de dentro do próprio terminal (sem --terminal)",
                      "factory verify with --terminal refused: the results file is written by this process, outside that terminal's sandbox. Run the command from inside the terminal itself (without --terminal)")
        }
        guard command == "factory.ratchet.update" || command == "factory.ratchet.raise", args["terminal"] != nil else { return nil }
        return tr("\(command.dropFirst("factory.ratchet.".count)) com --terminal recusado: o baseline é gravado por este processo, fora do sandbox daquele terminal. Rode o comando de dentro do próprio terminal (sem --terminal); `check` com --terminal segue valendo",
        "\(command.dropFirst("factory.ratchet.".count)) with --terminal refused: the baseline is written by this process, outside that terminal's sandbox. Run the command from inside the terminal itself (without --terminal); `check` with --terminal still works")
    }

    /// The daemon's answer -> what to print (`.null`: nothing) and the exit code. `newBaseline` is written (then `wrote: true`)
    /// only for `update`/`raise`, after the checks above; a writer's error goes to `err` and exits 1 with nothing printed.
    public static func handleRatchet(_ result: JSONValue, command: String, args: [String: JSONValue], cwd: String,
                                     home: URL = URL(fileURLWithPath: NSHomeDirectory()), err: (String) -> Void,
                                     write: (String, String, String) throws -> Void = { try BaselineWriter.write($0, root: $1, rel: $2) }) -> (JSONValue, Int32) {
        guard case .object(var o) = result else { return (result, 0) }
        if command != "factory.ratchet.check", case .string(let text)? = o["newBaseline"] {
            if let e = refusal(command, args) { err(e); return (.null, 1) }
            guard case .string(let root)? = o["root"], case .string(let rel)? = o["rel"], FactoryProfile.confinedPath(rel) else {
                err(tr("baseline não gravado: o daemon devolveu um caminho fora do projeto ou proibido",
        "baseline not written: the daemon returned a path outside the project or a forbidden one")); return (.null, 1)
            }
            let mine = ProjectRoot.resolve(cwd: cwd, paddock: nil, home: home).path
            guard SignedAppCheck.realPath(URL(fileURLWithPath: root)) == mine else {
                err(tr("baseline não gravado: a raiz do daemon (\(root)) não é a raiz do projeto desta pasta (\(mine))",
        "baseline not written: the daemon's root (\(root)) is not this folder's project root (\(mine))")); return (.null, 1)
            }
            do { try write(text, mine, rel) } catch {
                err(tr("baseline não gravado em \(rel): \((error as? BaselineWriter.Failure)?.message ?? "\(error)")",
        "baseline not written in \(rel): \((error as? BaselineWriter.Failure)?.message ?? "\(error)")")); return (.null, 1)
            }
            o["wrote"] = .bool(true)
        }
        return (.object(o), o["passed"] == .bool(false) ? 1 : 0)
    }
    /// i2: `factory.verify`'s answer: `newResults` written at `FactoryVerification.resultsPath` (the path is fixed here, never the
    /// daemon's) under the project root this process computes, which must be the daemon's `root`. Exits 1 when a scenario failed.
    public static func handleVerify(_ result: JSONValue, cwd: String, home: URL = URL(fileURLWithPath: NSHomeDirectory()), err: (String) -> Void,
                                    write: (String, String, String) throws -> Void = { try FactoryResultsWriter.write($0, root: $1, rel: $2) }) -> (JSONValue, Int32) {
        guard case .object(var o) = result else { return (result, 0) }
        let rel = FactoryVerification.resultsPath
        if case .string(let text)? = o["newResults"] {
            let mine = ProjectRoot.resolve(cwd: cwd, paddock: nil, home: home).path
            guard case .string(let root)? = o["root"], SignedAppCheck.realPath(URL(fileURLWithPath: root)) == mine else {
                err(tr("resultados não gravados: a raiz do daemon não é a raiz do projeto desta pasta (\(mine))",
                       "results not written: the daemon's root is not this folder's project root (\(mine))")); return (.null, 1)
            }
            do { try write(text, mine, rel) } catch {
                err(tr("resultados não gravados em \(rel): \((error as? FactoryResultsWriter.Failure)?.message ?? "\(error)")",
                       "results not written in \(rel): \((error as? FactoryResultsWriter.Failure)?.message ?? "\(error)")")); return (.null, 1)
            }
            o["wrote"] = .bool(true)
        }
        return (.object(o), o["passed"] == .bool(false) ? 1 : 0)
    }
}

/// i2: `collie factory verify`: each scenario (filtered by `area`, in the profile's order) run once by `run` (the router passes
/// `FactoryRatchet.measure`: the calling terminal's sandbox, no profile = refused before anything runs) and timed by `now`
/// (both injected: tests use no real clock). A run past its timeout (`.timeout`) fails with `timeoutExit` and `seconds` = the
/// limit. The runs are merged into `previous`; nothing is written here (F6a).
enum FactoryVerify {
    struct Outcome: Sendable, Equatable { var output: String, passed: Bool, results: FactoryVerification.Results }
    /// Seconds of scenario timeouts one call may add up to: the command's client timeout minus a 60 s margin (start-up, merge, reply).
    static let budget = Int(Commands.spec("factory.verify")?.timeoutSeconds ?? 3600) - 60

    static func run(_ scenarios: [FactoryProfile.Scenario], area: String?, previous: FactoryVerification.Results, now: () -> Date,
                    run: (FactoryProfile.Scenario) async throws(ProtocolError) -> ProcessResult) async throws(ProtocolError) -> Outcome {
        guard !scenarios.isEmpty else {
            throw ProtocolError(code: .notFound, message: tr("sem cenários em factory.verification.scenarios de collie-work.json; próxima ação: defina um cenário {area, command} para cada área com tela ou serviço",
                                                             "no scenarios in factory.verification.scenarios of collie-work.json; next action: define a scenario {area, command} for each area with a screen or a service"))
        }
        let chosen = scenarios.filter { area == nil || $0.area == area }
        guard !chosen.isEmpty else {
            throw ProtocolError(code: .notFound, message: tr("nenhum cenário da área '\(area ?? "")'; existem: \(scenarios.map(\.area).joined(separator: ", "))",
                                                             "no scenario for area '\(area ?? "")'; available: \(scenarios.map(\.area).joined(separator: ", "))"))
        }
        // The CLI waits `factory.verify`'s fixed timeout and only it writes the results (F6a): scenarios that could outlast it
        // would run and be thrown away, so a choice whose timeouts add up past it (minus a margin) is refused before anything runs.
        let total = chosen.reduce(0) { $0 + $1.timeout }
        guard total <= budget else {
            throw ProtocolError(code: .invalidArgs, message: tr("os cenários escolhidos somam \(total) s de timeout, acima dos \(budget) s que o CLI espera por factory verify; nada rodou. Próxima ação: rode por área (--area <nome>) ou diminua os timeouts",
                                                                "the chosen scenarios' timeouts add up to \(total) s, over the \(budget) s the CLI waits for factory verify; nothing ran. Next action: run by area (--area <name>) or lower the timeouts"))
        }
        let iso = ISO8601DateFormatter()
        var runs: [FactoryVerification.Run] = [], lines: [String] = []
        for sc in chosen {
            let start = now()
            let status: Int, seconds: Int, tail: String, late: Bool
            do {
                let r = try await run(sc)
                status = Int(r.status); tail = r.stderr; late = false
                seconds = min(sc.timeout, max(0, Int(now().timeIntervalSince(start).rounded())))
            } catch where error.code == .timeout {
                status = FactoryVerification.timeoutExit; seconds = sc.timeout; tail = ""; late = true
            }
            let code = (0...255).contains(status) ? status : 255
            runs.append(.init(area: sc.area, command: sc.command, passed: code == 0, exitCode: code, date: iso.string(from: start), seconds: seconds))
            if code == 0 { lines.append(tr("cenário \(sc.area): passou (\(seconds) s)", "scenario \(sc.area): passed (\(seconds) s)")) }
            else if late {
                lines.append(tr("cenário \(sc.area): falhou, passou do timeout de \(sc.timeout) s", "scenario \(sc.area): failed, ran past its \(sc.timeout) s timeout"))
            } else {
                let why = RerailText.clean(String(tail.suffix(300)), max: 300)
                lines.append(tr("cenário \(sc.area): falhou (código \(code), \(seconds) s)", "scenario \(sc.area): failed (code \(code), \(seconds) s)") + (why.isEmpty ? "" : ": \(why)"))
            }
        }
        switch FactoryVerification.merged(runs, into: previous) {
        case .failure(let e): throw ProtocolError(code: .invalidArgs, message: e.message)
        case .success(let r): return Outcome(output: lines.map { $0 + "\n" }.joined(), passed: runs.allSatisfy(\.passed), results: r)
        }
    }
}

extension CommandRouter {
    /// `factory.verify` (i2): the profile's scenarios run by `FactoryVerify.run`, each through `FactoryRatchet.measure` (the
    /// terminal's sandbox) with its own timeout. F6a: writes nothing; `newResults` (the whole file, merged) and `root` go back.
    func factoryVerify(_ t: TerminalRecord, area: String?) async throws(ProtocolError) -> JSONValue {
        let root = URL(fileURLWithPath: t.projectRoot ?? ProjectRoot.resolve(cwd: t.cwd, paddock: ws.paddocks.first { $0.id == t.paddockId }, home: sandboxHomeDir).path)
        let work: ProjectWorkConfig?
        switch WorkConfigFile.config(root: root) {
        case .failure(let e): throw e
        case .success(let c): work = c
        }
        let previous: FactoryVerification.Results
        switch FactoryDoctorReader.data(root, FactoryVerification.resultsPath) {
        case .failure(let e): throw e
        case .success(nil): previous = .init()
        case .success(let d?):
            switch FactoryVerification.parse(d) {
            case .failure(let e): throw ProtocolError(code: .invalidArgs, message: tr("\(FactoryVerification.resultsPath): \(e.message); corrija ou apague o arquivo",
                                                                                     "\(FactoryVerification.resultsPath): \(e.message); fix or delete the file"))
            case .success(let r): previous = r
            }
        }
        let user = await loopUserEnv(), sandboxHome = config.sandboxHome, collie = config.paths.root, shell = config.shell, on = sandboxed(t), id = t.id
        let o = try await FactoryVerify.run(work?.factory?.scenarios ?? [], area: area, previous: previous, now: { Date() }) { sc async throws(ProtocolError) in
            try await FactoryRatchet.measure(sc.command, in: root, sandboxHome: sandboxHome, terminal: id, sandboxed: on, collieRoot: collie, shell: shell, user: user) {
                (c, d, p, e) async throws(ProtocolError) in try await RouterLoopHost.runCheck(c, in: d, profile: p, env: e, timeout: .seconds(sc.timeout))
            }
        }
        return .object(["output": .string(o.output), "passed": .bool(o.passed), "wrote": .bool(false), "root": .string(root.path),
                        "rel": .string(FactoryVerification.resultsPath), "newResults": .string(o.results.render())])
    }
}
