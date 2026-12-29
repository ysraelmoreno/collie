import Foundation
import CollieCore

/// C5 + D8: the counters plus the last context size feed the pure `RotationPolicy`; `execute` runs a rotation safely.
/// Rotation acts on agent-driven sessions only (a loop's attempt agent, a non-Shepherd `summon`); an interactive session
/// (a Shepherd, a terminal the owner made) gets the advice (`ContextAdvice`), never a restart.
enum RotationDriver {
    /// The loop guard: at most this many rotations per task (a loop's task, a summon's terminal), and a fresh session works
    /// `minTurnsBetween` turns before it may rotate again, so a wrong count can never rotate without end.
    static let maxPerTask = 2, minTurnsBetween = 2
    /// Codex has no tool hook or transcript: PTY output bytes since spawn stand in for context size.
    /// ponytail: coarse (build output fills the scrollback without filling the context); calibrate at the baseline (W0.1).
    static let codexPTYBytes = 4 << 20

    /// One literal, not config (YAGNI). `Int.max` = this agent has no such signal.
    static func limits(agent: String) -> RotationLimits {
        switch agent {
        case "claude": RotationLimits(contextTokens: ContextAdvice.warn, turns: .max, toolCalls: .max)
        case "cursor": RotationLimits(contextTokens: .max, turns: 12, toolCalls: 40)
        case "codex": RotationLimits(contextTokens: .max, turns: 12, toolCalls: .max)
        default: RotationLimits(contextTokens: .max, turns: 40, toolCalls: .max)
        }
    }

    static func evaluate(agent: String, contextTokens: Int?, turns: Int?, toolCalls: Int?, ptyBytes: Int?) -> RotationDecision {
        let l = limits(agent: agent)
        // Codex's PTY proxy is reported as size
        let size = contextTokens ?? (agent == "codex" && (ptyBytes ?? 0) >= codexPTYBytes ? l.contextTokens : nil)
        return RotationPolicy.decide(contextTokens: size, turns: turns, toolCalls: toolCalls, limits: l)
    }

    /// Who drives the session. A sub-Shepherd counts as interactive: the owner may be typing there.
    enum Session: String, Sendable { case loop, summon, interactive }

    static func session(isShepherd: Bool, summonedBy: UUID?, loop: Bool) -> Session {
        if loop { return .loop }
        return !isShepherd && summonedBy != nil ? .summon : .interactive
    }

    /// Why a due rotation did not run: the `contextRotation` metric's `mode`.
    enum Skip: String, Sendable { case interactive, engineOff, maxPerTask, tooSoon, askPending, stateNotWritten, restartFailed }

    enum Outcome: Equatable, Sendable {
        case none
        case rotated(RotationReason)
        case skipped(RotationReason, Skip)
    }

    /// The order is the contract: the guard, then the state, then the restart. A state that is not written never restarts
    /// (nothing is lost); an interactive session or the engine off never even writes. `rotations`: this task's so far;
    /// `turnsSinceStart`: the current session's (its counters restart with each fresh session).
    static func execute(_ d: RotationDecision, session: Session, turnsSinceStart: Int, rotations: Int,
                        engineOn: Bool, isolation: isolated (any Actor)? = #isolation,
                        saveState: () async -> Bool, restart: () async -> Bool) async -> Outcome {
        guard d.rotate else { return .none }
        let reason = d.reason ?? .manual
        if !engineOn { return .skipped(reason, .engineOff) }
        if session == .interactive { return .skipped(reason, .interactive) }
        if rotations >= maxPerTask { return .skipped(reason, .maxPerTask) }
        if rotations > 0, turnsSinceStart < minTurnsBetween { return .skipped(reason, .tooSoon) }
        guard await saveState() else { return .skipped(reason, .stateNotWritten) }
        return await restart() ? .rotated(reason) : .skipped(reason, .restartFailed)
    }

    /// C5 before module 3 covers a summon: the first prompt of the fresh session. The previous session is gone, so the packet
    /// says why, what it was last asked and what it last said (both scrubbed and cut by the caller), then the rendered state.
    /// The summoner does not remember to resend anything (`summonerNotice` tells it), so this has to be enough to go on.
    static func summonPacket(reason: RotationReason, state: String?, lastRequest: String? = nil, lastReply: String? = nil) -> String {
        let why = reasonText(reason)
        var parts = [tr("[collie] Sessão nova (rotação: \(why)): a anterior foi encerrada, você continua o mesmo trabalho sem a conversa dela.",
                        "[collie] New session (rotation: \(why)): the previous one was closed, you carry on the same work without its conversation.")]
        if let r = lastRequest, !r.isEmpty { parts.append(tr("Último pedido que você recebeu: «\(r)»", "The last request you got: «\(r)»")) }
        if let r = lastReply, !r.isEmpty { parts.append(tr("O fim da sua última resposta: «\(r)»", "The end of your last reply: «\(r)»")) }
        parts.append(tr("O estado salvo está abaixo; a passagem de turno completa: collie work handoff. Quem pediu não sabe do reinício: se a próxima mensagem depender de algo que você não tem, diga o que falta em vez de supor. Agora responda só \"ok\".",
                        "The saved state is below; the full handoff: collie work handoff. Whoever asked does not know about the restart: if the next message depends on something you do not have, say what is missing instead of guessing. Now reply only \"ok\"."))
        let base = parts.joined(separator: "\n")
        guard let state, !state.isEmpty else { return base }
        return base + "\n\n" + state
    }

