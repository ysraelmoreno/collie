import Foundation
import Darwin
import os
import JavaScriptCore
import CollieProtocol

/// cr-2: `collie_run`'s sandbox. The script runs as the body of an `async` function in a fresh `JSContext`, **in a
/// child process** (the hidden `collie __sandbox`): the public JavaScriptCore has no time limit, so an endless loop
/// only ends by killing the process. The child has nothing but JavaScript's own globals, `console.log` and
/// `collie.<namespace>.<fn>(args) -> Promise`; every call goes back to the parent as a JSON line and the parent runs it
/// through `binding` (the MCP server's `Client.call`, same token) after `MCPSchema.refusal`. No other way to the daemon.
///
/// Lines, child -> parent: `{"call":{id,command,args}}`, `{"done":{logs,value}}`, `{"error":text}`, `{"fatal":text}`;
/// parent -> child: the `Start`, then `{"id":n,"value":v}` or `{"id":n,"error":text}` per call.
public enum Sandbox {
    public struct Limits: Sendable {
        /// Wall time of the whole run (`CursorMCPPolicy` cuts a call near 60 s: the caller passes the lower ceiling).
        public var seconds: Double
        public var calls: Int, output: Int
        /// The child's physical footprint.
        public var memory: UInt64
        public init(seconds: Double = 20, calls: Int = 50, output: Int = 65_536, memory: UInt64 = 256 << 20) {
            self.seconds = seconds; self.calls = calls; self.output = output; self.memory = memory
        }
    }
    /// A binding's failure: its message is the script's exception, verbatim.
    public struct Failure: Error, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }
    public struct Outcome: Sendable, Equatable {
        public let text: String, isError: Bool
        /// Measure only: binding calls and the bytes they returned (what stayed in the sandbox instead of the context).
        public var calls = 0, fetched = 0
    }
    public typealias Binding = @Sendable (_ command: String, _ args: [String: JSONValue]) async throws -> JSONValue
    /// Calls `fire` once, `seconds` from now (tests inject their own). `fire` does nothing once the run has ended
    /// (cr-2b: the flag stands in for cancelling the timer).
    public typealias Alarm = @Sendable (_ seconds: Double, _ fire: @escaping @Sendable () -> Void) -> Void
    /// Kills the child by pid (tests inject their own, like the alarm).
    public typealias Kill = @Sendable (_ pid: pid_t) -> Void
    public static let sigkill: Kill = { _ = Darwin.kill($0, SIGKILL) }

    public static let childArgument = "__sandbox"
    public static let truncated = "[collie: output truncated]"
    /// The child's own deadline is the parent's plus this: it ends itself even when nobody kills it.
    static let grace = 0.5
    static let sourceURL = "collie-run.js"
    /// cr-2b: the longest line either side sends. A call's line: 1 MB; a `done`/`error` line: the output limit with
    /// room for JSON escaping (a control character takes 6 bytes).
    static let callLine = 1 << 20
    static func resultLine(_ output: Int) -> Int { output * 8 + 4096 }
    static let oversized = "the sandbox sent an oversized line"
    /// How often the child samples its memory, in ms (cr-2b: 50 ms let a doubling loop pass the limit by GBs).
    static let samplePeriod = 10

    /// cr-2b: at most `limit` runs at once (each child may take `Limits.memory`); the rest get an error at once.
    public final class Gate: Sendable {
        public let limit: Int
        private let running = OSAllocatedUnfairLock(initialState: 0)
        public init(limit: Int) { self.limit = limit }
        public func run(_ body: () async -> Outcome) async -> Outcome {
            guard running.withLock({ n -> Bool in guard n < limit else { return false }; n += 1; return true }) else {
                return fail("too many collie_run at once (at most \(limit)); wait for one to end")
            }
            defer { running.withLock { $0 -= 1 } }
            return await body()
        }
    }
    /// The `collie mcp` process's gate.
    public static let runs = Gate(limit: 3)

    public static let timer: Alarm = { seconds, fire in
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now() + seconds)
        t.setEventHandler { t.cancel(); fire() }   // the handler keeps the source alive until cancel
        t.resume()
    }

    struct Start: Codable {
        struct Fn: Codable { var ns: String, name: String, command: String }
        var code: String, functions: [Fn], seconds: Double, memory: UInt64, output: Int
    }

    // MARK: parent

    /// Runs `code` with `specs` as `collie.*` (the caller passes `ReadOnlyAPI.specs`). `executable` is `collie`.
    /// cr-2b: a spec off `ReadOnlyAPI.commands` is refused here too, whatever the caller passes.
    public static func run(code: String, specs: [CommandSpec], shepherd: Bool = false, executable: URL,
                           limits: Limits = Limits(), alarm: Alarm = timer, kill: @escaping Kill = sigkill,
                           binding: @escaping Binding) async -> Outcome {
        await run(code: code, specs: specs, shepherd: shepherd, executable: executable, limits: limits, alarm: alarm,
                  kill: kill, readList: Set(ReadOnlyAPI.commands), binding: binding)
    }

    /// cr-2c: `collie_run`'s path from the MCP server: the code argument, then this process's gate (`runs`), then `run`.
    public static func script(code: String?, specs: [CommandSpec], shepherd: Bool, executable: URL, limits: Limits,
                              binding: @escaping Binding) async -> Outcome {
        guard let code else { return Outcome(text: "invalidArgs: code is required", isError: true) }
        return await runs.run {
            await run(code: code, specs: specs, shepherd: shepherd, executable: executable, limits: limits, binding: binding)
        }
    }

    /// cr-2c: what a test sees of one run as it starts: the drive task and the parent's pipe ends.
    typealias Probe = @Sendable (_ drive: Task<Void, Never>, _ fds: [Int32]) -> Void

    /// One run's child, under one lock: kill it only while it is still ours.
    final class Child: Sendable {
        private struct State {
            var waiting: CheckedContinuation<Outcome, Never>?
            /// The run has its outcome: the alarm has nothing left to do.
            var over = false
            /// Foundation reaped the child: its pid may already be another process's.
            var exited = false
            /// cr-2c: the task reading the child; cancelled with the run's outcome (a binding may hang forever).
            var task: Task<Void, Never>?
        }
        private let state = OSAllocatedUnfairLock(initialState: State())
        private let kill: Kill
        let pid: OSAllocatedUnfairLock<pid_t?> = .init(initialState: nil)
        init(kill: @escaping Kill) { self.kill = kill }
        func exited() { state.withLock { $0.exited = true } }
        func wait(_ c: CheckedContinuation<Outcome, Never>) { state.withLock { $0.waiting = c } }
        /// Keeps the drive task, or cancels it at once when the run is already over (an alarm that fired first).
        func keep(_ t: Task<Void, Never>) {
            if state.withLock({ s -> Bool in if s.over { return true }; s.task = t; return false }) { t.cancel() }
        }
        /// Kills the child unless Foundation reaped it.
        func stop() { state.withLock { s in if !s.exited, let p = pid.withLock({ $0 }) { kill(p) } } }
        /// The run's outcome, once; `stop` first kills a child still running. A late call (the alarm after the end)
        /// does nothing: the child is gone or someone else's.
        func finish(_ o: Outcome, stop: Bool) {
            let (c, t) = state.withLock { s -> (CheckedContinuation<Outcome, Never>?, Task<Void, Never>?) in
                guard !s.over else { return (nil, nil) }
                if stop, !s.exited, let p = pid.withLock({ $0 }) { kill(p) }
                s.over = true
                defer { s.waiting = nil; s.task = nil }
                return (s.waiting, s.task)
            }
            t?.cancel()
            c?.resume(returning: o)
        }
    }

    /// `readList` is internal: only a test widens it (the owner-only refusal needs a command off the list).
    static func run(code: String, specs: [CommandSpec], shepherd: Bool, executable: URL, limits: Limits, alarm: Alarm,
                    kill: @escaping Kill, readList: Set<String>, probe: Probe? = nil, binding: @escaping Binding) async -> Outcome {
        if let bad = specs.first(where: { !readList.contains($0.name) }) { return fail("internal: '\(bad.name)' is not on the read list") }
        let fns: [DtsGenerator.Function]
        do { fns = try DtsGenerator.functions(specs, shepherd: shepherd) } catch { return fail("internal: \(error)") }
        let start = Start(code: code, functions: fns.map { .init(ns: $0.namespace, name: $0.name, command: $0.command) },
                          seconds: limits.seconds + grace, memory: limits.memory, output: limits.output)
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = executable
        p.arguments = [childArgument]
        p.environment = [:]   // no COLLIE_TOKEN or anything else in the child
        p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)   // a dead child is an error, not our SIGPIPE
        let child = Child(kill: kill)
        // ponytail: Foundation reaps before this handler runs, so a recycled pid can slip in between; that needs the
        // pid space to wrap in microseconds. A pidfd-like handle would close it, Darwin has none.
        p.terminationHandler = { _ in child.exited() }
        do { try p.run() } catch { return fail("the sandbox did not start: \(error)") }
        let pid = p.processIdentifier
        child.pid.withLock { $0 = pid }
        defer { child.stop(); withExtendedLifetime(p) {} }
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        guard (try? writer.write(contentsOf: line(start))) != nil else { return fail("the sandbox did not start") }
        let allowed = Set(fns.map(\.command)), replies = DispatchQueue(label: "collie.sandbox.replies")
        return await withCheckedContinuation { (c: CheckedContinuation<Outcome, Never>) in
            child.wait(c)
            alarm(limits.seconds) { child.finish(fail(timeLimit(limits.seconds)), stop: true) }
            // cr-2c: the outcome cancels this task (a hung binding is abandoned); then the parent's ends close, the
            // writer behind any pending reply (the child is killed by then: a reply stuck on its pipe fails)
            let task = Task {
                child.finish(await drive(reader, writer, replies: replies, allowed: allowed, limits: limits, binding: binding), stop: false)
                try? reader.close()
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in replies.async { try? writer.close(); done.resume() } }
            }
            child.keep(task)
            probe?(task, [reader.fileDescriptor, writer.fileDescriptor])
        }
    }

    /// Reads the child's lines, each under its ceiling, and answers its calls. Replies go out on their own queue:
    /// reading never waits on a write (a child writing calls while we write a big reply would block both).
    private static func drive(_ reader: FileHandle, _ writer: FileHandle, replies: DispatchQueue, allowed: Set<String>,
                              limits: Limits, binding: @escaping Binding) async -> Outcome {
        var calls = 0, fetched = 0, text = [UInt8]()
        let most = max(callLine, resultLine(limits.output))
        do {
            for try await byte in reader.bytes {
                guard byte == 0x0A else {
                    text.append(byte)
                    if text.count > most { return fail(oversized) }   // the caller's defer kills the child
                    continue
                }
                defer { text.removeAll(keepingCapacity: true) }
                guard let msg = try? JSONDecoder().decode([String: JSONValue].self, from: Data(text)) else {
                    return fail("the sandbox sent a bad line")
                }
                if msg["call"] != nil ? text.count > callLine : text.count > resultLine(limits.output) { return fail(oversized) }
                if case .object(let c)? = msg["call"] {
                    calls += 1
                    guard calls <= limits.calls else { return fail("more than \(limits.calls) collie calls in one run; split the work") }
                    var reply: [String: JSONValue] = ["id": c["id"] ?? .null]
                    do { reply["value"] = try await bind(c, allowed: allowed, binding: binding) }
                    catch { reply["error"] = .string((error as? Failure)?.message ?? "\(error)") }
                    if Task.isCancelled { return fail("the run was stopped") }   // the outcome is already out
                    let data = line(JSONValue.object(reply))
                    fetched += data.count
                    replies.async { _ = try? writer.write(contentsOf: data) }   // a dead child: the write fails, no SIGPIPE
                } else if case .object(let d)? = msg["done"] {
                    var o = d
                    o["calls"] = .number(Double(calls))
                    return Outcome(text: cap((try? String(decoding: encoder.encode(JSONValue.object(o)), as: UTF8.self)) ?? "null", limits.output),
                                   isError: false, calls: calls, fetched: fetched)
                } else if case .string(let e)? = msg["error"] ?? msg["fatal"] {
                    return fail(cap(e, limits.output))
                }
            }
        } catch {}
        return fail("the sandbox ended without an answer")
    }

    /// One call from the script: only a listed command, object arguments, `MCPSchema.refusal` first.
    private static func bind(_ c: [String: JSONValue], allowed: Set<String>, binding: @escaping Binding) async throws -> JSONValue {
        guard case .string(let command)? = c["command"], allowed.contains(command) else { throw Failure("not a collie_run function") }
        guard case .object(let args)? = c["args"] else { throw Failure("invalidArgs: the arguments must be one object") }
        if let why = MCPSchema.refusal(command: command, args: args) { throw Failure("invalidArgs: " + why) }
        // cr-2c: the binding runs on its own task; cancelling the run stops waiting for it (and cancels it), so a
        // daemon that never answers holds that task only, not the run's
        let inner = Task { try await binding(command, args) }, race = Race()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSONValue, Error>) in
                race.wait(c)
                Task { race.end(await inner.result) }
            }
        } onCancel: { inner.cancel(); race.end(.failure(CancellationError())) }
    }

    /// The first result wins: the binding's or the cancellation's.
    private final class Race: Sendable {
        private let state = OSAllocatedUnfairLock<(c: CheckedContinuation<JSONValue, Error>?, r: Result<JSONValue, Error>?)>(initialState: (nil, nil))
        func wait(_ c: CheckedContinuation<JSONValue, Error>) {
            if let r = state.withLock({ s -> Result<JSONValue, Error>? in if let r = s.r { return r }; s.c = c; return nil }) { c.resume(with: r) }
        }
        func end(_ r: Result<JSONValue, Error>) {
            state.withLock { s -> CheckedContinuation<JSONValue, Error>? in
                guard s.r == nil else { return nil }
                s.r = r
                defer { s.c = nil }
                return s.c
            }?.resume(with: r)
        }
    }

    /// One line per run in `file` (JSONL, 0600): `fetched` vs `returned` bytes is what `collie_run` kept out of the
    /// context. Never fails the run.
    /// ponytail: no rotation; a line is ~90 bytes, rotate if the file ever matters.
    public static func record(_ o: Outcome, to file: URL, at: Date = Date()) {
        let entry: JSONValue = .object(["at": .number(at.timeIntervalSince1970.rounded()), "ok": .bool(!o.isError),
                                        "calls": .number(Double(o.calls)), "fetched": .number(Double(o.fetched)),
                                        "returned": .number(Double(o.text.utf8.count))])
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let data = line(entry)
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }   // one write(2) with O_APPEND: lines stay whole
    }

    static func timeLimit(_ s: Double) -> String { "time limit of \(String(format: "%g", s)) s exceeded; the script was stopped" }
    static func fail(_ text: String) -> Outcome { Outcome(text: "collie_run: " + text, isError: true) }
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }()
    private static func line<T: Encodable>(_ v: T) -> Data { ((try? encoder.encode(v)) ?? Data("null".utf8)) + Data("\n".utf8) }
    static func cap(_ s: String, _ limit: Int) -> String {
        s.utf8.count <= limit ? s : String(decoding: s.utf8.prefix(limit), as: UTF8.self) + "\n" + truncated
    }

    // MARK: child

    private final class State {
        var logs: [String] = [], bytes = 0, cut = false, end: [String: JSONValue]?
        let limit: Int
        init(limit: Int) { self.limit = limit }
        func log(_ s: String) {
            guard !cut else { return }
            bytes += s.utf8.count
            if bytes > limit { cut = true; logs.append(Sandbox.truncated) } else { logs.append(s) }
        }
    }
    private static let out = NSLock()
    private static func send(_ data: Data) { out.withLock { try? FileHandle.standardOutput.write(contentsOf: data + Data("\n".utf8)) } }
    /// The watchdog's way out: it never waits on `out` (the main thread may hold it, blocked on a pipe nobody reads)
    /// nor on the pipe. The notice goes only if the lock is free and the pipe has room; `_exit` always.
    /// ponytail (cr-2c): it sets O_NONBLOCK on the shared stdout and uses the static `encoder` from the timer's thread;
    /// harmless today, `_exit` follows at once.
    private static func die(_ notice: String) -> Never {
        if out.try(), let data = try? encoder.encode(["fatal": notice]) {
            _ = fcntl(STDOUT_FILENO, F_SETFL, fcntl(STDOUT_FILENO, F_GETFL) | O_NONBLOCK)
            (data + Data("\n".utf8)).withUnsafeBytes { _ = write(STDOUT_FILENO, $0.baseAddress, $0.count) }
        }
        _exit(3)
    }

    /// `collie __sandbox`: one run. Ends itself at its deadline, past its memory, or when its parent is gone (a killed
    /// `collie mcp` must not leave an orphan spinning in `while(true){}`).
    public static func child() -> Int32 {
        guard let first = readLine(), let start = try? JSONDecoder().decode(Start.self, from: Data(first.utf8)),
              let ctx = JSContext() else { return 2 }
        watch(start)
        let s = State(limit: start.output)
        // a call over the ceiling never leaves: the script gets an exception
        let sendLine: @convention(block) (String) -> Bool = { s in
            let data = Data(s.utf8)
            guard data.count <= callLine else { return false }
            send(data)
            return true
        }
        let log: @convention(block) (String) -> Void = { s.log($0) }
        // cr-2c: a value over what the logs leave of the output limit is cut and marked, as text, so the parent's own
        // cut of the whole answer never splits it; the logs stay. Half the room: quoting may double the JSON text.
        let done: @convention(block) (String) -> Void = { json in
            let room = max(0, s.limit - s.bytes - 256)
            let value = json.utf8.count > room ? .string(cap(json, room / 2))
                : (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) ?? .null
            s.end = ["done": .object(["logs": .array(s.logs.map(JSONValue.string)), "value": value])]
        }
        let fail: @convention(block) (String) -> Void = { s.end = ["error": .string(cap($0, s.limit))] }
        let fns = start.functions.map { ["ns": $0.ns, "name": $0.name, "command": $0.command] }
        // one cast each: `sendLine` has another type, and a mixed array of blocks crashed the compiler (Swift 6.2)
        let blocks: [Any] = [unsafeBitCast(sendLine, to: AnyObject.self)] + [log, done, fail].map { unsafeBitCast($0, to: AnyObject.self) }
        guard let api = ctx.evaluateScript(prelude)?.call(withArguments: blocks + [fns, sourceURL]), ctx.exception == nil else {
            return finish(["error": .string("internal: the sandbox did not start")], output: start.output)
        }
        let p = ctx.evaluateScript("(async () => {\n" + start.code + "\n})()", withSourceURL: URL(string: sourceURL))
        if let e = ctx.exception {
            let line = e.forProperty("line").flatMap { $0.isNumber ? " (line \(Int($0.toInt32()) - 1))" : nil } ?? ""
            return finish(["error": .string(cap((e.toString() ?? "error") + line, start.output))], output: start.output)
        }
        api.invokeMethod("finish", withArguments: [(p ?? JSValue(undefinedIn: ctx)) as Any])
        while s.end == nil {
            guard api.invokeMethod("waiting", withArguments: [])?.toInt32() ?? 0 > 0 else {
                s.end = ["error": .string("the script waits on something that never settles (no collie call is pending)")]
                break
            }
            guard let reply = readLine() else { return 0 }   // the parent is gone
            api.invokeMethod("settle", withArguments: [reply])
        }
        return finish(s.end ?? [:], output: start.output)
    }

    /// Sends the last line, measured against the parent's ceiling first: a result over it becomes an error.
    private static func finish(_ o: [String: JSONValue], output: Int) -> Int32 {
        let data = (try? encoder.encode(o)) ?? Data("{}".utf8)
        guard data.count <= resultLine(output) else {
            let why = "the result is over the output limit of \(output) bytes; return less"
            send((try? encoder.encode(["error": why])) ?? Data("{}".utf8))
            return 0
        }
        send(data)
        return 0
    }

    /// Deadline, memory and parent checks on a timer queue (the main thread may be stuck in JavaScript); RLIMIT_CPU
    /// as the last stop.
    /// The memory ceiling is approximate: the footprint is sampled every `samplePeriod` ms, so one period of
    /// allocation can pass it. cr-2c: no RLIMIT_AS/RLIMIT_DATA: Darwin does not enforce them on the mmap'd JavaScript
    /// heap, and if it ever did, `JSContext()` reserves far more address space than it uses and every run would fail.
    private static func watch(_ start: Start) {
        let cpu = rlim_t(start.seconds.rounded(.up)) + 1
        var rl = rlimit(rlim_cur: cpu, rlim_max: cpu + 1)
        _ = setrlimit(RLIMIT_CPU, &rl)
        let parent = getppid(), deadline = DispatchTime.now() + start.seconds, memory = start.memory
        let late = timeLimit(start.seconds - grace)
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now(), repeating: .milliseconds(samplePeriod))
        t.setEventHandler {
            _ = t   // the handler keeps the source alive (never cancelled: the process ends)
            if getppid() != parent { _exit(4) }
            if let why = sample(used: footprint(), memory: memory, now: .now(), deadline: deadline, late: late) { die(why) }
        }
        t.resume()
    }

    /// One sample of the watchdog: why the child must stop now, if it must.
    static func sample(used: UInt64, memory: UInt64, now: DispatchTime, deadline: DispatchTime, late: String) -> String? {
        if used > memory { return "memory limit of \(memory >> 20) MB exceeded (\(used >> 20) MB in use); the script was stopped" }
        return now >= deadline ? late : nil
    }

    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// Builds `collie` and `console` from the natives and returns the run's controls; the natives stay in this closure.
    /// Errors raised here carry no `sourceURL`, so only the script's own get a line.
    private static let prelude = #"""
    (function (send, log, done, fail, fns, url) {
      const parse = JSON.parse, stringify = JSON.stringify, pending = new Map();
      let next = 0;
      const call = (command, args) => new Promise((resolve, reject) => {
        const id = ++next;
        pending.set(id, [resolve, reject]);
        if (!send(stringify({ call: { id, command, args: args === undefined ? {} : args } }))) {
          pending.delete(id);
          reject(new Error('the arguments of a collie call are over 1 MB; send less'));
        }
      });
      const show = x => {
        if (typeof x === 'string') return x;
        try { const s = stringify(x); return s === undefined ? String(x) : s; } catch (e) { return String(x); }
      };
      const describe = e => {
        const at = e !== null && typeof e === 'object' && e.sourceURL === url && typeof e.line === 'number' ? ' (line ' + (e.line - 1) + ')' : '';
        let text;
        try { text = String(e); } catch (x) { text = 'uncaught exception'; }
        return text + at;
      };
      const c = {};
      for (const f of fns) {
        const fn = args => call(f.command, args);
        if (f.name === '') c[f.ns] = fn; else (c[f.ns] = c[f.ns] || {})[f.name] = fn;
      }
      for (const k of Object.keys(c)) Object.freeze(c[k]);
      globalThis.collie = Object.freeze(c);
      globalThis.console = Object.freeze({ log: (...a) => log(a.map(show).join(' ')) });
      return {
        finish: p => { Promise.resolve(p).then(v => {
          let s;
          try { s = stringify(v); } catch (e) { fail('the return value is not JSON: ' + String(e)); return; }
          done(s === undefined ? 'null' : s);
        }, e => fail(describe(e))); },
        settle: line => {
          const r = parse(line), p = pending.get(r.id);
          if (!p) return;
          pending.delete(r.id);
          if ('error' in r) p[1](new Error(r.error)); else p[0](r.value);
        },
        waiting: () => pending.size,
      };
    })
    """#
}
