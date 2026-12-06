import Testing
import Foundation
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

/// Every pid the injected kill got; it kills for real, so no child outlives the test.
private final class Kills: Sendable {
    private let pids = OSAllocatedUnfairLock<[pid_t]>(initialState: [])
    var count: Int { pids.withLock { $0.count } }
    var kill: Sandbox.Kill { { [pids] pid in pids.withLock { $0.append(pid) }; Sandbox.sigkill(pid) } }
}

private final class Calls: Sendable {
    private let list = OSAllocatedUnfairLock<[String]>(initialState: [])
    func add(_ c: String) { list.withLock { $0.append(c) } }
    var commands: [String] { list.withLock { $0 } }
}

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

private let readOnly = ReadOnlyAPI.specs(Commands.all, shepherd: false)
private let never: Sandbox.Alarm = { _, _ in }

private func run(_ code: String, specs: [CommandSpec] = readOnly, executable: URL = collie, limits: Sandbox.Limits = .init(),
                 alarm: @escaping Sandbox.Alarm = never, kill: @escaping Sandbox.Kill = Sandbox.sigkill, calls: Calls = Calls(),
                 answer: @escaping @Sendable (String, [String: JSONValue]) throws -> JSONValue = { _, _ in .null }) async -> Sandbox.Outcome {
    await Sandbox.run(code: code, specs: specs, executable: executable, limits: limits, alarm: alarm, kill: kill) { c, a in
        calls.add(c)
        return try answer(c, a)
    }
}

private func value(_ o: Sandbox.Outcome) -> Any? {
    ((try? JSONSerialization.jsonObject(with: Data(o.text.utf8))) as? [String: Any])?["value"]
}

/// cr-2b: hardening of `collie_run`'s sandbox after the independent review (docs/superpowers/specs/collie-run/cr-2b.md).
@Suite struct CollieRunHardeningTests {
    // 1. kill on a recycled pid

    /// The alarm fires after a run that ended: the child is gone (its pid maybe someone else's), so nothing is killed.
    @Test func lateAlarmKillsNothing() async {
        let fire = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
        let kills = Kills()
        let o = await run("return 1", alarm: { _, f in fire.withLock { $0 = f } }, kill: kills.kill)
        #expect(!o.isError, "\(o)")
        let before = kills.count
        fire.withLock { $0 }?()
        #expect(kills.count == before)
    }

    /// The alarm before the end still stops the child; its second firing adds nothing (the run's end may kill the
    /// not-yet-reaped child once more, harmless).
    @Test func alarmBeforeTheEndKillsTheChild() async {
        let kills = Kills(), afterFirst = OSAllocatedUnfairLock(initialState: -1), afterSecond = OSAllocatedUnfairLock(initialState: -1)
        let o = await run("while (true) {}", alarm: { _, fire in
            fire(); afterFirst.withLock { $0 = kills.count }
            fire(); afterSecond.withLock { $0 = kills.count }
        }, kill: kills.kill)
        #expect(o.isError && o.text.contains("time limit of 20 s exceeded"), "\(o)")
        #expect(afterFirst.withLock { $0 } == 1 && afterSecond.withLock { $0 } == 1)
    }

    // 2. lines with no ceiling

