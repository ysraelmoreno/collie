import Foundation
import CollieCore
import CollieProtocol

/// i3: `collie factory bait run <id>`. Honest scope: it proves the MECHANICAL judge only, the `gate` of `collie-work.json`
/// (the check and the loop's gate) failing on the bait. `veto` baits (a review persona) and `guard` baits need an agent and
/// stay the `factory-bait` skill's script: here they answer `pending` and nothing is recorded.
/// The bait is planted in a disposable `git clone --local --no-hardlinks` of the project (only what is committed, never the
/// owner's working tree) under `<collie root>/factory-bait/<uuid>`, which is removed on every way out (success, failure,
/// timeout, cancellation). Nothing is pushed nor written in the real repository: the CLI writes `newResults` (F6a).
/// x4: the copy is the adopted base's commit (`baitBase`) and the gate runs offline in the strict sandbox (`sandboxedGate`).
/// Decision (i3): the gate is read from the copy's `collie-work.json` BEFORE the patch is applied, i.e. HEAD's gate, the one
/// the loop judges with; a bait that edits `collie-work.json` cannot pick its own judge.
enum FactoryBaitRun {
    static let defaultTimeout = 900, timeouts = 1...1800
    static let folder = "factory-bait"

    struct Outcome: Sendable, Equatable {
        var output: String
        /// nil: pending (a `veto`/`guard` bait; nothing ran, nothing to record).
        var caught: Bool?
        var run: BaitResults.Run?
        var newResults: BaitResults?
    }

    typealias Git = ([String], URL) async throws(ProtocolError) -> ProcessResult
    typealias Gate = (String, URL, Int) async throws(ProtocolError) -> ProcessResult

