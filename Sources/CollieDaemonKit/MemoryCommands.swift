import Foundation
import CollieCore
import CollieProtocol

/// `memory.*`: the admin token (same managed-terminal ancestry check as `admin.*`) or a terminal token.
/// Memory isn't leash-gated: a terminal reads/writes the memory of its cwd's repo (plus the global one);
/// review/restore/pin/cleanup/purge/repos are admin-only (and `memory.engine`, but for its `report` action). The admin picks the store with `repo` (default: its cwd).
/// A terminal in a lot also reads/writes that lot's store, never another lot's: `--lot`/`--all` reach another lot only for
/// the admin, or a Shepherd over lots whose every live member it reaches (`mayEnter`, as `lot.join`); else `notFound`.
extension CommandRouter {
    /// `memory.*` commands that change no record (the rest re-render the skills dirs).
    static let memoryReads: Set<String> = ["memory.search", "memory.list", "memory.get", "memory.context", "memory.hookContext",
                                           "memory.hookRelevant", "memory.task", "memory.mcp-profile", "memory.digest", "memory.repos", "memory.curator", "memory.stats", "memory.doc-search", "memory.dream",
                                           "memory.engine"]

    func memoryCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        let caller = try await principal(r, peer: peer)   // nil = admin
        if let me = caller, Self.reviewMemoryReads.contains(r.command), reviewerHooksBare(me) { throw Self.reviewMemoryDenied(r.command) }
        if let me = caller { memory.events.noteAgent(me.id, Self.agentName(me)) }   // the events of this terminal say who it runs
        func invalid(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }
        let paddockName = caller?.paddockId.flatMap { id in ws.paddocks.first { $0.id == id }?.name }
        let myLot = caller.flatMap { ws.lot(of: $0.id) }
        let project: RepoMemory
        if let me = caller {
            project = await memory.repo(for: me.cwd)
        } else if let p = str(r, "repo") {
            // the global store folder only exists after the first write: a fresh install must not refuse it
            let exists = p == memory.global.path ? true : try await memory.global.run({ _ in FileManager.default.fileExists(atPath: p) })
            guard exists else { throw invalid("repo '\(p)' does not exist") }
            project = await memory.repo(for: p)
        } else {
            project = await memory.repo(for: r.cwd ?? memory.global.path)
        }
        /// A lot the caller may read: unknown and out-of-reach lots look the same (no leak).
        func enterable(_ l: Lot) -> Bool { caller.map { mayEnter(l, $0) } ?? true }
        let lotArg = try str(r, "lot").map { n throws(ProtocolError) -> Lot in
            guard let l = try? findLot(n), enterable(l) else { throw ProtocolError(code: .notFound, message: "Lot '\(n)' not found") }
            return l
        }
        let repo = if let lotArg { await memory.lotStore(lotArg.id) } else { project }
        // agents read their lot + repo + the global memory; the admin (or an explicit --lot) works on exactly that store
        var stores = [repo]
        if caller != nil, lotArg == nil {
            stores = (repo === memory.global ? [] : [repo]) + [memory.global]
            if let myLot { stores.insert(await memory.lotStore(myLot.id), at: 0) }
        }
        let adminCommands: Set<String> = ["memory.review", "memory.restore", "memory.pin", "memory.unpin",
                                          "memory.cleanup", "memory.purge", "memory.repos", "memory.curator",
                                          "memory.digest", "memory.undo", "memory.resolve", "memory.confirm", "memory.consolidate", "memory.doc-add",
                                          "memory.trust", "memory.untrusted", "memory.provenance-status", "memory.cursor-mode",
                                          "memory.engine"]
        // `memory.engine report` is the one engine action a terminal may run (aggregates only); anything else, or no action, stays admin-only
        let terminalReport = r.command == "memory.engine" && str(r, "action") == "report"
        if caller != nil, adminCommands.contains(r.command), !terminalReport {
            throw ProtocolError(code: .unauthorized, message: "'\(r.command)' is admin-only")
        }
        func id() throws(ProtocolError) -> UUID {
            guard let u = UUID(uuidString: try need(r, "id")) else { throw invalid("'id' must be a memory id") }
            return u
        }
        /// Runs `change` on the record `id` in `repo`'s store (refuses an unknown id).
        func update(_ id: UUID, _ change: @escaping @Sendable (inout MemoryRecord, RepoMemory) throws -> Void) async throws -> JSONValue {
            let rec = try await repo.run { m -> MemoryRecord in
                guard var rec = m.store.all().records.first(where: { $0.id == id }) else {
                    throw ProtocolError(code: .notFound, message: "memory \(id.uuidString.lowercased()) not found")
                }
                try change(&rec, m)
                return rec
            }
            return try memJSON(rec, repo)
        }

