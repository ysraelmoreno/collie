import Foundation
import CollieCore
import CollieProtocol
import CollieTerminal
import Synchronization

/// "Something changed": a terminal's output, an ask's state, a badge, an inbox entry. Carries no data: whoever
/// re-checks a condition on change instead of on a timer (tests, p3-2) reads the state it cares about.
final class ChangePulse: Sendable {
    private let subs = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])
    /// Subscribe before reading the state, so a change in between is not missed (one pending pulse is kept).
    func changes() -> AsyncStream<Void> {
        let (s, c) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let k = UUID()
        subs.withLock { $0[k] = c }
        c.onTermination = { [weak self] _ in self?.subs.withLock { _ = $0.removeValue(forKey: k) } }
        return s
    }
    func fire() { for c in subs.withLock({ Array($0.values) }) { c.yield() } }
}

public struct AskResult: Sendable, Equatable {
    public enum Source: String, Sendable { case hook, idle }
    public var output: String
    public var source: Source
    public var truncated: Bool
    /// C1: how the ask's check ended (`ask --check`); nil: no check was asked.
    public var check: AskCheckReport?
    public init(output: String, source: Source, truncated: Bool, check: AskCheckReport? = nil) {
        self.output = output; self.source = source; self.truncated = truncated; self.check = check
    }
}

/// Tracks whether a terminal enabled bracketed paste (`ESC[?2004h` / `ESC[?2004l`); fed from the PTY queue.
final class PasteModeTracker: @unchecked Sendable {
    private static let on = Data("\u{1B}[?2004h".utf8), off = Data("\u{1B}[?2004l".utf8)
    private let lock = NSLock()
    private var carry = Data()      // tail of the previous read: sequences may split across reads
    private var _enabled = false
    var enabled: Bool { lock.withLock { _enabled } }

    func feed(_ d: Data) {
        lock.withLock {
            let buf = carry + d
            let a = buf.range(of: Self.on, options: .backwards)?.lowerBound
            let b = buf.range(of: Self.off, options: .backwards)?.lowerBound
            if let a, a > (b ?? Int.min) { _enabled = true } else if b != nil { _enabled = false }
            carry = Data(buf.suffix(Self.on.count - 1))
        }
    }
}

/// What happened to a terminal's pending approval: `raised` a new one (the chat says so), `updated` the same one
/// (redrawn at another width, or restored after keys it ignored), `cleared` (answered: input, an approval).
enum ApprovalEvent: Sendable, Equatable { case raised(Approval), updated(Approval), cleared(UUID) }

/// The approval prompt a terminal shows that nobody answered: the hub's `AttentionDetector` on the output, fed on the
/// PTY queue (no hop through the hub, so no lag), or Claude Code's `Notification` hook. Only input clears it (the user's
/// keys, a written prompt, an approval) or a new, different prompt replaces it, so the chat never types into a dialog
/// it lost track of. Output right after an input is scanned once `Fanout.inputQuiet` is over (`QuietDetector`); keys the
/// prompt ignored (nothing printed, or only an in-place redraw) put it back then.
/// An approval is written only while its captured text (`Approval.prompt`) is still a contiguous block of the last
/// `screenLines` non-empty lines (`take`).
final class ApprovalTracker: @unchecked Sendable {
    static let promptLines = 15, screenLines = 40
    private let lock = NSLock()
    private var quiet: QuietDetector
    private let terminalId: UUID, name: String
    private let scrollback: ScrollbackBuffer
    /// Called under the lock, so events keep their order.
    private let onEvent: @Sendable (ApprovalEvent) -> Void
    private var _pending: Approval?
    private var fromHook = false   // raised by the hook: the screen match that follows is the same dialog
    private var heldHook: String?  // a hook that came right after input: raised when the window ends
    private var restorable: Approval?   // cleared by input: back if the keys drew no reaction (window end)
    private var inputs = 0         // counts inputs: a re-raise only if none came since the answer
    /// `now`: tests drive the clock.
    init(terminalId: UUID, name: String, preset: Preset, agent: String? = nil, scrollback: ScrollbackBuffer,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }, onEvent: @escaping @Sendable (ApprovalEvent) -> Void) {
        self.terminalId = terminalId; self.name = name; self.scrollback = scrollback; self.onEvent = onEvent
        quiet = QuietDetector(preset: preset, agent: agent, now: now)
    }
    var pending: Approval? { lock.withLock { _pending } }
    /// Output since the last input is not scanned yet (its window is open, or over and not scanned): a prompt may be
    /// on screen that `pending` doesn't show yet.
    var inWindow: Bool { lock.withLock { quiet.unscanned } }

    func feed(_ d: Data) { scan(ANSI.strip(String(decoding: d, as: UTF8.self))) }

    private func scan(_ text: String) {
        lock.withLock {
            let why = quiet.feed(text)
            let prev = quiet.ended != nil ? restorable : nil
            if quiet.ended != nil { restorable = nil }
            if let why {
                heldHook = nil   // the screen saw the dialog itself
                let prompt = Self.capture(scrollback)
                // the hook's dialog now drawn (the card shows it: an event), or the same one drawn again (a resize:
                // same id, no chat line, no event — the card's text only wraps differently)
                if var a = _pending, fromHook || Self.sameDialog(a, why, prompt) {
                    a.prompt = prompt; _pending = a
                    if fromHook { fromHook = false; onEvent(.updated(a)) }
                    return
                }
                // the cleared prompt drawn again (an arrow key moved Select's cursor): the same request, no chat line
                if var prev, _pending == nil, Self.sameDialog(prev, why, prompt) { prev.prompt = prompt; restore(prev); return }
                onEvent(.raised(raise(AttentionDetector.kind(why), why, hook: false)))
                return
            }
            // ponytail: keys that printed no newline (nothing, an in-place redraw, a char typed at a line prompt) left
            // the prompt where it was; ceiling — a program that takes the key silently and works quietly for the window
            // is taken for one that ignored it (as R9), until the next input
            if let prev, _pending == nil, quiet.ended?.contains("\n") == false { restore(prev); return }
            guard let m = heldHook, !quiet.unscanned else { return }
            heldHook = nil
            if _pending == nil { onEvent(.raised(raise(.menu, m, hook: true))) }
        }
    }

    /// `a`'s dialog drawn again, maybe at another width (a resize): same reason, and the same text from a few lines above
    /// the one that shows the reason on (what the dialog asks about, then its options), once spacing, line breaks and box
    /// borders are gone; at another width those lines hold more or less of it, so one may be the end of the other.
    // ponytail: heuristic — the shorter must be at least half the longer; a question wrapped at the new width (its
    // reason no longer on one line) counts as a new prompt
    static func sameDialog(_ a: Approval, _ why: String, _ prompt: String) -> Bool {
        guard a.reason == why else { return false }
        if a.prompt == prompt { return true }
        func tail(_ s: String) -> String? {
            let lines = s.split(separator: "\n")
            guard let i = lines.lastIndex(where: { $0.range(of: why, options: .caseInsensitive) != nil }) else { return nil }
            return String(String.UnicodeScalarView(lines[max(0, i - 4)...].joined().unicodeScalars.filter {
                !$0.properties.isWhitespace && !(0x2500...0x257F).contains($0.value) && $0 != "❯" && $0 != ">" }))   // borders, cursor
        }
        guard let x = tail(a.prompt), let y = tail(prompt) else { return false }
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        return !short.isEmpty && long.hasSuffix(short) && short.count * 2 >= long.count
    }

    private func restore(_ a: Approval) {   // under lock
        _pending = a; fromHook = false
        onEvent(.updated(a))
    }

    /// Claude's hook announced a permission dialog (Claude sends it only while the dialog is still open, 6 s after it
    /// appeared). Ignored when one is already pending (the screen saw it first); right after input, held until the window
    /// ends, so a dialog drawn then is not lost.
    func hookPermission(_ message: String) {
        lock.withLock {
            guard _pending == nil else { return }
            guard !quiet.unscanned else { heldHook = message; return }   // the input's window-end scan raises it
            onEvent(.raised(raise(.menu, message, hook: true)))
        }
    }

    /// The user's keys, or an unguarded ask's prompt (`echo`: its echo is not a prompt). A prompt they don't move comes
    /// back when the window ends.
    func input(echo: String? = nil) { lock.withLock { answered(echo: echo, restore: true) } }

    enum Gate: Equatable { case written, pending, window }
    /// A guarded prompt's write: counted as input only when no approval is pending and no output is waiting to be
    /// scanned, in one step (a prompt raised between a separate check and the input would be cleared, then typed into).
    func inputIfClear(echo: String) -> Gate {
        lock.withLock {
            if _pending != nil { return .pending }
            if quiet.unscanned { return .window }
            answered(echo: echo, restore: false)
            return .written
        }
    }
    /// Inputs counted so far (tests: an approval counts once, not again through the hub).
    var inputCount: Int { lock.withLock { inputs } }

    /// Approval `id` if it is still the pending prompt and still on screen; taken (answered from now on) so nothing else
    /// answers it. A stale one stays pending: only input clears it, the chat keeps refusing. `inputs`: for `reraise`.
    func take(_ id: UUID) -> (approval: Approval, inputs: Int)? {
        lock.withLock {
            guard let a = _pending, a.id == id else { return nil }
            // gone from the screen: nothing is written, and it is dropped so its card goes (`approve` says it is stale)
            guard onScreen(a) else { drop(); return nil }
            answered(echo: nil, restore: false); heldHook = nil   // R9 puts it back if the key is ignored
            return (a, inputs)
        }
    }

    /// The answer's key drew no reaction (R9: a Select in typeahead mode ignores "1"): `a` is pending again, unless
    /// there was input or another prompt since.
    func reraise(_ a: Approval, ifInputs n: Int) {
        lock.withLock {
            guard inputs == n, _pending == nil, stillAsked(a) else { return }
            _pending = a; fromHook = false
            onEvent(.raised(a))
        }
    }

    /// Drops the pending approval (`id`: only that one) and writes nothing: a Stop hook (no dialog is open), or the user
    /// dismissed it (they look at the terminal themselves).
    @discardableResult
    func dismiss(_ id: UUID? = nil) -> Bool {
        lock.withLock {
            guard let a = _pending, id == nil || a.id == id else { return false }
            drop()
            return true
        }
    }

    private func drop() {   // under lock
        _pending = nil; fromHook = false; restorable = nil; heldHook = nil
        onEvent(.cleared(terminalId))
    }

    private func raise(_ kind: ApprovalKind, _ reason: String, hook: Bool) -> Approval {   // under lock
        let a = Approval(terminalId: terminalId, terminal: name, kind: kind, reason: reason, prompt: Self.capture(scrollback))
        _pending = a; fromHook = hook
        return a
    }

    private func answered(echo: String?, restore: Bool) {   // under lock
        let was = _pending
        // keys in a row: the prompt the first one cleared is the one to put back, unless a line break came after any of
        // them (`y⏎` then `ls`: answered — never brought back)
        restorable = restore ? (was ?? (quiet.unscanned && !quiet.heldHasNewline ? restorable : nil)) : nil
        quiet.input(echo: echo); _pending = nil; fromHook = false; inputs += 1
        if was != nil { onEvent(.cleared(terminalId)) }
        DispatchQueue.global().asyncAfter(deadline: QuietDetector.windowEnd) { [weak self] in self?.windowEnded() }
    }

    /// The window is over: scan what it held; an overflow is decided once the output stayed stopped.
    func windowEnded() {
        scan("")
        guard lock.withLock({ quiet.overflowArmed }) else { return }
        DispatchQueue.global().asyncAfter(deadline: QuietDetector.overflowEnd) { [weak self] in self?.overflowCheck() }
    }

    /// `QuietDetector.overflowCheck`: an overflowed window whose output stayed stopped is an `unknown` approval.
    func overflowCheck() {
        lock.withLock {
            guard _pending == nil, let why = quiet.overflowCheck() else { return }
            onEvent(.raised(raise(AttentionDetector.kind(why), why, hook: false)))
        }
    }

    /// `a`'s dialog is the last thing drawn: a dialog that took the key is followed by something else.
    private func stillAsked(_ a: Approval) -> Bool {
        let block = a.prompt.split(separator: "\n").map(String.init)
        return !block.isEmpty && Self.lines(scrollback, block.count) == block
    }

    private func onScreen(_ a: Approval) -> Bool {
        let block = a.prompt.split(separator: "\n").map(String.init)
        let screen = Self.lines(scrollback, Self.screenLines)
        return !block.isEmpty && block.count <= screen.count
            && (0...(screen.count - block.count)).contains { screen[$0..<($0 + block.count)].elementsEqual(block) }
    }

    static func capture(_ sb: ScrollbackBuffer) -> String { lines(sb, promptLines).joined(separator: "\n") }

    /// The last `n` non-empty lines on screen (ANSI stripped, trailing blanks trimmed).
    // ponytail: scrollback is append-only text, not a screen grid: a cursor-positioned redraw appends its frame again
    static func lines(_ sb: ScrollbackBuffer, _ n: Int) -> [String] {
        let text = sb.text(since: max(0, sb.mark() - 64 * 1024)).text
        let all = text.split(separator: "\n").map { String($0.reversed().drop(while: \.isWhitespace).reversed()) }
        return Array(all.filter { !$0.isEmpty }.suffix(n))
    }
}

