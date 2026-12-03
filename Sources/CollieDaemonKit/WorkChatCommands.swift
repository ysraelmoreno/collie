import Foundation
import CollieCore
import CollieProtocol

/// `work.chat.*` (the app alone): status questions answered from the registry (no tokens), anything else typed into one
/// agent — `@name`, else the work's Shepherd — whose reply comes back later as a chat message. Each message written is a
/// `work.chat` plugin event to the Work panels; each work store change a `work.changed`.
extension CommandRouter {
    /// "@Dev" alone; `WorkPanelModel.isPortuguese` knows its start in both languages (b4: "mandar", never broken by the rename).
    static func nothingToSend(after name: String) -> String { tr("Nada para mandar depois de @\(name).", "Nothing to send after @\(name).") }

    static let chatReplyTimeout: Duration = .seconds(1800)

    func chatCommand(_ r: Request) async throws -> JSONValue {
        switch r.command {
        case "work.chat.send": return try await chatSend(r)
        case "work.chat.history":
            let before = try str(r, "before").map { s throws(ProtocolError) in
                guard let id = UUID(uuidString: s) else { throw ProtocolError(code: .notFound, message: tr("Mensagem não encontrada.", "Message not found.")) }
                return id
            }
            let limit = Int(try num(r, "limit", max: 200) ?? 50)
            return try isoJSON(try await chat.page(before: before, limit: limit))
        case "work.chat.clear":
            try await chat.clear()
            return .object([:])
        case "work.approvals": return try isoJSON(await asks.approvals())
        case "work.approve":
            guard let id = UUID(uuidString: try need(r, "id")) else { throw ProtocolError(code: .invalidArgs, message: tr("Aprovação inválida.", "Invalid approval.")) }
            return try await approve(id, allow: flag(r, "allow"))
        case "work.approval.dismiss":   // nothing is typed: the user looks at the terminal
            guard let id = UUID(uuidString: try need(r, "id")) else { throw ProtocolError(code: .invalidArgs, message: tr("Aprovação inválida.", "Invalid approval.")) }
            return .object(["dismissed": .bool(await asks.dismissApproval(id))])
        default: throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'")
        }
    }

