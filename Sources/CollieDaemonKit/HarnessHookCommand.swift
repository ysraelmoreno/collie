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
        var session = harnessSessions[key] ?? HarnessHook.Session()
        let run = harnessRun ?? harnessRunner(for: me, in: root)
        let reply: HarnessHook.Reply
        switch event {
        case .pretool:
            let passed = await harnessCheckPassed(tid, root: root, loaded: loaded)
            reply = await HarnessHook.pretool(payload: payload, loaded: loaded, loopRunning: loopRunning, root: root.path,
                                              session: &session, checkPassed: passed,
                                              ask: harnessAsk ?? { _ in nil })   // ponytail: no app card yet, an `ask` is refused
        case .stop:
            // hb5: the turn's files by state diff; the write tools' list (read before `plugin.hook` `stop` takes it) only orders them
            let files = loopRunning || loaded.config?.harness?.turnEnd == nil ? [] : await harnessTurnFiles(tid, root: root, hint: pluginTurn.peek(tid))
            reply = await HarnessHook.stop(payload: payload, loaded: loaded, loopRunning: loopRunning, files: files,
                                           session: &session, run: run)
        case .cursorPretool:
            let passed = await harnessCheckPassed(tid, root: root, loaded: loaded)
            reply = await HarnessHook.cursorPretool(payload: payload, loaded: loaded, loopRunning: loopRunning, root: root.path,
                                                    session: &session, checkPassed: passed,
                                                    ask: harnessAsk ?? { _ in nil })   // as Claude's: no card yet, refused
        case .prompt, .cursorStart:
            // hb5: the turn starts here: its tree's state, for `turnEnd`'s diff
            if !loopRunning, loaded.config?.harness?.turnEnd != nil, let s = await HarnessEvidence.snapshot(root) { harnessTurnStart[tid] = s }
            let head = (try? await GitRunner.run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: root, timeout: .seconds(10)))?.stdout ?? ""
            reply = await HarnessHook.prompt(loaded: loaded, loopRunning: loopRunning,
                                             state: head.trimmingCharacters(in: .whitespacesAndNewlines) + (loopRunning ? "+loop" : ""),
                                             session: &session, run: run)
        }
        harnessSessions[key] = session
        return reply
    }

    /// h6: a Cursor turn ended (idle) with `files` changed: the `turnEnd` follow-up to type, or nil. Per terminal (one
    /// cursor-agent session per terminal).
    /// hb5: `files` (the write tools') only orders the turn's files; the state diff decides them.
    func harnessCursorTurnEnd(_ me: TerminalRecord, files hint: [String]) async -> String? {
        guard !reviewerHooksBare(me), let root = try? await projectRoot(of: me) else { return nil }
        let loaded = await harnessLoaded(me, root: root).loaded, loopRunning = await harnessLoopRunning(me)
        guard !loopRunning, loaded.config?.harness?.turnEnd != nil else { return nil }
        let files = await harnessTurnFiles(me.id, root: root, hint: hint)
        guard !files.isEmpty else { return nil }
        let key = "\(me.id.uuidString)/cursor-turnEnd"
        var session = harnessSessions[key] ?? HarnessHook.Session()
        let text = await HarnessHook.cursorTurnEnd(loaded: loaded, loopRunning: loopRunning,
                                                   files: files, session: &session, run: harnessRun ?? harnessRunner(for: me, in: root))
        harnessSessions[key] = session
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
        let o = await HarnessGitHooks.decide(hook, loaded: loaded, loopRunning: await harnessLoopRunning(me),
                                             remote: str(r, "remote"), checkPassed: await harnessCheckPassed(tid, root: root, loaded: loaded), run: harnessRun ?? harnessRunner(for: me, in: root),
                                             ask: harnessAsk ?? { _ in nil })   // ponytail: no app card yet (as h4), an `ask` is refused
        return o.json
    }

    /// h5 `harness.doctor` (terminal only): the terminal's git hooks dir. Missing or unreadable, git fails open.
    /// h6: a Cursor terminal whose committed `turnEnd` is `block` gets the warning (it runs as advisory there).
    func harnessDoctor(from tid: UUID) async -> JSONValue {
        let d = HarnessGitHooks.dir(tid, root: config.paths.root), problems = HarnessGitHooks.doctor(d)
        var lines = problems.isEmpty ? ["hooks de git: ok (\(d.path), 0555, pre-commit e pre-push)"] : problems.map { "problema: \($0)" }
        if let me = ws.terminals.first(where: { $0.id == tid }), CommandRouter.agentName(me) == "cursor",
           let root = try? await projectRoot(of: me), await harnessLoaded(me, root: root).loaded.config?.harness?.turnEnd?.mode == .block { lines.append("aviso: " + HarnessHook.cursorNoTurnEndHook) }
        let note = "O hook de git segura o agente cooperativo; --no-verify e afins só são recusados no PreToolUse do Claude, e o push de verdade só pela proteção de branch no remoto."
        return .object(["output": .string((lines + [note]).joined(separator: "\n")), "passed": .bool(problems.isEmpty),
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
    /// hashed only when the harness has a `requireBefore`.
    func harnessCheckPassed(_ tid: UUID, root: URL, loaded: HarnessHook.Loaded) async -> @Sendable (String) -> Bool {
        guard loaded.config?.harness?.requireBefore.isEmpty == false else { return { _ in false } }
        let tree = await HarnessEvidence.treeHash(root), store = harnessEvidence
        return { store.passed($0, for: tid, tree: tree) }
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
        guard let c = await harnessLoaded(me, root: root).loaded.config else {
            throw ProtocolError(code: .invalidArgs, message: "o collie-work.json commitado não existe ou não pôde ser lido")
        }
        guard let command = HarnessGitHooks.checkCommand(name, c) else {
            throw ProtocolError(code: .invalidArgs, message: "o collie-work.json commitado não define '\(HarnessHook.clean(name, 100))' (gate, smoke ou uma área)")
        }
        // the tree the check ran on: hashed before it runs (an edit while it runs is a new tree)
        let tree = await HarnessEvidence.treeHash(root) ?? ""
        let ran = await (harnessRun ?? harnessRunner(for: me, in: root))(command, HarnessGitHooks.runTimeout)
        harnessEvidence.record(HarnessEvidence.Record(name: name, passed: ran.ok && !tree.isEmpty, treeHash: tree), for: tid)
        return .object(["name": .string(name), "passed": .bool(ran.ok), "treeHash": .string(tree), "command": .string(command),
                        "output": .string(HarnessHook.tail(ran.output, HarnessGitHooks.maxMessage))])
    }

    /// A loop runs in the terminal's paddock: the hooks allow everything (the loop has its own gate).
    private func harnessLoopRunning(_ me: TerminalRecord) async -> Bool {
        guard let pid = me.paddockId, let all = try? await work.list(includeClosed: false) else { return false }
        return all.contains { $0.paddockId == pid && $0.loop?.state == .running }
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
