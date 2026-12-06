import Testing
import Foundation
import Darwin
import os
import CollieProtocol
@testable import CollieRunKit

private final class Box {}

/// `collie`, built with the tests: next to the test bundle, else `.build/debug` (as in `CollieRunSandboxTests`).
private let collie: URL = {
    let dir = Bundle(for: Box.self).bundleURL.deletingLastPathComponent()
    if FileManager.default.isExecutableFile(atPath: dir.appendingPathComponent("collie").path) { return dir.appendingPathComponent("collie") }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/debug/collie")
}()

/// Opens once; every waiter, earlier or later, goes on.
private final class Latch: Sendable {
    private let state = OSAllocatedUnfairLock<(open: Bool, waiting: [CheckedContinuation<Void, Never>])>(initialState: (false, []))
    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            if state.withLock({ s -> Bool in if s.open { return true }; s.waiting.append(c); return false }) { c.resume() }
        }
    }
    func open() { for c in state.withLock({ s -> [CheckedContinuation<Void, Never>] in s.open = true; defer { s.waiting = [] }; return s.waiting }) { c.resume() } }
}

/// Records pids only: never kills anything.
private final class Kills: Sendable {
    private let pids = OSAllocatedUnfairLock<[pid_t]>(initialState: [])
    var list: [pid_t] { pids.withLock { $0 } }
    var kill: Sandbox.Kill { { [pids] pid in pids.withLock { $0.append(pid) } } }
}

private let readOnly = ReadOnlyAPI.specs(Commands.all, shepherd: false)

/// An fd's identity: the same number may be reused by another open once ours is closed.
private func identity(_ fd: Int32) -> (dev_t, ino_t)? {
    var st = stat()
    return fstat(fd, &st) == 0 ? (st.st_dev, st.st_ino) : nil
}

/// What the probe saw as the run started: its drive task, and its pipe ends with their identity then.
private final class Seen: Sendable {
    struct Fd: Sendable { let fd: Int32, dev: dev_t, ino: ino_t }
    private let state = OSAllocatedUnfairLock<(task: Task<Void, Never>?, fds: [Fd])>(initialState: (nil, []))
    var task: Task<Void, Never>? { state.withLock { $0.task } }
    var fds: [Fd] { state.withLock { $0.fds } }
    var probe: Sandbox.Probe {
        { [state] task, fds in
            let ids = fds.compactMap { fd -> Fd? in
                guard let i = identity(fd) else { return nil }
                return Fd(fd: fd, dev: i.0, ino: i.1)
            }
            state.withLock { $0 = (task, ids) }
        }
    }
}

/// cr-2c: leftovers of the second independent review of cr-2b (docs/superpowers/specs/collie-run/cr-2c.md).
@Suite struct CollieRunCleanupTests {
    // 1. the drive task and the pipe after the alarm

    /// A binding that never answers (and ignores cancellation), the alarm fired by hand: the run's task still ends and
    /// the parent's pipe ends are closed.
    @Test func hungBindingLeavesNoTaskNorPipeAfterTheAlarm() async throws {
        let fire = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
        let seen = Seen(), never = Latch()
        defer { never.open() }
        let (entered, inside) = AsyncStream<Void>.makeStream()
        let alarm: Sandbox.Alarm = { _, f in fire.withLock { $0 = f } }
        let binding: Sandbox.Binding = { _, _ in inside.yield(); await never.wait(); return .null }
        let run = Task {
            await Sandbox.run(code: "return await collie.memory.get({ id: 'x' })", specs: readOnly, shepherd: false,
                              executable: collie, limits: Sandbox.Limits(), alarm: alarm, kill: Sandbox.sigkill,
                              readList: Set(ReadOnlyAPI.commands), probe: seen.probe, binding: binding)
        }
        var it = entered.makeAsyncIterator()
        _ = await it.next()
        let f = try #require(fire.withLock { $0 })
        f()
        let out = await run.value
        #expect(out.isError && out.text.contains("time limit of 20 s exceeded"), "\(out)")
        let task = try #require(seen.task)
        await task.value   // hangs if the task still waits on the binding
        let fds = seen.fds
        #expect(fds.count == 2)
        for fd in fds {
            let now = identity(fd.fd)
            #expect(now == nil || now?.0 != fd.dev || now?.1 != fd.ino, "fd \(fd.fd) is still our pipe")
        }
    }

    // 3. a big return value