    /// The line typed to the summoner once its helper was restarted: data, not an instruction to change course.
    static func summonerNotice(name: String, reason: RotationReason) -> String {
        let why = reasonText(reason)
        return tr("[collie] \(name) foi reiniciado (rotação: \(why)): sessão nova, sem a conversa anterior. Ele recebeu o estado, o último pedido e o fim da última resposta. Se o próximo pedido depender de mais contexto, inclua esse contexto na mensagem.",
                  "[collie] \(name) was restarted (rotation: \(why)): a new session without the earlier conversation. It got the state, the last request and the end of its last reply. If the next request depends on more context, put that context in the message.")
    }

    private static func reasonText(_ reason: RotationReason) -> String {
        switch reason {
        case .contextSize: tr("contexto grande", "large context")
        case .toolCallCount: tr("muitas chamadas de ferramenta", "many tool calls")
        case .turnCount: tr("muitos turnos", "many turns")
        case .manual: tr("pedido", "requested")
        }
    }
}

extension CommandRouter {
    /// The signals of `me`'s session now: turns and tool calls (`counters`), the last call's context (Claude, from the
    /// transcript of its last Stop) and the PTY bytes (Codex).
    func rotationSignals(_ me: TerminalRecord) async -> (agent: String, decision: RotationDecision, turns: Int, tools: Int, pty: Int?) {
        let agent = Self.agentName(me), turns = counters.turns(me.id), tools = counters.tools(me.id)
        let pty = agent == "codex" ? await registry.process(me.id)?.outputBytes : nil
        var tokens: Int?
        if agent == "claude", let transcript = conversations.transcripts[me.id] {
            let dir = await projectsDir(me)
            tokens = try? await UnixSocketClient.offPool({ ContextAdvice.lastContext(transcript, projectsDir: dir) })
        }
        return (agent, RotationDriver.evaluate(agent: agent, contextTokens: tokens, turns: turns, toolCalls: tools, ptyBytes: pty), turns, tools, pty)
    }

    /// The `contextRotation` metric, one line per rotation and per skipped one (numbers only): `reason` the signal,
    /// `mode` rotated|advice|a `Skip`, `where` the session kind, `ok` it rotated; `messages` turns, `hits` tool calls,
    /// `bytes` PTY output (Codex).
    func emitRotation(_ tid: UUID, agent: String, session: RotationDriver.Session, reason: RotationReason, mode: String,
                      turns: Int, tools: Int, pty: Int?, work: UUID? = nil) {
        memory.events.emit(MemoryEvent(type: .contextRotation, terminal: tid, work: work, agent: agent, bytes: pty, where: session.rawValue,
                                       hits: tools, ok: mode == "rotated", reason: reason.rawValue, messages: turns, mode: mode))
    }

    @discardableResult
    private func record(_ o: RotationDriver.Outcome, _ me: TerminalRecord, _ s: (agent: String, decision: RotationDecision, turns: Int, tools: Int, pty: Int?),
                        session: RotationDriver.Session, work: UUID?) -> RotationDriver.Outcome {
        switch o {
        case .none: break
        case .rotated(let r): emitRotation(me.id, agent: s.agent, session: session, reason: r, mode: "rotated", turns: s.turns, tools: s.tools, pty: s.pty, work: work)
        case .skipped(let r, let why): emitRotation(me.id, agent: s.agent, session: session, reason: r, mode: why.rawValue, turns: s.turns, tools: s.tools, pty: s.pty, work: work)
        }
        return o
    }