        switch r.command {
        case "memory.save":
            // feedback is the user's (a correction, the app): an agent can't save one
            guard let kind = MemoryKind(rawValue: try need(r, "kind")), caller == nil || kind != .feedback else {
                throw invalid("kind must be decision|map|pitfall|procedure")
            }
            let lot = lotArg ?? myLot
            guard let scope = MemoryScope(rawValue: str(r, "scope") ?? (lot != nil ? "lot" : "project")) else {
                throw invalid("scope must be lot|project|paddock|global")
            }
            // `git rev-parse` that could not run is not "outside a repo": a project save would land in the global store
            if scope == .project, project === memory.global, let cwd = caller?.cwd ?? r.cwd, await memory.gitFailed(cwd) {
                throw ProtocolError(code: .unavailable, message: tr("não consegui identificar o repositório de \(cwd) (o git falhou); nada foi gravado, tente de novo",
                                                                    "could not identify the repository of \(cwd) (git failed); nothing was saved, try again"))
            }
            let origin = caller.map { "\($0.name) (\($0.preset.rawValue))" } ?? "app"
            // validated before anything is written: a bad link saves nothing
            let links = try await saveLinks(r.args["links"], among: stores)
            var quando = str(r, "quando")?.trimmingCharacters(in: .whitespacesAndNewlines)
            if quando?.isEmpty == true { quando = nil }
            let cut = (quando?.count ?? 0) > MemoryRecord.quandoMax
            if cut { quando = quando.map { String($0.prefix(MemoryRecord.quandoMax)) } }
            let (saved, target, old) = try await saveMemory(kind, scope: scope, subject: try need(r, "subject"), title: try need(r, "title"),
                                                            body: str(r, "body") ?? "", path: str(r, "path"), repo: project,
                                                            paddock: paddockName, lot: lot, origin: origin,
                                                            proposed: caller != nil && kind == .procedure, links: links, quando: quando)
            if kind == .pitfall { await enqueuePitfall(saved.id, store: target) }
            if let me = caller { await engineLink(saved.id, store: target, repo: project, me: me) }
            var ev = MemoryEvent(type: .created, terminal: caller?.id, ids: [saved.id], kinds: [kind.rawValue], scopes: [saved.scope.rawValue],
                                 source: caller == nil ? "user" : "agent")
            ev.place(store: target.key)
            memory.events.emit(ev)
            return try memJSON(saved, target, ["superseded": old.map { .string($0.id.uuidString) } ?? .null,
                                               "line": .string(Self.saveLine(saved.title) + (cut ? tr(" (quando cortado em \(MemoryRecord.quandoMax) caracteres)", " (quando cut to \(MemoryRecord.quandoMax) characters)") : ""))])

        case "memory.search":
            let query = try need(r, "query")
            let limit = Int(try num(r, "limit", max: 50) ?? 10), inactive = flag(r, "inactive")
            if flag(r, "all") {
                guard lotArg == nil else { throw invalid("--lot and --all are exclusive") }
                for l in ws.lots where l.id != myLot?.id && enterable(l) { stores.insert(await memory.lotStore(l.id), at: 0) }
            }
            let vector = await memory.embed(query), factors = await memory.scores.all()
            var cands: [MemoryIndex.Candidate] = [], from: [UUID: RepoMemory] = [:]
            for s in stores {
                // over-fetch: paddock memories of other paddocks are filtered out below
                // the picked repo's index must work; a broken global one only drops its hits
                let required = s === repo && s.exists   // a lot with no memories yet has no index: no hits
                let found = try await s.run { m in
                    (required ? try m.requireIndex() : m.index())?.candidates(query, vector: vector, limit: limit * 2 + 10, includeInactive: inactive) ?? []
                }
                // an agent never reads text the daemon did not write (hand-planted file): the owner sees it via `memory untrusted`
                let prov = memory.provenance
                for var c in found where caller == nil || (MemoryService.visible(c.record, paddock: paddockName, lot: s.lotId) && prov.isVerified(c.record)) {
                    c.m *= factors[c.record.id] ?? 1
                    cands.append(c); from[c.record.id] = s
                }
            }
            let hits = MemoryIndex.rank(cands, lang: vector?.lang).prefix(limit).map { (hit: $0, store: from[$0.record.id]!) }   // one scale (R10)
            if let me = caller { searched(me, ids: hits.map(\.hit.record.id), lot: myLot?.id, project: project.root?.path) }
            for s in stores {
                let ids = hits.filter { $0.store === s }.map(\.hit.record.id)
                if !ids.isEmpty { _ = try? await s.run { m in m.index()?.noteRead(ids) } }
            }
            return .array(try hits.map { try memJSON($0.hit.record, $0.store, ["score": .number($0.hit.score)]) })

        case "memory.doc-add":
            // ponytail: no copy of the file is kept; the chunks live in the index only (delete the cache: re-ingest the file)
            let given = try need(r, "path")
            let url = URL(fileURLWithPath: given, relativeTo: r.cwd.map { URL(fileURLWithPath: $0) }).standardizedFileURL
            let chunks: [(heading: String, body: String)]
            do {
                chunks = DocIngest.chunk(LotBoards.scrub(try DocIngest.extract(url)))
            } catch let f as DocIngest.Failure { throw invalid(f.message) }
            guard !chunks.isEmpty else { throw invalid("no text in \(url.lastPathComponent)") }
            let source = url.lastPathComponent, tag = str(r, "paddock")
            let ids = try await repo.run { m in try m.requireIndex().replaceChunks(source: source, paddock: tag, chunks) }
            Task.detached { await repo.fillVectors(opening: false) }   // the meaning vectors arrive after the words
            let jobs = await enqueueDocTerms(store: repo, source: source, chunks: zip(ids, chunks).map { ($0, $1.heading, $1.body) })
            return .object(["source": .string(source), "chunks": .number(Double(ids.count)), "termJobs": .number(Double(jobs))])

        case "memory.doc-search":
            let query = try need(r, "query"), limit = Int(try num(r, "limit", max: 20) ?? 5)
            if let raw = str(r, "kind") {   // the unified index (D9: no project key); without --kind nothing below changes
                guard config.contextEngine else { return .array([]) }   // the daemon's brake: no index
                let kinds = try Set(raw.split(separator: ",").map { k throws(ProtocolError) -> UnifiedIndex.Kind in
                    guard let v = UnifiedIndex.Kind(rawValue: k.trimmingCharacters(in: .whitespaces)) else { throw invalid("kind must be doc|spec|attempt|memory") }
                    return v
                })
                let extras = kinds.subtracting([.doc])
                if !extras.isEmpty {
                    let root = caller.map { URL(fileURLWithPath: $0.projectRoot ?? $0.cwd) } ?? project.root
                    guard let root else { return .array([]) }   // no project: nothing to index
                    let attempts = extras.contains(.attempt) ? UnifiedIndex.attempts(root: config.paths.root) : []
                    let prov = memory.provenance, agent = caller != nil   // an agent's index holds no memory text the ledger does not vouch for
                    for s in stores {
                        let specs = s.root.map { UnifiedIndex.specFiles(root: $0) } ?? []
                        _ = try? await s.run { m in
                            guard let ix = m.index() else { return }
                            try UnifiedIndex.sync(ix, kinds: extras, specs: specs, attempts: attempts, memories: m.store.all().records.filter { !agent || prov.isVerified($0) },
                                                  storeKey: s.key, lot: s.lotId)
                        }
                    }
                }
                let source = str(r, "source"), full = flag(r, "full")
                var hits: [UnifiedIndex.Hit] = []
                for s in stores {
                    let prov = memory.provenance, agent = caller != nil
                    hits += (try? await s.run { m in
                        let found = m.index().map { UnifiedIndex.search($0, query: query, kinds: kinds, source: source, paddock: paddockName, limit: limit, full: full) } ?? []
                        // the shared index is also synced by the app and the CLI (unfiltered): an agent's memory hit is checked
                        // against the ledger at search time, whoever synced it
                        guard agent, found.contains(where: { $0.kind == .memory }) else { return found }
                        return UnifiedIndex.vouched(found, records: m.store.all().records, by: prov)
                    }) ?? []
                }
                return .array(hits.sorted { $0.score > $1.score }.prefix(limit).map {
                    .object(["source": .string($0.source), "kind": .string($0.kind.rawValue), "heading": .string($0.heading), "text": .string($0.text),
                             "ref": .string($0.ref), "score": .number($0.score)])
                })
            }
            let vector = await memory.embed(query)
            var found: [MemoryIndex.ChunkHit] = []
            for s in stores {
                found += (try? await s.run { m in m.index()?.searchChunks(query, vector: vector, paddock: paddockName, limit: limit) }) ?? []
            }
            return .array(found.sorted { $0.score > $1.score }.prefix(limit).map {
                .object(["source": .string($0.source), "heading": .string($0.heading), "text": .string($0.body), "score": .number($0.score)])
            })

        case "memory.list":
            let kind = try str(r, "kind").map { k throws(ProtocolError) -> MemoryKind in
                guard let v = MemoryKind(rawValue: k) else { throw invalid("kind must be feedback|decision|map|pitfall|procedure") }
                return v
            }
            guard let status = MemoryStatus(rawValue: str(r, "status") ?? "active") else {
                throw invalid("status must be active|proposed|superseded|archived|discarded")
            }
            let unreviewed = flag(r, "unreviewed"), candidates = flag(r, "candidates"), (keep, asked) = await proposalState()
            let provenance = memory.provenance
            var rows: [JSONValue] = [], problems: [JSONValue] = [], rowHits: [Int] = []
            for s in stores {
                let (recs, probs, missing) = try await s.run { m in
                    let idx = m.index()   // refresh first: resolves two actives a land (or a hand edit) left behind
                    try? MemoryCleanup.expireProposals(store: m.store, keep: keep, asked: asked)
                    let all = m.store.all()
                    let recs = all.records.filter {
                        $0.status == status && (kind == nil || $0.kind == kind) && (!unreviewed || !$0.reviewed)
                            && (!candidates || $0.isEnforceCandidate(verified: provenance.isVerified($0)))
                    }.sorted { $0.updatedAt > $1.updatedAt }
                    var missing: [UUID: Date] = [:]
                    for r in recs where r.kind == .map { if let d = idx?.stats(r.id)?.missingSince { missing[r.id] = d } }
                    return (recs, all.problems, missing)
                }
                for rec in recs where caller == nil || (MemoryService.visible(rec, paddock: paddockName, lot: s.lotId) && provenance.isVerified(rec)) {
                    rows.append(try memJSON(rec, s, missing[rec.id].map { ["missingSince": .string(isoString($0))] } ?? [:]))
                    rowHits.append(rec.hits ?? 0)
                }
                problems += probs.map { .object(["file": .string(s.store.dir.appendingPathComponent($0.file).path), "error": .string($0.error)]) }
            }
            // --candidates: the most repeated first, across the stores (each store's rows come newest first)
            if candidates { rows = zip(rows, rowHits).enumerated().sorted { ($1.element.1, $0.offset) < ($0.element.1, $1.offset) }.map(\.element.0) }
            return .object(["records": .array(rows), "problems": .array(problems)])

        case "memory.get":
            // the pointer at session start names an id8: a full id as before, or a unique prefix (8+ hex characters) of a visible memory
            let id: UUID
            if let u = UUID(uuidString: try need(r, "id")) { id = u } else { id = try await memoryId(prefix: try need(r, "id"), stores: stores, caller: caller, paddock: paddockName) }
            for s in stores {
                let found = try await s.run { m -> (MemoryRecord, MemoryStats?)? in
                    guard let rec = m.store.all().records.first(where: { $0.id == id }) else { return nil }
                    return (rec, m.index()?.stats(id))
                }
                guard let (rec, st) = found, caller == nil || MemoryService.visible(rec, paddock: paddockName, lot: s.lotId) else { continue }
                if caller != nil, !memory.provenance.isVerified(rec) {
                    throw ProtocolError(code: .notFound, message: tr("a memória \(id.uuidString.lowercased()) não está no registro de procedência: o dono pode revisá-la com `collie memory untrusted`", "memory \(id.uuidString.lowercased()) is not in the provenance ledger: the owner can review it with `collie memory untrusted`"))
                }
                var extra: [String: JSONValue] = ["reads": .number(Double(st?.reads ?? 0)), "score": .number(await memory.scores.factor(id))]
                if let d = st?.lastReadAt { extra["lastReadAt"] = .string(isoString(d)) }
                if let d = st?.missingSince { extra["missingSince"] = .string(isoString(d)) }
                _ = try? await s.run { m in m.index()?.noteRead([id]) }
                if let me = caller { searched(me, ids: [rec.id], lot: myLot?.id, project: project.root?.path); await memory.noteGet(me.id, record: rec) }
                return try memJSON(rec, s, extra)
            }
            throw ProtocolError(code: .notFound, message: "memory \(id.uuidString.lowercased()) not found")

        case "memory.context":
            let cwd = caller?.cwd ?? project.root?.path ?? memory.global.path
            return .object(["output": .string(await memory.contextText(cwd: cwd, paddock: paddockName, lot: (lotArg ?? myLot)?.id).text)])

        case "memory.checklist":
            let cwd = caller?.cwd ?? project.root?.path ?? memory.global.path
            let text = await memory.checklist(cwd: cwd, lot: (lotArg ?? myLot)?.id).text
            return .object(["output": .string(text.isEmpty ? "Nenhuma armadilha registrada neste projeto." : text)])

        case "memory.hookContext", "memory.hookRelevant":
            guard var me = caller else { throw ProtocolError(code: .unauthorized, message: "'\(r.command)' is for terminals only") }
            // Debug Mode (internal): `hook.*` times each step of the hook before the memory is read; counts and durations only
            if let tr = str(r, "transcript") { await Debug.span("hook.noteSession") { await memory.noteSession(me.id, transcript: tr) } }   // the session its events name
            await Debug.span("hook.transcript") { await claudeHook(me.id, transcript: str(r, "transcript"), r.command == "memory.hookContext" ? .start : .prompt) }   // `check` reads it
            // FIX-F P9: the model SessionStart names, recorded before this start's metrics
            if let m = str(r, "model").flatMap(HookPayload.modelId) { await Debug.span("hook.model") { await noteModel(me.id, m) }; me.model = m }
            // the conversation to reopen: Cursor names it, Claude's transcript file is named after it
            if Self.agentName(me) == "claude", let tr = str(r, "transcript") {
                await Debug.span("hook.agentSession") { await noteAgentSession(me.id, id: URL(fileURLWithPath: tr).deletingPathExtension().lastPathComponent) }
            } else if Self.agentName(me) == "cursor", let id = str(r, "session") { await Debug.span("hook.agentSession") { await noteAgentSession(me.id, id: id) } }
            // F2 Z1 (reviewerHooksBare): a loop reviewer gets only who it is and what it may not do: no memory, pitfall,
            // rule, board post, document, comment nor checklist, all of them text another agent (the one judged) can write
            if reviewerHooksBare(me) {
                if r.command == "memory.hookContext" { await asks.sessionHooked(me.id) } else { await asks.promptSubmitted(me.id) }
                let bare = r.command == "memory.hookContext" ? CollieOrientation.reviewer(me.name) : ""
                if r.command == "memory.hookContext" { recordInjection(me, source: r.command, where: "start", budgetOn: config.contextEngine, [("orientation", bare)]) }
                return .object(["output": .string(bare)])
            }
            let text: String
            if r.command == "memory.hookContext" {
                await Debug.span("hook.asks") { await asks.sessionHooked(me.id) }
                let budgetOn = config.contextEngine   // M1 + D9: always on; only the daemon's brake leaves the text as it was
                let place = ["compact", "resume"].contains(str(r, "source") ?? "") ? "compact" : "start"
                // compact/resume: the work state (first), the board's handoff and status posts, then the memory index, in one 4096-byte budget
                let recall = ["compact", "resume"].contains(str(r, "source") ?? "")
                if !recall { engineSessions[me.id] = nil }   // a new session: the last one's edited files are not its (e4)
                var stateText = "", rest0: [String] = []   // the state is sized below, once the budget is known; the others have their own caps
                if recall {
                    if let w = try? await work.active(terminal: me.id) {
                        // a native compact drops the agent's own notes: its decisions and failed attempts come back first (≤ 2048 B,
                        // `state.show`'s guard: the brake and no folder paddock). ponytail: fixed share, the memory index takes the rest
                        if budgetOn, ws.paddocks.first(where: { $0.id == me.paddockId })?.isFolder != true,
                           let loaded = StateStore(root: config.paths.root).load(work: w.id),
                           case let st = { var t = loaded; t.done = []; t.refs = []; return t }(),   // the board has the done list; a compact loses decisions and failed attempts
                           st != AgentState(updatedAt: st.updatedAt) {
                            stateText = st.render(lang: L10n.current)
                        }
                        rest0.append(WorkStatusText.recall(w))
                    }
                    if let myLot { rest0.append(await boards.recall(to: me.id, lot: myLot, limit: 1_200)) }
                    rest0 = rest0.filter { !$0.isEmpty }
                }
                // only Claude and Cursor run this hook
                let cursor = Self.agentName(me) == "cursor"
                if cursor { await Debug.span("hook.cursor") { await cursorSessionStarted(me.id, transcript: str(r, "transcript"), session: str(r, "session")) } }
                let mode: CursorMemoryMode = cursor ? CollieSettings.load(config.paths.root).cursorMemoryMode : .start
                // PRD B3 req. 4: a Shepherd hears of the recurring pitfalls no check enforces yet
                var candidates = 0
                if me.isShepherd {
                    let provenance = memory.provenance
                    for s in stores {
                        candidates += ((try? await s.run { m in m.store.all().records.filter { $0.isEnforceCandidate(verified: provenance.isVerified($0)) } }) ?? [])
                            .filter { MemoryService.visible($0, paddock: paddockName, lot: s.lotId) }.count
                    }
                }
                let orientation = await Debug.span("hook.orientation") { await orientationText(for: me, agent: cursor ? "cursor" : "claude", memoryTask: cursor && mode == .full, candidates: candidates) }
                if cursor && mode == .off {
                    text = orientation
                    recordInjection(me, source: r.command, where: place, budgetOn: budgetOn, [("orientation", orientation)])
                    return .object(["output": .string(text)])
                }   // "Desligada": no memory block
                // Cursor `full`: the time line (≤ 70 B) and the focus block, all under `cursorCap` with the orientation
                let stamp = cursor && mode == .full ? tr("memória de \(Self.hourMinute.string(from: Date())); novidades e memória da tarefa: memory_task", "memory as of \(Self.hourMinute.string(from: Date())); news and the task's memory: memory_task") : ""
                var total = Self.cursorCap - orientation.utf8.count - 2 - (stamp.isEmpty ? 0 : stamp.utf8.count + 2)
                // M1 T9: the memory block never gets more than the channel budget (6000 B); Claude's 4096 B is already under it
                if budgetOn { total = Swift.min(total, ContextBudget.bytes(.memory)) }
                // the head is the state, the work's recall and the board's recall, then the memory index and the docs line: all in `cap`.
                // Index first: it takes only what the head leaves. When even the head does not fit (`fitHead`): the state is cut first,
                // by whole lines (its goal, decisions and failed attempts come before `next`), then the board's recall, then the work's.
                let cap = Swift.min(4096, total)
                let (head, used) = ContextBudget.fitHead(state: stateText, rest: rest0, cap: cap)
                let room = Swift.max(0, cap - used)
                await Debug.span("hook.skills") { await refreshSkills(me.id) }   // a session (re)starts: its skills as the stores are now (a hand edit, a pull)
                let w = await Debug.span("hook.work") { try? await work.active(terminal: me.id) }
                await Debug.span("hook.resetDocs") { await memory.resetDocs(me.id) }
                let docs = await Debug.span("hook.docs") { await memory.docsLine(cwd: me.cwd, paddock: paddockName, lot: myLot?.id) }
                let docsRoom = docs.isEmpty ? 0 : docs.utf8.count + 2
                let docsKept = docsRoom <= room ? docs : ""   // no room for the line after the head: it goes, not the head
                let docsTaken = docsKept.isEmpty ? 0 : docsRoom
                let rest = await Debug.span("memory.context") {
                    await memory.context(for: me.id, cwd: me.cwd, paddock: paddockName, lot: myLot?.id, work: w?.id,
                                         limit: Swift.max(0, room - docsTaken),
                                         source: str(r, "source"), workTitle: w?.title,
                                         openTasks: (w?.tasks ?? []).filter { [.open, .inProgress].contains($0.state) }.map(\.title),
                                         lotGoal: myLot?.goal,
                                         focusBlock: mode == .full && cursor ? (Self.focusBudget, Self.focusMax, Swift.max(0, total - used - docsTaken)) : nil)
                }
                let secrets = await Debug.span("hook.secrets") { await auth.secrets() }
                let mem = (head + [rest == MemoryService.header ? "" : rest, docsKept]).filter { !$0.isEmpty }.joined(separator: "\n\n")
                    // P2: a secret in a memory (a hand-written file skips `memory.save`'s hiding) never reaches the agent
                    .scrubbed(secrets)
                // ponytail: the bare header (no memories) counts as empty
                var full = mem.isEmpty || mem == MemoryService.header ? orientation : orientation + "\n\n" + mem
                if !stamp.isEmpty { full += "\n\n" + stamp }
                // the hard cap (B1: no client check on sessionStart, the server's limit unknown): whole lines off the end,
                // never the orientation. ponytail: the budgets above keep it from firing; this is the guard
                let capped = cursor ? Self.capped(full, keep: orientation, max: Self.cursorCap) : full
                // Rules.md: cursor-agent ignored a plugin rule alone (see `delegateBrief`), so the text goes here too, in what is
                // left under the 10 000 of additional_context (the Shepherd's brief is added by the hook client)
                let rulesPart = cursor ? cursorRulesContext(me, used: capped.utf8.count) : ""
                text = capped + rulesPart
                // M1 T10: one line per channel, always (`rules` only measured: its 16 KiB cap is the owner's, not ours)
                recordInjection(me, source: r.command, where: place, budgetOn: budgetOn,
                                [("orientation", orientation), ("memory", (mem.isEmpty || mem == MemoryService.header ? "" : mem) + stamp),
                                 ("rules", cursor ? rulesPart : rulesText(me))])
            } else {
                // one 2048-byte budget: retractions, the rules pushed to the caller, board posts addressed to it (newest
                // first), the user's comments on its pages, then memories
                let prompt = HookPayload.boundedPrompt(try need(r, "prompt"))
                // a likely correction goes to the curator detached: the hook never waits for it
                // R12: taken at every submit (it starts over); the user's own keystrokes, or a proposal at most
                await asks.promptSubmitted(me.id)
                let (user, likely) = asks.provenance.submit(me.id, prompt: prompt)
                let correction = CorrectionDetector.isCorrection(prompt, lastTurn: lastTurn[me.id])
                await memory.resolvePending(for: me.id, correction: correction, user: user)   // the last prompt's hits, before this one's search
                if correction || CorrectionDetector.isProcedure(prompt) {
                    Task { await self.enqueueCorrection(terminal: me.id, prompt: prompt, user: user, likely: likely && correction) }
                }
                text = await promptBlock(me, paddock: paddockName, lot: myLot, query: Self.hookQuery(prompt: prompt, loop: loopTerminalIds.contains(me.id), engine: config.contextEngine), pull: false)
            }
            return .object(["output": .string(text)])

        case "memory.untrusted":
            // spec 2026-11-17 cursor memory §7 (Confiar): every memory that isn't what the daemon wrote, in the workspace's
            // stores, with the daemon's last text for it (`before`; absent: it never wrote this id) and the text now
            var out: [JSONValue] = []
            var seen: [RepoMemory] = []
            for cwd in ws.terminals.map(\.cwd) + ws.paddocks.flatMap({ [$0.repoRoot, $0.path] }) {
                let m = await memory.repo(for: cwd)
                if !seen.contains(where: { $0 === m }) { seen.append(m) }
            }
            if !seen.contains(where: { $0 === memory.global }) { seen.append(memory.global) }
            var lots: [(RepoMemory, Lot)] = []
            for l in ws.lots { lots.append((await memory.lotStore(l.id), l)) }
            let prov = memory.provenance
            for (s, lot) in seen.map({ ($0, Lot?.none) }) + lots.map({ ($0.0, Optional($0.1)) }) {
                let recs = (try? await s.run { m in m.store.all().records.filter { !prov.isVerified($0) } }) ?? []
                for rec in recs {
                    var o: [String: JSONValue] = ["id": .string(rec.id.uuidString.lowercased()), "kind": .string(rec.kind.rawValue),
                                                  "title": .string(rec.title), "status": .string(rec.status.rawValue),
                                                  "after": .string(MemoryFile.render(rec)), "file": .string(s.file(rec))]
                    if let lot { o["lot"] = .string(lot.name) } else { o["repo"] = .string(s.path) }
                    if let t = prov.entry(rec.id)?.text { o["before"] = .string(t) }
                    out.append(.object(o))
                }
            }
            return .array(out)

        case "memory.provenance-status":
            return .object(["restarted": .bool(memory.provenance.restartedAt != nil), "adopted": .number(Double(memory.provenance.adoptedCount))]
                .merging(memory.provenance.restartedAt.map { ["restartedAt": .string(isoString($0))] } ?? [:]) { a, _ in a })

        case "memory.cursor-mode":
            // Preferências › Memória › "Memória no Cursor"; for sessions started after the change
            var s = CollieSettings.load(config.paths.root)
            if let v = str(r, "value") {
                guard let m = CursorMemoryMode(rawValue: v) else { throw invalid("value must be full|start|off") }
                s.cursorMemory = m.rawValue
                do { try s.save(config.paths.root) } catch { throw ProtocolError(code: .internal, message: "preferences.json: \(error)") }
            }
            return .object(["mode": .string(s.cursorMemoryMode.rawValue)])

        case "memory.mcp-profile":
            // spec 2026-11-17 cursor memory §4: memory_task and its MCP instructions only for a hookless agent with the
            // preference on (Claude has the prompt hook: the tool would be tokens for nothing)
            guard let me = caller else { throw ProtocolError(code: .unauthorized, message: "'memory.mcp-profile' is for terminals only") }
            let agent = Self.agentName(me)
            let on = ["cursor", "codex"].contains(agent) && CollieSettings.load(config.paths.root).cursorMemoryMode == .full
            var profile: [String: JSONValue] = ["agent": .string(agent), "memoryTask": .bool(on)]
            if ["cursor", "codex"].contains(agent) {
                // a Cursor Shepherd's delegation rides here: its rule file and sessionStart context never reach the model (2026.12.15)
                profile["orientation"] = .string(CollieOrientation.mcpOrientation(await orientationText(for: me, agent: agent, memoryTask: on),
                                                                                  isShepherd: me.isShepherd, agent: agent))
            }
            return .object(profile)

        case "memory.task":
            // spec 2026-11-17 cursor memory §3: what a prompt would bring, pulled by an agent with no prompt hook (Cursor,
            // Codex). The text is the agent's: no provenance, no correction capture, no pending uses (B3)
            guard let me = caller else { throw ProtocolError(code: .unauthorized, message: "'memory.task' is for terminals only") }
            let text = await promptBlock(me, paddock: paddockName, lot: myLot, query: HookPayload.boundedPrompt(try need(r, "task")), pull: true)
            return .object(["output": .string(text.isEmpty ? tr("Nada novo para esta tarefa.", "Nothing new for this task.") : text)])

        case "memory.review":
            let id = try id()
            let action = try need(r, "action")
            guard ["approve", "discard", "archive"].contains(action) else { throw invalid("action must be approve|discard|archive") }
            let title = str(r, "title"), body = str(r, "body"), subject = str(r, "subject").map(MemoryRecord.normalize)
            if title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true || subject?.isEmpty == true {
                throw invalid("subject and title must not be blank")
            }
            let edited = title != nil || body != nil || subject != nil
            let wasProposed = try await repo.run { m in m.store.all().records.first { $0.id == id }?.status == .proposed }
            let out = try await update(id) { rec, m in
                let store = m.store
                if let title { rec.title = title }
                if let body { rec.body = body }
                let resubject = subject.map { $0 != rec.subject } ?? false
                let prev = rec.supersedes
                if let subject { rec.subject = subject }
                if edited { rec.updatedAt = Date() }
                rec.reviewed = true
                let wasActive = rec.status == .active
                let id = rec.id
                /// The decision `rec` replaced becomes current again (if it is still the one replaced by `rec`).
                func restorePrevious() throws {
                    if let prev, store.all().records.contains(where: { $0.id == prev && $0.status == .superseded && $0.supersededBy == id }) {
                        _ = try MemoryCleanup.restore(prev, store: store, index: m.index())
                    }
                }
                if action == "archive" {
                    // out of injections, restorable, never purged; a replaced decision stays replaced
                    rec.status = .archived
                    try store.write(rec)
                } else if action == "discard" {
                    rec.status = .discarded
                    try store.write(rec)
                    // discarding the current one makes the decision it replaced current again
                    if wasActive { try restorePrevious() }
                } else if rec.status == .proposed {
                    // approving a proposal makes it current: it replaces the active one of its key
                    rec.status = .active
                    rec = try store.save(rec).saved
                } else if resubject, rec.status == .active {
                    rec.supersedes = nil   // it no longer replaces anything under the old subject
                    rec = try store.save(rec).saved   // new chain key: replaces that subject's active one
                    try restorePrevious()   // the old subject's previous decision is current again
                } else {
                    try store.write(rec)
                }
            }
            if edited, caller == nil { await memory.scores.penalize(id, ScoreStore.userEdit, reason: tr("editada pelo usuário", "edited by the user")) }
            if action != "approve" || wasProposed {   // approving a proposal (a procedure too) makes it: created by the user
                var ev = MemoryEvent(type: action == "approve" ? .created : action == "archive" ? .archived : .retracted, ids: [id], source: "user")
                ev.place(store: repo.key)
                memory.events.emit(ev)
            }
            // L3: the user decided on a waiting quote: its correction job is moot (never a second rule)
            await cancelCorrection(quote: id)
            return out

        case "memory.trust":
            // P1 "Confiar": the memory as it reads now becomes the daemon's (the file is left as the user edited it)
            let id = try id()
            let rec = try await repo.run { m -> MemoryRecord in
                guard let rec = m.store.all().records.first(where: { $0.id == id }) else {
                    throw ProtocolError(code: .notFound, message: "memory \(id.uuidString.lowercased()) not found")
                }
                return rec
            }
            memory.provenance.record(rec)
            return .object(["id": .string(id.uuidString.lowercased()), "trusted": .bool(true)])

        case "memory.promote":
            let id = try id()
            guard lotArg != nil || myLot != nil else { throw invalid("'memory.promote' moves a lot memory: you are in no lot (app: --lot)") }
            let src = lotArg != nil ? repo : stores[0]
            let target = project
            let old = try await src.run { m -> MemoryRecord in
                guard let rec = m.store.all().records.first(where: { $0.id == id && $0.status == .active }) else {
                    throw ProtocolError(code: .notFound, message: "memory \(id.uuidString.lowercased()) not found")
                }
                return rec
            }
            // a feedback is the user's rule: only the app (or the curator) moves it
            if caller != nil, MemoryLearning.usersKind(old.kind) {
                throw ProtocolError(code: .unauthorized, message: "a \(old.kind.rawValue) memory is the user's: only the app can promote it")
            }
            let rec = MemoryRecord(kind: old.kind, scope: target === memory.global ? .global : .project, subject: old.subject,
                                   title: old.title, body: old.body, path: old.path, reviewed: caller == nil && old.reviewed, pinned: caller == nil && old.pinned,   // an agent's promotion is unreviewed and unpinned
                                   supersedes: old.id, origin: old.origin, aliases: old.aliases)
            let saved = try await target.run { m in try m.store.save(rec).saved }   // replaces the project's active one of that subject
            try await src.run { m in
                var o = old; o.status = .superseded; o.supersededBy = saved.id; o.updatedAt = saved.updatedAt
                try m.store.write(o)
            }
            return try memJSON(saved, target, ["promotedFrom": .string(id.uuidString)])

        case "memory.supersede":   // DX backlog 9: a stale memory retired by a newer one (memory restore undoes it)
            let id = try id()
            guard let by = UUID(uuidString: try need(r, "by")) else { throw invalid("'by' must be a memory id") }
            guard by != id else { throw invalid("a memory can't supersede itself") }
            return try await update(id) { rec, m in
                guard m.store.all().records.contains(where: { $0.id == by && $0.status == .active }) else {
                    throw ProtocolError(code: .notFound, message: "active memory \(by.uuidString.lowercased()) not found")
                }
                rec.status = .superseded; rec.supersededBy = by
                try m.store.write(rec)
            }

        case "memory.enforce":   // PRD B3: a check now enforces this pitfall/decision, so it leaves the injection (not the search)
            let id = try id(), clear = flag(r, "clear"), by = str(r, "by")
            guard clear != (by != nil) else { throw invalid(tr("diga --by <caminho> ou --clear", "say --by <path> or --clear")) }
            let agent = caller != nil
            if let by {
                // B3.4: the app names the repo (never its cwd's); the item's repo is the caller's worktree
                guard agent || str(r, "repo") != nil else { throw invalid(tr("--by: o app precisa dizer --repo <repositório git>", "--by: the app must say --repo <git repository>")) }
                guard let root = project.root else { throw invalid(tr("--by precisa de um repositório git", "--by needs a git repository")) }
                // the charset first: a name with a line break or a control character is never echoed
                guard MapDrift.safePath(by), isRepoRelative(by) else {
                    throw invalid(tr("--by: caminho relativo à raiz do repo, sem '..', só letras, dígitos e ._/@+-", "--by: path relative to the repo root, no '..', only letters, digits and ._/@+-"))
                }
                let facts = config.gitFacts(root)
                guard let head = await facts.head(), await facts.existed(at: head, by) == true,
                      try await project.run({ _ in Self.isRegularFile(root.appendingPathComponent(by).path) }) else {
                    throw invalid(tr("--by: '\(by)' não é um arquivo rastreado em HEAD deste repositório", "--by: '\(by)' is not a file tracked at HEAD of this repository"))
                }
            }
            // B3.4: an agent changes only a project memory of its own store (as `memory.supersede`); a global or a lot one
            // is shared with others, so only the app marks or unmarks it
            let reach = agent ? [project] : [repo, project, memory.global].reduce(into: [RepoMemory]()) { a, s in if !a.contains(where: { $0 === s }) { a.append(s) } }
            for s in reach {
                let found = try await s.run { m -> (rec: MemoryRecord, changed: Bool)? in
                    guard var rec = m.store.all().records.first(where: { $0.id == id }),
                          !agent || MemoryService.visible(rec, paddock: paddockName, lot: m.lotId) else { return nil }
                    guard !agent || rec.scope == .project else {
                        throw ProtocolError(code: .unauthorized, message: tr("só o dono impõe itens globais ou de lote", "only the owner enforces global or lot items"))
                    }
                    guard rec.kind == .pitfall || rec.kind == .decision else {
                        throw ProtocolError(code: .invalidArgs, message: tr("só armadilha (pitfall) ou decisão pode ser imposta por checagem; esta é \(rec.kind.rawValue)", "only a pitfall or decision can be enforced by a check; this one is \(rec.kind.rawValue)"))
                    }
                    guard by != nil || rec.enforcedBy != nil else { return (rec, false) }   // --clear with nothing to clear
                    rec.enforcedBy = by
                    try m.store.write(rec)
                    return (rec, true)
                }
                guard let found else { continue }
                guard found.changed else { return try memJSON(found.rec, s, ["message": .string(tr("não estava imposto", "was not enforced"))]) }
                let rec = found.rec
                var ev = MemoryEvent(type: .enforced, terminal: caller?.id, ids: [id], kinds: [rec.kind.rawValue], scopes: [rec.scope.rawValue],
                                     source: caller == nil ? "user" : "agent", reason: by, mode: clear ? "clear" : "set")
                ev.place(store: s.key)
                memory.events.emit(ev)
                return try memJSON(rec, s)
            }
            // the agent sees it in a store it may not change (its lot's, the global one)
            if agent {
                for s in stores where s !== project {
                    if try await s.run({ m in m.store.all().records.contains { $0.id == id && MemoryService.visible($0, paddock: paddockName, lot: m.lotId) } }) {
                        throw ProtocolError(code: .unauthorized, message: tr("só o dono impõe itens globais ou de lote", "only the owner enforces global or lot items"))
                    }
                }
            }
            throw ProtocolError(code: .notFound, message: tr("memória \(id.uuidString.lowercased()) não encontrada", "memory \(id.uuidString.lowercased()) not found"))

        case "memory.restore":
            let id = try id()
            let rec = try await repo.run { m in try MemoryCleanup.restore(id, store: m.store, index: m.index()) }
            await memory.scores.reset(id)   // a restored memory starts over
            await memory.lifecycle.userKept(id, now: Date())
            return try memJSON(rec, repo)

        case "memory.pin", "memory.unpin":
            let pinned = r.command == "memory.pin"
            return try await update(try id()) { rec, m in rec.pinned = pinned; try m.store.write(rec) }

        case "memory.flag":   // the agent's judgement of a memory injected into its own session (admin token: no session, refused)
            let verdicts = ["useful", "wrong", "outdated"].filter { flag(r, $0) || str(r, "verdict") == $0 }
            guard verdicts.count == 1, str(r, "verdict").map({ verdicts.contains($0) }) ?? true, let verdict = FlagVerdict(rawValue: verdicts[0]) else {
                throw invalid(tr("diga um veredito: --useful, --wrong ou --outdated", "give a verdict: --useful, --wrong or --outdated"))
            }
            let (session, target) = try await memory.flagTarget(caller?.id, prefix: try need(r, "id"))
            let reason = String(LotBoards.scrub(str(r, "reason") ?? "", secrets: await auth.secrets())
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
            var rec: MemoryRecord?
            for s in stores where rec == nil { rec = try await s.run { m in m.store.all().records.first { $0.id == target } } }
            let (contested, queued) = try await memory.applyFlag(session: session, id: target, record: rec, verdict: verdict, reason: reason, terminal: caller?.id)
            return .object(["id": .string(target.uuidString.lowercased()), "contested": .bool(contested), "queued": .bool(queued)])

        case "memory.cleanup":
            let apply = flag(r, "apply"), scores = await memory.scores.all()
            let (items, changed) = try await repo.run { m -> ([CleanupItem], [UUID]) in
                let index = try m.requireIndex()
                let records = m.store.all().records
                var stats: [UUID: MemoryStats] = [:]
                for rec in records { if let s = index.stats(rec.id) { stats[rec.id] = s } }
                let items = MemoryCleanup.plan(records: records, stats: stats, scores: scores, now: Date())
                return (items, apply ? try MemoryCleanup.apply(items, store: m.store).map(\.id) : [])
            }
            return .object(["items": try isoJSON(items), "applied": .array(changed.map { .string($0.uuidString) })])

        case "memory.digest":
            let since = try str(r, "since").map { s throws(ProtocolError) -> Date in
                guard let d = ISO8601DateFormatter().date(from: s) else { throw invalid("since must be an ISO 8601 date") }
                return d
            } ?? .distantPast
            await settleConfirms()
            var entries = digest.since(since, openAsks: true)
            // the panel names a store with `repo`: that store's learnings and the lots' (a lot is shared by projects), never another project's
            if str(r, "repo") != nil { entries = entries.filter { $0.store == repo.key || $0.store.hasPrefix("lot:") } }
            return .object(["entries": try isoJSON(entries), "curator": try isoJSON(await curator.status())])

        case "memory.undo", "memory.resolve":
            guard let e = UUID(uuidString: try need(r, "entry")) else { throw invalid("'entry' must be a digest entry id") }
            if r.command == "memory.undo" { return try isoJSON(try await undoDigest(e)) }
            let keep = try need(r, "keep")
            guard ["newer", "older"].contains(keep) else { throw invalid("keep must be newer|older") }
            return try isoJSON(try await resolveAsk(e, keepNewer: keep == "newer"))

        case "memory.confirm":   // "Parece uma correção sua — confirmar?": Confirmar | Descartar (the app only)
            guard let e = UUID(uuidString: try need(r, "entry")) else { throw invalid("'entry' must be a digest entry id") }
            let action = try need(r, "action")
            guard ["confirm", "discard"].contains(action) else { throw invalid("action must be confirm|discard") }
            return try isoJSON(try await confirmLikely(e, confirm: action == "confirm"))

        case "memory.consolidate":   // run now: the store's cleanup (in the digest) and its cluster job queued
            await consolidate(repo)
            return .object(["queued": .number(Double(await curator.queued(kind: .consolidate).filter { $0.store == repo.key }.count))])

        case "memory.capture":   // a terminal: its own conversation; the app: --terminal <name>
            let t: TerminalRecord
            if let me = caller { t = me } else {
                let n = try need(r, "terminal")
                guard let x = ws.terminals.first(where: { $0.name == n }) else { throw ProtocolError(code: .notFound, message: "Terminal '\(n)' not found") }
                t = x
            }
            guard await captureConversationNow(t.id) else {
                throw ProtocolError(code: .notFound, message: "no conversation seen for '\(t.name)' yet")
            }
            return .object(["queued": .number(Double(await curator.queued(kind: .conversation).count))])

        case "memory.stats":
            return try await memoryStats(r, caller: caller, myLot: myLot, lotArg: lotArg, project: project, stores: stores, paddock: paddockName)

        case "memory.engine":
            return try await memoryEngine(r)

        case "memory.curator":   // admin-only (the app's Preferências): cap, consent, provider/model, test, testCall
            func provider(_ k: String) throws(ProtocolError) -> CuratorProvider? {
                guard let v = str(r, k) else { return nil }
                guard let p = CuratorProvider(rawValue: v) else {
                    throw invalid("'\(k)' must be one of \(CuratorProvider.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                return p
            }
            if flag(r, "noCap") { await curator.setCap(nil) } else if let n = try num(r, "cap", max: 10_000) { await curator.setCap(Int(n)) }
            if let d = str(r, "dream") {
                guard ["on", "off"].contains(d) else { throw invalid("'dream' must be on|off") }
                await curator.setDream(d == "on")
            }
            if let p = try provider("consent") { await curator.consent(p) }   // the sheet was accepted: before the switch
            if let p = try provider("provider") { try await curator.setProvider(p, model: str(r, "model")) }
            var extra: [String: JSONValue] = [:]
            if flag(r, "test") {
                let t = await curator.test()
                extra["test"] = .object(["availability": .string(t.availability), "models": .array(t.models.map { .string($0) })])
            }
            if flag(r, "cursorLogin") {   // the Preferences' "Entrar": the app opens a terminal with this line, on a click only
                guard let exe = BinaryLocator.locate("cursor-agent", env: await userEnv.current(), home: NSHomeDirectory()) else {
                    throw ProtocolError(code: .unavailable, message: CursorCuratorRunner.missing)
                }
                do { extra["cursorLogin"] = .string(try CursorCuratorRunner.prepareLogin(root: config.paths.root, exe: exe)) }
                catch { throw ProtocolError(code: .internal, message: "curator: \(error.localizedDescription)") }
            }
            if flag(r, "testCall") {
                extra["testCall"] = .array(try await curator.testCalls().map {
                    .object(["format": .string($0.format), "result": .string($0.result)])
                })
            }
            guard case .object(var o) = try isoJSON(await curator.status()) else { throw ProtocolError(code: .internal, message: "curator status") }
            o.merge(extra) { _, new in new }
            return .object(o)

        case "memory.dream":   // --dryRun: any terminal, its own repo (read only); a pass now: admin only
            var r = r
            if flag(r, "dry-run") { r.args["dryRun"] = .bool(true) }   // P4: the kebab spelling the help used is the same flag
            if !flag(r, "dryRun"), caller != nil { throw ProtocolError(code: .unauthorized, message: "'memory.dream' without --dry-run is admin-only") }
            return try await dreamCommand(r, repo: repo, now: Date())

        case "memory.purge":
            let n = try await repo.run { m -> Int in
                let gone = m.store.all().records.filter { $0.status == .discarded }
                for rec in gone { try m.store.delete(rec.id) }
                return gone.count
            }
            return .object(["deleted": .number(Double(n))])

        case "memory.repos":
            var seen: [RepoMemory] = []
            for cwd in ws.terminals.map(\.cwd) + ws.paddocks.flatMap({ [$0.repoRoot, $0.path] }) {
                let m = await memory.repo(for: cwd)
                if m !== memory.global, !seen.contains(where: { $0 === m }) { seen.append(m) }
            }
            seen.append(memory.global)
            return .array(seen.map { m in
                var o: [String: JSONValue] = ["path": .string(m.path), "scope": .string(m.scope.rawValue)]
                if let f = ws.paddocks.first(where: { $0.path == m.root?.path }) {
                    o["paddock"] = .string(f.name)
                }
                return .object(o)
            })

        default:
            throw invalid("Unknown command '\(r.command)'")
        }
    }

    /// `memory.save`'s validation and store choice: `repo` is the caller's (its cwd's), `paddock` its paddock's name.
    /// Returns the saved record, the store it went to and the record it replaced (same subject).
    /// `proposed`: written as a proposal (R12: an agent's procedure waits for the user), replacing nothing.
    func saveMemory(_ kind: MemoryKind, scope: MemoryScope, subject rawSubject: String, title rawTitle: String, body: String,
                    path rawPath: String?, repo: RepoMemory, paddock paddockName: String?, lot: Lot? = nil,
                    origin: String, proposed: Bool = false, links: [MemoryLink] = [],
                    quando: String? = nil) async throws -> (MemoryRecord, RepoMemory, MemoryRecord?) {
        func invalid(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }
        // memory is never secret-bearing: a live token pasted in is hidden
        let secrets = await auth.secrets()
        func hide(_ x: String) -> String { secrets.reduce(x) { $0.replacingOccurrences(of: $1, with: "[hidden]") } }
        let subject = MemoryRecord.normalize(hide(rawSubject))
        let title = hide(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        let body = hide(body)
        guard !subject.isEmpty, !title.isEmpty else { throw invalid("subject and title must not be blank") }
        guard subject.count <= 300, title.count <= 300, body.utf8.count <= 64 * 1024 else {
            throw invalid("subject/title are limited to 300 characters and body to 64 KiB")
        }
        var target = repo, effective = scope, paddock: String?, lotId: UUID?
        switch scope {
        case .lot:
            guard let lot else { throw invalid("scope 'lot' needs a terminal in a lot (app: --lot)") }
            target = await memory.lotStore(lot.id); lotId = lot.id
        case .paddock:
            guard let paddockName, repo.root != nil else { throw invalid("scope 'paddock' needs a terminal on a paddock") }
            paddock = paddockName
        case .global: target = memory.global
        case .project: if repo.root == nil { effective = .global }   // outside git: the global store
        }
        var path = rawPath
        if let p = path, let root = target.root?.path, p.hasPrefix(root + "/") { path = String(p.dropFirst(root.count + 1)) }
        if let p = path, !isRepoRelative(p) { throw invalid("path must be relative to the repo root (no '..')") }
        var rec = MemoryRecord(kind: kind, scope: effective, paddock: paddock, lotId: lotId, subject: subject, title: title, body: body,
                               path: path, status: proposed ? .proposed : .active, origin: origin)
        rec.links = links.map { MemoryLink(id: $0.id, type: $0.type, reason: hide($0.reason)) }
        rec.quando = quando.map(hide)
        let new = rec
        let (saved, old) = try await target.run { m -> (saved: MemoryRecord, superseded: MemoryRecord?) in
            if proposed { try m.store.write(new); return (new, nil) }
            return try m.store.save(new)
        }
        return (saved, target, old)
    }

    /// `memory.save`'s `links` (an array of {id, type, reason}, or that array as JSON text from the CLI), each id resolved
    /// among the memories of `stores` (the full id or a unique prefix of 8 or more). Throws on any bad entry.
    func saveLinks(_ raw: JSONValue?, among stores: [RepoMemory]) async throws -> [MemoryLink] {
        func invalid(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }
        var items: [JSONValue]
        switch raw {
        case nil, .null?: return []
        case .array(let a)?: items = a
        case .string(let t)?:
            guard case .array(let a)? = try? JSONDecoder().decode(JSONValue.self, from: Data(t.utf8)) else {
                throw invalid("links must be a JSON array of {id, type, reason}")
            }
            items = a
        default: throw invalid("links must be an array of {id, type, reason}")
        }
        var ids: [String] = []
        for s in stores { ids += try await s.run { $0.exists ? $0.store.all().records.map { $0.id.uuidString.lowercased() } : [] } }
        return try items.map { item throws(ProtocolError) -> MemoryLink in
            guard case .object(let o) = item, case .string(let rawId)? = o["id"], case .string(let rawType)? = o["type"] else {
                throw invalid("each link needs id and type")
            }
            guard let type = MemoryLink.Kind(rawValue: rawType) else {
                throw invalid("link type '\(rawType)' must be relacionada|substitui|contradiz|cita")
            }
            var reason = ""
            if case .string(let t)? = o["reason"] { reason = t.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard reason.count <= MemoryLink.reasonMax else { throw invalid("link reason is limited to \(MemoryLink.reasonMax) characters") }
            let want = rawId.lowercased(), hits = Set(want.count >= 8 ? ids.filter { $0.hasPrefix(want) } : [])
            guard hits.count == 1, let id = hits.first.flatMap({ UUID(uuidString: $0) }) else {
                throw invalid("link id '\(rawId)' is no memory you can see (nothing saved)")
            }
            return MemoryLink(id: id, type: type, reason: reason)
        }
    }

    /// A project decision, saved as `memory.save` would for a caller whose cwd is `cwd` (nil: the global store);
    /// a later one with the same subject replaces it. `by`: the record's origin.
    @discardableResult
    func saveDecision(subject: String, title: String, body: String, cwd: String?, by: String) async throws -> MemoryRecord {
        var repo = memory.global
        if let cwd { repo = await memory.repo(for: cwd) }
        return try await saveMemory(.decision, scope: .project, subject: subject, title: title, body: body, path: nil,
                                    repo: repo, paddock: nil, origin: by).0
    }

    /// A record for agents/the app: ISO dates plus where it lives (`file`) and extras.
    /// `path` itself is a regular file: not a directory, not a symlink (never followed).
    static func isRegularFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    /// The line the owner sees in the terminal ("guardei: <title>" / "saved: <title>", the CLI and the MCP tool print it
    /// first): one line, whatever the title holds.
    static func saveLine(_ title: String) -> String {
        tr("guardei: ", "saved: ") + title.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    private func memJSON(_ rec: MemoryRecord, _ s: RepoMemory, _ extra: [String: JSONValue] = [:]) throws -> JSONValue {
        guard case .object(var o) = try isoJSON(rec) else { return .null }
        o["file"] = .string(s.file(rec))
        o["verified"] = .bool(memory.provenance.isVerified(rec))
        if let id = s.lotId { o["lot"] = .string(ws.lots.first { $0.id == id }?.name ?? id.uuidString.lowercased()) }
        if let p = rec.enforcedBy { o["enforced"] = .string("imposta por \(p)") }   // what `memory get`/`search` show the reader
        o.merge(extra) { _, b in b }
        return .object(o)
    }

    private func isoString(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }

    /// w3-10: a loop task's terminal (`MemoryService.noteLoopTerminal`), placed as its `searched` events are (its lot, its
    /// cwd's project): without it `memory stats --project`/`--lot` drops the `loopTask` and the task's pulls count 0.
    func noteLoopTerminal(_ id: UUID) async {
        loopTerminalIds.insert(id)
        let cwd = ws.terminals.first { $0.id == id }?.cwd
        let project = if let cwd { await memory.repo(for: cwd).root?.path } else { String?.none }
        await memory.noteLoopTerminal(id, lot: ws.lot(of: id)?.id, project: project)
    }

    private func searched(_ me: TerminalRecord, ids: [UUID], lot: UUID?, project: String?) {
        memory.events.emit(MemoryEvent(type: .searched, terminal: me.id, lot: lot, project: project, ids: ids, hits: ids.count,
                                    engine: "old", moment: "query"))   // ponytail: `memory.search` is the old search in every mode
    }

    /// `memory.stats`: the period's events (and 30 days before it, for dead memories and repeats) in the caller's scope —
    /// an agent: its lot's, its project's and the global ones, never another lot's; the app: all, or `--project`/`--lot`;
    /// `--terminal` narrows to one terminal's. Records (dead memories, age, score) come from the stores in that scope.
    private func memoryStats(_ r: Request, caller: TerminalRecord?, myLot: Lot?, lotArg: Lot?, project: RepoMemory, stores: [RepoMemory],
                             paddock: String?) async throws -> JSONValue {
        let now = Date()
        guard let since = MemoryObservability.since(str(r, "since") ?? "7d", now: now) else {
            throw ProtocolError(code: .invalidArgs, message: "since must be like 7d, 24h, 2w or an ISO 8601 date")
        }
        if caller != nil, let l = lotArg, l.id != myLot?.id { throw ProtocolError(code: .notFound, message: "Lot '\(l.name)' not found") }
        let tid = try str(r, "terminal").map { n throws(ProtocolError) -> UUID in
            guard let t = ws.terminals.first(where: { $0.name == n }) else { throw ProtocolError(code: .notFound, message: "Terminal '\(n)' not found") }
            return t.id
        }
        let projectArg = caller == nil ? str(r, "project") : nil
        let mine = project.root?.path
        func placed(lot: UUID?, project p: String?) -> Bool {
            if let l = lotArg, lot != l.id { return false }
            if caller != nil {
                if let lot, lot != myLot?.id { return false }
                if let p, p != mine { return false }
            } else if let projectArg, p != projectArg { return false }
            return true
        }
        let from = min(since, now.addingTimeInterval(-Double(MemoryObservability.deadAfterDays) * 86_400))
        let events = memory.events.read(since: from).filter { placed(lot: $0.lot, project: $0.project) && (tid == nil || $0.terminal == tid) }
        var scoped = stores
        if let projectArg { scoped = [await memory.repo(for: projectArg)] }
        var records: [MemoryRecord] = []
        for s in scoped {
            records += try await s.run { m in m.store.all().records.filter { $0.status == .active } }
                .filter { caller == nil || MemoryService.visible($0, paddock: paddock, lot: s.lotId) }
        }
        let open = digest.since(.distantPast, openAsks: true).filter {
            var e = MemoryEvent(type: .asked); e.place(store: $0.store)
            return placed(lot: e.lot, project: e.project)
        }
        let provenance = memory.provenance
        var report = MemoryObservability.compute(events: events, since: since, now: now, records: records, verified: provenance.isVerified,
                                         scores: await memory.scores.all(),
                                         openDigest: open, curator: await curator.status(), lifecycle: await memory.lifecycle.all())
        report.context = Self.contextStats(root: config.paths.root, events: events, since: since, now: now, paddock: caller == nil ? nil : paddock ?? "")
        return try isoJSON(report)
    }
}

private extension String {
    /// `LotBoards.scrub` (live tokens, key=/password=/Bearer/sk-) on injected memory text.
    func scrubbed(_ secrets: Set<String>) -> String { LotBoards.scrub(self, secrets: secrets) }
}

extension CommandRouter {
    /// The agent a terminal runs: its preset, or the program its command starts (`custom`): claude|cursor|codex|other.
    static func agentName(_ t: TerminalRecord) -> String {
        if AgentLaunch.isClaude(t) { return "claude" }
        let program = t.command.flatMap(EssentialPaths.commandAgent)?.name
        if t.preset == .cursor || program == "cursor-agent" { return "cursor" }
        if t.preset == .codex || program == "codex" { return "codex" }
        return "other"
    }

    /// `t` runs an agent: by preset, or (`custom`) by the program its command starts.
    static func isAgent(_ t: TerminalRecord) -> Bool { [.claude, .codex, .cursor].contains(t.preset) || agentName(t) != "other" }

    /// Cursor's sessionStart (spec 2026-11-17 cursor memory §1–2): the whole text, the focus block's bytes and memories.
    static let cursorCap = 9_000, focusBudget = 2_500, focusMax = 8
    static let hourMinute: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm"; return f }()

    /// `text` in at most `max` UTF-8 bytes: whole lines dropped from the end, never into `keep` (its prefix).
    static func capped(_ text: String, keep: String, max: Int) -> String {
        guard text.utf8.count > max else { return text }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        while lines.joined(separator: "\n").utf8.count > max, lines.joined(separator: "\n").utf8.count > keep.utf8.count { lines.removeLast() }
        let out = lines.joined(separator: "\n")
        return out.utf8.count <= max ? out : String(decoding: Array(keep.utf8.prefix(max)), as: UTF8.self)
    }

    /// F2 Z1: a loop reviewer, by either mark the router has: its id in `loopReviewers` (set in its summon) or a `cwd`
    /// inside `reviewRoot` (a reviewer a fallen daemon left, no longer marked). Either is enough: a terminal wrongly
    /// taken for one only loses its memory block. ponytail: the name tail (`AgentNaming.isReviewer`) is not required.
    /// Hooks here; the reads it would run itself (`collie memory search`, `lot.*`) are `reviewMemoryDenied` (F2 V3).
    /// F2 V3 (reviewMemoryDenied): the reads a reviewer would run itself (`collie memory search`: it has `COLLIE_TOKEN`
    /// and the CLI); with `lot.*` (in `lotCommand`) they are refused to it, the judged agent's words never reach its judge.
    static let reviewMemoryReads: Set<String> = ["memory.search", "memory.list", "memory.get", "memory.checklist",
                                                 "memory.context", "memory.doc-search"]
    static func reviewMemoryDenied(_ command: String) -> ProtocolError {
        ProtocolError(code: .unauthorized, message: "'\(command)' is refused to a loop reviewer: it judges the tree, not the memories of who it judges")
    }

    func reviewerHooksBare(_ t: TerminalRecord) -> Bool {
        if loopReviewers.contains(t.id) { return true }
        let root = SignedAppCheck.realPath(WorkLoop.reviewRoot(of: config.paths.root))
        return SignedAppCheck.realPath(URL(fileURLWithPath: t.cwd)).hasPrefix(root + "/")
    }

    /// `prefix` (8+ hex characters, or a UUID's start) → the one visible memory's id in `stores`; refuses none or several.
    func memoryId(prefix raw: String, stores: [RepoMemory], caller: TerminalRecord?, paddock: String?) async throws(ProtocolError) -> UUID {
        let shown = raw.trimmingCharacters(in: .whitespaces).lowercased(), p = shown.replacingOccurrences(of: "-", with: "")
        guard p.count >= 8, shown.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { throw ProtocolError(code: .invalidArgs, message: "'id' must be a memory id") }
        let prov = memory.provenance
        var found: Set<UUID> = []
        for s in stores {
            found.formUnion((try? await s.run { m in
                m.store.all().records.filter {
                    $0.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "").hasPrefix(p)
                        // an agent never probes ids the ledger does not vouch for: unverified, hidden and unknown all look alike
                        && (caller == nil || (MemoryService.visible($0, paddock: paddock, lot: m.lotId) && prov.isVerified($0)))
                }.map(\.id)
            }) ?? [])
        }
        guard found.count == 1, let id = found.first else {
            throw ProtocolError(code: found.isEmpty ? .notFound : .invalidArgs,
                                message: found.isEmpty ? "memory \(shown) not found" : tr("id ambíguo: use mais caracteres", "ambiguous id: use more characters"))
        }
        return id
    }

    /// The query a prompt's memory retrieval uses: for a loop's attempt (the engine on) its task, read from the packet
    /// (`TaskPacket.retrievalQuery`), not the packet's first terms (boilerplate); anything else, the prompt itself.
    static func hookQuery(prompt: String, loop: Bool, engine: Bool) -> String {
        guard loop, engine, let q = TaskPacket.retrievalQuery(prompt) else { return prompt }
        return q
    }

    /// One 2048-byte budget: retractions, the rules pushed to the caller (`pull`: also the user's rules changed since its
    /// session started), board posts addressed to it (newest first), the user's comments on its pages, then memories
    /// relevant to `query` and document chunks; scrubbed. `pull`: `memory.task` (relevance leaves the pending uses alone).
    fileprivate func promptBlock(_ me: TerminalRecord, paddock: String?, lot myLot: Lot?, query: String, pull: Bool) async -> String {
        if reviewerHooksBare(me) { return "" }   // F2 Z1: `memory.task` too (the hook of an agent with no prompt hook)
        var left = 2048, parts: [String] = []
        func add(_ s: String) { if !s.isEmpty { parts.append(s); left -= s.utf8.count + 2 } }
        let ret = await memory.retractions(for: me.id, paddock: paddock, lot: myLot?.id, limit: left)
        add(ret)
        await refreshSkills(me.id, force: !ret.isEmpty)   // a retracted procedure leaves its dir; a new lot, its set
        // ponytail: retractions that overflowed hold the rest for the next prompt (titles are one line: no "\n…" inside)
        if ret.contains("\n… e mais ") || ret.contains("\n… and ") { left = 0 }   // both languages: the header may be written in either
        add(await memory.pushedRules(for: me.id, cwd: me.cwd, paddock: paddock, lot: myLot?.id, limit: left))
        if pull, left > 0 { add(await memory.newRules(for: me.id, cwd: me.cwd, paddock: paddock, lot: myLot?.id, limit: left)) }
        if let myLot, left > 0 { add(await boards.inject(to: me.id, lot: myLot, limit: left)) }
        if left > 0 { add(await commentsInject(to: me.id, limit: left)) }   // the user's comments on its pages, also outside a lot
        let w = try? await work.active(terminal: me.id)
        let engine = CollieSettings.load(config.paths.root).memoryEngineMode
        if engine == .shadow, left > 0 { await memory.shadow(.start, for: me.id, cwd: me.cwd, paddock: paddock, lot: myLot?.id, text: query, push: !pull, limit: left) }
        if left > 0 { add(await memory.relevant(for: me.id, cwd: me.cwd, paddock: paddock, lot: myLot?.id, work: w?.id, prompt: query, limit: left, pull: pull, engine: engine == .on)) }
        if left > 0 { add(await memory.docHits(for: me.id, cwd: me.cwd, paddock: paddock, lot: myLot?.id, prompt: query, limit: min(left, 1_800))) }
        return parts.joined(separator: "\n\n").scrubbed(await auth.secrets())
    }
}