    /// Over the output limit the value is cut and marked; the logs stay and it is not an error.
    @Test func bigReturnIsCutAndKeepsTheLogs() async throws {
        let o = await Sandbox.run(code: "console.log('before');\nreturn 'x'.repeat(700000)", specs: readOnly, executable: collie,
                                  alarm: { _, _ in }) { _, _ in .null }
        #expect(!o.isError, "\(o.text.prefix(200))")
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(o.text.utf8)) as? [String: Any], "\(o.text.prefix(200))")
        #expect(obj["logs"] as? [String] == ["before"])
        let value = try #require(obj["value"] as? String)
        #expect(value.hasSuffix(Sandbox.truncated) && value.utf8.count < 65_536 + 100)
    }

    // 4. weak tests made real

    /// `collie_run`'s path (`Sandbox.script`, what `MCPServer.runScript` calls) goes through `Sandbox.runs`: with
    /// three runs inside, a fourth is refused before any child starts.
    @Test func scriptPathRefusesTheFourthRun() async {
        let latch = Latch(), ok = Sandbox.Outcome(text: "ok", isError: false)
        let (entered, inside) = AsyncStream<Void>.makeStream()
        let running = (0..<3).map { _ in Task { await Sandbox.runs.run { inside.yield(); await latch.wait(); return ok } } }
        var it = entered.makeAsyncIterator()
        for _ in 0..<3 { await it.next() }
        let fourth = await Sandbox.script(code: "return 1", specs: readOnly, shepherd: false, executable: collie,
                                          limits: .init()) { _, _ in .null }
        latch.open()
        for t in running { _ = await t.value }
        #expect(fourth.isError && fourth.text.contains("too many collie_run at once"), "\(fourth)")
    }

    @Test func scriptWithoutCodeIsRefused() async {
        let o = await Sandbox.script(code: nil, specs: readOnly, shepherd: false, executable: collie, limits: .init()) { _, _ in .null }
        #expect(o == Sandbox.Outcome(text: "invalidArgs: code is required", isError: true))
    }

    /// A child Foundation reaped is never killed: its pid may be someone else's. One still running is.
    @Test func stopKillsOnlyAChildNotReaped() {
        let kills = Kills()
        let reaped = Sandbox.Child(kill: kills.kill)
        reaped.pid.withLock { $0 = 999_999 }
        reaped.exited()
        reaped.stop()
        reaped.finish(Sandbox.fail("x"), stop: true)
        #expect(kills.list.isEmpty)
        let alive = Sandbox.Child(kill: kills.kill)
        alive.pid.withLock { $0 = 999_998 }
        alive.stop()
        #expect(kills.list == [999_998])
    }

    /// The watchdog's sample, fired by hand with the footprint given: over the limit it stops, under it it does not.
    @Test func memorySampleIsDeterministic() {
        let mb: UInt64 = 1 << 20, now = DispatchTime(uptimeNanoseconds: 1_000), later = DispatchTime(uptimeNanoseconds: 2_000)
        #expect(Sandbox.sample(used: 63 * mb, memory: 64 * mb, now: now, deadline: later, late: "late") == nil)
        #expect(Sandbox.sample(used: 65 * mb, memory: 64 * mb, now: now, deadline: later, late: "late")
                == "memory limit of 64 MB exceeded (65 MB in use); the script was stopped")
        #expect(Sandbox.sample(used: 0, memory: 64 * mb, now: later, deadline: later, late: "late") == "late")
    }

    // 4. the malformed plug-in's warning, through collie_api

    /// `collie_api`'s answer (`DtsGenerator.answer`, what `MCPServer.api` returns) with an external plug-in whose
    /// command is invalid: a `// warning:` line and the good functions, in every form of the answer.
    @Test func collieApiWarnsAboutAMalformedPlugin() {
        let specs = Commands.all + [CommandSpec(name: "acme.go", summary: "fine"), CommandSpec(name: "acme.9lives", summary: "bad")]
        let external = ["acme.go": "acme", "acme.9lives": "acme"]
        let index = DtsGenerator.answer(namespace: nil, search: nil, specs: specs, shepherd: false, external: external)
        let ns = DtsGenerator.answer(namespace: "acme", search: nil, specs: specs, shepherd: false, external: external)
        let found = DtsGenerator.answer(namespace: nil, search: "go", specs: specs, shepherd: false, external: external)
        for a in [index, ns, found] {
            #expect(!a.isError && a.text.hasPrefix("// warning: left out of plug-in acme: ") && a.text.contains("9lives"), "\(a.text.prefix(300))")
        }
        #expect(index.text.contains("collie.acme (") && index.text.contains("collie.work ("), "\(index.text.prefix(300))")
        #expect(ns.text.contains("go(") && found.text.contains("collie.acme.go"))
    }
}
