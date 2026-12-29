import Foundation
import CollieCore
import CollieProtocol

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
        await chatTouched(tid)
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

    /// `check` of a Claude terminal (one Claude runs, or whose hooks named a Claude transcript): `now:`, the conversation
    /// from its transcript and a `next:` cursor for `--since`. nil for any other terminal (Codex, Cursor: as before).
    func claudeCheck(_ t: TerminalRecord, lines: Int, since: String?) async throws(ProtocolError) -> String? {
        guard Self.agentName(t) == "claude" || claudeChecks.path[t.id] != nil else {
            if since != nil { throw ProtocolError(code: .invalidArgs, message: "--since works for Claude terminals only") }
            return nil
        }
        var cursor: ClaudeCheck.Cursor?
        if let since {
            guard let c = ClaudeCheck.decode(since) else {
                throw ProtocolError(code: .invalidArgs, message: "--since takes the `next:` value a check printed")
            }
            cursor = c
        }
        let (url, held) = await claudeTranscript(t.id)
        guard let url else {
            if let held, let other = ws.terminals.first(where: { $0.id == held }) {
                return "now: unknown\n(\(other.name) resumed the same conversation: its transcript is read there)"
            }
            return "now: starting"
        }
        let projects = await claudeProjectsDir(t), secrets = await auth.secrets(), at = Date()
        guard let r = ClaudeCheck.read(url, projects: projects, since: cursor, maxLines: lines, secrets: secrets, now: at) else {
            return "now: unknown\n(the transcript cannot be read)"
        }
        // with --since the window may not reach back to the open tool: `now:` reads the plain tail
        let state = cursor == nil ? r.view
            : ClaudeCheck.read(url, projects: projects, maxLines: 50, secrets: secrets, now: at)?.view ?? r.view
        let written = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        var out = ["now: " + ClaudeCheck.now(claudeSignals(t.id), view: state, lastWrite: written, at: at)]
        if r.reset { out.append("(the transcript was replaced or truncated: read from its end, not from --since)") }
        out += r.view.lines
        if r.view.sidechain > 0 { out.append("(\(r.view.sidechain) sub-agent lines hidden)") }
        out.append("next: " + ClaudeCheck.encode(r.cursor))
        return out.joined(separator: "\n")
    }
}

extension ClaudeCheck {
    /// No hook and no transcript write for this long while a turn looks open: `now:` says `unknown` (a lost Stop, a
    /// killed agent), never `idle`. ponytail: one bound for thinking and tools alike; a tool silent longer reads unknown.
    static let quiet: TimeInterval = 15 * 60

    /// `check`'s `now:` (design §6.3), from the hook signals and the rendered window: `idle` only after a Stop seen after
    /// the last UserPromptSubmit; `starting` after SessionStart with no prompt yet; `running <tool> Ns` / `thinking Ns`
    /// while a turn is open; `unknown` with no signal at all (a restarted daemon), after an Esc interruption, past `quiet`.
    static func now(_ h: ClaudeHooks, view: View, lastWrite: Date?, at: Date) -> String {
        func secs(_ d: Date) -> Int { max(0, Int(at.timeIntervalSince(d))) }
        guard let p = h.prompt else { return h.stop != nil ? "idle" : h.start != nil ? "starting" : "unknown" }
        if let s = h.stop, s >= p { return "idle" }
        if at.timeIntervalSince(max(p, lastWrite ?? p)) > quiet { return "unknown" }
        if view.lines.last(where: { $0.hasPrefix("› ") })?.hasPrefix("› [Request interrupted") == true { return "unknown" }
        if let o = view.open.last { return "running \(o.name) \(secs(max(o.since ?? p, p)))s" }
        return "thinking \(secs(p))s"
    }

    static func encode(_ c: Cursor) -> String { "\(c.dev).\(c.ino).\(c.offset)" }

    static func decode(_ s: String) -> Cursor? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        let n = parts.compactMap { UInt64($0) }
        return parts.count == 3 && n.count == 3 ? Cursor(dev: n[0], ino: n[1], offset: n[2]) : nil
    }
}
