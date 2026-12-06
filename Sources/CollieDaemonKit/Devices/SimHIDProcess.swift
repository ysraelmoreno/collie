import Foundation
import os
import CollieDevice
import CollieProtocol

/// What `SimSession` writes HID events to: `SimHIDProcess` (tests: a fake).
protocol SimHIDLink: AnyObject, Sendable {
    /// true once the helper said `ready` within its deadline; false (missing, exited, deadline) and the link is dead.
    func ready() async -> Bool
    /// One event, waiting for its reply: true when answered (`ok`, or refused as malformed: `axe` would not do better);
    /// false when the helper is gone or wedged (`error send-timeout`, veto 5): the caller drops the link and uses `axe`.
    func send(_ e: SimHIDEvent) async -> Bool
    /// Idempotent; a `ready` or `send` waiting gets false.
    func terminate()
}

/// One `collie-simhid --udid --width --height` for a `SimSession` (de-1b): a `LongProcess` with a stdin pipe, in its own
/// group, ended with the session. The first stdout line decides: `ready` within `readyTimeout` (veto 1; the timer is
/// injected, tests fire it by hand) or the link is dead. `onGone` runs when the helper exits after `ready`, never before.
final class SimHIDProcess: SimHIDLink {
    /// The helper loads two frameworks and finds the device: well under a second on a warm Mac.
    static let readyTimeout: Duration = .seconds(5)

    private struct State {
        var proc: LongProcess?
        var ready: Bool?                                  // nil: undecided
        var readyWaiter: CheckedContinuation<Bool, Never>?
        var replies: [CheckedContinuation<Bool, Never>] = []   // one per line written, in order
        var exited = false
        var exitWaiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let timeout: Duration
    private let after: @Sendable (Duration, @escaping @Sendable () -> Void) -> Void
    private let onGone: @Sendable () -> Void

    var pid: pid_t? { state.withLock { $0.proc?.pid } }

    init(executable: URL, udid: String, width: Double, height: Double, runDir: URL, readyTimeout: Duration = SimHIDProcess.readyTimeout,
         after: @escaping @Sendable (Duration, @escaping @Sendable () -> Void) -> Void = SimHIDProcess.timer,
         onGone: @escaping @Sendable () -> Void) throws(ProtocolError) {
        self.timeout = readyTimeout; self.after = after; self.onGone = onGone
        let p = try LongProcess(executable: executable, args: ["--udid", udid, "--width", String(format: "%g", width), "--height", String(format: "%g", height)],
                                env: ProcessInfo.processInfo.environment, runDir: runDir, stdin: true,
                                onLine: { [weak self] in self?.line($0) }, onExit: { [weak self] _ in self?.gone() })
        state.withLock { $0.proc = p }
    }

    /// The default deadline: a one-shot dispatch timer.
    @Sendable static func timer(_ d: Duration, _ fire: @escaping @Sendable () -> Void) {
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now() + Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18)
        t.setEventHandler { fire(); t.cancel() }
        t.resume()
    }

    func ready() async -> Bool {
        after(timeout) { [weak self] in self?.decide(false) }
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let now: Bool? = state.withLock { if $0.ready == nil { $0.readyWaiter = c }; return $0.ready }
            if let now { c.resume(returning: now) }
        }
        if !ok { terminate() }
        return ok
    }

    func send(_ e: SimHIDEvent) async -> Bool {
        guard var line = try? JSONEncoder().encode(e) else { return true }
        line.append(10)
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let p: LongProcess? = state.withLock {
                guard !$0.exited, $0.ready == true, let proc = $0.proc else { return nil }
                $0.replies.append(c)
                return proc
            }
            guard let p else { return c.resume(returning: false) }
            // ponytail: a blocking write on the caller's thread; the helper reads every line at once, so the pipe stays empty
            if !p.write(line) { p.terminate() }   // dying: its exit answers `c` with false
        }
    }

    func terminate() { state.withLock { $0.proc }?.terminate() }

    /// Tests: until the helper's leader was reaped.
    func exited() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let done = state.withLock { if !$0.exited { $0.exitWaiters.append(c) }; return $0.exited }
            if done { c.resume() }
        }
    }

    private func decide(_ ok: Bool) {
        let w: CheckedContinuation<Bool, Never>? = state.withLock { s in
            guard s.ready == nil else { return nil }
            s.ready = ok
            defer { s.readyWaiter = nil }
            return s.readyWaiter
        }
        w?.resume(returning: ok)
    }

    /// Stdout thread.
    private func line(_ s: String) {
        guard let r = try? JSONDecoder().decode(SimHIDReply.self, from: Data(s.utf8)) else { return }
        switch r {
        case .ready: decide(true)
        case .missing: decide(false)   // it exits `SimHID.exitMissing`
        case .ok, .error:
            let wedged = r == .error(SimHID.sendTimeoutReason)
            let c: CheckedContinuation<Bool, Never>? = state.withLock { $0.replies.isEmpty ? nil : $0.replies.removeFirst() }
            c?.resume(returning: !wedged)
            if wedged { terminate() }   // it exits `SimHID.exitWedged` by itself; this makes sure
        }
    }

    /// The leader was reaped.
    private func gone() {
        decide(false)
        let (waiting, exits, wasReady) = state.withLock { s in
            s.exited = true
            defer { s.replies = []; s.exitWaiters = [] }
            return (s.replies, s.exitWaiters, s.ready == true)
        }
        for c in waiting { c.resume(returning: false) }
        if wasReady { onGone() }
        for c in exits { c.resume() }
    }
}
