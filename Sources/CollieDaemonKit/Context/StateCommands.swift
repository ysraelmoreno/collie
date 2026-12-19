import Foundation
import CollieCore
import CollieProtocol

/// `state.set` / `state.show` (module 2, task 9). The state is the caller's active work's `AgentState`; the work always
/// comes from the calling terminal, never from an argument, so a terminal cannot read or write another work's state.
/// Behind the project's `context.state` (on by default; an explicit `false` turns it off): off, both answer "desligado" and no file is created.
/// Text is cut and cleaned by `StateStore` (`clamped`), never refused for being long.
extension CommandRouter {
    func stateCommand(_ r: Request, peer: pid_t, now: Date = Date()) async throws -> JSONValue {
        guard let me = try await principal(r, peer: peer) else {   // the app/admin has no work of its own
            throw ProtocolError(code: .notFound, message: tr("state: só um terminal com trabalho ativo", "state: only a terminal with an active work"))
        }
        guard contextStateOn(me) else {
            return .object(["output": .string(tr("desligado (context.state)", "off (context.state)")), "enabled": .bool(false)])
        }
        guard let w = try await work.active(terminal: me.id) else {
            throw ProtocolError(code: .notFound, message: tr("sem trabalho ativo neste terminal", "no active work in this terminal"))
        }
        let store = StateStore(root: config.paths.root)
        switch r.command {
        case "state.show":
            let s = store.load(work: w.id)
            return .object(["output": .string(s?.render(lang: L10n.current) ?? tr("sem estado ainda", "no state yet")), "enabled": .bool(true)])
        case "state.set":
            let goal = str(r, "goal"), next = str(r, "next"), decision = str(r, "decision"), done = str(r, "done")
            let failed = str(r, "failed"), ref = str(r, "ref")
            guard [goal, next, decision, done, failed, ref].contains(where: { $0?.isEmpty == false }) else {
                throw ProtocolError(code: .invalidArgs, message: tr("state set: nada para gravar (--goal, --decision, --done, --failed, --next, --ref)",
                                                                      "state set: nothing to write (--goal, --decision, --done, --failed, --next, --ref)"))
            }
            let saved = store.update(work: w.id, now: now) { s in
                if let goal, !goal.isEmpty { s.goal = goal }
                if let next, !next.isEmpty { s.next = next }
                if let decision, !decision.isEmpty { s.decisions.append(decision) }
                if let done, !done.isEmpty { s.done.append(done) }
                if let failed, !failed.isEmpty {   // "what::why"; no separator: all of it is the what
                    let p = failed.components(separatedBy: "::")
                    s.failed.append(.init(what: p[0], why: p.dropFirst().joined(separator: "::")))
                }
                if let ref, !ref.isEmpty { s.refs.append(Self.stateRef(ref)) }
            }
            guard saved else { throw ProtocolError(code: .internal, message: tr("state: não gravou", "state: not written")) }
            return .object(["output": .string("ok"), "enabled": .bool(true)])
        default:
            throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'")
        }
    }

    /// S8: the one reader of `context.state` for `state set/show`, the Stop advice and the rotation advice (the handoff
    /// applies the same rule): the working tree of the terminal's paddock repo, off for a folder paddock; a pasture terminal
    /// reads its project folder. The loop reads the switch once at `work run`, from the commit (an uncommitted edit reaches
    /// these first).
    func contextStateOn(_ me: TerminalRecord) -> Bool {
        let paddock = ws.paddocks.first { $0.id == me.paddockId }
        if paddock?.isFolder == true { return false }
        let root = paddock?.repoRoot ?? me.projectRoot ?? me.cwd
        return ContextSwitches.state(project: try? WorkConfigFile.config(root: URL(fileURLWithPath: root)).get())
    }

    /// `r-xxxxxxxx` is a result, 8 hex a memory, anything else a path; a malformed one is dropped by `clamped`.
    static func stateRef(_ s: String) -> AgentState.Ref {
        let r = ResultRef(id: s)
        if r.isValid { return .result(r) }
        let m = AgentState.Ref.memory(s)
        return m.isValid ? m : .path(s)
    }
}