    /// A child that sends a 2 MB line: the parent stops reading at the ceiling, says so and ends the child.
    @Test func oversizedLineEndsTheChild() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cr2b-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("fake-sandbox")
        // one 2 MB line, then wait on stdin (the parent's pipe) until killed
        try "#!/bin/sh\n/usr/bin/head -c 2000000 /dev/zero | /usr/bin/tr '\\000' x\nexec /bin/cat > /dev/null\n"
            .write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let kills = Kills()
        let o = await run("return 1", executable: fake, kill: kills.kill)
        #expect(o == Sandbox.Outcome(text: "collie_run: " + Sandbox.oversized, isError: true), "\(o.text.prefix(200))")
        #expect(kills.count == 1)
    }

    /// The child measures a call before sending it: a 2 MB query is the script's exception, the binding never runs.
    @Test func oversizedCallNeverLeavesTheChild() async {
        let calls = Calls()
        let o = await run("try { await collie.memory.search({ query: 'x'.repeat(2 << 20) }) } catch (e) { return e.message }", calls: calls)
        #expect(value(o) as? String == "the arguments of a collie call are over 1 MB; send less", "\(o.text.prefix(200))")
        #expect(calls.commands.isEmpty)
    }

    /// The child measures its result against the output limit: a 1 MB return value never becomes a 1 MB line
    /// (cr-2c: it is cut and marked instead of an error; `CollieRunCleanupTests` checks the logs stay).
    @Test func oversizedResultStaysUnderTheLimit() async {
        let o = await run("return 'x'.repeat(1 << 20)")
        #expect(!o.isError && o.text.utf8.count < 65_536 + 200 && o.text.contains(Sandbox.truncated), "\(o.text.prefix(200))")
    }

    // 3. the watchdog stuck behind the output lock

    /// Ten calls of 100 KB at once, each answered with 100 KB: the child writes calls while the parent writes replies.
    /// With reading behind a blocking write both sides stopped on full pipes.
    @Test func bigRepliesDoNotDeadlock() async {
        let reply = String(repeating: "y", count: 100_000)
        let o = await run("const r = await Promise.all(Array.from({ length: 10 }, (_, i) => collie.memory.get({ id: i + 'x'.repeat(100000) })));\nreturn r.map(s => s.length)",
                          answer: { _, _ in .string(reply) })
        #expect(value(o) as? [Int] == Array(repeating: 100_000, count: 10), "\(o.text.prefix(200))")
    }

    /// Nobody reads the child's stdout and it blocks writing a big call while holding the output lock: the watchdog
    /// still reaches `_exit` at the deadline.
    @Test func watchdogExitsWhileStdoutIsFull() async throws {
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = collie; p.arguments = [Sandbox.childArgument]; p.environment = [:]
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        let ended = AsyncStream<Int32> { c in p.terminationHandler = { c.yield($0.terminationStatus); c.finish() } }
        try p.run()
        let start = Sandbox.Start(code: "collie.memory.get({ id: 'x'.repeat(300000) });\nwhile (true) {}",
                                  functions: [.init(ns: "memory", name: "get", command: "memory.get")],
                                  seconds: 0.3, memory: 256 << 20, output: 1000)
        try i.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(start) + Data("\n".utf8))
        var it = ended.makeAsyncIterator()
        #expect(await it.next() == 3)
        withExtendedLifetime(o) {}   // the pipe stays open (and full) until the child is gone
    }

    // 4. concurrency

    @Test func fourthRunAtOnceIsRefused() async {
        let gate = Sandbox.Gate(limit: 3), latch = Latch()
        let ok = Sandbox.Outcome(text: "ok", isError: false)
        let (entered, inside) = AsyncStream<Void>.makeStream()
        let running = (0..<3).map { _ in Task { await gate.run { inside.yield(); await latch.wait(); return ok } } }
        var it = entered.makeAsyncIterator()
        for _ in 0..<3 { await it.next() }
        let fourth = await gate.run { ok }
        #expect(fourth.isError && fourth.text.contains("too many collie_run at once"), "\(fourth)")
        latch.open()
        for t in running { #expect(await t.value == ok) }
        #expect(await gate.run { ok } == ok)   // a slot is free again
    }

    // 5. the read list, inside run

    @Test func specOffTheReadListIsRefusedInRun() async {
        let calls = Calls()
        let specs = readOnly + Commands.all.filter { $0.name == "paddock.land" }
        let o = await run("return typeof collie.paddock.land", specs: specs, calls: calls)
        #expect(o == Sandbox.Outcome(text: "collie_run: internal: 'paddock.land' is not on the read list", isError: true), "\(o)")
        #expect(calls.commands.isEmpty)
    }

    // 6. memory

    /// Allocation as fast as JavaScript can touch it: the run ends on the memory limit. cr-2c: the margin is wide (a
    /// loaded machine delays the 10 ms sample); `CollieRunCleanupTests` checks the sample itself, by hand.
    @Test func allocationLoopEndsUnderTheCeiling() async throws {
        let o = await run("const a = [];\nfor (;;) a.push(new Uint8Array(1 << 22).fill(1))", limits: .init(seconds: 15, memory: 64 << 20))
        #expect(o.isError && o.text.contains("memory limit of 64 MB exceeded"), "\(o)")
        let used = try #require(o.text.firstMatch(of: /\((\d+) MB in use\)/).flatMap { Int($0.1) })
        #expect(used < 64 * 16, "\(o)")
    }

    // 8. a malformed external plug-in in collie_api

    @Test func malformedExternalPluginKeepsTheGoodFunctionsAndWarns() throws {
        let specs = [CommandSpec(name: "acme.go", summary: "fine"), CommandSpec(name: "acme.9lives", summary: "bad name"),
                     CommandSpec(name: "acme.a..b", summary: "empty part")]
        let c = try DtsGenerator.catalog(specs, external: ["acme.go": "acme", "acme.9lives": "acme", "acme.a..b": "acme"])
        #expect(c.functions.map(\.path) == ["collie.acme.go"])
        #expect(c.warnings.count == 2)
        #expect(c.warnings.allSatisfy { $0.hasPrefix("left out of plug-in acme: ") })
        #expect(c.warnings.contains { $0.contains("9lives") } && c.warnings.contains { $0.contains("a..b") })
    }

    /// A plug-in function colliding with a built-in is the one left out, wherever it sits in the list.
    @Test func externalCollisionLosesToTheBuiltIn() throws {
        let specs = [CommandSpec(name: "work.task-add", summary: "plug-in"), CommandSpec(name: "work.task.add", summary: "built-in")]
        let c = try DtsGenerator.catalog(specs, external: ["work.task-add": "acme"])
        #expect(c.functions.map(\.command) == ["work.task.add"])
        #expect(c.warnings.count == 1 && c.warnings[0].contains("both become collie.work.taskAdd"))
    }

    @Test func everyBuiltInCommandGeneratesWithoutError() throws {
        for shepherd in [false, true] {
            let c = try DtsGenerator.catalog(Commands.all, shepherd: shepherd)
            #expect(c.warnings.isEmpty && !c.functions.isEmpty)
        }
        #expect(throws: DtsGenerator.Failure.self) { try DtsGenerator.catalog([CommandSpec(name: "x.9lives", summary: "s")]) }
    }
}
