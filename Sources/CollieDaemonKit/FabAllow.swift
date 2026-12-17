import Foundation
import CollieCore
import CollieProtocol

extension CommandRouter {
    static let fabStatusLogLines = 8

    static func fabStatusJSON(_ run: FabRunState, pending: Bool, doc: FabDoc? = nil, now: Date = Date()) -> JSONValue {
        let items = run.items.map { i -> JSONValue in
            var o: [String: JSONValue] = ["id": .string(FabIntake.clean(i.id, max: 100)), "step": .string(FabIntake.clean(i.step, max: 100)),
                                          "phase": .string(i.phase.rawValue)]
            if let n = i.note { o["note"] = .string(FabIntake.clean(n, max: 300)) }
            if let lane = doc.flatMap({ FabLanes.lane(of: i.step, FabExpand.doc($0, i.expanded)) }) ?? i.lane {
                o["lane"] = .string(FabIntake.clean(lane, max: 100))
            }
            o["log"] = .array(i.events.suffix(fabStatusLogLines).map { .string(FabIntake.clean($0.text, max: 200)) })
            return .object(o)
        }
        var out: [String: JSONValue] = ["id": .string(run.flow), "status": .string(run.status.rawValue), "awaitingCard": .bool(pending),
                                        "items": .array(items), "daily": .number(Double(run.daily[FabRunner.day(now)] ?? 0))]
        if let e = run.sourceError.map({ FabIntake.clean($0, max: 300) }), !e.isEmpty { out["sourceError"] = .string(e) }
        return .object(out)
    }

    private func fabStarterShepherd(root: URL, named: String?) async throws -> TerminalRecord {
        var found: TerminalRecord?
        for t in ws.terminals where t.isShepherd && t.bayId == nil && t.paddockId != nil {
            if let named, t.name != named { continue }
            guard try await fabServes(t, root: root) else {
                guard named == nil else {
                    throw ProtocolError(code: .invalidArgs, message: tr("'\(t.name)' não é Pastor deste projeto", "'\(t.name)' is not a Shepherd of this project"))
                }
                continue
            }
            found = t
            break
        }
        guard let found else {
            throw ProtocolError(code: .notShepherd, message: tr("nenhum Pastor deste projeto num cercado para iniciar a fábrica", "no Shepherd of this project in a paddock to start the factory"))
        }
        return found
    }

    func fabServes(_ t: TerminalRecord, root: URL) async throws -> Bool {
        var homes = [try await projectRoot(of: t)]
        if let paddock = ws.paddocks.first(where: { $0.id == t.paddockId }) { homes += [URL(fileURLWithPath: paddock.repoRoot), URL(fileURLWithPath: paddock.path)] }
        let want = SignedAppCheck.realPath(root)
        return homes.contains { SignedAppCheck.realPath($0) == want }
    }