    /// x4: `base` (the adopted harness base, `baitBase`): the copy is checked out at that commit, never the caller's HEAD;
    /// the catalog, the gate and the patch are all read from the copy. nil: the clone's HEAD.
    static func run(id: String, root: URL, collieRoot: URL, timeout: Int, base: String? = nil, now: () -> Date, git: Git, gate: Gate) async throws(ProtocolError) -> Outcome {
        guard timeouts.contains(timeout) else {
            throw ProtocolError(code: .invalidArgs, message: tr("--timeout precisa ser de \(timeouts.lowerBound) a \(timeouts.upperBound) segundos", "--timeout must be \(timeouts.lowerBound) to \(timeouts.upperBound) seconds"))
        }
        if let base, base.range(of: "^[0-9a-f]{7,64}$", options: .regularExpression) == nil {
            throw ProtocolError(code: .invalidArgs, message: tr("a base adotada '\(base)' não é um sha", "the adopted base '\(base)' is not a sha"))
        }
        let folderURL = collieRoot.appendingPathComponent(folder)
        let copy = folderURL.appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true) }
        catch { throw ProtocolError(code: .internal, message: "\(error)") }
        defer { try? FileManager.default.removeItem(at: copy) }   // always: success, failure, timeout, cancellation

        let c = try await git(["clone", "--local", "--no-hardlinks", "--quiet", root.path, copy.path], folderURL)
        guard c.status == 0 else { throw ProtocolError(code: .internal, message: tr("git clone da cópia falhou: \(RerailText.clean(String(c.stderr.prefix(300)), max: 300))", "git clone of the copy failed: \(RerailText.clean(String(c.stderr.prefix(300)), max: 300))")) }
        if let base {
            let co = try await git(["checkout", "--quiet", "--detach", base], copy)
            guard co.status == 0 else { throw ProtocolError(code: .invalidArgs, message: tr("a base adotada \(base.prefix(7)) não sai na cópia (\(RerailText.clean(String(co.stderr.prefix(300)), max: 300))); nada rodou", "the adopted base \(base.prefix(7)) does not check out in the copy (\(RerailText.clean(String(co.stderr.prefix(300)), max: 300))); nothing ran")) }
        }
        let bait = try find(id, root: copy)
        guard bait.expect == .checkFail else {
            return Outcome(output: tr("isca \(id): pending. expect '\(bait.expect.rawValue)' precisa de um agente (o revisor ou um guarda do laço): rode o roteiro da skill factory-bait. `bait run` prova só o juiz mecânico (o gate); nada registrado\n",
                                      "bait \(id): pending. expect '\(bait.expect.rawValue)' needs an agent (the reviewer or a loop guard): run the factory-bait skill's script. `bait run` proves only the mechanical judge (the gate); nothing recorded\n"))
        }
        let previous: BaitResults
        switch FactoryDoctorReader.baitResults(root: root) {
        case .failure(let e): throw ProtocolError(code: .invalidArgs, message: tr("\(e.message); corrija ou apague o arquivo", "\(e.message); fix or delete the file"))
        case .success(let r): previous = r ?? BaitResults()
        }
        guard previous.runs.count < FactoryBait.maxRuns else {
            throw ProtocolError(code: .invalidArgs, message: tr("\(FactoryBait.resultsPath) já tem \(FactoryBait.maxRuns) execuções (o limite); nada rodou", "\(FactoryBait.resultsPath) already has \(FactoryBait.maxRuns) runs (the limit); nothing ran"))
        }

        let gateCommand: String
        switch WorkConfigFile.config(root: copy) {
        case .failure(let e): throw e
        case .success(let cfg):
            guard let g = cfg?.gate, !g.isEmpty else {
                throw ProtocolError(code: .invalidArgs, message: tr("sem gate no collie-work.json commitado: nada para a isca provar. Próxima ação: defina \"gate\" em collie-work.json (o check comum a todas as tarefas), commite e rode de novo",
                                                                    "no gate in the committed collie-work.json: nothing for the bait to prove. Next action: set \"gate\" in collie-work.json (the check common to every task), commit and run again"))
            }
            gateCommand = g
        }
        // the patch read from the copy (only what is committed); the catalog path already passed `FactoryProfile.confinedPath`
        switch FactoryDoctorReader.data(copy, bait.patch) {
        case .failure(let e): throw ProtocolError(code: .invalidArgs, message: tr("patch da isca \(id): \(e.message); nada registrado", "bait \(id)'s patch: \(e.message); nothing recorded"))
        case .success(nil): throw ProtocolError(code: .invalidArgs, message: tr("patch da isca \(id) (\(bait.patch)) não existe no commit; nada registrado", "bait \(id)'s patch (\(bait.patch)) is not in the commit; nothing recorded"))
        case .success: break
        }
        // x5: the gate first on the clean copy, same profile: one that already fails there (offline: `npm ci`, a `swift build`
        // with dependencies out of the cache) would "catch" any patch. Decision: a clean timeout is inconclusive too.
        let clean: Int32
        do { clean = try await gate(gateCommand, copy, timeout).status }
        catch where error.code == .timeout { clean = -1 }
        guard clean == 0 else {
            let code = clean == -1 ? "timeout" : "código \(clean)"
            throw ProtocolError(code: .invalidArgs, message: tr("inconclusivo: o gate falha sem o defeito (\(code)); nada registrado",
                                                                "inconclusive: the gate fails without the defect (\(clean == -1 ? "timeout" : "code \(clean)")); nothing recorded"))
        }
        let patch = copy.appendingPathComponent(bait.patch).path
        for args in [["apply", "--check", patch], ["apply", patch]] {
            let a = try await git(args, copy)
            guard a.status == 0 else {
                throw ProtocolError(code: .invalidArgs, message: tr("o patch da isca \(id) não aplica neste commit (\(RerailText.clean(String(a.stderr.prefix(300)), max: 300))); nada registrado",
                                                                    "bait \(id)'s patch does not apply to this commit (\(RerailText.clean(String(a.stderr.prefix(300)), max: 300))); nothing recorded"))
            }
        }

        let start = now()
        let caught: Bool, cost: Int, line: String
        do {
            let r = try await gate(gateCommand, copy, timeout)
            cost = min(timeout, FactoryBait.maxCost, max(0, Int(now().timeIntervalSince(start).rounded())))
            caught = r.status != 0
            line = caught
                ? tr("isca \(id): pega pelo gate (código \(r.status), \(cost) s)", "bait \(id): caught by the gate (code \(r.status), \(cost) s)")
                : tr("isca \(id): a isca passou pelo juiz (o gate saiu 0 com o defeito): reforce o gate da camada \(bait.layer.rawValue)", "bait \(id): the bait got past the judge (the gate exited 0 with the defect): strengthen the gate of layer \(bait.layer.rawValue)")
        } catch where error.code == .timeout {
            // a judge that hangs lets nothing through
            caught = true; cost = min(timeout, FactoryBait.maxCost)
            line = tr("isca \(id): pega por tempo: o gate passou do timeout de \(timeout) s (um juiz que trava não deixa passar)", "bait \(id): caught by time: the gate ran past its \(timeout) s timeout (a judge that hangs lets nothing through)")
        }
        let run = BaitResults.Run(bait: id, date: ISO8601DateFormatter().string(from: start), caught: caught, layer: bait.layer, costSeconds: cost)
        var next = previous
        next.runs.append(run)
        return Outcome(output: line + "\n", caught: caught, run: run, newResults: next)
    }

    /// x4: the commit a bait run copies: the repository's adopted harness base (`HarnessPin`, `harness adopt`). With none,
    /// the HEAD of a main checkout only: a linked worktree (a paddock, field or andar) is where agents commit, so its
    /// HEAD is never taken. nil: the clone's own HEAD (a main checkout without a base).
    static func baitBase(root: URL, daemonRoot: URL) async throws(ProtocolError) -> String? {
        if let f = await HarnessPin.repoFile(root: root, daemonRoot: daemonRoot), let pin = HarnessPin.load(f) { return pin.head }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path, isDirectory: &isDir), isDir.boolValue else {
            throw ProtocolError(code: .invalidArgs, message: tr("bait run recusado: \(root.path) é uma worktree (cercado, field ou andar) e o repositório não tem base adotada; rode do checkout principal ou adote a base com `collie harness adopt`",
                                                                "bait run refused: \(root.path) is a worktree (paddock, field or andar) and the repository has no adopted base; run it from the main checkout or adopt the base with `collie harness adopt`"))
        }
        return nil
    }

    /// x4: the gate under the strict sandbox profile with the copy as its project, offline (`SandboxInput.offline`): it
    /// writes in the copy (temp and caches under its `.git`) and, like an agent, in the home paths agents write (`~/.npm`,
    /// `~/.cache`, `~/.claude.json`, Keychains; no privilege an agent lacks), no network, no `~/.ssh` keys nor Collie's data (the
    /// admin token). The patch may rewrite the script the gate calls; whatever it does, it does in here.
    static func sandboxedGate(collieRoot: URL, home: URL, socket: URL, collie: URL, shell: String, user: [String: String]) -> Gate {
        { (command, dir, seconds) async throws(ProtocolError) -> ProcessResult in
            let id = UUID()
            defer { SandboxLaunch.remove(id, root: collieRoot) }
            let tmp = dir.appendingPathComponent(".git/collie-tmp")
            let git = SandboxInput.gitDirs(of: dir)
            var input = SandboxInput(terminal: id, project: dir, mainGitDir: git.common, worktreeGitDir: git.worktree, home: home, collieRoot: collieRoot,
                                     terminalDir: SandboxLaunch.dir(id, root: collieRoot), socket: socket, agent: .shell, mode: .strict)
            input.offline = true; input.userTemp = tmp; input.userCache = tmp
            let profile: URL
            do {
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                profile = try SandboxLaunch.prepare(input, root: collieRoot, collie: collie)
            } catch { throw ProtocolError(code: .internal, message: tr("o perfil do sandbox do gate não saiu (\(error)); nada rodou", "the gate's sandbox profile did not come out (\(error)); nothing ran")) }
            var env = RouterLoopHost.checkEnv(user, sandbox: (id, collieRoot, shell, home))
            env["TMPDIR"] = tmp.path + "/"
            return try await RouterLoopHost.runCheck(command, in: dir, profile: profile, env: env, timeout: .seconds(seconds))
        }
    }

    /// The catalog's bait `id`, read by `FactoryDoctorReader.data` (no link, confined, bounded): absent catalog or id = notFound.
    static func find(_ id: String, root: URL) throws(ProtocolError) -> FactoryBait.Bait {
        let rel = FactoryBait.catalogPath
        switch FactoryDoctorReader.data(root, rel) {
        case .failure(let e): throw e
        case .success(nil): throw ProtocolError(code: .notFound, message: tr("sem catálogo de iscas: \(rel) não existe no projeto", "no bait catalog: \(rel) does not exist in the project"))
        case .success(let d?):
            switch FactoryBait.parseCatalog(d) {
            case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "\(rel): \(e.message)")
            case .success(let c):
                guard let b = c.baits.first(where: { $0.id == id }) else {
                    throw ProtocolError(code: .notFound, message: tr("isca '\(id)' não está em \(rel); existem: \(c.baits.map(\.id).joined(separator: ", "))", "bait '\(id)' is not in \(rel); available: \(c.baits.map(\.id).joined(separator: ", "))"))
                }
                return b
            }
        }
    }

    /// The doctor's bait line and `baits` JSON (i3): how many runs, how many got past, which mechanical layers never had one.
    /// No score changes here: the escapes already lower their layer through `FactoryDoctor.BaitResults`.
    static func doctorSummary(_ r: BaitResults) -> (line: String, json: JSONValue) {
        let escaped = r.runs.filter { !$0.caught }.count
        let without = [FactoryDoctor.Layer.static, .judge].filter { l in !r.runs.contains { $0.layer == l } }.map(\.rawValue)
        let json: JSONValue = .object(["runs": .number(Double(r.runs.count)), "escaped": .number(Double(escaped)), "layersWithoutBait": .array(without.map(JSONValue.string))])
        guard !r.runs.isEmpty else {
            return (tr("nenhuma isca executada: o juiz nunca foi provado; rode `collie factory bait run <id>`", "no bait run: the judge was never proven; run `collie factory bait run <id>`"), json)
        }
        let n = r.runs.count
        var line = tr("iscas: \(n) \(n == 1 ? "execução" : "execuções"), \(escaped) \(escaped == 1 ? "passou" : "passaram")", "baits: \(n) \(n == 1 ? "run" : "runs"), \(escaped) got through")
        if !without.isEmpty { line += tr("; sem isca: ", "; no bait: ") + without.joined(separator: ", ") }
        return (line, json)
    }
}