    private func chatSend(_ r: Request) async throws -> JSONValue {
        let text = (str(r, "text") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ProtocolError(code: .invalidArgs, message: tr("Mensagem vazia.", "Message is empty.")) }
        guard text.count <= ChatMessage.maxText else {
            throw ProtocolError(code: .invalidArgs, message: tr("A mensagem passa de 8 000 caracteres.", "The message is over 8,000 characters."))
        }
        var w: Work?
        if let s = str(r, "work") {
            guard let id = UUID(uuidString: s), let found = try await work.get(id) else {
                throw ProtocolError(code: .notFound, message: tr("Trabalho não encontrado.", "Work not found."))
            }
            w = found
        }
        let user = ChatMessage(role: .user, workId: w?.id, text: text)
        func reply(_ t: String) async throws -> JSONValue {
            try await post(user)
            try await post(ChatMessage(role: .collie, workId: w?.id, text: t, replyTo: user.id))
            return .object(["messageId": .string(user.id.uuidString.lowercased()), "queued": .bool(false)])
        }

        var names: [UUID: String] = [:]
        for t in ws.terminals { names[t.id] = t.name }
        for f in ws.paddocks { names[f.id] = f.name }

        // "?": a free question to the on-device assistant (before status phrases and @name); its answer is never typed anywhere
        if text.hasPrefix("?") {
            let question = text.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { throw ProtocolError(code: .invalidArgs, message: tr("Nada para perguntar depois de ?.", "Nothing to ask after ?.")) }
            if case .unavailable(let why) = await assistant.status() {
                return try await reply(tr("Perguntas livres precisam do macOS 26 com Apple Intelligence ligada (\(why)).", "Free questions need macOS 26 with Apple Intelligence turned on (\(why))."))
            }
            try await post(user)
            let store = work, view = WorkRegistryView(works: { try await store.list(includeClosed: true) }, names: names,
                                                      badges: await hub.currentBadges)
            let workId = w?.id, userId = user.id
            Task { [weak self] in
                guard let self else { return }
                let a = await assistant.answer(question: question, selected: workId, registry: view)
                let text = a.text.map { tr("Assistente: ", "Assistant: ") + $0 } ?? Self.questionFailure(a.reason ?? tr("o modelo não respondeu", "the model did not answer"))
                do { try await post(ChatMessage(role: .collie, workId: workId, text: text, replyTo: userId)) }
                catch { workLog("chat: \((error as? ProtocolError)?.message ?? "\(error)")") }
            }
            return .object(["messageId": .string(user.id.uuidString.lowercased()), "queued": .bool(true)])
        }

        if let q = StatusQuestion.match(text) {
            guard q != .summary || w != nil else { return try await reply(tr("Escolha um trabalho para ver o resumo.", "Pick a work to see its summary.")) }
            return try await reply(try await statusAnswer(q, w))
        }

        let target: TerminalRecord, prompt: String
        if text.hasPrefix("@") {
            let word = text.dropFirst().prefix { !$0.isWhitespace }
            let rest = text.dropFirst(1 + word.count).trimmingCharacters(in: .whitespacesAndNewlines)
            var name = String(word)
            while let c = name.last, ",.:;!?".contains(c) { name.removeLast() }   // "@Dev, faz isso"
            let hits = ws.terminals.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            guard hits.count <= 1 else { return try await reply(tr("Mais de um terminal se chama \(name).", "More than one terminal is named \(name).")) }
            guard !name.isEmpty, let t = hits.first else { return try await reply(tr("Não conheço \(name).", "I don't know \(name).")) }
            guard !rest.isEmpty else { throw ProtocolError(code: .invalidArgs, message: Self.nothingToSend(after: name)) }
            (target, prompt) = (t, rest)
        } else if let w {
            guard let own = ws.terminals.first(where: { $0.id == w.terminalId }) else {
                return try await reply(tr("O terminal deste trabalho não existe mais.", "This work's terminal no longer exists."))
            }
            let shepherd = own.isShepherd ? own : ConnectionGraph.reachable(from: own.id, in: ws)
                .filter(\.isShepherd).min { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            (target, prompt) = (shepherd ?? own, text)
        } else {
            return try await reply(tr("Escolha um trabalho ou comece com @nome.", "Pick a work or start with @name."))
        }

        guard await registry.process(target.id)?.isRunning == true else { return try await reply(tr("\(target.name) não está rodando.", "\(target.name) is not running.")) }
        // a pasted text ends with Enter: at an approval prompt that Enter would answer it blindly
        if await hub.currentBadges[target.id] == .attention {
            return try await reply(tr("\(target.name) está esperando uma aprovação; responda o pedido primeiro.", "\(target.name) is waiting for an approval; answer the request first."))
        }
        var sent = user; sent.terminal = target.name
        try await deliver(sent, to: target, prompt: prompt)
        return .object(["messageId": .string(user.id.uuidString.lowercased()), "queued": .bool(true)])
    }

    /// A status question's answer (the chat's and `work.status`'s): from the registry, no tokens, nothing typed.
    /// `w` nil: all open works (`summary` needs one).
    func statusAnswer(_ q: StatusQuestion, _ w: Work?) async throws -> String {
        if q == .summary, let w {
            return WorkSummary.make(w, terminalAlive: await registry.process(w.terminalId)?.isRunning == true, now: Date()).markdown(boldTitle: true)
        }
        var names: [UUID: String] = [:]
        for t in ws.terminals { names[t.id] = t.name }
        for f in ws.paddocks { names[f.id] = f.name }
        let works = if let w { [w] } else { try await work.list(includeClosed: false) }
        return WorkStatusText.answer(q, works: works, names: names, badges: await hub.currentBadges, now: Date())
    }

    /// The delivery part of a chat message (the app's work chat and the phone's `agent.ask`): `sent` (the user's
    /// message to `target`) posted, then `prompt` asked as the user in the background; the agent's reply, or why there
    /// is none, posted as its answer. `delivered`: the prompt was typed; `failed`: it never will be (why).
    func deliver(_ sent: ChatMessage, to target: TerminalRecord, prompt: String,
                 delivered: (@Sendable () -> Void)? = nil, failed: (@Sendable (String) -> Void)? = nil) async throws {
        try await post(sent)
        let id = target.id, name = target.name, workId = sent.workId
        final class Typed: @unchecked Sendable { let lock = NSLock(); var yes = false }   // delivered: a later timeout is "no reply", not "failed"
        let typed = Typed()
        let onDelivered: @Sendable () -> Void = { typed.lock.withLock { typed.yes = true }; delivered?() }
        Task { [weak self] in
            guard let self else { return }
            let answer: ChatMessage
            // a reply arriving after the timeout is dropped: the turn holds its slot until it ends, but nobody waits for it
            do {
                let a = try await asks.askAsUser(to: id, prompt: prompt, timeout: Self.chatReplyTimeout, onDelivered: onDelivered)
                answer = ChatMessage(role: .agent, workId: workId, terminal: name, text: a.output, replyTo: sent.id)
            } catch {
                let text = (error as? ProtocolError) == AskCoordinator.awaitingApproval(name)
                    ? tr("\(name) está esperando uma aprovação; a mensagem não foi enviada.", "\(name) is waiting for an approval; the message was not sent.")
                    : tr("\(name) não respondeu (\(Self.reason(error))).", "\(name) did not answer (\(Self.reason(error))).")
                if !typed.lock.withLock({ typed.yes }) { failed?(Self.reason(error)) }
                answer = ChatMessage(role: .collie, workId: workId, terminal: name, text: text, replyTo: sent.id)
            }
            do { try await post(answer) } catch { workLog("chat: \((error as? ProtocolError)?.message ?? "\(error)")") }
        }
    }

    /// `work.approve`: `{sent, reason?, code?}`; the chat gets "Aprovado"/"Negado" once the prompt is answered, plus
    /// ` do <from>` when a paired phone answered ("Aprovado do iPhone de Ana (Tailscale)"). `code` (stale, unknown,
    /// failed) is the stable form of `reason` (remote API spec, "Wire details").
    func approve(_ id: UUID, allow: Bool, from: String? = nil) async throws -> JSONValue {
        func result(_ sent: Bool, _ reason: String? = nil, _ code: String? = nil) -> JSONValue {
            var o: [String: JSONValue] = ["sent": .bool(sent)]
            if let reason { o["reason"] = .string(reason) }
            if let code { o["code"] = .string(code) }
            return .object(o)
        }
        let a: Approval, sent: Bool
        switch await asks.approve(id, allow: allow) {
        case .stale: return result(false, tr("pedido não está mais pendente", "request is no longer pending"), "stale")
        case .unknown: return result(false, tr("saída demais para conferir; olhe o terminal", "too much output to check; look at the terminal"), "unknown")
        case .failed: return result(false, tr("o terminal não recebeu a resposta", "the terminal did not receive the answer"), "failed")
        case .sent(let x): (a, sent) = (x, true)
        case .dismissed(let x): (a, sent) = (x, false)
        }
        await hub.answered(a.terminalId)
        try await post(ChatMessage(role: .collie, workId: try? await work.active(terminal: a.terminalId)?.id, terminal: a.terminal,
                                   text: (allow ? "Aprovado" : "Negado") + (from.map { " do \($0)" } ?? "")))
        return result(sent)
    }

    /// ApprovalTracker: a new prompt gets the badge, "‹terminal› pede permissão: ‹…›" in the chat and `work.approval
    /// {approval}` to the panels; the same one changed (redrawn, restored) the badge and the event only; one cleared
    /// (answered) `work.approval {terminalId, cleared: true}`, so the panels drop its card.
    func approvalChanged(_ e: ApprovalEvent) async {
        switch e {
        case .raised(let a): await approvalRaised(a)
        case .updated(let a):
            await hub.approvalRaised(a)
            do { await emitToWorkPanels("work.approval", .object(["approval": try isoJSON(a)])) }
            catch { workLog("approval: \((error as? ProtocolError)?.message ?? "\(error)")") }
        case .cleared(let t):
            await hub.approvalCleared(t)
            await emitToWorkPanels("work.approval", .object(["terminalId": .string(t.uuidString.lowercased()), "cleared": .bool(true)]))
        }
    }

    private func approvalRaised(_ a: Approval) async {
        await hub.approvalRaised(a)
        let line = a.kind == .menu ? a.reason : a.prompt.split(separator: "\n").last.map(String.init) ?? a.reason
        let text = a.kind == .unknown
            ? tr("\(a.terminal) pode estar esperando você (saída demais para conferir); olhe o terminal.", "\(a.terminal) may be waiting for you (too much output to check); look at the terminal.")
            : tr("\(a.terminal) pede permissão: \(line)", "\(a.terminal) asks for permission: \(line)")
        do {
            try await post(ChatMessage(role: .collie, workId: try? await work.active(terminal: a.terminalId)?.id, terminal: a.terminal,
                                       text: text))
            await emitToWorkPanels("work.approval", .object(["approval": try isoJSON(a)]))
        } catch { workLog("approval: \((error as? ProtocolError)?.message ?? "\(error)")") }
    }

    /// `work.rerail`: types `RerailText.block` into `t` through `inject` (same FIFO and readiness gate as `ask`, never
    /// into a pending approval), then "Recoloquei ‹t› no trilho." and the block in the chat. `wait: false` (a Shepherd on
    /// itself, mid-turn): queued without waiting, so its own tool call can't hold the turn the inject waits for.
    /// Refused at once when `t` shows an approval prompt, or does not take a paste as one prompt (a shell, a program
    /// without bracketed paste: each line would run). A Shepherd's own rerail is queued once at a time.
    func rerail(_ t: TerminalRecord, _ w: Work, now: Date, wait: Bool) async throws -> JSONValue {
        let block = RerailText.block(w, now: now), id = t.id, name = t.name
        let atApproval = ProtocolError(code: .unavailable, message: tr("\(name) está pedindo aprovação; recolocar no trilho depois de responder", "\(name) is asking for approval; put back on track after answering"))
        guard await !asks.hasPendingApproval(id) else { throw atApproval }
        // ponytail: paste mode as of now; an agent that turns it off before the queued block is written still gets it
        guard t.preset != .shell, await asks.pasteEnabled(id) else {
            throw ProtocolError(code: .unavailable, message: tr("\(name) não aceita colar texto com segurança; recolocar no trilho só em agentes", "\(name) does not accept pasted text safely; put back on track only in agents"))
        }
        let result = JSONValue.object(["injected": .bool(wait), "chars": .number(Double(block.count))])
        func run() async throws(ProtocolError) {
            do { try await asks.inject(to: id, prompt: block) } catch {
                guard error == AskCoordinator.awaitingApproval(name) else { throw error }
                throw atApproval
            }
            do { try await post(ChatMessage(role: .collie, workId: w.id, terminal: name, text: tr("Recoloquei \(name) no trilho.\n\n", "I put \(name) back on track.\n\n") + block)) }
            catch { workLog("rerail: \((error as? ProtocolError)?.message ?? "\(error)")") }
        }
        if wait { try await run() } else {
            guard selfRerails.insert(id).inserted else { return result }   // one already queued: it carries the same state
            Task {
                do { try await run() } catch { workLog("rerail \(name): \((error as? ProtocolError)?.message ?? "\(error)")") }
                selfRerails.remove(id)
            }
        }
        return result
    }


    /// The chat line for a free question the assistant did not answer.
    static func questionFailure(_ reason: String) -> String {
        reason == WorkAssistant.busy ? reason
            : tr("O assistente não respondeu (\(reason == "timeout" ? "o modelo demorou mais de 20 s" : reason)).", "The assistant did not answer (\(reason == "timeout" ? "the model took more than 20 s" : reason)).")
    }

    /// Why an agent did not answer, for the chat.
    static func reason(_ e: any Error) -> String {
        guard let p = e as? ProtocolError else { return tr("erro interno", "internal error") }
        switch p.code {
        case .timeout:
            return p.message.contains(ErrorTag.promptNotDelivered) || p.message.contains(ErrorTag.notAcceptingInput)
                ? tr("a mensagem não foi entregue", "the message was not delivered") : tr("sem resposta em 30 min", "no answer in 30 min")
        case .notRunning: return tr("o terminal parou", "the terminal stopped")
        default: return tr("erro interno", "internal error")
        }
    }

    /// Written to the chat, then `work.chat {message}` to every Work panel.
    private func post(_ m: ChatMessage) async throws {
        try await chat.append(m)
        asks.changed.fire()   // p3-5: a chat line is a change (tests re-check on it, not on a timer)
        await emitToWorkPanels("work.chat", .object(["message": try isoJSON(m)]))
    }

    /// The work store wrote work `id` (`WorkStore.onChange`).
    func workChanged(_ id: UUID) async {
        await emitToWorkPanels("work.changed", .object(["workId": .string(id.uuidString.lowercased())]))
        await hub.emit(.work(id, paddock: (try? await work.get(id))?.paddockId))   // the app's Trilho re-reads work.status
        await keepSummary(id)
        // every close (done, removed, merge/land) passes here: its injected memories get the outcome
        // a work gone from the store drops its injections too
        do {
            if let w = try await work.get(id) {
                if w.closedAt != nil { await memory.scores.outcome(work: id, merged: w.closedBy == "merge") }
            } else { await memory.scores.outcome(work: id, merged: false) }
        } catch {}   // unreadable store: decided on its next change
    }

    /// A work that just closed keeps its deterministic summary in its repo's Memory as an unreviewed decision
    /// (`memory.review` approves it). The subject is fixed per work, so closing again supersedes the earlier one.
    /// Never waits on the model; a failure is logged and told in the chat, the close stays.
    func keepSummary(_ id: UUID) async {
        guard let w = try? await work.get(id), let closedAt = w.closedAt else { savedClose[id] = nil; return }   // reopened or gone
        guard savedClose[id] != closedAt else { return }
        savedClose[id] = closedAt   // set before any await: one save per close
        memory.events.emit(MemoryEvent(type: .workClosed, terminal: w.terminalId, work: id, lot: w.lotId ?? ws.lot(of: w.terminalId)?.id,
                                       reason: w.closedBy, merged: w.closedBy == "merge"))
        let removedCwd = closeCwd.removeValue(forKey: id)
        func decided(_ d: String, _ why: String? = nil) {
            summaryDecisions.append(d)
            if let why { workLog("summary \(id.uuidString.lowercased()): \(why)") }
        }
        // DX backlog 8: plain notes ("Context compacted") and jobs alone make a summary of noise
        guard !w.tasks.isEmpty || !w.commits.isEmpty || w.notes.contains(where: \.decision) else { return decided("empty", "empty work, not saved") }
        let paddock = ws.paddocks.first { $0.id == w.paddockId }
        // the terminal's cwd (v1 memory resolves its git root); a removed terminal leaves its cwd, else its paddock's worktree
        guard let cwd = ws.terminals.first(where: { $0.id == w.terminalId })?.cwd ?? removedCwd ?? paddock?.path else {
            return decided("no-repo", "terminal has no directory, not saved")
        }
        let repo = await memory.repo(for: cwd)
        guard repo.root != nil else { return decided("no-repo", "no repository, not saved") }
        let alive = await registry.process(w.terminalId)?.isRunning == true
        let body = WorkSummary.make(w, terminalAlive: alive, now: Date(), escape: false).markdown()
        do {
            _ = try await saveMemory(.decision, scope: paddock != nil ? .paddock : .project,
                                     subject: "trabalho \(w.id.uuidString.prefix(8).lowercased())", title: "Resumo: \(RerailText.clean(w.title))",
                                     body: body, path: nil, repo: repo, paddock: paddock?.name, origin: "Collie (resumo)")
            decided("saved")
        } catch {
            decided("failed", (error as? ProtocolError)?.message ?? "\(error)")
            do { try await post(ChatMessage(role: .collie, workId: w.id, terminal: nil, text: tr("Não consegui guardar o resumo de \(RerailText.clean(w.title)) na Memória.", "I could not save the summary of \(RerailText.clean(w.title)) to Memory."))) }
            catch { workLog("chat: \((error as? ProtocolError)?.message ?? "\(error)")") }
        }
    }

    private func emitToWorkPanels(_ name: String, _ payload: JSONValue) async {
        for p in ws.panels where p.pluginId == "work" { await pluginEmitted(panel: p.id, name: name, payload: payload) }
    }
}

/// The "recolocar no trilho" block: only the live state of a work (open and in-progress tasks, running jobs, the 5 newest
/// decisions), Portuguese, at most `limit` characters. Titles come from agents: control/newline characters become spaces.
enum RerailText {
    static let limit = 2000
    private static let maxItem = 120

