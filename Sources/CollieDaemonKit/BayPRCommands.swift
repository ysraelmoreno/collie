import Foundation
import CollieCore
import CollieProtocol

/// p6-3: `admin.bay.pr`, the owner's click that pushes only the bay's branch (design: no push without the owner's click,
/// even with automatic landing on). Only the admin channel reaches it (`adminOnly` refuses a terminal's token); no
/// terminal command, no land flow and no pre-check pushes. The push is `git push <remote> refs/heads/<b>:refs/heads/<b>`
/// by the daemon's own git in the paddock's dir: no other refspec, no `-u`, `--force*`, `--tags`, `--no-verify`; the
/// repository's `push.default`/`remote.<n>.push` lose to the explicit refspec, `push.followTags` and submodules are off.
/// Decision: the moves `pronto|bloqueado → aguardandoPR` and `pronto → bloqueado(base-protegida)` are this command's
/// alone, written here rather than widening `Bay.State.canGo` (whose table the land flows rely on).
extension CommandRouter {
    static let bayPushStates: [Bay.State] = [.pronto, .bloqueado, .aguardandoPR]
    static let bayPushCap = 64 << 10

    static func bayPushBusy(_ a: Bay) -> ProtocolError {
        ProtocolError(code: .conflict, message: tr("a baia '\(a.name)' está sendo publicada (push): espere o fim",
                                                   "the bay '\(a.name)' is being published (push): wait for it to end"))
    }

    /// `pr` as `bay.get`/`bay.list` show it.
    static func prJSON(_ pr: BayPR) -> JSONValue {
        var o: [String: JSONValue] = ["provider": .string(pr.provider.rawValue), "pushedHead": .string(String(pr.pushedHead.prefix(12))),
                                      "pushedAt": .string(ISO8601DateFormatter().string(from: pr.pushedAt)), "remote": .string(pr.remote)]
        if let u = pr.url { o["url"] = .string(u) }
        return .object(o)
    }

    func bayPR(_ a: Bay, paddock p: Paddock) async throws -> JSONValue {
        func refuse(_ pt: String, _ en: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: tr(pt, en)) }
        switch a.state {
        case .pronto, .bloqueado, .aguardandoPR: break
        case .ativo: throw refuse("a baia '\(a.name)' está ativa: marque-a pronta antes de publicar", "the bay '\(a.name)' is active: mark it ready before publishing")
        case .verificando: throw refuse("a baia '\(a.name)' está verificando: espere o fim ou cancele", "the bay '\(a.name)' is checking: wait for it or cancel")
        case .aterrissado: throw refuse("a baia '\(a.name)' já aterrissou na base: nada para publicar", "the bay '\(a.name)' already landed on the base: nothing to publish")
        case .descartado: throw refuse("a baia '\(a.name)' foi descartada", "the bay '\(a.name)' was dropped")
        }
        // f6-3: a `land-interrompido` keeps its marker for the owner's `bay.ready`; a push would leave that marker behind
        // a bay the start repair no longer holds. Decision: refused on the reason alone, whatever the state.
        guard a.blockedReason?.kind != .landInterrompido else {
            throw ProtocolError(code: .conflict, message: tr("a baia '\(a.name)' tem um landing interrompido: resolva o landing interrompido antes: marque a baia pronta",
                                                             "the bay '\(a.name)' has an interrupted landing: resolve the interrupted landing first: mark the bay ready"))
        }
        guard bayLandTasks[a.id] == nil, !bayDropping.contains(a.id) else {
            throw ProtocolError(code: .conflict, message: tr("a baia '\(a.name)' já está em andamento", "the bay '\(a.name)' is already in progress"))
        }
        guard !bayPushing.contains(a.id) else { throw Self.bayPushBusy(a) }
        bayPushing.insert(a.id)   // before the first await (the actor is reentrant)
        defer { bayPushing.remove(a.id) }