extension CommandRouter {
    /// `factory.bait.run` (i3), the owner's alone (routed through `adminOnly`): the project of the request's `cwd`.
    func factoryBaitRun(_ r: Request) async throws(ProtocolError) -> JSONValue {
        // x4: never from a terminal of an agent (the admin token's peer check refuses one; a request naming one too)
        if r.terminalId != nil {
            throw ProtocolError(code: .unauthorized, message: tr("factory bait run não roda de dentro de um terminal de agente", "factory bait run does not run from inside an agent's terminal"))
        }
        guard let cwd = r.cwd else { throw ProtocolError(code: .invalidArgs, message: tr("factory bait run precisa do cwd do pedido", "factory bait run needs the request's cwd")) }
        let root = ProjectRoot.resolve(cwd: cwd, paddock: nil, home: sandboxHomeDir)
        let timeout = Int(try num(r, "timeout", min: 1, max: Double(FactoryBaitRun.timeouts.upperBound)) ?? Double(FactoryBaitRun.defaultTimeout))
        let base = try await FactoryBaitRun.baitBase(root: root, daemonRoot: config.paths.root)
        let gate = FactoryBaitRun.sandboxedGate(collieRoot: config.paths.root, home: config.sandboxHome ?? URL(fileURLWithPath: NSHomeDirectory()),
                                                socket: config.paths.socket, collie: config.collieExecutable, shell: config.shell, user: await loopUserEnv())
        let o = try await FactoryBaitRun.run(id: try need(r, "id"), root: root, collieRoot: config.paths.root, timeout: timeout, base: base, now: { Date() },
                                             git: { (a, d) async throws(ProtocolError) in try await GitRunner.run(a, in: d, timeout: .seconds(600)) },
                                             gate: gate)
        return Self.baitRunJSON(o, root: root)
    }

