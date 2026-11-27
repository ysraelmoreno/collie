import Foundation
import CollieCore
import CollieProtocol

/// h4 `guard.hook` (terminal only, always ok): Claude's PreToolUse (`pretool`), Stop (`stop`) and UserPromptSubmit
/// (`prompt`) against the harness of the `collie-work.json` committed at HEAD. Answers `{kind, text?}` (`HarnessHook.Reply`);
/// the hook prints it. A Claude terminal only: the others answer `none`. Any failure is `none` (the agent goes on).
extension CommandRouter {
    func harnessHook(_ r: Request, from tid: UUID) async -> JSONValue {
        let reply = await harnessReply(r, from: tid)
        var o: [String: JSONValue] = ["kind": .string(reply.kind)]
        if let t = reply.text { o["text"] = .string(t) }
        return .object(o)
    }

    private func harnessReply(_ r: Request, from tid: UUID) async -> HarnessHook.Reply {
        guard let me = ws.terminals.first(where: { $0.id == tid }), !reviewerHooksBare(me),
              let event = HarnessHook.Event(rawValue: str(r, "event") ?? ""),
              event.isCursor ? CommandRouter.agentName(me) == "cursor" : AgentLaunch.isClaude(me),
              let payload = str(r, "payload").map({ Data($0.utf8) }), payload.count <= HarnessHook.maxPayload,
              let root = try? await projectRoot(of: me) else { return .none }
        let loopRunning = await harnessLoopRunning(me)
        let loaded = await harnessLoaded(me, root: root).loaded
        let key = "\(tid.uuidString)/\(HookPayload.sessionId(stdinJSON: payload) ?? "-")"
        if harnessSessions.count > 500 { harnessSessions.removeAll() }
        let before = harnessSessions[key] ?? HarnessHook.Session()
        var session = before
        let run = harnessRun ?? harnessRunner(for: me, in: root)
        let reply: HarnessHook.Reply
        switch event {
        case .pretool:
            let passed = await harnessCheckPassed(tid, root: root, loaded: loaded, command: Self.bashCommand(payload))
            reply = await HarnessHook.pretool(payload: payload, loaded: loaded, loopRunning: loopRunning, root: root.path,
                                              session: &session, checkPassed: passed,
                                              ask: harnessAsk ?? { _ in nil })   // ponytail: no app card yet, an `ask` is refused
        case .stop:
            // hb5: the turn's files by state diff; the write tools' list (read before `plugin.hook` `stop` takes it) only orders them
            let files = loopRunning || loaded.config?.harness?.turnEnd == nil ? [] : await harnessTurnFiles(tid, root: root, hint: pluginTurn.peek(tid))
            // hc4: protected files against the harness base, whoever wrote them
            let changed = await harnessProtectChanged(me, root: root, loaded: loaded, loopRunning: loopRunning)
            reply = await HarnessHook.stop(payload: payload, loaded: loaded, loopRunning: loopRunning, files: files,
                                           session: &session, protectChanged: changed.changed,
                                           protectNotice: HarnessProtect.baseMovedMessage(changed.baseMoved), run: run)
        case .cursorPretool:
            let passed = await harnessCheckPassed(tid, root: root, loaded: loaded, command: HarnessHook.claudePayload(cursor: payload).flatMap(Self.bashCommand))
            reply = await HarnessHook.cursorPretool(payload: payload, loaded: loaded, loopRunning: loopRunning, root: root.path,
                                                    session: &session, checkPassed: passed,
                                                    ask: harnessAsk ?? { _ in nil })   // as Claude's: no card yet, refused
        case .prompt, .cursorStart:
            if event == .cursorStart { HarnessHook.cursorSessionStarted(&harnessSessions, terminal: tid) }   // hb6 m7
            // hb5: the turn starts here: its tree's state, for `turnEnd`'s diff
            if !loopRunning, loaded.config?.harness?.turnEnd != nil, let s = await HarnessEvidence.snapshot(root) { harnessTurnStart[tid] = s }
            let head = (try? await GitRunner.run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: root, timeout: .seconds(10)))?.stdout ?? ""
            reply = await HarnessHook.prompt(loaded: loaded, loopRunning: loopRunning,
                                             state: head.trimmingCharacters(in: .whitespacesAndNewlines) + (loopRunning ? "+loop" : ""),
                                             session: &session, run: run)
        }
        // hb6 m6: merged on what is stored now (a parallel call of the session may have written during the awaits), no await
        harnessSessions[key] = HarnessHook.Session.merge(harnessSessions[key], before: before, after: session)
        return reply
    }

    /// h6: a Cursor turn ended (idle) with `files` changed: the `turnEnd` follow-up to type, or nil. Per terminal (one
    /// cursor-agent session per terminal).
    /// hb5: `files` (the write tools') only orders the turn's files; the state diff decides them.
    func harnessCursorTurnEnd(_ me: TerminalRecord, files hint: [String]) async -> String? {
        guard !reviewerHooksBare(me), let root = try? await projectRoot(of: me) else { return nil }
        let loaded = await harnessLoaded(me, root: root).loaded, loopRunning = await harnessLoopRunning(me)
        guard !loopRunning, let h = loaded.config?.harness, h.turnEnd != nil || !h.protect.isEmpty else { return nil }
        let files = h.turnEnd == nil ? [] : await harnessTurnFiles(me.id, root: root, hint: hint)
        // hc4; hc13 ponytail: the base-moved warning stays out of Cursor's follow-up (it types a message to fix)
        let changed = await harnessProtectChanged(me, root: root, loaded: loaded, loopRunning: loopRunning).changed
        guard !files.isEmpty || !changed.isEmpty else { return nil }
        let key = HarnessHook.cursorTurnEndKey(me.id)
        let before = harnessSessions[key] ?? HarnessHook.Session()
        var session = before
        let text = await HarnessHook.cursorTurnEnd(loaded: loaded, loopRunning: loopRunning,
                                                   files: files, session: &session, protectChanged: changed,
                                                   run: harnessRun ?? harnessRunner(for: me, in: root))
        harnessSessions[key] = HarnessHook.Session.merge(harnessSessions[key], before: before, after: session)   // hb6 m6
        return text
    }

    /// h5 `harness.git` (terminal only, any agent): git's `pre-commit`/`pre-push` against the committed harness
    /// (`HarnessGitHooks.decide`). Answers `{exit, output?}`. A repository other than the terminal's project (a test's
    /// temporary one) is not this harness's: exit 0.
    func harnessGit(_ r: Request, from tid: UUID) async throws(ProtocolError) -> JSONValue {
        guard let hook = HarnessGitHooks.Hook(rawValue: str(r, "hook") ?? "") else {
            throw ProtocolError(code: .invalidArgs, message: "hook: use pre-commit ou pre-push")
        }
        guard let me = ws.terminals.first(where: { $0.id == tid }), let root = try? await projectRoot(of: me) else { return HarnessGitHooks.Outcome.pass.json }
        if let cwd = str(r, "cwd") {
            let top = (try? await GitRunner.run(["rev-parse", "--show-toplevel"], in: root, timeout: .seconds(10)))?.stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let top, !top.isEmpty, SignedAppCheck.realPath(URL(fileURLWithPath: top)) == SignedAppCheck.realPath(URL(fileURLWithPath: cwd))
            else { return HarnessGitHooks.Outcome.pass.json }
        }
        let loaded = await harnessLoaded(me, root: root).loaded
        // hc8: what the push sends (git's stdin), resolved by the same function as the PreToolUse's
        let stdin = str(r, "refs") ?? ""
        let heads = hook == .prePush && !stdin.isEmpty ? await PushHeads.resolve(prePush: stdin, resolveRev: HarnessEvidence.resolver(root)) : nil
        let o = await HarnessGitHooks.decide(hook, loaded: loaded, loopRunning: await harnessLoopRunning(me),
                                             remote: str(r, "remote"), refs: HarnessGitHooks.pushRefs(stdin), heads: heads,
                                             checkPassed: await harnessCheckPassed(tid, root: root, loaded: loaded, heads: heads), run: harnessRun ?? harnessRunner(for: me, in: root),
                                             ask: harnessAsk ?? { _ in nil })   // ponytail: no app card yet (as h4), an `ask` is refused
        return o.json
    }

    /// h5 `harness.doctor` (terminal only): the terminal's git hooks dir. Missing or unreadable, git fails open.
    /// h6: a Cursor terminal whose committed `turnEnd` is `block` gets the warning (it runs as advisory there).
    func harnessDoctor(from tid: UUID) async -> JSONValue {
        let d = HarnessGitHooks.dir(tid, root: config.paths.root), problems = HarnessGitHooks.doctor(d)
        var lines = problems.isEmpty ? ["hooks de git: ok (\(d.path), 0555 e sem escrita deste usuário, pre-commit e pre-push)"] : problems.map { "problema: \($0)" }
        if let me = ws.terminals.first(where: { $0.id == tid }), CommandRouter.agentName(me) == "cursor",
           let root = try? await projectRoot(of: me), await harnessLoaded(me, root: root).loaded.config?.harness?.turnEnd?.mode == .block { lines.append("aviso: " + HarnessHook.cursorNoTurnEndHook) }
        return .object(["output": .string((lines + [HarnessGitHooks.doctorNote]).joined(separator: "\n")), "passed": .bool(problems.isEmpty),
                        "path": .string(d.path), "problems": .array(problems.map { .string($0) })])
    }

    /// hb5: the files the turn changed: its tree's state now against the one at its start (the next turn starts from now).
    /// No start seen (a daemon restart mid-turn): the write tools' `hint`. Outside a repository: the hint.
    func harnessTurnFiles(_ tid: UUID, root: URL, hint: [String]) async -> [String] {
        guard let now = await HarnessEvidence.snapshot(root) else { return hint }
        defer { harnessTurnStart[tid] = now }
        guard let start = harnessTurnStart[tid] else { return hint }
        return HarnessEvidence.turnFiles(start, now, hint: hint)
    }

    /// hb5: `requireBefore`'s check: a `harness.check` of this terminal that passed on the tree as it is now. The tree is
    /// hashed only when the harness has a `requireBefore`. hc8: a push (the PreToolUse's `command`, or the pre-push's
    /// `heads`) also sends only the record's `head` (`PushHeads`, fail-closed).
    func harnessCheckPassed(_ tid: UUID, root: URL, loaded: HarnessHook.Loaded, command: String? = nil,
                            heads given: PushHeads? = nil) async -> @Sendable (String) -> Bool {
        guard loaded.config?.harness?.requireBefore.isEmpty == false else { return { _ in false } }
        var heads = given
        if heads == nil, let command { heads = await PushHeads.resolve(command: command, resolveRev: HarnessEvidence.resolver(root)) }
        let tree = await HarnessEvidence.treeHash(root), store = harnessEvidence, pushed = heads
        return { store.passed($0, for: tid, tree: tree, heads: pushed) }
    }

    /// The `Bash` command of a Claude PreToolUse payload, or nil.
    static func bashCommand(_ payload: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: payload) as? [String: Any], o["tool_name"] as? String == "Bash" else { return nil }
        return (o["tool_input"] as? [String: Any])?["command"] as? String
    }

    /// hb5 `harness.check <gate|smoke|area>` (terminal only): runs the committed check with the terminal's runner (its
    /// sandbox, as an ask's check) and records `{name, passed, treeHash}` for this terminal; `requireBefore` reads it.
    func harnessCheck(_ r: Request, from tid: UUID) async throws(ProtocolError) -> JSONValue {
        guard let name = str(r, "name")?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            throw ProtocolError(code: .invalidArgs, message: "name: gate, smoke ou o nome de uma área")
        }
        guard let me = ws.terminals.first(where: { $0.id == tid }) else { throw ProtocolError(code: .notFound, message: "terminal desconhecido") }
        let root: URL
        do { root = try await projectRoot(of: me) } catch { throw ProtocolError(code: .unavailable, message: "sem projeto: \(error)") }
        let loaded = await harnessLoaded(me, root: root).loaded
        guard let c = loaded.config else {
            throw ProtocolError(code: .invalidArgs, message: "o collie-work.json commitado não existe ou não pôde ser lido")
        }
        guard let command = HarnessGitHooks.checkCommand(name, c) else {
            throw ProtocolError(code: .invalidArgs, message: "o collie-work.json commitado não define '\(HarnessHook.clean(name, 100))' (gate, smoke ou uma área)")
        }
        // the tree the check ran on: hashed before it runs and again after (hc8: a change while it runs is no evidence), and
        // the commit it ran on (`head`), which a push must send
        let tree = await HarnessEvidence.treeHash(root) ?? ""
        let head = await HarnessEvidence.resolver(root)("HEAD^{commit}") ?? ""
        var ran = await (harnessRun ?? harnessRunner(for: me, in: root))(command, HarnessGitHooks.runTimeout)
        let after = await HarnessEvidence.treeHash(root) ?? ""
        if tree.isEmpty || after != tree {
            ran = HarnessHook.Ran(ok: false, output: ran.output + "\na árvore mudou durante o check: o resultado não vale; rode `collie harness check \(HarnessHook.clean(name, 100))` de novo sem editar")
        }
        // hc4: a protected file that differs from the harness base: `block` fails the check, `ask`/`advisory` warn
        let protect = await harnessProtectChanged(me, root: root, loaded: loaded, loopRunning: false)
        if let m = HarnessProtect.message(protect.changed) {
            ran = HarnessHook.Ran(ok: ran.ok && c.harness?.protectMode != .block, output: ran.output + "\n" + m)   // at the end: the output is tailed
        }
        // hc13: the owner changed the base: a warning, never a failure
        if let m = HarnessProtect.baseMovedMessage(protect.baseMoved) { ran.output += "\n" + m }
        harnessEvidence.record(HarnessEvidence.Record(name: name, passed: ran.ok && !tree.isEmpty, treeHash: tree, head: head), for: tid)
        return .object(["name": .string(name), "passed": .bool(ran.ok), "treeHash": .string(tree), "head": .string(head), "command": .string(command),
                        "output": .string(HarnessHook.tail(ran.output, HarnessGitHooks.maxMessage))])
    }

    /// The terminal is one a running loop runs: the hooks allow everything (the loop has its own gate).
    private func harnessLoopRunning(_ me: TerminalRecord) async -> Bool {
        guard me.paddockId != nil, let all = try? await work.list(includeClosed: false) else { return false }
        return Self.harnessLoopRuns(me, in: all)
    }

    /// hb6 m3: only the terminals a running loop runs (each attempt's and the lanes': a running `.loop` job of a running
    /// loop in the terminal's paddock, by its terminal id, or by its name when the job has none yet). The Shepherd, the
    /// `summon` workers and the human terminals of the paddock stay under the harness.
    static func harnessLoopRuns(_ me: TerminalRecord, in works: [Work]) -> Bool {
        guard let pid = me.paddockId else { return false }
        return works.contains { w in
            // w3-1: and of the terminal's andar (nil: the paddock's): an andar's loop runs only its own agents
            w.paddockId == pid && w.andarId == me.andarId && w.loop?.state == .running && w.jobs.contains {
                $0.kind == .loop && $0.state == .running && ($0.terminal == me.id || ($0.terminal == nil && $0.id == me.name))
            }
        }
    }

    /// hb6 m1: the PreToolUse hook's launch (its timeout, fail-closed) from the harness the terminal's paddock applies now.
    func harnessPretoolPolicy(_ rec: TerminalRecord) async -> HarnessHook.PretoolPolicy {
        guard AgentLaunch.isClaude(rec) || CommandRouter.agentName(rec) == "cursor", !reviewerHooksBare(rec),
              let root = try? await projectRoot(of: rec) else { return HarnessHook.PretoolPolicy() }
        return HarnessHook.PretoolPolicy(await harnessLoaded(rec, root: root).loaded.config?.harness)
    }

    /// The terminal's check runner (its sandbox profile and env, like an ask's check) in the project root.
    private func harnessRunner(for t: TerminalRecord, in root: URL) -> HarnessHook.Runner {
        let check = askCheckRunner(for: t)
        return { command, timeout in
            do {
                let p = try await check(command, root, .seconds(timeout))
                return HarnessHook.Ran(ok: p.status == 0, output: p.stdout + (p.stderr.isEmpty ? "" : "\n" + p.stderr))
            } catch {
                let e = error as? ProtocolError
                return HarnessHook.Ran(ok: false, output: e?.code == .timeout ? "estourou o prazo de \(timeout) s" : e?.message ?? "\(error)")
            }
        }
    }
}
