import Foundation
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
/// group, ended with the session. The first stdout line decides: `ready` within `readyTimeout` (veto 1; `sleep` injected,
/// tests use a manual clock) or the link is dead. `onGone` runs when the helper exits after `ready`, never before.
final class SimHIDProcess: SimHIDLink, @unchecked Sendable {   // state under `lock`
    /// The helper loads two frameworks and finds the device: well under a second on a warm Mac.
    static let readyTimeout: Duration = .seconds(5)

    private let lock = NSLock()
    private var proc: LongProcess?
    private var readyState: Bool?                           // nil: undecided
    private var readyWaiter: CheckedContinuation<Bool, Never>?
    private var replies: [CheckedContinuation<Bool, Never>] = []   // one per line written, in order
    private var exited = false
    private let timeout: Duration
    private let sleep: @Sendable (Duration) async -> Void
    private let onGone: @Sendable () -> Void

    var pid: pid_t? { lock.withLock { proc?.pid } }

    init(executable: URL, udid: String, width: Double, height: Double, runDir: URL, readyTimeout: Duration = SimHIDProcess.readyTimeout,
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         onGone: @escaping @Sendable () -> Void) throws(ProtocolError) {
        self.timeout = readyTimeout; self.sleep = sleep; self.onGone = onGone
        let p = try LongProcess(executable: executable, args: ["--udid", udid, "--width", String(format: "%g", width), "--height", String(format: "%g", height)],
                                env: ProcessInfo.processInfo.environment, runDir: runDir, stdin: true,
                                onLine: { [weak self] in self?.line($0) }, onExit: { [weak self] _ in self?.gone() })
        lock.withLock { proc = p }
    }

    func ready() async -> Bool {
        let timeout = timeout, sleep = sleep
        Task { [weak self] in await sleep(timeout); self?.decide(false) }
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let now: Bool? = lock.withLock { if readyState == nil { readyWaiter = c }; return readyState }
            if let now { c.resume(returning: now) }
        }
        if !ok { terminate() }
        return ok
    }

    func send(_ e: SimHIDEvent) async -> Bool {
        guard var line = try? JSONEncoder().encode(e) else { return true }
        line.append(10)
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let p: LongProcess? = lock.withLock {
                guard !exited, readyState == true, let proc else { return nil }
                replies.append(c)
                return proc
            }
            guard let p else { return c.resume(returning: false) }
            // ponytail: a blocking write on the caller's thread; the helper reads every line at once, so the pipe stays empty
            if !p.write(line) { p.terminate() }   // dying: its exit answers `c` with false
        }
    }

    func terminate() { lock.withLock { proc }?.terminate() }

    private func decide(_ ok: Bool) {
        let w: CheckedContinuation<Bool, Never>? = lock.withLock {
            guard readyState == nil else { return nil }
            readyState = ok
            defer { readyWaiter = nil }
            return readyWaiter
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
            let c: CheckedContinuation<Bool, Never>? = lock.withLock { replies.isEmpty ? nil : replies.removeFirst() }
            c?.resume(returning: !wedged)
            if wedged { terminate() }   // it exits `SimHID.exitWedged` by itself; this makes sure
        }
    }

    /// The leader was reaped.
    private func gone() {
        decide(false)
        let (waiting, wasReady): ([CheckedContinuation<Bool, Never>], Bool) = lock.withLock {
            exited = true
            defer { replies = [] }
            return (replies, readyState == true)
        }
        for c in waiting { c.resume(returning: false) }
        if wasReady { onGone() }
    }
}