    func fabStart(_ f: RepoFab, root: URL, shepherd: String?, asker: TerminalRecord? = nil) async throws -> JSONValue {
        let id = f.id
        let errors = f.issues.filter { $0.level == .error }
        guard errors.isEmpty else {
            throw ProtocolError(code: .invalidArgs, message: tr("o fluxo '\(id)' tem \(errors.count) erro(s); corrija antes de ligar", "flow '\(id)' has \(errors.count) error(s); fix them before turning it on"))
        }
        let key = await fabKey(id, root: root)
        let current = await fabState.get(key)?.status
        guard fabCards[key] == nil, current == nil || current == .off || current == .awaitingAllow else {
            if current == .paused {
                throw ProtocolError(code: .conflict, message: tr("a fábrica '\(id)' está pausada: retome ou pare antes de ligar de novo", "factory '\(id)' is paused: resume or stop it before turning it on again"))
            }
            throw ProtocolError(code: .conflict, message: tr("a fábrica '\(id)' já está ligada ou esperando o Allow", "factory '\(id)' is already on or waiting for Allow"))
        }
        let starter: TerminalRecord
        if let asker {
            try fabAskAllowed(key, asker)
            starter = try await fabAsker(asker, root: root)
        } else {
            starter = try await fabStarterShepherd(root: root, named: shepherd)
        }
        guard let pid = starter.paddockId, let paddock = ws.paddocks.first(where: { $0.id == pid }), !paddock.isFolder else {
            throw ProtocolError(code: .invalidArgs, message: tr("'\(starter.name)' não está num cercado com worktree git", "'\(starter.name)' is not in a paddock with a git worktree"))
        }
        let built = try await fabFeed(f.doc, cwd: root)
        var remote: String?
        if f.doc.steps.contains(where: { if case .land(.pr) = $0.kind { true } else { false } }) { remote = await fabPRRemote(paddock) }
        let card = AppCard(kind: .confirm, paddock: pid, paddockName: paddock.name, app: "fab-run",
                           name: tr("Fábrica de software", "Software factory"), base: nil,
                           call: Self.fabAskedLine(asker) + FabAllowText.summary(f.doc, commands: built?.shown ?? [], place: (paddock.name, starter.name), remote: remote), by: asker?.id)
        guard fabCards[key] == nil else {
            throw ProtocolError(code: .conflict, message: tr("a fábrica '\(id)' já está esperando o Allow", "factory '\(id)' is already waiting for Allow"))
        }
        fabCards[key] = card.id
        let cwd = root.path, doc = f.doc, source = f.text, sid = starter.id, aid = asker?.id
        await fabState.update(key) { r in
            r.cwd = cwd
            r.status = .awaitingAllow
        }
        let wait = config.loopCardWait
        Task { [weak self] in
            guard let self else { return }
            let allowed = await self.confirmCard(card, wait: wait)
            let withdrawn = await self.takeFabCard(key)
            guard allowed, !withdrawn else {
                if let aid { await self.fabAskDenied(key, aid) }
                if !withdrawn { await self.fabState.update(key) { if $0.status == .awaitingAllow { $0.status = .off } } }
                return
            }
            let now = await FabFiles.list(root: root, home: self.sandboxHomeDir).flows.first(where: { $0.id == id })
            guard now?.text == source else {
                await self.fabState.update(key) { if $0.status == .awaitingAllow { $0.status = .off } }
                return
            }
            await self.startFab(key, doc: doc, cwd: cwd, starter: sid)
        }
        guard asker == nil else {
            return .object(["id": .string(id), "state": .string("awaiting approval"),
                            "note": .string(tr("pedido criado, aguardando o Allow do dono", "request created, waiting for the owner's Allow"))])
        }
        return .object(["id": .string(id), "state": .string("awaiting approval"), "card": .string(card.id.uuidString.lowercased())])
    }

    private func takeFabCard(_ id: String) -> Bool { fabCards.removeValue(forKey: id) == nil }

    func startFab(_ flow: String, doc: FabDoc, cwd: String, starter: UUID) async {
        fabStarters[flow] = starter
        fabAskDenials.removeValue(forKey: flow)
        var feed: FabFeed?
        var failure: String?
        do throws(ProtocolError) { feed = try await fabFeed(doc, cwd: URL(fileURLWithPath: cwd))?.feed } catch { failure = error.message }
        await fabEngine().start(flow, doc: doc, cwd: cwd, feed: feed)
        if let failure { await fabState.update(flow) { $0.sourceError = failure } }
    }

    func fabFeed(_ doc: FabDoc, cwd: URL) async throws(ProtocolError) -> FabFeedBuild? {
        let env = await loopUserEnv()
        return try FabFeedBuilder.build(doc, cwd: cwd, runDir: config.paths.runDir, env: env)
    }

    func fabStop(_ key: String) async throws -> JSONValue {
        let id = FabState.id(of: key)
        let card = fabCards.removeValue(forKey: key)
        if let card {
            appWaiters.removeValue(forKey: card)?.resume(returning: false)
            await dropAppCard(card)
        }
        let status = await fabState.get(key)?.status
        guard card != nil || (status != nil && status != .off) else {
            throw ProtocolError(code: .invalidArgs, message: tr("a fábrica '\(HerdFormat.printable(String(id.prefix(64))))' não está ligada", "factory '\(HerdFormat.printable(String(id.prefix(64))))' is not on"))
        }
        await fabEngine().stop(key)
        fabStarters.removeValue(forKey: key)
        return .object(["state": .string(card != nil ? "cancelled" : "stopped")])
    }
}

enum FabAllowText {
    static let limit = 1500
    static let mark = "⚠ "

    private static func q(_ x: String, _ n: Int = 60) -> String {
        "«" + FabIntake.clean(x, max: n).replacingOccurrences(of: "«", with: "‹").replacingOccurrences(of: "»", with: "›") + "»"
    }

