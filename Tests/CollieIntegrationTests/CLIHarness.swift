import Testing
import Foundation
import Darwin
import CollieCore
import CollieProtocol
import CollieDaemonKit

private let pkg = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let collieURL = pkg.appendingPathComponent(".build/debug/collie")
private let colliedURL = pkg.appendingPathComponent(".build/debug/collied")
private let fixture = pkg.appendingPathComponent("Tests/Fixtures/fake-agent.sh").path

/// Waits for a positive condition; `seconds` is floored at 20 s (free when it passes, absorbs a loaded machine).
func waitFor(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(max(seconds, 20))
    while ContinuousClock.now < deadline { if cond() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
    return cond()
}

/// Waits for `p` to exit with waitpid (returns at once if it was already reaped). Not `Process.waitUntilExit()`
/// in an async test: it waits on the run loop of the thread that called `run()`, the test resumes on another pool
/// thread after an `await`, and the wait never returns (ColliedProcessTests hung there in a CI run and locally).
func reap(_ p: Process) { var s: Int32 = 0; while waitpid(p.processIdentifier, &s, 0) < 0 && errno == EINTR {} }

/// c11-1: ends `p` from any thread (a `defer` in an async test): SIGTERM, up to `grace` for it to exit (a kqueue wait
/// on its exit, no polling), then SIGKILL, and reaped. Returns at once when it was reaped already (here or by Foundation).
func reap(_ p: Process, grace: Duration) {
    let pid = p.processIdentifier
    var s: Int32 = 0
    guard pid > 0, waitpid(pid, &s, WNOHANG) == 0 else { return }
    kill(pid, SIGTERM)
    let kq = kqueue(); defer { close(kq) }
    var ev = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
    var out = kevent()
    let (sec, atto) = grace.components
    var ts = timespec(tv_sec: Int(sec), tv_nsec: Int(atto / 1_000_000_000))
    let n = kevent(kq, &ev, 1, &out, 1, &ts)
    if n <= 0 || out.flags & UInt16(EV_ERROR) != 0 { kill(pid, SIGKILL) }   // timed out (or no watch): SIGKILL a zombie is harmless
    while waitpid(pid, &s, 0) < 0 && errno == EINTR {}
}

private final class Box: @unchecked Sendable { var d = Data() }
struct Run { var status: Int32; var out: String; var err: String }

/// Runs `collie` off the cooperative pool and waits for exit.
/// The test process's environment without any `COLLIE_*`: run inside a Collie terminal, its socket, token or
/// `COLLIE_SHEPHERD` would leak into the `collie` under test (DX backlog 17).
func cleanEnv() -> [String: String] { ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("COLLIE_") } }

func runCollie(_ args: [String], env: [String: String], stdin: String? = nil) async throws -> Run {
    try await withCheckedThrowingContinuation { c in
        Thread {
            do {
                let p = Process(); p.executableURL = collieURL; p.arguments = args
                p.environment = cleanEnv().merging(["COLLIE_USER_ENV": "off"].merging(env) { $1 }) { $1 }
                let o = Pipe(), e = Pipe(), i = Pipe()
                p.standardOutput = o; p.standardError = e; p.standardInput = i
                try p.run()
                if let stdin { i.fileHandleForWriting.write(Data(stdin.utf8)) }
                try? i.fileHandleForWriting.close()
                let od = Box(), ed = Box()
                let g = DispatchGroup()
                g.enter(); Thread { od.d = o.fileHandleForReading.readDataToEndOfFile(); g.leave() }.start()
                g.enter(); Thread { ed.d = e.fileHandleForReading.readDataToEndOfFile(); g.leave() }.start()
                p.waitUntilExit(); g.wait()
                c.resume(returning: Run(status: p.terminationStatus, out: String(decoding: od.d, as: UTF8.self), err: String(decoding: ed.d, as: UTF8.self)))
            } catch { c.resume(throwing: error) }
        }.start()
    }
}

/// A live collied process with terminals A and B (connected, fake-agent) and their credentials.
struct Rig {
    var root: URL; var socket: URL; var adminTokenFile: URL
    var aId: String, aToken: String, bId: String, bToken: String
    var env: [String: String] { ["COLLIE_SOCKET": socket.path, "COLLIE_TERMINAL_ID": aId, "COLLIE_TOKEN": aToken, "COLLIE_ADMIN_TOKEN_FILE": adminTokenFile.path] }
}

func withRig(_ body: (Rig) async throws -> Void) async throws {
    let root = URL(fileURLWithPath: "/tmp/collie-\(UUID().uuidString.prefix(8))")
    defer { try? FileManager.default.removeItem(at: root) }
    let proc = Process(); proc.executableURL = colliedURL; proc.arguments = ["--root", root.path, "--no-terminal-sandbox"]
    proc.environment = ProcessInfo.processInfo.environment.merging(["COLLIE_USER_ENV": "off"]) { $1 }
    try proc.run()
    defer { if proc.isRunning { kill(proc.processIdentifier, SIGTERM); reap(proc) } }
    let sock = root.appendingPathComponent("run/collied.sock"), tf = root.appendingPathComponent("admin.token")
    #expect(await waitFor(5) { FileManager.default.fileExists(atPath: sock.path) && FileManager.default.fileExists(atPath: tf.path) })
    let admin = try String(contentsOf: tf, encoding: .utf8)
    func spawn(_ name: String) async throws -> (String, String) {
        let tokFile = root.appendingPathComponent("\(name).tok")
        let cmd = "echo $COLLIE_TOKEN > '\(tokFile.path)'; COLLIE_FAKE_HOOK=cli COLLIE_CLI_PATH='\(collieURL.path)' exec sh '\(fixture)'"
        let r = try await UnixSocketClient.send(Request(id: "s", token: admin, command: "admin.spawn", args: [
            "name": .string(name), "preset": .string("custom"), "cwd": .string("/tmp"), "command": .string(cmd)]), to: sock, timeoutSeconds: 5)
        guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "spawn \(r)") }
        #expect(await waitFor(5) { (try? String(contentsOf: tokFile, encoding: .utf8))?.count ?? 0 > 60 })
        return (id, try String(contentsOf: tokFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    let (a, at) = try await spawn("A"), (b, bt) = try await spawn("B")
    let c = try await UnixSocketClient.send(Request(id: "c", token: admin, command: "admin.leash", args: ["a": .string("A"), "b": .string("B")]), to: sock, timeoutSeconds: 5)
    #expect(c.ok)
    try await body(Rig(root: root, socket: sock, adminTokenFile: tf, aId: a, aToken: at, bId: b, bToken: bt))
}