    static func clean(_ x: String, max: Int = maxItem) -> String {
        let c = plain(x).trimmingCharacters(in: .whitespaces)
        return c.count > max ? String(c.prefix(max)) + "…" : c
    }

    /// `x` on one line with nothing hidden in it: control and newline characters become spaces, format characters
    /// (bidi overrides, zero-width) are dropped, so what the agent reads is what the chat shows. Not trimmed, not cut.
    static func plain(_ x: String) -> String {
        String(String.UnicodeScalarView(x.unicodeScalars.filter { $0.properties.generalCategory != .format }.map { sc in
            CharacterSet.controlCharacters.contains(sc) || CharacterSet.newlines.contains(sc) ? " " : sc }))
    }

    static func block(_ w: Work, now: Date) -> String {
        let label: [JobKind: String] = [.subagent: tr("subagente", "subagent"), .shell: "shell"]
        let sections: [(String, [String])] = [
            (tr("Em andamento", "In progress"), w.tasks.filter { $0.state == .inProgress }.map { clean($0.title) }),
            (tr("Abertas", "Open"), w.tasks.filter { $0.state == .open }.map { clean($0.title) }),
            (tr("Rodando", "Running"), w.jobs.filter { $0.state == .running }.map { "\(label[$0.kind]!) \(clean($0.label))" }),
            (tr("Decisões recentes", "Recent decisions"), w.notes.filter(\.decision).suffix(5).map { clean($0.text) }),
        ]
        // ponytail: k items per section; over the limit, retry with fewer (k = 0 keeps only the counts)
        for k in [20, 8, 3, 1, 0] {
            var lines = [tr("[Collie] Estado atual do trabalho \"\(clean(w.title).replacingOccurrences(of: "\"", with: "'"))\" — considere encerrado tudo o que não está aqui.", "[Collie] Current state of the work \"\(clean(w.title).replacingOccurrences(of: "\"", with: "'"))\" — consider everything not listed here as closed.")]
            for (head, items) in sections where !items.isEmpty {
                lines.append("\(head):")
                lines += items.prefix(k).map { "- " + $0 }
                if items.count > k { lines.append(tr("- … e mais \(items.count - k)", "- … and \(items.count - k) more")) }
            }
            lines.append(tr("Continue a partir daqui. Ao adiar use `collie work task defer`, ao desistir `collie work task drop`.", "Continue from here. To defer use `collie work task defer`, to give up `collie work task drop`."))
            let text = lines.joined(separator: "\n")
            if text.count <= limit || k == 0 { return text }
        }
        return ""   // unreachable: k == 0 returns
    }
}