        let git = fieldGit(p), dir = git.dir
        func out(_ args: [String]) async -> String? {
            (try? await git.laneGit(args, in: dir)).flatMap { $0.status == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
        }
        let branch = a.branch
        let range = a.base.isEmpty ? "HEAD..\(branch)" : "\(a.base)..\(branch)"
        guard let n = await out(["rev-list", "--count", range]).flatMap({ Int($0) }), n > 0 else {
            throw refuse("nenhum commit da baia '\(a.name)' sobre a base: nada para publicar", "no commit of the bay '\(a.name)' over the base: nothing to publish")
        }
        guard let head = await out(["rev-parse", "--verify", "refs/heads/\(branch)^{commit}"]) else {
            throw ProtocolError(code: .notFound, message: tr("a branch \(branch) da baia não existe", "the bay's branch \(branch) does not exist"))
        }

        // the remote: `origin` (as `paddock land --mode pr`), else the only one; never one named by the caller
        let names = (await out(["remote"]) ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        let remote: String
        if names.contains("origin") { remote = "origin" }
        else if names.count == 1 { remote = names[0] }
        else if names.isEmpty { throw refuse("nenhum remoto configurado no repositório do cercado", "no remote configured in the paddock's repository") }
        else {
            throw refuse("o repositório tem \(names.count) remotos e nenhum origin (\(names.joined(separator: ", "))): ajuste o repositório",
                         "the repository has \(names.count) remotes and no origin (\(names.joined(separator: ", "))): fix the repository")
        }
        guard !remote.hasPrefix("-") else { throw refuse("nome de remoto inválido", "invalid remote name") }
        // the fetch URL (not the push one): it names the provider; parsing drops any credential
        let fetch = await out(["remote", "get-url", remote]).flatMap(GitRemote.parse)

        // f6-4: the push never runs a repository hook (GitRunner's `core.hooksPath=/dev/null`), not even `<common>/hooks`:
        // the usual managers put there a fixed shim that runs what the working tree says (`.pre-commit-config.yaml`,
        // `lefthook.yml`, `package.json`, `npm test`), which the agent edits, and this push runs outside the sandbox with
        // the owner's keys. Decision: the owner is warned (`hooksIgnored`) whenever the repo has a hook a plain push would run.
        // Decision: `config` replaces an inherited GIT_CONFIG_* list (a daemon started from a terminal whose env carries
        // the harness's core.hooksPath), so the lookup reads the repository's own config.
        let pushConfig = [("push.followTags", "false"), ("push.recurseSubmodules", "no")]
        let hooksIgnored = await Self.repoHasHooks(in: dir, config: pushConfig)
            ? tr("os hooks do repositório não foram executados no push do Collie (eles rodam código do projeto fora do sandbox); rode-os você no terminal antes de publicar",
                 "the repository's hooks were not run by Collie's push (they run the project's code outside the sandbox); run them yourself in the terminal before publishing")
            : nil

        let pushed: ProcessResult
        do {
            pushed = try await GitRunner.$sandbox.withValue(nil) {
                try await GitRunner.run(["push", remote, "refs/heads/\(branch):refs/heads/\(branch)"],
                                        in: dir, timeout: .seconds(120), config: pushConfig, cap: Self.bayPushCap)
            }
        } catch { throw (error as? ProtocolError) ?? ProtocolError(code: .internal, message: "\(error)") }
        let raw = pushed.stderr + "\n" + pushed.stdout
        let shown = PushOutput.shown(raw)

        // after the push's await: still this bay, in a state it publishes from (the guards above hold the flows off)
        guard let i = ws.bays.firstIndex(where: { $0.id == a.id }), Self.bayPushStates.contains(ws.bays[i].state) else {
            throw ProtocolError(code: .conflict, message: tr("a baia '\(a.name)' mudou durante o push; recarregue", "the bay '\(a.name)' changed during the push; reload"))
        }
        let rejection = PushOutput.rejection(in: raw)
        if case .protected(let line) = rejection {
            ws.bays[i].state = .bloqueado
            // f6-4: `line` is already redacted, then cut (`PushOutput.rejection`)
            ws.bays[i].blockedReason = BayBlock(.baseProtegida, detail: [line])
            ws.bays[i].decision = nil
            let b = ws.bays[i], hub = hub
            try await persist()
            Task { await hub.emit(.bay(b)) }
            throw ProtocolError(code: .conflict, message: tr("o servidor recusou o push (branch protegida): \(line)",
                                                             "the server refused the push (protected branch): \(line)"))
        }
        guard rejection == nil, pushed.status == 0 else {
            throw ProtocolError(code: .unavailable, message: tr("o push não foi aceito:\n\(shown)", "the push was not accepted:\n\(shown)"))
        }
        guard await out(["rev-parse", "--verify", "refs/heads/\(branch)^{commit}"]) == head else {
            throw ProtocolError(code: .conflict, message: tr("a branch da baia andou durante o push: publique de novo", "the bay's branch moved during the push: publish again"))
        }

        let forge = fetch.map(GitForge.detect) ?? .unknown
        var url: String?, remotePage: String?
        if let fetch, forge != .unknown {
            url = PushOutput.pullRequestURL(in: raw, remote: fetch)?.absoluteString
            if url == nil, case .url(let u) = GitForge.newPullRequestURL(remote: fetch, branch: branch, target: p.baseBranch) { url = u }
        } else if let fetch, case .none(let page) = GitForge.newPullRequestURL(remote: fetch, branch: branch, target: p.baseBranch) {
            remotePage = page
        }
        let provider = BayPR.Provider(rawValue: "\(forge)") ?? .unknown
        guard let j = ws.bays.firstIndex(where: { $0.id == a.id }), Self.bayPushStates.contains(ws.bays[j].state) else {
            throw ProtocolError(code: .conflict, message: tr("a baia '\(a.name)' mudou durante o push; recarregue", "the bay '\(a.name)' changed during the push; reload"))
        }
        ws.bays[j].pr = BayPR(remote: remote, branch: branch, pushedHead: head, target: p.baseBranch, url: url, provider: provider, pushedAt: Date())
        ws.bays[j].state = .aguardandoPR
        ws.bays[j].blockedReason = nil
        ws.bays[j].decision = nil
        let b = ws.bays[j], hub = hub
        try await persist()
        Task { await hub.emit(.bay(b)) }
        var o: [String: JSONValue] = ["name": .string(a.name), "state": .string(b.state.rawValue), "provider": .string(provider.rawValue),
                                      "output": .string(shown), "remote": .string(remote), "pushedHead": .string(String(head.prefix(12)))]
        if let url { o["url"] = .string(url) }
        if let remotePage { o["remotePage"] = .string(remotePage) }
        if let hooksIgnored { o["hooksIgnored"] = .string(hooksIgnored) }
        return .object(o)
    }

    /// f6-4: the repo has a hook a plain `git push` would run: an executable `pre-push` or `reference-transaction` in
    /// `<common>/hooks`, or a configured `core.hooksPath` (any scope but this command's `-c`) naming an existing folder
    /// (relative to the working tree, as git reads it). Decision: a configured folder counts whatever it holds.
    static func repoHasHooks(in dir: URL, config: [(String, String)]) async -> Bool {
        func git(_ args: [String]) async -> String {
            let r = try? await GitRunner.$sandbox.withValue(nil) {
                try await GitRunner.run(args, in: dir, timeout: .seconds(10), config: config)
            }
            return r?.status == 0 ? r?.stdout ?? "" : ""
        }
        let fm = FileManager.default
        let common = await git(["rev-parse", "--path-format=absolute", "--git-common-dir"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !common.isEmpty, ["pre-push", "reference-transaction"].contains(where: {
            fm.isExecutableFile(atPath: URL(fileURLWithPath: common).appendingPathComponent("hooks/\($0)").path)
        }) { return true }
        // `--show-scope` lines are `<scope>\t<value>`; the last one outside `command` wins, as git reads it
        let set = await git(["config", "--show-scope", "--type=path", "--get-all", "core.hooksPath"])
            .split(separator: "\n").compactMap { l -> String? in
                let p = l.split(separator: "\t", maxSplits: 1)
                return p.count == 2 && p[0] != "command" ? String(p[1]) : nil
            }.last
        guard let set, !set.isEmpty else { return false }
        let top = await git(["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let path = set.hasPrefix("/") ? set : URL(fileURLWithPath: top.isEmpty ? dir.path : top).appendingPathComponent(set).path
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