    private static func ids(_ xs: [String]) -> String {
        let shown = xs.prefix(4).map { q($0, 24) }.joined(separator: " ")
        return xs.count > 4 ? shown + tr(" … e mais \(xs.count - 4)", " … and \(xs.count - 4) more") : shown
    }

    private static func checked(_ check: String?) -> String {
        guard let check, !check.isEmpty else { return "" }
        return tr(", confere \(q(check, 50))", ", checks \(q(check, 50))")
    }

    private static func landGrade(_ id: String, _ byId: [String: FabStep]) -> (strong: Bool, judge: Bool) {
        var seen = Set<String>(), todo = byId[id]?.needs ?? [], strong = false, judge = false
        while let n = todo.popLast() {
            guard seen.insert(n).inserted, let s = byId[n] else { continue }
            todo += s.needs
            switch s.kind {
            case .human: strong = true
            case .task(_, _, _, let check?, _, _): if !check.isEmpty { strong = true }
            case .decide(let check, let criterion, _):
                if !(check ?? "").isEmpty { strong = true }
                if !(criterion ?? "").isEmpty { judge = true }
            case .review: judge = true
            default: break
            }
        }
        return (strong, judge)
    }

    static func argv(_ argv: [String]) -> String {
        let shown = argv.prefix(8).map { q($0, 40) }.joined(separator: " ")
        return shown + (argv.count > 8 ? tr(" … e mais \(argv.count - 8)", " … and \(argv.count - 8) more") : "")
    }

    static func commandLines(_ commands: [FabShownCommand]) -> [String] {
        var groups: [(ops: [String], argv: [String])] = []
        for c in commands {
            if let i = groups.firstIndex(where: { $0.argv == c.argv }) { groups[i].ops.append(c.op) } else { groups.append(([c.op], c.argv)) }
        }
        let lines = groups.prefix(3).map { g in
            tr("roda fora do sandbox (\(g.ops.joined(separator: ", "))): ", "runs outside the sandbox (\(g.ops.joined(separator: ", "))): ") + argv(g.argv)
        }
        guard groups.count > 3 else { return lines }
        return lines + [tr("… e mais \(groups.count - 3) comando(s) fora do sandbox", "… and \(groups.count - 3) more command(s) outside the sandbox")]
    }

    static func prLine(_ steps: [String], remote: String?) -> String {
        let r = remote.map { q($0, 40) } ?? tr("(nenhum remoto definido no cercado)", "(no remote set in the paddock)")
        return tr("abre PR no remoto ", "opens a PR on remote ") + r + tr(" (push da branch da baia): ", " (pushes the bay's branch): ") + ids(steps)
    }

