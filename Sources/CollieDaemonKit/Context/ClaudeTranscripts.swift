import Foundation
import CollieCore

/// The hook signals of one Claude terminal that `check`'s `now:` reads: its SessionStart, its last UserPromptSubmit and
/// its last Stop (not a continued one), as the daemon received them (in memory: a restart starts with none, and `now:`
/// says `unknown` until the next hook, never `idle`).
struct ClaudeHooks: Equatable, Sendable {
    var start: Date?
    var prompt: Date?
    var stop: Date?
}

/// Per terminal: the Claude transcript its hooks name, vetted (`TranscriptChunk.allowed` under the terminal's Claude
/// projects dir) at SessionStart, UserPromptSubmit and Stop, and its hook signals. A file two terminals share (both
/// resumed the same conversation) belongs to the one whose hook named it last: the other one's `check` says so.
/// ponytail: one entry per terminal, never pruned (tiny), as `ConversationTriggers`.
struct ClaudeTranscripts {
    var path: [UUID: URL] = [:]
    /// Real path → the terminal whose hook named it last.
    var owner: [String: UUID] = [:]
    var hooks: [UUID: ClaudeHooks] = [:]

    enum Event { case start, prompt, stop }

    /// `<projects>/<cwd, each non-alphanumeric byte a dash>/<session>.jsonl`, as Claude names it, for `cwd` or its real
    /// path; nil when neither exists. ponytail: a cwd encoded past 200 characters (Claude shortens it) is not looked for.
    static func rebuild(cwd: String, session: String, projects: URL) -> String? {
        guard UUID(uuidString: session) != nil else { return nil }
        for c in [cwd, SignedAppCheck.realPath(URL(fileURLWithPath: cwd))] {
            let enc = String(c.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
            guard enc.count <= 200 else { continue }
            let f = projects.appendingPathComponent(enc).appendingPathComponent(session + ".jsonl").path
            if FileManager.default.fileExists(atPath: f) { return f }
        }
        return nil
    }
}

extension CommandRouter {
    /// A Claude hook of `tid` (SessionStart, UserPromptSubmit, a Stop that ends the turn) named `transcript`: its signal
    /// noted, the path vetted and kept with `tid` as its owner. A refused path forgets the one kept before (the terminal's
    /// file is unknown then). A Cursor terminal's hooks name Cursor's files: not kept here.
    func claudeHook(_ tid: UUID, transcript: String?, _ event: ClaudeTranscripts.Event, at: Date = Date()) async {
        switch event {
        case .start: claudeChecks.hooks[tid, default: .init()].start = at
        case .prompt: claudeChecks.hooks[tid, default: .init()].prompt = at
        case .stop: claudeChecks.hooks[tid, default: .init()].stop = at
        }
        guard let transcript, let me = ws.terminals.first(where: { $0.id == tid }), Self.agentName(me) != "cursor" else { return }
        claudeKeep(tid, TranscriptChunk.allowed(transcript, projectsDir: await claudeProjectsDir(me)))
    }

    private func claudeKeep(_ tid: UUID, _ url: URL?) {
        claudeChecks.path[tid] = url
        if let url { claudeChecks.owner[url.path] = tid }
    }

    /// `tid`'s vetted transcript, `heldBy` another terminal when that one's hook named the same file last (then no `url`).
    /// None kept (a restarted daemon): rebuilt from the conversation id the terminal record keeps.
    func claudeTranscript(_ tid: UUID) async -> (url: URL?, heldBy: UUID?) {
        if claudeChecks.path[tid] == nil, let me = ws.terminals.first(where: { $0.id == tid }), let s = me.session,
           !["cursor", "codex"].contains(s.agent) {
            let projects = await claudeProjectsDir(me)
            if let f = ClaudeTranscripts.rebuild(cwd: me.cwd, session: s.id, projects: projects),
               let url = TranscriptChunk.allowed(f, projectsDir: projects), claudeChecks.owner[url.path] == nil {
                claudeKeep(tid, url)
            }
        }
        guard let url = claudeChecks.path[tid] else { return (nil, nil) }
        if let other = claudeChecks.owner[url.path], other != tid { return (nil, other) }
        return (url, nil)
    }

    func claudeSignals(_ tid: UUID) -> ClaudeHooks { claudeChecks.hooks[tid] ?? .init() }
}