/// The ask's time limits, in one place so tests inject short ones (M11.1). `production` holds the daemon's numbers;
/// the code path is the same either way, only the durations come from outside.
public struct AskLimits: Sendable, Equatable {
    /// Idle fallback: a turn with no hook ends once its output was quiet this long.
    public var idleQuiet: Duration
    /// Cap of a timed-out turn that still holds its target's slot (lost hook, hung agent).
    public var heldMax: Duration
    /// How long a Claude capture block holds the queue when the continued Stop never comes.
    public var captureHold: Duration
    /// Injection readiness: a fresh terminal is ready once it printed and then stayed quiet this long...
    public var readyQuiet: Duration
    /// ...or this long after attach, whatever it shows.
    public var readyMax: Duration
    /// A Claude prompt written and no UserPromptSubmit after this: not submitted, if the agent is quiet too.
    public var submitConfirm: Duration
    /// The shortest turn timeout an `ask`/`wait` request may ask for, in seconds.
    public var minTimeoutSeconds: Double
    /// An `afterQuiet` write (a reply typed into its asker, the user's ask) waits for its target to print nothing
    /// this long (production: the hub's `working` window, what the badge reads).
    public var replyQuiet: Duration = StreamHub.workingWindow
    /// rv-1: the Enter waits at most this long for the paste's echo on screen (`PromptInjector.echoed`); `submitDelay` is the least.
    public var echoMax: Duration = .seconds(3)
    /// P14: a Claude shows no input until its SessionStart hooks ran (slow under load): with no input signal it is
    /// forced ready only after this, not `readyMax`.
    public var claudeReadyMax: Duration = .seconds(45)

    public static let production = AskLimits(idleQuiet: .seconds(2), heldMax: .seconds(600), captureHold: .seconds(120),
                                             readyQuiet: .milliseconds(300), readyMax: .seconds(10), submitConfirm: .seconds(8),
                                             minTimeoutSeconds: 1)

    public init(idleQuiet: Duration, heldMax: Duration, captureHold: Duration, readyQuiet: Duration, readyMax: Duration,
                submitConfirm: Duration, minTimeoutSeconds: Double) {
        self.idleQuiet = idleQuiet; self.heldMax = heldMax; self.captureHold = captureHold
        self.readyQuiet = readyQuiet; self.readyMax = readyMax; self.submitConfirm = submitConfirm
        self.minTimeoutSeconds = minTimeoutSeconds
    }
}

