import Foundation
import CollieCore

/// Token cost visualizer: the Stop hook's transcript reads, off the hook path. `enqueue` only notes the session (a second
/// Stop while one is pending replaces it: one read per session) and wakes the one worker; the worker vets the path
/// (`TranscriptChunk.allowed`), reads the new part off the actor (`TokenUsageReader`) and appends to the ledger. Every
/// failure is silent: a refused path, an unreadable or too big file add nothing. `gate`: a test's hold before each read.
actor TokenCapture {
    struct Job: Sendable { var transcript: String, agent: String, paddock: String?, terminal: UUID?, projectsDir: URL }

    let ledger: TokenLedger
    private let autoDrain: Bool, gate: (@Sendable () async -> Void)?
    private var pending: [String: Job] = [:]
    /// The message ids counted per session in this process (dedupe across reads and rewrites).
    /// ponytail: kept for the daemon's life; a few KB per session, pruned if it ever shows.
    private var seen: [String: Set<String>] = [:]
    private var worker: Task<Void, Never>?

    init(ledger: TokenLedger, autoDrain: Bool = true, gate: (@Sendable () async -> Void)? = nil) {
        self.ledger = ledger; self.autoDrain = autoDrain; self.gate = gate
    }

    var pendingCount: Int { pending.count }

    func enqueue(session: String, transcript: String, agent: String, paddock: String?, terminal: UUID? = nil, projectsDir: URL) {
        pending[session] = Job(transcript: transcript, agent: agent, paddock: paddock, terminal: terminal, projectsDir: projectsDir)
        if autoDrain, worker == nil { worker = Task { await self.run() } }
    }

    /// Returns once every pending read is done (the running worker's included).
    func drain() async {
        while true {
            if let w = worker { await w.value; continue }
            guard !pending.isEmpty else { return }
            worker = Task { await self.run() }
        }
    }

    private func run() async {
        while let (session, job) = pending.first {
            pending[session] = nil
            await read(session, job)
        }
        worker = nil
    }

    private func read(_ session: String, _ job: Job) async {
        guard let url = TranscriptChunk.allowed(job.transcript, projectsDir: job.projectsDir) else { return }
        await gate?()
        let mark = await ledger.offset(session: session), offset = mark?.offset ?? 0
        if await ledger.paused {   // the user's switch: nothing read, and what is said meanwhile is never filled in later
            var st = stat()
            if stat(url.path, &st) == 0 { await ledger.setOffset(session: session, offset: UInt64(st.st_size), userTurn: mark?.userTurn ?? 0) }
            return
        }
        let known = seen[session], ids = known ?? [], turn = mark?.userTurn ?? 0
        guard let r = try? await UnixSocketClient.offPool({ () -> (turns: [TokenTurn], end: UInt64, seen: Set<String>, userTurn: Int)? in
            var s = ids, u = turn
            return TokenUsageReader.read(url, from: offset, seen: &s, userTurn: &u).map { ($0.turns, $0.end, s, u) }
        }) else { return }
        seen[session] = r.seen
        // rewritten while no ids of it were in memory (a daemon restart): its calls cannot be told from the counted ones
        if known != nil || r.end >= offset {
            await ledger.append(r.turns.map { LedgerEntry($0, session: session, agent: job.agent, paddock: job.paddock, terminal: job.terminal) })
        }
        await ledger.setOffset(session: session, offset: r.end, userTurn: r.userTurn)
    }
}

extension CommandRouter {
    /// A Stop that named `transcript`: its token usage queued for the ledger (session: the agent's id, else the
    /// transcript's name). Called detached: the hook never waits on it.
    func captureTokens(_ tid: UUID, transcript: String, session: String?) async {
        guard let me = ws.terminals.first(where: { $0.id == tid }) else { return }
        let projects = await claudeProjectsDir(me)
        let s = session ?? URL(fileURLWithPath: transcript).deletingPathExtension().lastPathComponent
        await tokenCapture.enqueue(session: s, transcript: transcript, agent: Self.agentName(me),
                                   paddock: ws.paddocks.first { $0.id == me.paddockId }?.name, terminal: tid, projectsDir: projects)
    }
}