    /// D8, a summon: at the end of its turn, past a limit, the state is written (its active work's, else one keyed by the
    /// terminal), then the terminal is relaunched in place (same id and name, so leashes and the summoner's `ask` keep
    /// pointing at it) with a fresh session, whose first prompt is the packet. Never while an ask is queued for it.
    /// `decide`/`restart`: tests.
    @discardableResult
    func summonRotation(_ tid: UUID, now: Date = Date(), decide: RotationDecision? = nil,
                        restart: ((TerminalRecord, String) async -> Bool)? = nil,
                        notify: (@Sendable (UUID, String) async -> Void)? = nil) async -> RotationDriver.Outcome {
        guard let me = ws.terminals.first(where: { $0.id == tid }),
              RotationDriver.session(isShepherd: me.isShepherd, summonedBy: me.summonedBy, loop: loopTerminalIds.contains(tid)) == .summon else { return .none }
        var s = await rotationSignals(me)
        if let decide { s.decision = decide }
        guard s.decision.rotate else { return .none }
        let queued = await asks.queued(tid), busy = await asks.isBusy(tid)
        if queued > 0 || busy {
            return record(.skipped(s.decision.reason ?? .manual, .askPending), me, s, session: .summon, work: nil)
        }
        let key = tid.uuidString, work = (try? await work.active(terminal: tid))?.id
        let store = StateStore(root: config.paths.root), stateKey = work ?? tid
        let last = lastTurn[tid]
        let secrets = await auth.secrets()
        func clean(_ t: String?) -> String? {
            guard let t else { return nil }
            let c = LotBoards.scrub(t, secrets: secrets).split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return c.isEmpty ? nil : c
        }
        let request = clean(await asks.lastRequestText(tid)), reply = clean(last.map { String($0.suffix(300)) })
        let o = await RotationDriver.execute(s.decision, session: .summon, turnsSinceStart: s.turns, rotations: counters.rotations(key), engineOn: config.contextEngine,
                                             saveState: {
            store.update(work: stateKey, now: now) { st in
                if st.next.isEmpty, let last, !last.isEmpty { st.next = tr("continuar de: ", "continue from: ") + String(last.suffix(160)) }
            }
        }, restart: {
            let packet = RotationDriver.summonPacket(reason: s.decision.reason ?? .manual, state: store.load(work: stateKey)?.render(lang: L10n.current),
                                                     lastRequest: request, lastReply: reply)
            if let restart { return await restart(me, packet) }
            return await self.relaunchFresh(me, packet: packet)
        })
        if case .rotated(let reason) = o {
            counters.rotated(key)
            // the summoner knows nothing of the restart: tell it, off this call (the line waits for the summoner to be quiet)
            if let by = me.summonedBy, ws.terminals.contains(where: { $0.id == by }) {
                let line = RotationDriver.summonerNotice(name: me.name, reason: reason)
                if let notify { await notify(by, line) } else { Task { [asks] in try? await asks.inject(to: by, prompt: line, afterQuiet: true) } }
            }
        }
        Debug.mark("ctx.rotation", ["outcome": Debug.caseName(o), "session": "summon", "terminal": tid.uuidString])   // #27
        return record(o, me, s, session: .summon, work: work)
    }

    /// Relaunched in place with no resume (a fresh conversation), then the packet typed once it is quiet.
    private func relaunchFresh(_ t: TerminalRecord, packet: String) async -> Bool {
        do { try reserve(t.name) } catch { return false }
        defer { launching.remove(t.name.lowercased()) }
        do { _ = try await relaunch(t, resume: false) } catch { return false }
        try? await asks.inject(to: t.id, prompt: packet, afterQuiet: true)
        return true
    }

    /// D8, the loop's side (NATIVE-1 wires it into the attempt machine): at the attempt's turn boundary (the turn ended with
    /// no commit, where the nudge would go), past a limit, the work's state is written. `.rotated`: the state is on disk and
    /// the attempt goes on with a fresh agent (dismiss, summon, ask the new task packet), the attempt not counted; anything
    /// else: carry on as before (the nudge). The restart itself is the attempt machine's, so it is never done here.
    /// `agent` must be a loop terminal (`noteLoopTerminal`); any other is interactive and never rotates. `decide`: tests.
    func loopRotation(agent: UUID, work: UUID, task: String, now: Date = Date(), decide: RotationDecision? = nil) async -> RotationDriver.Outcome {
        guard let me = ws.terminals.first(where: { $0.id == agent }) else { return .none }
        var s = await rotationSignals(me)
        if let decide { s.decision = decide }
        let session: RotationDriver.Session = loopTerminalIds.contains(agent) ? .loop : .interactive
        let key = "\(work.uuidString)|\(task)", store = StateStore(root: config.paths.root)
        let o = await RotationDriver.execute(s.decision, session: session, turnsSinceStart: s.turns, rotations: counters.rotations(key), engineOn: config.contextEngine,
                                             saveState: { store.update(work: work, now: now) { _ in } }, restart: { true })
        if case .rotated = o { counters.rotated(key) }
        Debug.mark("ctx.rotation", ["outcome": Debug.caseName(o), "session": Debug.caseName(session), "terminal": agent.uuidString])   // #27
        return record(o, me, s, session: session, work: work)
    }
}
