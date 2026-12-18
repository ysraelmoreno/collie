import Foundation
import CollieProtocol

/// A test helper's wait for a child `git`, with a deadline: `Process.waitUntilExit()` has none, and a `git` that never
/// exits (a stuck lock, a loaded machine) left the whole `swift test` run parked, `.timeLimit` unable to stop a blocked
/// thread. Waits for the exit event (kqueue `NOTE_EXIT`, no polling). Past `seconds` the child gets `terminate()`, then
/// SIGKILL after a short grace, and this throws naming the command and its arguments. On the exit, `waitUntilExit()`
/// only syncs Foundation's state (the child is gone: it returns at once).
func waitBounded(_ p: Process, seconds: Int = 60) throws {
    let pid = p.processIdentifier
    let kq = kqueue(); defer { close(kq) }
    var ev = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
    var out = kevent()
    var limit = timespec(tv_sec: seconds, tv_nsec: 0)
    // 0: the deadline passed; < 0 or EV_ERROR (ESRCH): it exited before the watch was set, which is also done
    guard kevent(kq, &ev, 1, &out, 1, &limit) == 0 else { p.waitUntilExit(); return }
    let cmd = ([p.executableURL?.path ?? "?"] + (p.arguments ?? [])).joined(separator: " ")
    p.terminate()
    var grace = timespec(tv_sec: 2, tv_nsec: 0)
    if kevent(kq, nil, 0, &out, 1, &grace) == 0 { kill(pid, SIGKILL) }
    throw ProtocolError(code: .timeout, message: "did not exit within \(seconds) s: \(cmd)")
}