    static func baitRunJSON(_ o: FactoryBaitRun.Outcome, root: URL) -> JSONValue {
        func value<T: Encodable>(_ v: T) -> JSONValue { (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(v))) ?? .null }
        return .object(["output": .string(o.output), "pending": .bool(o.caught == nil), "caught": o.caught.map(JSONValue.bool) ?? .null,
                        "run": o.run.map(value) ?? .null, "newResults": o.newResults.map { .string($0.render()) } ?? .null,
                        "root": .string(root.path), "rel": .string(FactoryBait.resultsPath), "wrote": .bool(false)])
    }
}

extension RatchetCLI {
    /// i3: `factory.bait.run`'s answer: `newResults` written at `FactoryBait.resultsPath` (fixed here) under the project root this
    /// process computes, which must be the daemon's `root`. Exit 0 caught, 1 got past the judge, 2 pending.
    public static func handleBaitRun(_ result: JSONValue, cwd: String, home: URL = URL(fileURLWithPath: NSHomeDirectory()), err: (String) -> Void,
                                     write: (String, String, String) throws -> Void = { try FactoryResultsWriter.write($0, root: $1, rel: $2) }) -> (JSONValue, Int32) {
        guard case .object(var o) = result else { return (result, 1) }
        if o["pending"] == .bool(true) { return (.object(o), 2) }
        guard case .string(let text)? = o["newResults"] else { return (.object(o), 1) }
        let rel = FactoryBait.resultsPath, mine = ProjectRoot.resolve(cwd: cwd, paddock: nil, home: home).path
        guard case .string(let root)? = o["root"], SignedAppCheck.realPath(URL(fileURLWithPath: root)) == mine else {
            err(tr("resultados não gravados: a raiz do daemon não é a raiz do projeto desta pasta (\(mine))", "results not written: the daemon's root is not this folder's project root (\(mine))")); return (.null, 1)
        }
        do { try write(text, mine, rel) } catch {
            err(tr("resultados não gravados em \(rel): \((error as? FactoryResultsWriter.Failure)?.message ?? "\(error)")", "results not written in \(rel): \((error as? FactoryResultsWriter.Failure)?.message ?? "\(error)")")); return (.null, 1)
        }
        o["wrote"] = .bool(true)
        return (.object(o), o["caught"] == .bool(true) ? 0 : 1)
    }
}