/// Owns everything about inter-agent asks: per-target FIFO, deadlock graph, hook/idle completion, timeouts.
public actor AskCoordinator {
    private struct Target {
        var name: String
        var preset: Preset
        var process: PTYProcess
        var scrollback: ScrollbackBuffer
        var paste: PasteModeTracker
        var approval: ApprovalTracker
        var queue: [UUID] = []
        var inflight: (id: UUID, mark: Int)?
        var attachedAt = ContinuousClock.now
        var ready = false   // latched by the readiness poller; pump injects nothing before it
        /// Latched on the first `turn.completed`: from then on the target completes by hook only (no idle fallback).
        var hookCapable = false
        /// Last turn finished by idle before the latch; its hook may still be on its way and is not a new turn.
        var idleOwed = false
        /// Output of that idle-finished turn (tail): a hook whose message isn't in it is the current turn's, not
        /// the owed one. nil = unknown (held turn expired): swallow the next hook unconditionally.
        var owedText: String?
        /// In-flight ask during which an owed hook was swallowed without proof it was the owed one: it may have
        /// been this ask's own hook, so this turn is not held on timeout and owes nothing on cap expiry.
        var swallowedFor: UUID?
        /// A re-pump is scheduled for a user ask waiting for the agent to stop working.
        var quietPoll = false
        /// Claude's Stop may answer with a capture block: no queued ask is typed until the daemon decided, and, when it
        /// blocked, until the continued Stop (or `captureHoldMax`): the capture turn never takes, or answers, an ask.
        var captureHold: UUID?
        /// Claude as launched by Collie (no custom command): it enables bracketed paste and has our hooks.
        var claudeTUI = false
        /// Cursor (preset or a custom `cursor-agent` command): idle waits while its footer says it is working.
        var cursorTUI = false
        /// A prompt was written: `ask`'s fresh-agent guard is over.
        var typed = false
        var sessionHooked = false   // SessionStart reached the daemon: this Claude's hooks work
        var submits = 0             // UserPromptSubmit hooks seen
        /// A turn is running (UserPromptSubmit seen, its Stop not yet): a prompt written now waits in Claude's queue.
        var inTurn = false
        var turnEnds = 0            // Stop hooks seen (not continued)
        /// The in-flight prompt written to this Claude whose UserPromptSubmit hasn't come: a Stop now ends an earlier turn.
        var awaitingSubmit: UUID?
        /// `awaitingSubmit` was written with no turn running: a Stop before its UserPromptSubmit is its own turn's (a short
        /// turn, the hook late to a slow daemon), and that late hook is owed (`submitOwed`): it starts no turn.
        var awaitingIdle = false, submitOwed = false
        /// M2.0: a prompt written to it had its Enter sent again (`confirmSubmit`). Never reset: the loop reads it
        /// after its ask, and a loop's agent lives for one attempt.
        var submitRetried = false
        /// rv-1: the in-flight prompt's paste and each Enter written after it (the diagnosis of a "did not submit").
        var pastedAt: ContinuousClock.Instant?
        var enters: [ContinuousClock.Instant] = []
    }
    private struct Waiter {
        var from: UUID, to: UUID, prompt: String, raw: Bool
        /// Caller resumed once written; the waiter stays in flight until its turn ends (hook/idle/hold cap)
        /// so the next queued ask isn't typed into, or completed by, the injected prompt's turn.
        var inject = false
        /// The user's ask: typed only once the target printed nothing for `StreamHub.workingWindow` (it is not
        /// working on a turn of its own), so the reply is never another turn's.
        var afterQuiet = false
        /// Never typed while the target shows an unanswered approval prompt: its Enter would answer it blindly.
        var guardsApproval = false
        /// Timed out after delivery: caller already failed; the turn still holds the slot until it ends.
        var held = false
        /// R17: the app's work chat (`askAsUser`): the user's own text.
        var user = false
        /// `ask --no-wait`: the asker isn't blocked, so no edge in the deadlock graph.
        var detached = false
        /// An agent's task to another agent: the asker's registered name, typed before the prompt (`senderPrefix`).
        var senderName: String?
        /// The id the prefix shows (`ask --no-wait`: its inbox id); nil: the waiter's own, short.
        var askId: String?
        /// A hookless Cursor's task: the prompt ends asking it to answer with `collie reply` (a clean, immediate answer).
        var replyHint = false
        /// `ask --no-wait`: told once the prompt is written (and, for a Claude TUI, submitted) — the inbox's deliveredAt.
        var onDelivered: (@Sendable () -> Void)?
        /// `askDelivered` logged (once); `finish` then logs `askDone`.
        var announced = false
        var cont: CheckedContinuation<Result<AskResult, ProtocolError>, Never>?
        var timer: Task<Void, Never>?
    }

    /// D1: Cursor's `preToolUse` seen, its `postToolUse` not yet (since when): the terminal is mid-turn even with a quiet screen.
    /// Capped by `heldMax`, so a tool whose post never came (cancelled) does not hold an ask for ever.
    private var toolSince: [UUID: ContinuousClock.Instant] = [:]
    // ponytail: the last event wins (a `post` clears the mark). Counting the tools in flight was tried and held real Cursor
    // turns for 10 minutes: a Cursor turn sends more `preToolUse` than `postToolUse` (parallel reads), so the count never
    // came back to zero. The ceiling: two parallel tools with one `post` release the turn early.
    func cursorTool(_ t: UUID, running: Bool) {
        toolSince[t] = running ? .now : nil
        // hb6 m7: a turn the user typed (no ask in flight) ends by idle too, so the router's `cursorStop` hears it
        guard !running, let tg = targets[t], tg.cursorTUI, tg.inflight == nil, !userTurnWatch.contains(t) else { return }
        userTurnWatch.insert(t)
        poll { await $0.pollUserTurn(t) }
    }
    /// Calls `check` every 100 ms until it returns false or the coordinator is gone (the idle pollers share it).
    private nonisolated func poll(_ check: @escaping @Sendable (AskCoordinator) async -> Bool) {
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, await check(self) else { return }
            }
        }
    }
    /// hb6 m7: Cursor terminals watched for the idle end of a turn no ask is waiting on.
    private var userTurnWatch: Set<UUID> = []
    /// Idle as `pollIdle` sees it (quiet, no working footer, no tool running): the turn ended. An ask taking over stops it
    /// (its own `pollIdle` tells the router). False stops the poller.
    private func pollUserTurn(_ to: UUID) -> Bool {
        guard let t = targets[to], t.inflight == nil else { userTurnWatch.remove(to); return false }
        guard let last = t.process.lastOutputAt, ContinuousClock.now - last >= idleQuiet, !Self.cursorIsWorking(t.scrollback),
              toolSince[to] == nil else { return true }
        userTurnWatch.remove(to)
        cursorTurnSink.yield(to)
        return false
    }
    /// A Cursor turn ended by idle (its ask just closed): the router asks the plug-ins' `stop` (D1). nil: dropped.
    nonisolated let cursorTurnEnds: AsyncStream<UUID>
    private nonisolated let cursorTurnSink: AsyncStream<UUID>.Continuation

    /// Injection readiness: a fresh terminal (login shell, agent TUI) can drop typeahead while it initialises.
    /// Ready once it printed something and then stayed quiet `limits.readyQuiet`, or `limits.readyMax` after attach.
    static let readyPoll: Duration = .milliseconds(50)
    /// A Claude still printing at `submitConfirm` may be mid-turn (it queues the prompt): given up on, unreported, here.
    static let submitConfirmMax: Duration = .seconds(30)
    /// Longer than this, an `ask` to a fresh agent is a task, not the answer to its dialog (`ask B y`).
    static let dialogAnswerMax = 8

    private let idleQuiet: Duration
    /// R12: what the app typed into each terminal, tainted by every write made here (asks, injects, the chat).
    nonisolated let provenance = InputProvenance()
    /// Where an ask's delivery and end go (the router points it at the memory event log; spec 2026-11-17 cursor memory §6).
    nonisolated let askEvents = AskEventSink()
    /// Fired on every change of `targets`/`waiters` and on every attached terminal's output (after its scrollback append).
    nonisolated let changed = ChangePulse()
    private var targets: [UUID: Target] = [:] { didSet { changed.fire() } }
    private var waiters: [UUID: Waiter] = [:] { didSet { changed.fire() } }   // queued + in-flight asks; also the deadlock graph (from -> to)
    /// `collie wait` callers blocked on a working agent: the deadlock graph's other edges (from -> to).
    private var waitEdges: [UUID: (from: UUID, to: UUID)] = [:]

    private let heldMax: Duration
    /// Every approval prompt as it appears, changes or clears (one consumer: the router tells the chat and the panels).
    nonisolated let approvalEvents: AsyncStream<ApprovalEvent>
    private nonisolated let approvalSink: AsyncStream<ApprovalEvent>.Continuation
    /// Guarded prompts held back because output after an input was not scanned yet (tests).
    private(set) var windowDeferrals = 0
    private let captureHoldMax: Duration
    private let submitConfirm: Duration
    /// Every time limit of this coordinator (M11.1): the daemon passes `AskLimits.production`, tests short ones.
    nonisolated let limits: AskLimits
    /// A4: renders a terminal's output into its screen (the daemon's `screenRenderer`); nil: Cursor's idle answer is the scrollback.
    private let screenRenderer: (@Sendable (Data, _ cols: Int, _ rows: Int) -> String)?
    public init(limits: AskLimits, screenRenderer: (@Sendable (Data, _ cols: Int, _ rows: Int) -> String)? = nil) {
        self.limits = limits; self.screenRenderer = screenRenderer
        idleQuiet = limits.idleQuiet; heldMax = limits.heldMax; captureHoldMax = limits.captureHold
        submitConfirm = limits.submitConfirm
        (approvalEvents, approvalSink) = AsyncStream.makeStream(of: ApprovalEvent.self, bufferingPolicy: .bufferingNewest(100))
        (cursorTurnEnds, cursorTurnSink) = AsyncStream.makeStream(of: UUID.self, bufferingPolicy: .bufferingNewest(100))
    }
    public init(idleQuietSeconds: Double, heldMaxSeconds: Double = 600, captureHoldSeconds: Double = 120,
                submitConfirmSeconds: Double? = nil, screenRenderer: (@Sendable (Data, Int, Int) -> String)? = nil) {
        var l = AskLimits.production
        l.idleQuiet = .seconds(idleQuietSeconds); l.heldMax = .seconds(heldMaxSeconds); l.captureHold = .seconds(captureHoldSeconds)
        if let submitConfirmSeconds { l.submitConfirm = .seconds(submitConfirmSeconds) }
        self.init(limits: l, screenRenderer: screenRenderer)
    }

    /// Registers a spawned terminal. Wires output (paste-mode tracking) and exit (fails its asks).
    public func attach(_ rec: TerminalRecord, process: PTYProcess, scrollback: ScrollbackBuffer) {
        let sink = approvalSink, paste = PasteModeTracker(), changed = changed
        // p3-5: an approval raised, restored or cleared on a timer (no output) is a change too
        let approval = ApprovalTracker(terminalId: rec.id, name: rec.name, preset: rec.preset, agent: CommandRouter.agentName(rec), scrollback: scrollback) { sink.yield($0); changed.fire() }
        // ponytail: output read between spawn and this assignment isn't scanned; an agent enabling
        // bracketed paste within those microseconds would get plain input. Hook it in PTYProcess.init if seen.
        process.onOutput = { paste.feed($0); approval.feed($0); changed.fire() }
        let prov = provenance, tid = rec.id
        process.onWrite = { origin, d in if origin == .user { prov.typed(tid, d) } else { prov.taint(tid) } }   // R16
        // a prompt printed before the hook (a trust dialog at launch): scanned on the PTY queue, as the hub does
        process.serialized { approval.feed(Data(scrollback.snapshot().data.suffix(4096))) }
        targets[rec.id] = Target(name: rec.name, preset: rec.preset, process: process, scrollback: scrollback, paste: paste,
                                 approval: approval)
        targets[rec.id]?.claudeTUI = rec.command == nil && rec.preset == .claude
        targets[rec.id]?.cursorTUI = CommandRouter.agentName(rec) == "cursor"
        let id = rec.id, me = ObjectIdentifier(process)
        // replays if already exited; ignored once the terminal was replaced by a new launch with the same id
        let prevExit = process.onExit
        process.onExit = { [weak self] code in prevExit?(code); Task { await self?.exited(id, me) } }
        // ponytail: 50 ms sampling may miss a quiet window shorter than readyQuiet + readyPoll
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.readyPoll)
                guard let self, await self.pollReady(id, me) else { return }
            }
        }
    }

    public func ask(from: UUID, to: UUID, prompt: String, raw: Bool, timeout: Duration, detached: Bool = false, askId: String? = nil,
                    onDelivered: (@Sendable () -> Void)? = nil) async throws(ProtocolError) -> AskResult {
        guard let t = targets[to], t.process.isRunning else {
            throw ProtocolError(code: .notRunning, message: "Terminal '\(targets[to]?.name ?? to.uuidString)' is not running")
        }
        if reaches(to, from) {
            throw ProtocolError(code: .deadlock,
                                message: "Deadlock: '\(t.name)' is already waiting on '\(name(from))'; '\(name(from))' cannot ask '\(t.name)'")
        }
        // R7: unguarded on purpose — v1 asks answer prompts (a Shepherd's `collie ask B y`); but a task sent to an agent
        // still opening must not answer its trust dialog with an Enter and be lost
        let task = t.claudeTUI && !t.typed && prompt.count > Self.dialogAnswerMax
        // the name is the registry's, never the asker's text; --raw and a dialog's answer (`ask B y`) stay exact
        let sender = !raw && from != to && prompt.count > Self.dialogAnswerMax ? targets[from]?.name : nil
        return try await enqueue(Waiter(from: from, to: to, prompt: prompt, raw: raw, guardsApproval: task, detached: detached,
                                  senderName: sender, askId: askId, replyHint: sender != nil && t.cursorTUI,
                                  onDelivered: onDelivered, cont: nil), timeout: timeout)
    }

    static let replyMax = 8192
    static let replyHintLine = "\n(Ao terminar, EXECUTE no shell: collie reply \"<resposta curta>\". Escrever o comando no texto nao envia a resposta.)"

    /// `collie reply`: completes the in-flight ask addressed to `terminal` with `message`. Throws `.notFound` when none is
    /// waiting for it (an inject's or the user's turn is not an ask to answer). Changes nothing else: the turn still ends
    /// by idle (no hook latch), so the next ask to a Cursor that forgets `reply` finishes too.
    func reply(terminal: UUID, message: String) throws(ProtocolError) {
        guard !message.isEmpty, message.utf8.count <= Self.replyMax else {
            throw ProtocolError(code: .invalidArgs, message: "reply: 1 to \(Self.replyMax) bytes")
        }
        guard let id = targets[terminal]?.inflight?.id, let w = waiters[id], !w.inject, !w.user, !w.held, w.from != terminal else {
            throw ProtocolError(code: .notFound, message: "no ask is waiting for your reply: `collie reply` answers an ask addressed to you; to report on your own, use `collie notify \"<text>\"`")
        }
        finish(id, .success(AskResult(output: message, source: .hook, truncated: false)))
    }

    /// What an agent's ask to another agent is typed after: who sent it, never editable by the sender.
    static func senderPrefix(name: String, askId: String) -> String {
        let clean = String(String.UnicodeScalarView(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0 }))
        return "[collie] pedido de \(clean.prefix(64)) (ask \(askId)): "
    }

    /// An edge `from -> to` for as long as `from` blocks waiting for `to`'s turn. Throws `.deadlock` if `to` already
    /// waits (ask or wait) on `from`.
    public func beginWait(from: UUID, to: UUID) throws(ProtocolError) -> UUID {
        if reaches(to, from) {
            throw ProtocolError(code: .deadlock,
                                message: "Deadlock: '\(name(to))' is already waiting on '\(name(from))'; '\(name(from))' cannot wait on '\(name(to))'")
        }
        let token = UUID()
        waitEdges[token] = (from, to)
        return token
    }

    public func endWait(_ token: UUID) { waitEdges[token] = nil }

    /// F3: the asks and waits `from` blocks on now (not the detached ones): what it waits for, not work it does.
    public func blocking(from: UUID) -> Int {
        waiters.values.filter { $0.from == from && $0.to != from && !$0.detached }.count + waitEdges.values.filter { $0.from == from }.count
    }

    /// The user's ask (work chat): same FIFO, readiness gate and hook/idle completion as `ask`, but no caller
    /// terminal, so no edge in the deadlock graph (`from == to`, as `inject`).
    /// `onDelivered`: told once the prompt is written, as `ask`'s (the remote API's `askState delivered`).
    public func askAsUser(to: UUID, prompt: String, timeout: Duration,
                          onDelivered: (@Sendable () -> Void)? = nil) async throws(ProtocolError) -> AskResult {
        guard let t = targets[to], t.process.isRunning else {
            throw ProtocolError(code: .notRunning, message: "Terminal '\(targets[to]?.name ?? to.uuidString)' is not running")
        }
        return try await enqueue(Waiter(from: to, to: to, prompt: prompt, raw: false, afterQuiet: true, guardsApproval: true, user: true,
                                        onDelivered: onDelivered, cont: nil),
                                 timeout: timeout)
    }

    /// Types `prompt` into `to` through the same readiness gate and FIFO as `ask`; returns once written,
    /// not when the turn ends. The turn still holds the queue, up to `hold`.
    /// `afterQuiet`: typed only once `to` is idle (printed nothing for `limits.replyQuiet`, not waiting on an ask).
    public func inject(to: UUID, prompt: String, hold: Duration = .seconds(1800), afterQuiet: Bool = false) async throws(ProtocolError) {
        guard let t = targets[to], t.process.isRunning else {
            throw ProtocolError(code: .notRunning, message: "Terminal '\(targets[to]?.name ?? to.uuidString)' is not running")
        }
        // from == to: adds no edge to the deadlock graph
        // R10: never typed into a pending approval prompt (a summon's first prompt, a herd role)
        _ = try await enqueue(Waiter(from: to, to: to, prompt: prompt, raw: false, inject: true, afterQuiet: afterQuiet, guardsApproval: true, cont: nil),
                              timeout: hold)
    }

    private func enqueue(_ waiter: Waiter, timeout: Duration) async throws(ProtocolError) -> AskResult {
        let id = UUID(), to = waiter.to
        let r = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Result<AskResult, ProtocolError>, Never>) in
                var w = waiter
                w.cont = c
                w.timer = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    await self?.timedOut(id, after: timeout)
                }
                waiters[id] = w
                targets[to]?.queue.append(id)
                if Task.isCancelled { finish(id, .failure(cancelled)) } else { pump(to) }
            }
        } onCancel: {
            Task { await self.abandon(id, ProtocolError(code: .internal, message: "ask cancelled")) }
        }
        return try r.get()
    }

    /// Hook: the terminal's agent finished its turn. No in-flight ask -> no-op.
    /// Returns the terminal whose ask this turn answered (not an inject's, nor the user's): its asker hears of it already.
    @discardableResult
    public func turnCompleted(terminal: UUID, message: String?) -> UUID? {
        guard var t = targets[terminal] else { return nil }
        t.approval.dismiss()   // the turn ended: no dialog is open
        t.inTurn = false; t.turnEnds += 1
        t.hookCapable = true
        // the first hook after idle-finished turns belongs to the last of them, not to the in-flight ask
        // ponytail: a Bool, not a count: a lost/coalesced hook or a hookless stretch costs at most one
        // timed-out ask. The latch is permanent for the life of the process: a plain shell that once sent
        // a hook stays hook-only (no idle fallback) until it is respawned.
        if t.idleOwed {
            t.idleOwed = false
            let owed = t.owedText
            t.owedText = nil
            let sig = message.map(Self.signature) ?? ""
            if !sig.isEmpty, let owed, owed.contains(sig) {
                targets[terminal] = t; return nil        // provably the idle turn's late hook
            }
            // the current turn's own answer, searched after its prompt's echo (a prompt may quote the old answer);
            // unknown owed turn (cap expiry) -> never "mine": its late answer is drawn after this mark too
            let mine = owed != nil && !sig.isEmpty && t.inflight.map { cur in
                let text = t.scrollback.text(since: cur.mark).text
                let echo = waiters[cur.id].map { Self.signature($0.prompt) } ?? ""
                // echo not found (TUI wrapped/decorated it): can't tell -> not mine (swallow, bounded)
                guard !echo.isEmpty, let r = text.range(of: echo, options: .backwards) else { return false }
                return text[r.upperBound...].contains(sig)
            } == true
            if !mine {                                   // can't tell: swallow (bounded: costs at most one ask)
                t.swallowedFor = t.inflight?.id
                targets[terminal] = t; return nil
            }
        }
        targets[terminal] = t
        guard let (id, mark) = t.inflight else { return nil }
        if t.awaitingSubmit == id {
            guard t.awaitingIdle else { return nil }   // queued behind this turn: not its reply
            targets[terminal]?.submitOwed = true
        }
        let asker = waiters[id].flatMap { $0.inject || $0.user ? nil : $0.from }
        if let message { finish(id, .success(AskResult(output: message, source: .hook, truncated: false))) }
        else {
            let s = t.scrollback.text(since: mark)
            finish(id, .success(AskResult(output: s.text, source: .hook, truncated: s.truncated)))
        }
        return asker
    }

    /// A Stop hook made the agent go on (Claude's `stop_hook_active`): no dialog is open; the capture turn it ran is
    /// over, so a held queue goes on. Its reply completes no ask.
    public func turnContinued(terminal: UUID) {
        targets[terminal]?.approval.dismiss()
        if let h = targets[terminal]?.captureHold { releaseCapture(terminal, h) }
    }

    /// Before Claude's Stop is reported: holds `terminal`'s queue until `releaseCapture` (no block) or the continued Stop.
    func holdForCapture(_ terminal: UUID) -> UUID? {
        guard targets[terminal] != nil else { return nil }
        let h = UUID()
        targets[terminal]?.captureHold = h
        return h
    }

    /// The daemon blocked the Stop: the hold lasts until the continued Stop, at most `captureHoldMax`.
    func captureBlocked(_ terminal: UUID, _ hold: UUID) {
        let cap = captureHoldMax
        Task { [weak self] in
            try? await Task.sleep(for: cap)
            await self?.releaseCapture(terminal, hold)
        }
    }

    /// `collie model`: something would type into, or answer from, `terminal` now: an ask in flight or queued, a capture
    /// hold, or (hooks seen) a running turn. `hooked`: its SessionStart hook came, so `inTurn` is known.
    func commandState(_ terminal: UUID) -> (busy: Bool, hooked: Bool)? {
        targets[terminal].map { ($0.inflight != nil || !$0.queue.isEmpty || $0.captureHold != nil || $0.inTurn, $0.sessionHooked) }
    }

    /// `collie model`: types `text`, a Claude slash command that opens no turn (no UserPromptSubmit, no Stop), into an
    /// idle `to` (`commandState` not busy, no approval). The queue is held, as a capture's, until `releaseCapture`: no ask
    /// is typed while the command's answer is read. Returns the hold and the scrollback mark before the write.
    func typeCommand(_ to: UUID, _ text: String) async throws(ProtocolError) -> (hold: UUID, mark: Int) {
        guard let t = targets[to], t.process.isRunning else {
            throw ProtocolError(code: .notRunning, message: "Terminal '\(targets[to]?.name ?? to.uuidString)' is not running")
        }
        guard t.ready else { throw ProtocolError(code: .unavailable, message: "'\(t.name)' is still starting; try again in a few seconds") }
        if t.approval.pending != nil { throw Self.dialogOpen(t.name) }
        if commandState(to)?.busy == true { throw Self.midTurn(t.name) }
        let hold = UUID(), mark = t.scrollback.mark()
        targets[to]?.captureHold = hold
        let data = PromptInjector.payload(text, raw: false, bracketed: t.paste.enabled), process = t.process, approval = t.approval, name = t.name
        let failed: ProtocolError? = await withCheckedContinuation { c in
            DispatchQueue.global().async {   // PTYProcess.write may spin 2 s: off the actor and the cooperative pool
                // output after the last input not scanned yet (the user just typed): give the scan its window, then refuse
                var gate = approval.inputIfClear(echo: text)
                for _ in 0..<15 where gate == .window { Thread.sleep(forTimeInterval: 0.2); gate = approval.inputIfClear(echo: text) }
                guard gate == .written else { return c.resume(returning: gate == .pending ? Self.dialogOpen(name) : Self.midTurn(name)) }
                do {
                    try process.write(data, origin: .collie)
                    Thread.sleep(forTimeInterval: PromptInjector.submitDelay)
                    try process.write(PromptInjector.submit, origin: .collie)
                    c.resume(returning: nil)
                } catch { c.resume(returning: ProtocolError(code: .notRunning, message: "Terminal '\(name)' is \(ErrorTag.notAcceptingInput)")) }
            }
        }
        if let failed { releaseCapture(to, hold); throw failed }
        return (hold, mark)
    }

    static func midTurn(_ name: String) -> ProtocolError {
        ProtocolError(code: .unavailable, message: "'\(name)' is in the middle of a turn; run again with --wait to switch once it ends")
    }
    static func dialogOpen(_ name: String) -> ProtocolError {
        ProtocolError(code: .unavailable, message: "'\(name)' shows a dialog or \(ErrorTag.approval); it must be answered first (collie check \(name) --screen)")
    }

    /// Ends hold `hold` (a later one stays) and types the next queued ask.
    func releaseCapture(_ terminal: UUID, _ hold: UUID) {
        guard targets[terminal]?.captureHold == hold else { return }
        targets[terminal]?.captureHold = nil
        pump(terminal)
    }

    /// The ids (as the asker saw them) of the asks `terminal` still owes an answer: queued and in flight, agents' only.
    func pendingAskIds(_ terminal: UUID) -> [String] {
        guard let t = targets[terminal] else { return [] }
        return (t.queue + [t.inflight?.id].compactMap { $0 }).compactMap { id in
            guard let w = waiters[id], !w.inject, !w.user, w.from != w.to else { return nil }
            return w.askId ?? String(id.uuidString.prefix(8)).lowercased()
        }
    }

    /// Fails the in-flight ask and every queued ask for this terminal.
    public func processExited(_ terminal: UUID, _ why: String = "exited") {
        guard let t = targets[terminal] else { return }
        let err = ProtocolError(code: .notRunning, message: "Terminal '\(t.name)' \(why)")
        // queued first: finishing the in-flight one would otherwise pump the next prompt into a dead terminal
        for id in t.queue + [t.inflight?.id].compactMap({ $0 }) { finish(id, .failure(err)) }
    }

    /// Kill/replace: fails the terminal's asks, then forgets it.
    public func detach(_ terminal: UUID) {
        processExited(terminal, "was dismissed before answering this ask: ask its replacement (`collie ask result` lists your asks)")
        targets[terminal] = nil
    }
    /// The readiness that holds a fresh terminal's first prompt: true once latched; false if the process is gone or
    /// `timeout` passes first.
    public func waitReady(_ id: UUID, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while let t = targets[id], t.process.isRunning {
            if t.ready { return true }
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: Self.readyPoll)
        }
        return false
    }
    var targetCount: Int { targets.count }
    /// An ask is in flight for `terminal` (status badge).
    func isBusy(_ terminal: UUID) -> Bool { targets[terminal]?.inflight != nil }

    /// A fresh terminal takes input: it printed and then stayed quiet `readyQuiet`, or `readyMax` after attach. P14: a
    /// Claude also needs an input signal (bracketed paste on, or its SessionStart hook came); without one it is forced
    /// ready only after `claudeReadyMax`, never by `readyMax` alone (a prompt written while it boots bounces).
    /// A Cursor also needs its input bar on screen (`inputBar`, or bracketed paste on): cursor-agent pauses at boot, and a
    /// prompt typed before its TUI draws is wiped by that draw. Without one it is forced ready only after `readyMax`.
    static func isReady(now: ContinuousClock.Instant, attachedAt: ContinuousClock.Instant, lastOutputAt: ContinuousClock.Instant?,
                        claudeTUI: Bool, pasteEnabled: Bool, sessionHooked: Bool, cursorTUI: Bool = false, inputBar: Bool = false,
                        limits: AskLimits) -> Bool {
        let quiet = lastOutputAt.map { now - $0 >= limits.readyQuiet } ?? false
        if cursorTUI { return quiet && (pasteEnabled || inputBar) || now - attachedAt >= limits.readyMax }
        // Claude quiet before an input signal is still opening (a pause in its boot)
        return quiet && (!claudeTUI || pasteEnabled || sessionHooked) || now - attachedAt >= (claudeTUI ? limits.claudeReadyMax : limits.readyMax)
    }

    /// Latches readiness and pumps queued asks; false stops the poller (ready, exited, or replaced).
    private func pollReady(_ terminal: UUID, _ process: ObjectIdentifier) -> Bool {
        guard let t = targets[terminal], ObjectIdentifier(t.process) == process, t.process.isRunning else { return false }
        guard Self.isReady(now: .now, attachedAt: t.attachedAt, lastOutputAt: t.process.lastOutputAt, claudeTUI: t.claudeTUI,
                           pasteEnabled: t.paste.enabled, sessionHooked: t.sessionHooked, cursorTUI: t.cursorTUI,
                           inputBar: t.cursorTUI && Self.cursorInputDrawn(ApprovalTracker.lines(t.scrollback, 10)),
                           limits: limits) else { return true }
        targets[terminal]?.ready = true
        pump(terminal)
        return false
    }

    /// P2: a `.timeout` whose prompt never reached the agent (`timedOut`'s "prompt not delivered", a stalled PTY write),
    /// not a reply that timed out after it did ("No reply from …"). P3: also the `.unavailable` "did not submit the
    /// prompt" (the Enter never took); any other `.unavailable` (a terminal gone) is not.
    nonisolated static func promptNotDelivered(_ e: ProtocolError) -> Bool {
        switch e.code {
        case .timeout: e.message.contains(ErrorTag.promptNotDelivered) || e.message.contains(ErrorTag.notAcceptingInput)
        case .unavailable: e.message.contains(ErrorTag.didNotSubmit)
        default: false
        }
    }

    private func timedOut(_ id: UUID, after timeout: Duration) {
        guard let w = waiters[id] else { return }   // already finished
        if w.held {   // cap reached: free the slot; owe its hook unless one may already have been it
            if targets[w.to]?.swallowedFor != id { targets[w.to]?.idleOwed = true; targets[w.to]?.owedText = nil }
            finish(id, .failure(ProtocolError(code: .timeout, message: "held turn expired")))
            return
        }
        let t = targets[w.to], name = name(w.to)
        let message = if let t, t.queue.contains(id), !t.ready {
            t.process.lastOutputAt == nil ? "'\(name)' produced no output yet; \(ErrorTag.promptNotDelivered)"
                                          : "'\(name)' is not ready yet (no quiet period); \(ErrorTag.promptNotDelivered)"
        } else if let t, t.queue.contains(id), t.inflight != nil {
            "'\(name)' is still busy with an earlier turn; \(ErrorTag.promptNotDelivered)"
        } else if let t, t.queue.contains(id), w.afterQuiet {
            "'\(name)' is still working; \(ErrorTag.promptNotDelivered)"
        } else { "No reply from '\(name)' within \(timeout.components.seconds)s" }
        abandon(id, ProtocolError(code: .timeout, message: message))
    }

    /// The caller gives up (timeout/cancel). Delivered and still running: fail the caller now but keep the slot
    /// until the turn ends (hook, idle, exit or heldMax). Freeing it would type the next prompt into the busy
    /// agent and hand this turn's late hook to that ask, shifting every later answer by one.
    private func abandon(_ id: UUID, _ err: ProtocolError) {
        guard var w = waiters[id], !w.held else { return }   // already held: a late cancel changes nothing
        guard targets[w.to]?.inflight?.id == id, !w.inject else { finish(id, .failure(err)); return }
        w.timer?.cancel()
        w.cont?.resume(returning: .failure(err))
        w.cont = nil
        w.held = true
        w.from = w.to   // the caller stopped waiting: no deadlock edge
        let cap = heldMax
        w.timer = Task { [weak self] in
            try? await Task.sleep(for: cap)
            await self?.timedOut(id, after: cap)
        }
        waiters[id] = w
        // A hook swallowed during this flight may have been this turn's own: release once the agent goes quiet
        // (agents print while working) instead of waiting for the cap.
        // ponytail: ceiling — a truly silent working agent released early shifts answers by one until a lost
        // hook or a restart realigns them; owing a hook here instead would bring back chained failures.
        guard targets[w.to]?.swallowedFor == id else { return }
        let quiet = idleQuiet * 2
        poll { await $0.releaseIfQuiet(id, quiet) }
    }

    /// Held ambiguous turn: frees the slot once output has been quiet `quiet`; false stops the poller.
    private func releaseIfQuiet(_ id: UUID, _ quiet: Duration) -> Bool {
        guard let w = waiters[id], w.held, let t = targets[w.to], t.inflight?.id == id else { return false }
        guard let last = t.process.lastOutputAt, ContinuousClock.now - last >= quiet else { return true }
        finish(id, .failure(ProtocolError(code: .timeout, message: "held turn released (quiet)")))
        return false
    }

    private func exited(_ terminal: UUID, _ process: ObjectIdentifier) {
        guard let t = targets[terminal], ObjectIdentifier(t.process) == process else { return }
        processExited(terminal)
    }

    // MARK: - internals

    /// Last non-empty line of a hook message (bounded): what an idle turn's screen output must contain for
    /// that hook to be the idle turn's own.
    static func signature(_ message: String) -> String {
        let line = message.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }
        return String((line ?? "").trimmingCharacters(in: .whitespaces).suffix(200))
    }

    private var cancelled: ProtocolError { ProtocolError(code: .internal, message: "ask cancelled") }
    private func name(_ id: UUID) -> String { targets[id]?.name ?? id.uuidString }

    /// True if `a` already waits (directly or transitively) on `b`.
    private func reaches(_ a: UUID, _ b: UUID) -> Bool {
        var seen: Set<UUID> = [], stack = [a]
        while let n = stack.popLast() {
            if n == b { return true }
            guard seen.insert(n).inserted else { continue }
            stack += waiters.values.filter { $0.from == n && !$0.detached }.map(\.to)
            stack += waitEdges.values.filter { $0.from == n }.map(\.to)
        }
        return false
    }

    /// Every completion path (success, timeout, error, exit, cancel) goes through here.
    private func finish(_ id: UUID, _ r: Result<AskResult, ProtocolError>) {
        guard let w = waiters.removeValue(forKey: id) else { return }
        w.timer?.cancel()
        if w.announced { askEvents.emit(MemoryEvent(type: .askDone, terminal: w.to, ask: id)) }
        if targets[w.to]?.inflight?.id == id { targets[w.to]?.inflight = nil }
        if targets[w.to]?.awaitingSubmit == id { targets[w.to]?.awaitingSubmit = nil }
        targets[w.to]?.queue.removeAll { $0 == id }
        w.cont?.resume(returning: r)
        pump(w.to)
    }

    /// The text of the last ask typed into each terminal (an agent's request, not a reply or an injected notice), cut. A
    /// rotation hands it to the fresh session, which would otherwise not know what it was last asked.
    private var lastRequest: [UUID: String] = [:]
    static let lastRequestMax = 600
    func lastRequestText(_ to: UUID) -> String? { lastRequest[to] }

    /// Starts the next queued ask for `to` if it is ready for injection and its slot is free.
    private func pump(_ to: UUID) {
        guard let t = targets[to], t.ready, t.inflight == nil, t.captureHold == nil, let id = t.queue.first, let w = waiters[id] else { return }
        // a reply delivered to its asker (`ask --no-wait`) is held instead: typed once the prompt is resolved (bounded by
        // its hold), while `to` itself waits on a blocking ask (quiet, but mid-turn), or until `to` is quiet
        let reply = w.inject && w.afterQuiet
        let held = reply && (t.approval.pending != nil || waiters.values.contains { $0.from == to && $0.to != to && !$0.detached })
        if w.guardsApproval, !reply, t.approval.pending != nil { finish(id, .failure(Self.awaitingApproval(t.name))); return }
        // output after an input not scanned yet may hold a prompt `pending` doesn't show: wait for the scan
        let unscanned = w.guardsApproval && t.approval.inWindow
        if unscanned { windowDeferrals += 1 }
        if unscanned || held || w.afterQuiet && t.process.lastOutputAt.map({ ContinuousClock.now - $0 < limits.replyQuiet }) == true {
            // ponytail: 100 ms polling of lastOutputAt (what the hub's `working` badge reads); bounded by the waiter's timeout
            guard !t.quietPoll else { return }
            targets[to]?.quietPoll = true
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                await self?.repump(to)
            }
            return
        }
        targets[to]?.queue.removeFirst()
        if !w.inject, !w.raw { lastRequest[to] = String(w.prompt.prefix(Self.lastRequestMax)) }
        let mark = t.scrollback.mark()
        targets[to]?.inflight = (id, mark)
        targets[to]?.swallowedFor = nil
        targets[to]?.typed = true
        // a dialog's answer and these never raise UserPromptSubmit
        // A3: Cursor too (no hook: its working footer is the confirmation)
        let confirm = (t.claudeTUI || t.cursorTUI) && !w.raw && t.approval.pending == nil && !w.prompt.hasPrefix("/") && !w.prompt.hasPrefix("!")
        let submits = t.submits, raw = w.raw, busy = t.inTurn, ends = t.turnEnds
        if confirm { targets[to]?.awaitingSubmit = id; targets[to]?.awaitingIdle = !busy }
        // PTYProcess.write may spin up to 2 s on a target that isn't reading: keep it off the actor and
        // off the cooperative pool, report failures back through finish.
        // the prompt kept (w.prompt) stays bare: the hook's echo/signature checks look for its last line
        let text = (w.senderName.map { Self.senderPrefix(name: $0, askId: w.askId ?? String(id.uuidString.prefix(8)).lowercased()) + w.prompt } ?? w.prompt) + (w.replyHint ? Self.replyHintLine : "")
        let data = PromptInjector.payload(text, raw: w.raw, bracketed: t.paste.enabled)
        let process = t.process, name = t.name, inject = w.inject, approval = t.approval, guards = w.guardsApproval, hold = reply
        DispatchQueue.global().async { [weak self] in
            // checked again at the write, in one step with counting the input: a prompt printed (or keys typed) since the
            // check above is not answered either
            // ponytail: a prompt printed between this check and the write itself (microseconds) still is
            if guards {
                switch approval.inputIfClear(echo: text) {   // its echo is not a prompt
                case .written: break
                case .pending where hold: Task { await self?.requeue(id) }; return   // held reply: retried after the prompt
                case .pending: Task { await self?.finish(id, .failure(Self.awaitingApproval(name))) }; return
                case .window: Task { await self?.requeue(id) }; return
                }
            } else { approval.input(echo: text) }
            do {
                try process.write(data, origin: w.user ? .user : .collie)   // R17: the user's own chat text is theirs
                // rv-1: the Enter goes once the paste shows on screen (bounded), from the actor (`sendEnter`)
                if !raw { Task { await self?.sendEnter(id, to, mark: mark, text: text, user: w.user, confirm: confirm ? (submits, busy, ends) : nil) } }
                else { Task { await self?.delivered(id) } }
            } catch {
                let e = (error as? PTYError) == .stalled
                    ? ProtocolError(code: .timeout, message: "target '\(name)' is \(ErrorTag.notAcceptingInput)")
                    : ProtocolError(code: .notRunning, message: "Terminal '\(name)' is not running")
                Task { await self?.finish(id, .failure(e)) }
            }
        }
        // claude/codex, and any terminal that ever sent a hook: hook only (cursor has no turn hook: idle, spike REPORT §7)
        guard [.shell, .custom, .cursor].contains(t.preset), !t.hookCapable else { return }
        poll { await $0.pollIdle(to, id) }
    }

    static func awaitingApproval(_ name: String) -> ProtocolError {
        ProtocolError(code: .unavailable, message: "'\(name)' is waiting for an \(ErrorTag.approval); \(ErrorTag.promptNotDelivered)")
    }

    /// Its write found output not scanned yet: back to the head of the queue, written after the scan (or refused).
    private func requeue(_ id: UUID) {
        guard let to = waiters[id]?.to, targets[to]?.inflight?.id == id else { return }
        targets[to]?.inflight = nil
        targets[to]?.queue.insert(id, at: 0)
        pump(to)
    }

    /// `terminal`'s approval tracker: the hub tells it of the user's keys synchronously (`Fanout.onInput`).
    func approvalTracker(_ terminal: UUID) -> ApprovalTracker? { targets[terminal]?.approval }

    /// `terminal` enabled bracketed paste: a pasted block stays one prompt instead of running line by line.
    func pasteEnabled(_ terminal: UUID) -> Bool { targets[terminal]?.paste.enabled ?? false }

    /// Claude Code's `Notification` hook announced a permission dialog in `terminal`.
    func hookPermission(_ terminal: UUID, message: String) { targets[terminal]?.approval.hookPermission(message) }

    /// Asks waiting in `terminal`'s queue (tests).
    func queued(_ terminal: UUID) -> Int { targets[terminal]?.queue.count ?? 0 }

    func approvalInputs(_ terminal: UUID) -> Int { targets[terminal]?.approval.inputCount ?? 0 }

    func hasPendingApproval(_ terminal: UUID) -> Bool { pendingApproval(terminal) != nil }

    /// Pending approval prompts, oldest first.
    func approvals() -> [Approval] {
        targets.values.filter(\.process.isRunning).compactMap(\.approval.pending).sorted { $0.at < $1.at }
    }

    /// `work.approval.dismiss`: drops approval `id`, writing nothing; false if it is not pending.
    func dismissApproval(_ id: UUID) -> Bool { targets.values.contains { $0.approval.dismiss(id) } }

    // real Claude drops keys sent in the first seconds after a dialog appears (its hooks still run): 3 s to take the key
    static let answerReaction: Double = 3
    /// `unknown`: an approval of kind `.unknown`, which nothing answers but the user's own keys (still pending).
    enum Answer: Sendable, Equatable { case stale, unknown, sent(Approval), dismissed(Approval), failed(Approval) }

    /// Answers approval `id`: the keys are written only if it is still its terminal's pending prompt, on screen, at the
    /// moment of writing; otherwise `.stale` and nothing is written. `dismissed`: a denied "press enter" (nothing to type).
    func approve(_ id: UUID, allow: Bool) async -> Answer {
        let candidates = targets.values.map { ($0.approval, $0.process, $0.scrollback) }
        return await withCheckedContinuation { c in
            // scrollback decode and PTYProcess.write (may spin 2 s): off the actor and the cooperative pool
            DispatchQueue.global().async {
                // ponytail: a prompt printed between take and write (microseconds) is answered with these keys
                if candidates.contains(where: { $0.0.pending.map { $0.id == id && $0.kind == .unknown } == true }) {
                    return c.resume(returning: .unknown)
                }
                var hit: (ApprovalTracker, Approval, Int, PTYProcess, ScrollbackBuffer)?
                for (t, p, sb) in candidates where hit == nil { hit = t.take(id).map { (t, $0.approval, $0.inputs, p, sb) } }   // take has a side effect: once each
                guard let (tracker, a, inputs, process, _) = hit else { return c.resume(returning: .stale) }
                guard let keys = Self.keys(a.kind, allow: allow) else { return c.resume(returning: .dismissed(a)) }
                // the user's click in the app (approvals are answered only from the app's work chat)
                do { try process.write(keys, origin: .user); c.resume(returning: .sent(a)) } catch { return c.resume(returning: .failed(a)) }
                // R9: a dialog that took the key is gone from the screen; still there (silent, or redrawn) means the key
                // was ignored: pending again, never retried here (two keys could answer the next dialog)
                DispatchQueue.global().asyncAfter(deadline: .now() + Self.answerReaction) { [weak self] in
                    Task { await self?.reraise(tracker, a, ifInputs: inputs) }
                }
            }
        }
    }

    /// R9 re-raise, unless the terminal exited or was relaunched (a new tracker) since.
    private func reraise(_ tracker: ApprovalTracker, _ a: Approval, ifInputs n: Int) {
        guard let t = targets[a.terminalId], t.approval === tracker, t.process.isRunning else { return }
        tracker.reraise(a, ifInputs: n)
    }

    func pendingApproval(_ terminal: UUID) -> Approval? { targets[terminal]?.approval.pending }

    /// What answers a prompt of `kind`; nil: nothing (a denied "press enter" is only dismissed; `unknown` never).
    static func keys(_ kind: ApprovalKind, allow: Bool) -> Data? {
        switch kind {
        case .unknown: nil
        case .yesNo: Data((allow ? "y\r" : "n\r").utf8)
        case .yesNoKey: Data((allow ? "y" : "n").utf8)
        // the digit picks option 1 ("Yes") wherever the cursor is (Claude's Select maps 1-9 to options); Esc is "No"
        case .menu: Data((allow ? "1" : "\u{1B}").utf8)
        case .enter: allow ? Data("\r".utf8) : nil
        }
    }

    private func repump(_ to: UUID) { targets[to]?.quietPoll = false; pump(to) }

    /// Inject written: resume its caller now; the waiter keeps the slot until its turn ends.
    private func delivered(_ id: UUID) {
        waiters[id]?.onDelivered?(); waiters[id]?.onDelivered = nil
        if let w = waiters[id], !w.announced {
            waiters[id]?.announced = true
            askEvents.emit(MemoryEvent(type: .askDelivered, terminal: w.to, ask: id))
        }
        // an ask's caller waits for the turn's reply (hook/idle): only an inject resumes on delivery
        guard waiters[id]?.inject == true else { return }
        waiters[id]?.cont?.resume(returning: .success(AskResult(output: "", source: .hook, truncated: false)))
        waiters[id]?.cont = nil
    }

    /// Submitted (or can't tell): its turn's Stop is its reply from now on.
    private func submitted(_ id: UUID, _ to: UUID) {
        if targets[to]?.awaitingSubmit == id { targets[to]?.awaitingSubmit = nil }
        delivered(id)
    }

    /// A3: a Cursor's prompt is queued, or written and not yet confirmed by its working footer: `wait` is not idle.
    func cursorUnsent(_ terminal: UUID) -> Bool {
        guard let t = targets[terminal], t.cursorTUI else { return false }
        return !t.queue.isEmpty || t.inflight.map { t.awaitingSubmit == $0.id } == true
    }

    /// M2.0: a prompt written to `terminal` had its Enter sent again (the loop's journal).
    func submitRetried(_ terminal: UUID) -> Bool { targets[terminal]?.submitRetried ?? false }

    /// M5.3: `terminal`'s last non-empty lines on screen, and whether it printed nothing for `quiet` (nil: unknown).
    func screen(_ terminal: UUID, quiet: Duration) -> (lines: [String], quiet: Bool)? {
        guard let t = targets[terminal] else { return nil }
        let still = t.process.lastOutputAt.map { ContinuousClock.now - $0 >= quiet } ?? false
        return (ApprovalTracker.lines(t.scrollback, 20), still)
    }

    /// Hook: this Claude's SessionStart reached the daemon.
    func sessionHooked(_ terminal: UUID) { targets[terminal]?.sessionHooked = true }
    /// Hook: this Claude submitted a prompt.
    /// ponytail: a Bool; an owed hook that never comes swallows the next real one (that prompt then goes by the printing fallback).
    func promptSubmitted(_ terminal: UUID) {
        guard let t = targets[terminal] else { return }
        if t.submitOwed { targets[terminal]?.submitOwed = false; return }
        if t.awaitingSubmit != nil, t.awaitingSubmit == t.inflight?.id { targets[terminal]?.awaitingSubmit = nil }   // its Stop is its reply now
        targets[terminal]?.submits += 1; targets[terminal]?.inTurn = true
    }

    /// A Claude prompt was written: an inject's caller hears of it only once submitted. No UserPromptSubmit and a quiet
    /// agent: it is stuck in the input, no turn will end, so the queue is freed and the caller told, instead of holding
    /// the slot up to the hold. Without proof either way (hooks not seen, a dialog open, always printing): as written.
    /// `busy`: written mid-turn (DX backlog 16): Claude queues it until that turn ends (`ends` still the Stop count), so the
    /// wait for its submit starts only then.
    /// M2.0: before failing, the Enter is sent again (a TUI under load takes the text after the first Enter came: the
    /// prompt sits typed and nothing submits it). rv-1: up to 3 times for Claude, spaced `submitConfirm`, then half of
    /// it, then all of it (8, 4, 8 s), each only while nothing proves the submit, the agent prints nothing and no dialog
    /// is pending; then `submitConfirm` more and the failure carries `submitDiagnosis`. No SessionStart yet is no proof
    /// either way: the wait goes on `readyMax` more for it, then decides as above. All of it is bounded by the ask's timeout.
    /// A Cursor gets one Enter more, then its screen decides (`cursorInput`): the prompt above the bar is submitted; gone
    /// (wiped by a TUI that drew after it) it is pasted once more and entered; still in the bar, or lost twice, the
    /// ask fails `didNotSubmit` with the diagnosis, as Claude's. `text`: what was typed (the prefixed prompt).
    private func confirmSubmit(_ id: UUID, _ to: UUID, after submits: Int, busy: Bool = false, ends: Int = 0, text: String) async {
        var start = ContinuousClock.now, resent = 0, unhooked: ContinuousClock.Instant?, repasted = false
        let gaps = [submitConfirm, submitConfirm / 2, submitConfirm]   // the wait before each retry
        while true {
            await tick(.milliseconds(100))
            guard let t = targets[to], t.inflight?.id == id else { return }   // its turn ended, or it failed
            if t.cursorTUI ? Self.cursorIsWorking(t.scrollback) : t.submits > submits { submitted(id, to); return }
            let now = ContinuousClock.now
            if busy && t.turnEnds == ends { start = now; continue }   // ponytail: bounded by the waiter's own timeout
            // Cursor's footer shows within about a second of a taken Enter: no reason to wait the Claude hook's time
            let wait = t.cursorTUI ? min(submitConfirm, .seconds(3)) : resent < gaps.count ? gaps[resent] : submitConfirm
            guard now - start >= wait else { continue }
            let printing = t.process.lastOutputAt.map { now - $0 < StreamHub.workingWindow } ?? false
            if printing && now - start < Self.submitConfirmMax { continue }
            if printing || t.approval.pending != nil { submitted(id, to); return }
            // rv-1: a Claude with no SessionStart yet is still coming up, not a submitted prompt: its hook gets readyMax more
            if !t.cursorTUI && !t.sessionHooked {
                let since = unhooked ?? now
                unhooked = since
                if now - since < limits.readyMax { continue }
            }
            if resent < (t.cursorTUI ? 1 : gaps.count) {
                // counted as input in one step with the check, as the prompt's own write: an Enter into a dialog
                // would answer it. Output not scanned yet may hold one: looked at again on the next poll.
                switch t.approval.inputIfClear(echo: "") {
                case .pending: submitted(id, to); return
                case .window: continue
                case .written: break
                }
                resent += 1
                targets[to]?.submitRetried = true
                askEvents.emit(MemoryEvent(type: .submitRetried, terminal: to, ask: id))
                // the hook's new wait starts once the Enter is written (a busy machine may run this late); a failed
                // write ends as before
                _ = await writeEnter(t.process, user: waiters[id]?.user == true)
                targets[to]?.enters.append(.now)
                start = .now
                continue
            }
            // Cursor: no footer is no proof (a fast turn ends before a poll sees it): its screen decides
            if t.cursorTUI {
                switch Self.cursorInput(screen: cursorScreen(t), text: text) {
                case .accepted: submitted(id, to); return
                case .lost where !repasted:
                    switch t.approval.inputIfClear(echo: text) {
                    case .pending: submitted(id, to); return
                    case .window: continue
                    case .written: break
                    }
                    repasted = true
                    askEvents.emit(MemoryEvent(type: .submitRetried, terminal: to, ask: id))
                    let user = waiters[id]?.user == true, mark = t.scrollback.mark()
                    if let error = await write(t.process, PromptInjector.payload(text, raw: false, bracketed: t.paste.enabled), user: user) {
                        finish(id, .failure(Self.writeFailure(error, t.name))); return
                    }
                    await waitEcho(id, to, mark: mark, text: text)
                    guard let p = targets[to]?.process, targets[to]?.inflight?.id == id else { return }
                    if let error = await writeEnter(p, user: user) { finish(id, .failure(Self.writeFailure(error, t.name))); return }
                    targets[to]?.enters.append(.now)
                    start = .now
                    continue
                case .lost, .inBox: break
                }
            }
            finish(id, .failure(ProtocolError(code: .unavailable, message:
                "'\(t.name)' \(ErrorTag.didNotSubmit); it may still be in its input. Check it with `collie check`. " + Self.submitDiagnosis(t))))
            return
        }
    }

    /// The one pause of the coordinator's prompt delivery (the Enter's echo wait, the submit's poll).
    private func tick(_ d: Duration) async { try? await Task.sleep(for: d) }

    /// PTYProcess.write may spin 2 s on a target that isn't reading: off the actor and the cooperative pool.
    private func writeEnter(_ process: PTYProcess, user: Bool) async -> Error? { await write(process, PromptInjector.submit, user: user) }
    private func write(_ process: PTYProcess, _ data: Data, user: Bool) async -> Error? {
        await withCheckedContinuation { (c: CheckedContinuation<Error?, Never>) in
            DispatchQueue.global().async {
                do { try process.write(data, origin: user ? .user : .collie); c.resume(returning: nil) }
                catch { c.resume(returning: error) }
            }
        }
    }

    private static func writeFailure(_ error: Error, _ name: String) -> ProtocolError {
        (error as? PTYError) == .stalled
            ? ProtocolError(code: .timeout, message: "target '\(name)' is \(ErrorTag.notAcceptingInput)")
            : ProtocolError(code: .notRunning, message: "Terminal '\(name)' is not running")
    }

    /// `submitDelay` at least, then until the paste written after `mark` shows on screen, or `limits.echoMax` passed.
    private func waitEcho(_ id: UUID, _ to: UUID, mark: Int, text: String) async {
        let pasted = ContinuousClock.now
        await tick(.seconds(PromptInjector.submitDelay))
        while ContinuousClock.now - pasted < limits.echoMax {
            guard let t = targets[to], t.inflight?.id == id else { return }
            if PromptInjector.echoed(text, in: t.scrollback.text(since: mark).text) { return }
            await tick(.milliseconds(50))
        }
    }

    /// rv-1: a non-raw prompt's Enter, written apart from its paste (`PromptInjector.submit`): after `submitDelay` at
    /// least, once the paste shows on screen (`PromptInjector.echoed`) or `limits.echoMax` passed (a TUI that never
    /// echoes is not waited on for ever). Then its submit is confirmed (`confirm`) or it is delivered.
    // ponytail: a dialog drawn within this wait takes the Enter; the input's window hides it from us (as before)
    private func sendEnter(_ id: UUID, _ to: UUID, mark: Int, text: String, user: Bool, confirm: (submits: Int, busy: Bool, ends: Int)?) async {
        targets[to]?.pastedAt = .now; targets[to]?.enters = []
        await waitEcho(id, to, mark: mark, text: text)
        guard let t = targets[to], t.inflight?.id == id else { return }
        if let error = await writeEnter(t.process, user: user) { finish(id, .failure(Self.writeFailure(error, t.name))); return }
        targets[to]?.enters.append(.now)
        if let c = confirm { await confirmSubmit(id, to, after: c.submits, busy: c.busy, ends: c.ends, text: text) } else { delivered(id) }
    }

    /// rv-1: why a prompt was not submitted, short and clean: the load, the terminal's age, its SessionStart, each Enter's
    /// offset from the paste and the last 6 lines on screen (no control or format characters, secrets hidden, 200
    /// characters a line). Never the prompt itself, only what the screen shows.
    private static func submitDiagnosis(_ t: Target) -> String {
        var load = [Double](repeating: 0, count: 3)
        let l = getloadavg(&load, 3) > 0 ? String(format: "%.2f", load[0]) : "?"
        func s(_ d: Duration) -> String { String(format: "%.1f", Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) }
        let pasted = t.pastedAt ?? t.attachedAt
        let enters = t.enters.map { s($0 - pasted) }.joined(separator: ", ")
        let screen = ApprovalTracker.lines(t.scrollback, 6).map(screenLine).joined(separator: " | ")
        return "diagnosis: load \(l); terminal \(s(.now - t.attachedAt)) s old; sessionHooked \(t.sessionHooked); "
            + "\(t.enters.count) Enter at \(enters) s after the paste; screen: \(screen)"
    }

    /// One screen line as the diagnosis shows it: no ANSI, control or format characters, secrets hidden, 200 characters.
    static func screenLine(_ line: String) -> String {
        let plain = String(String.UnicodeScalarView(ANSI.strip(line).unicodeScalars.map {
            [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) ? " " : $0 }))
        return String(LotBoards.scrub(plain).prefix(200))
    }

    /// Idle fallback; returns false once `id` is no longer in flight (stops the poller).
    /// cursor-agent's right footer placeholder while it works (spike REPORT §4).
    static let cursorWorking = "ctrl+c to stop"
    /// ponytail: "latest frame" = last 10 non-empty lines, since scrollback appends every repaint (spike REPORT §4).
    static func cursorIsWorking(_ sb: ScrollbackBuffer) -> Bool {
        let lines = ApprovalTracker.lines(sb, 10)
        guard let bar = lines.lastIndex(where: { $0.contains("→") }) else { return lines.last?.contains(cursorWorking) == true }
        return lines[bar].contains(cursorWorking)
    }

    /// cursor-agent's empty input bar (`→ Plan, search, build anything`) before its first turn.
    static let cursorPlaceholder = "Plan, search, build"
    /// cursor-agent's input bar once a turn ran.
    static let cursorFollowUp = "Add a follow-up"
    private static func isCursorBar(_ line: String) -> Bool { line.drop(while: \.isWhitespace).hasPrefix("→ ") }

    /// Cursor's TUI drew its input bar: a `→ ` line, or the empty bar's placeholder (`lines`: the latest on screen).
    /// What it prints before (Collie's `[model: …]` line, its boot) is not an input yet.
    static func cursorInputDrawn(_ lines: [String]) -> Bool {
        lines.contains { $0.contains(cursorPlaceholder) || isCursorBar($0) }
    }

    /// Where a prompt typed into a Cursor is, on its screen, when no working footer showed after its Enters.
    enum CursorInput: Equatable { case accepted, inBox, lost }
    /// `inBox`: the input bar still holds it (the Enter never took). `accepted`: it shows above the bar (its turn's echo),
    /// or the bar asks for a follow-up (a turn ran; its answer may have scrolled the echo off). `lost`: nowhere (typed
    /// before the TUI drew, and wiped by it).
    static func cursorInput(screen: String, text: String) -> CursorInput {
        var lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if let bar = lines.lastIndex(where: isCursorBar) {
            let box = lines.remove(at: bar)
            if PromptInjector.echoed(text, in: box) { return .inBox }
            if box.contains(cursorFollowUp) { return .accepted }
        }
        return PromptInjector.echoed(text, in: lines.joined(separator: "\n")) ? .accepted : .lost
    }

    /// `t`'s screen now: rendered (the daemon's `screenRenderer`), or its last 40 lines of scrollback.
    // ponytail: without a renderer (tests) a repaint that wiped the prompt still shows its echo in the scrollback
    private func cursorScreen(_ t: Target) -> String {
        guard let render = screenRenderer else { return ApprovalTracker.lines(t.scrollback, 40).joined(separator: "\n") }
        let size = t.process.size ?? (120, 40)
        return render(t.scrollback.snapshot().data, size.cols, size.rows)
    }

    /// Claude Code's footer counts its background shells (`· 1 shell`, `2 shells`). Only the latest frame counts (last 10
    /// non-empty lines, same window as `cursorIsWorking`): the largest number found, 0 for none.
    /// #26: the agent's own input box (a line that, past a box border, starts with the prompt marker `❯` or `>`) is
    /// what was typed, never the footer: "I typed 1 shell" counts none.
    static func backgroundShells(_ lines: [String]) -> Int {
        let found = lines.suffix(10).filter { !isInputLine($0) }.flatMap { line in
            line.matches(of: /(\d+) shells?\b/).compactMap { Int($0.1) }
        }
        return found.max() ?? 0
    }

    static func isInputLine(_ line: String) -> Bool {
        let head = line.drop { $0.isWhitespace || $0 == "│" }
        return head.first == "❯" || head.first == ">"
    }

    /// The background shells in a Claude terminal's footer. nil: the terminal is gone or not a Claude TUI.
    func backgroundShells(_ terminal: UUID) -> Int? {
        guard let t = targets[terminal], t.claudeTUI else { return nil }
        return Self.backgroundShells(ApprovalTracker.lines(t.scrollback, 10))
    }

    /// `collie diagnose`: why `terminal` is, or is not, busy for the asks. One line each; never any prompt text.
    func diagnosis(_ terminal: UUID) -> [String] {
        guard let t = targets[terminal] else { return ["asks: this terminal is not attached to the ask coordinator"] }
        let now = ContinuousClock.now
        func ago(_ i: ContinuousClock.Instant?) -> String { i.map { "\(Int((now - $0).components.seconds)) s ago" } ?? "never" }
        var l = ["kind: \(t.claudeTUI ? "claude TUI" : t.cursorTUI ? "cursor TUI" : "other"), turn hook: \(t.hookCapable), ready for a prompt: \(t.ready)"]
        l.append("in flight: \(t.inflight.map { waiters[$0.id]?.askId ?? String($0.id.uuidString.prefix(8)).lowercased() } ?? "none"), queued: \(t.queue.count)")
        l.append("prompt written, not confirmed: \(t.awaitingSubmit != nil), in a turn: \(t.inTurn), approval prompt pending: \(t.approval.pending != nil)")
        l.append("last output: \(ago(t.process.lastOutputAt))")
        if t.cursorTUI {
            l.append("working footer on screen: \(Self.cursorIsWorking(t.scrollback))")
            l.append("tool running (a preToolUse with no postToolUse after it): \(toolSince[terminal] != nil), started: \(ago(toolSince[terminal])) (held at most \(heldMax.components.seconds) s)")
        }
        return l
    }

    private func pollIdle(_ to: UUID, _ id: UUID) -> Bool {
        guard let t = targets[to], let (cur, mark) = t.inflight, cur == id, !t.hookCapable else { return false }
        guard t.scrollback.mark() > mark, let last = t.process.lastOutputAt,
              ContinuousClock.now - last >= idleQuiet else { return true }
        // Cursor has no turn hook: its working footer on the latest frame means the turn is still running (the
        // waiter's timeout still caps it). ponytail: "latest frame" = last 10 non-empty lines, since scrollback
        // appends every repaint; a taller footer redraw would need a screen grid (spike REPORT §4).
        if t.cursorTUI, Self.cursorIsWorking(t.scrollback) { return true }
        if t.cursorTUI, let s = toolSince[to], ContinuousClock.now - s < heldMax { return true }   // D1: a tool is running
        if t.cursorTUI, t.awaitingSubmit == id { return true }   // A3: written, not confirmed: its echo is not a finished turn
        let s = t.scrollback.text(since: mark)
        targets[to]?.idleOwed = true   // never consumed if the target really has no hook
        targets[to]?.owedText = String(s.text.suffix(64 * 1024))
        var result = AskResult(output: s.text, source: .idle, truncated: s.truncated)
        // A4: Ink repaints the whole frame on every spinner tick; the answer is the rendered screen, minus its frame
        if t.cursorTUI, let render = screenRenderer {
            let size = t.process.size ?? (120, 40)
            let screen = render(t.scrollback.snapshot().data, size.cols, size.rows)
            let answer = CursorScreen.answer(screen)
            if let reply = CursorScreen.unexecutedReply(in: answer) {
                // the agent wrote `collie reply "…"` instead of running it: its text is the reply, without the tool noise
                result = AskResult(output: reply, source: .idle, truncated: false)
            } else if !answer.isEmpty {
                let cut = CursorScreen.isCut(screen)
                result = AskResult(output: cut ? answer + "\n(resposta cortada na altura da tela: collie check \(t.name) --screen)" : answer,
                                   source: .idle, truncated: cut)
            }
        }
        finish(id, .success(result))
        if t.cursorTUI { cursorTurnSink.yield(to) }
        return false
    }
}

/// A settable, thread-safe sink for ask events (set once by the router; nil: dropped).
final class AskEventSink: @unchecked Sendable {   // `sink` is touched only under `lock`
    private let lock = NSLock()
    private var sink: (@Sendable (MemoryEvent) -> Void)?
    func set(_ f: @escaping @Sendable (MemoryEvent) -> Void) { lock.withLock { sink = f } }
    func emit(_ e: MemoryEvent) { lock.withLock { sink }?(e) }
}