    static func summary(_ doc: FabDoc, commands: [FabShownCommand] = [], place: (paddock: String, shepherd: String)? = nil, remote: String? = nil) -> String {
        var info: [String] = []
        if let place {
            info.append(tr("Roda no cercado \(q(place.paddock, 40)) com o Pastor \(q(place.shepherd, 40)).",
                           "Runs in paddock \(q(place.paddock, 40)) with Shepherd \(q(place.shepherd, 40))."))
        }
        info.append(tr("Ligar a fábrica ", "Turn on the factory ") + q(doc.name, 80) + tr(": \(doc.steps.count) passos.", ": \(doc.steps.count) steps."))
        var red: [String] = []
        var noLimit: [String] = [], noAuthors: [String] = [], judgeOnly: [String] = [], noCheck: [String] = [], prs: [String] = []
        let byId = Dictionary(doc.steps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for s in doc.steps {
            let c: String
            switch s.kind {
            case .source(let src):
                c = tr("fonte \(q(src.provider, 20)), autores: ", "source \(q(src.provider, 20)), authors: ") + (src.authors.isEmpty ? tr("sem filtro", "no filter") : ids(src.authors))
                    + (src.claimLabels.map { e in e.isEmpty ? "" : tr(", ao pegar +", ", on claim +") + ids(e.add) + " -" + ids(e.remove) } ?? "")
                    + (src.triage.map { t in tr(", triagem por \(q(t.agent, 20)) (rótulos ", ", triage by \(q(t.agent, 20)) (labels ") + ids(t.may.labels)
                        + tr("; etapas ", "; lanes ") + ids(t.may.lanes) + ")" } ?? "")
                if src.authors.isEmpty { noAuthors.append(s.id) }
            case .task(let agent, _, _, let check, _, _):
                c = tr("tarefa de \(q(agent, 20))", "task by \(q(agent, 20))") + checked(check)
            case .expand(_, let agent, let max, _):
                c = tr("expand por \(q(agent, 20))", "expand by \(q(agent, 20))") + (max == .unlimited ? tr(", sem limite", ", no limit") : "")
            case .decide(let check, let criterion, _):
                c = "decide" + checked(check) + ((criterion ?? "").isEmpty ? "" : tr(", juiz", ", judge"))
            case .review(let persona, let rounds, _):
                c = tr("revisão \(q(persona, 24)), \(rounds) rodada(s)", "review \(q(persona, 24)), \(rounds) round(s)")
            case .human:
                c = tr("humano", "human")
            case .land(let mode):
                let g = landGrade(s.id, byId)
                c = (g.strong ? "land" : (g.judge ? tr("land (só juiz)", "land (judge only)") : tr("land (sem conferência)", "land (no check)")))
                    + (mode == .pr ? tr(", abre PR", ", opens a PR") : "")
                if mode == .pr { prs.append(s.id) }
                if !g.strong { if g.judge { judgeOnly.append(s.id) } else { noCheck.append(s.id) } }
            }
            info.append("• " + q(s.id, 30) + " " + c)
            if let f = s.onFail {
                let max: String
                switch f.max {
                case .unlimited:
                    max = tr("sem limite", "no limit")
                    noLimit.append(s.id)
                case .count(let n):
                    max = "\(n)"
                }
                info.append("• " + q(s.id, 30) + tr(" volta a \(q(f.goto, 30)) (até \(max), depois \(f.then.rawValue))", " goes back to \(q(f.goto, 30)) (up to \(max), then \(f.then.rawValue))"))
            }
        }
        let b = doc.budget
        var budget: [String] = []
        if let a = b.attempts { budget.append(tr("\(a) tentativas", "\(a) attempts")) }
        if let t = b.tokens { budget.append("tokens " + q(t, 20)) }
        if let m = b.minutes { budget.append("\(m) min") }
        if budget.isEmpty { red.append(tr("sem orçamento (tentativas, tokens, minutos)", "no budget (attempts, tokens, minutes)")) } else {
            info.append(tr("orçamento: ", "budget: ") + budget.joined(separator: ", "))
        }
        if doc.isContinuous {
            if let d = b.daily, !d.isEmpty { info.append(tr("teto diário: ", "daily cap: ") + q(d, 30)) } else { red.append(tr("sem teto diário", "no daily cap")) }
        }
        if let n = FabValidator.worstCaseTerminals(doc) { info.append(tr("terminais no pior caso: \(n)", "worst-case terminals: \(n)")) } else {
            red.append(tr("terminais no pior caso: sem teto", "worst-case terminals: no cap"))
        }
        if !noLimit.isEmpty { red.append(tr("voltas sem limite: ", "loops with no limit: ") + ids(noLimit)) }
        if !noAuthors.isEmpty { red.append(tr("fonte sem filtro de autores: ", "source with no author filter: ") + ids(noAuthors)) }
        if !judgeOnly.isEmpty { red.append(tr("land só por juiz: ", "land by judge only: ") + ids(judgeOnly)) }
        if !prs.isEmpty { red.append(prLine(prs, remote: remote)) }
        red += commandLines(commands)
        if !noCheck.isEmpty { red.append(tr("land sem conferência nem humano: ", "land with no check or human: ") + ids(noCheck)) }
        info.append(tr("Vale até ser parada; não é \"Sempre neste cercado\".", "Lasts until stopped; it is not \"Always in this paddock\"."))
        let reds = red.map { mark + String($0.prefix(190)) }
        var room = limit - reds.reduce(0) { $0 + $1.count + 1 } - 40
        var kept: [String] = [], dropped = 0
        for l in info {
            let line = String(l.prefix(200))
            if room >= line.count + 1 {
                kept.append(line)
                room -= line.count + 1
            } else {
                dropped += 1
            }
        }
        if dropped > 0 { kept.append(tr("… e mais \(dropped)", "… and \(dropped) more")) }
        return (kept + reds).joined(separator: "\n")
    }
}
