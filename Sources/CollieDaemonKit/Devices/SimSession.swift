import Foundation
import CollieCore
import CollieDevice
import CollieProtocol

/// One `ui.device` viewer as a session sees it: a `StreamConn` (tests: a recorder).
protocol DeviceViewer: AnyObject, Sendable {
    func send(_ line: Data)
    func send(_ f: StreamFrame)
    /// Bytes queued and not sent yet.
    var queuedBytes: Int { get }
    func closeAfterFlush()
    /// Input backpressure (`DeviceSession`): bytes taken from this viewer and not written to the device yet.
    func inputQueued(_ n: Int)
    func inputDone(_ n: Int)
}

extension StreamConn: DeviceViewer {}

/// What `DeviceService` drives of a panel's screen: `DeviceSession` (Android, scrcpy), `EmulatorSession` (Android
/// emulator, gRPC) or `SimSession` (iOS Simulator).
protocol ViewerSession: AnyObject, Sendable {
    var panel: UUID { get }
    var isEnded: Bool { get }
    var viewerCount: Int { get }
    var pid: pid_t? { get }
    /// Work the end left running (Android's `forward --remove`); the daemon stop waits for it.
    var cleanup: Task<Void, Never>? { get }
    /// Adds an open viewer; false when the session already ended.
    func join(_ c: any DeviceViewer) -> Bool
    /// Viewers left.
    func leave(_ c: any DeviceViewer) -> Int
    func input(_ d: Data, from c: any DeviceViewer)
    /// Idempotent, from any thread.
    func end(_ st: String, _ message: String?)
}

extension DeviceSession: ViewerSession {}

/// One iOS Simulator panel's live screen: `axe stream-video` (MJPEG on stdout, a `LongProcess`) split into JPEGs and fanned
/// out to the panel's `ui.device` viewers. `videoMeta` is the screen in points (from `describe-ui`), what input uses.
/// Viewers' `in` frames are `SimInput` JSON, run in order: through the `collie-simhid` helper once it is ready (de-1b;
/// `text` always on `axe type`), else one `axe` invocation each. A helper that fails, wedges or dies drops to `axe`
/// for good, the event in flight sent by `axe` once.
/// Ends once (stream exit, panel closed, daemon stop, idle grace): status to the viewers, stream terminated.
/// The stream alone is replaced when it passes `memoryLimit`; viewers keep the last frame meanwhile.
/// Without `video` (de-2: the panel draws the IOSurface from CollieSimScreen.xpc) the session is `streaming` once the meta
/// is out and runs no `axe stream-video` until `wantVideo` (a viewer on the fallback path).
final class SimSession: ViewerSession, @unchecked Sendable {   // state under `lock`
    let panel: UUID
    let udid: String
    /// A viewer with more than this queued (unsent) skips frames until it is back under (each JPEG stands alone).
    static let dropAbove = 1 << 20
    /// Inputs waiting or running; more are dropped.
    static let maxPending = 32
    /// Longest text a run of typed characters is coalesced into.
    static let maxText = 1000
    /// `axe stream-video` queues captured frames without limit when it encodes slower than it captures: measured at
    /// 230 MB/s with a fast reader, and once 27 GB on a 16 GB Mac, taking the window server down. Normal runs stay under 200 MB.
    static let memoryLimit: UInt64 = 512 << 20
    /// A stream reaching the limit sooner than this is a runaway (seen at 230 MB/s; the panel's settings under load: ~70 MB/s).
    static let minStreamLife: TimeInterval = 3
    /// Runaways in a row before the session ends with an error instead of starting another stream.
    static let maxRunaways = 3

    private let lock = NSLock()
    private var viewers: [ObjectIdentifier: any DeviceViewer] = [:]
    private var state = "connecting"
    private var meta: StreamFrame?
    private var last: Data?              // the last frame's line: a viewer joining mid-stream sees the screen at once
    private var ended = false
    private var proc: LongProcess?
    private var sim: Simulator?
    private var queue: [Job] = []        // inputs not started yet; one runner drains them in order
    private var running = false
    private var runner: Task<Void, Never>?
    private var hid: (any SimHIDLink)?        // the helper, once ready
    private var hidStarting: (any SimHIDLink)?   // launched, `ready` not answered yet (`end` kills it)
    private var transport: String?            // "hid" | "axe" once a helper was tried (`deviceTransport`)
    private var touchDown: (x: Double, y: Double, at: Date)?   // the live touch's down: its `axe` fallback at the up
    private let hidLaunch: (@Sendable (CGSize, _ onGone: @escaping @Sendable () -> Void) -> (any SimHIDLink)?)?
    private let runAxe: (@Sendable (Simulator, [String]) async -> Void)?
    private var stream = 0               // the current `axe stream-video`; an older one's frames and exit are ignored
    private var runaways = 0
    private var video: Bool
    private var launch: (axe: URL, runDir: URL)?   // set at start: what `wantVideo` needs to start the stream later
    private let onEnd: @Sendable (SimSession) -> Void
    private let memoryLimit: UInt64
    private let memoryOf: @Sendable (pid_t) -> UInt64?

    /// One input: the `SimInput` and its `axe` arguments (empty for a live touch: `axeTouch` makes them at the up).
    private struct Job { let input: SimInput; var args: [String] }

    /// `hid`: launches the helper for the screen size (points) once the meta is known; nil: no helper (no `deviceTransport`).
    /// `runAxe`: tests record the `axe` arguments instead of running AXe.
    init(panel: UUID, udid: String, video: Bool = true, memoryLimit: UInt64 = SimSession.memoryLimit,
         memoryOf: @escaping @Sendable (pid_t) -> UInt64? = SimSession.footprint,
         hid: (@Sendable (CGSize, _ onGone: @escaping @Sendable () -> Void) -> (any SimHIDLink)?)? = nil,
         runAxe: (@Sendable (Simulator, [String]) async -> Void)? = nil, onEnd: @escaping @Sendable (SimSession) -> Void) {
        self.panel = panel; self.udid = udid; self.video = video; self.memoryLimit = memoryLimit; self.memoryOf = memoryOf; self.onEnd = onEnd
        self.hidLaunch = hid; self.runAxe = runAxe
    }

    /// A viewer wants the JPEG stream (the panel fell back from the IOSurface): starts it once, now or when the meta is out.
    func wantVideo() {
        let go: (axe: URL, runDir: URL)? = lock.withLock {
            guard !ended, !video else { return nil }
            video = true
            return meta == nil ? nil : launch   // before the meta: `start` launches it
        }
        if let go { launchStream(axe: go.axe, runDir: go.runDir) }
    }

    /// What the process costs the machine, compressed pages included (a resident size shrinks just when memory runs out).
    static func footprint(_ pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return rc == 0 ? info.ri_phys_footprint : nil
    }

    /// Replaces the stream once it passes `memoryLimit`.
    /// ponytail: the group's leader only; `axe` from Homebrew is a wrapper that `exec`s, so the leader is the one that grows
    private func watchMemory(_ pid: pid_t, stream id: Int, axe: URL, runDir: URL) {
        let started = Date()
        Task { [weak self] in
            while let self, self.lock.withLock({ !self.ended && self.stream == id }) {
                if let used = self.memoryOf(pid), used > self.memoryLimit {
                    self.replaceStream(used: used, life: Date().timeIntervalSince(started), axe: axe, runDir: runDir)
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The old stream goes first: two at once would cost the memory this exists to save.
    private func replaceStream(used: UInt64, life: TimeInterval, axe: URL, runDir: URL) {
        let (old, giveUp): (LongProcess?, Bool) = lock.withLock {
            runaways = life < Self.minStreamLife ? runaways + 1 : 0
            guard runaways < Self.maxRunaways else { return (nil, true) }
            stream += 1
            defer { proc = nil }
            return (proc, false)
        }
        if giveUp {
            return end("error", "axe stream-video was stopped at \(used >> 20) MB of memory (limit \(memoryLimit >> 20) MB)")
        }
        old?.terminate()
        launchStream(axe: axe, runDir: runDir)
    }

    var isEnded: Bool { lock.withLock { ended } }
    var viewerCount: Int { lock.withLock { viewers.count } }
    var pid: pid_t? { lock.withLock { proc?.pid } }
    var cleanup: Task<Void, Never>? { nil }

    /// Sets state unless the session already ended (then the caller undoes what it just made).
    private func own(_ set: () -> Void) -> Bool { lock.withLock { guard !ended else { return false }; set(); return true } }

    // MARK: viewers

    func join(_ c: any DeviceViewer) -> Bool {
        lock.withLock {
            guard !ended else { return false }
            if let meta { c.send(meta) }
            c.send(.deviceStatus(state: state, message: nil))
            if let transport { c.send(.deviceTransport(transport)) }
            if let last { c.send(last) }
            viewers[ObjectIdentifier(c)] = c
            return true
        }
    }

    func leave(_ c: any DeviceViewer) -> Int { lock.withLock { viewers[ObjectIdentifier(c)] = nil; return viewers.count } }

    /// Queued behind the previous input; dropped when it is not a valid `SimInput`, before `start`, or past `maxPending`.
    /// Typed characters join a `type` still waiting (one `axe type` per keystroke would back up and drop text).
    /// Veto 7: a live move replaces a move still last in the queue, and a live down or up is never dropped (a lost up
    /// leaves the finger pressed on the simulator).
    func input(_ d: Data, from c: any DeviceViewer) {
        guard let i = try? JSONDecoder().decode(SimInput.self, from: d), let args = Self.argv(i) else { return }
        lock.withLock {
            guard !ended, sim != nil else { return }
            if args.first == "type", let last = queue.last, last.args.first == "type", last.args[2].count + args[2].count <= Self.maxText {
                queue[queue.count - 1].args[2] += args[2]
                return
            }
            let phase: SimHIDEvent.Phase? = if case .touch(let p, _, _) = i { p } else { nil }
            if phase == .move, case .touch(.move, _, _)? = queue.last?.input {
                queue[queue.count - 1] = Job(input: i, args: args)
                return
            }
            guard phase == .down || phase == .up || queue.count + (running ? 1 : 0) < Self.maxPending else { return }
            queue.append(Job(input: i, args: args))
            guard !running else { return }
            running = true
            runner = Task { [weak self] in
                while let j = self?.lock.withLock({ () -> Job? in
                    if let self, !self.queue.isEmpty { return self.queue.removeFirst() }
                    self?.running = false; return nil
                }) {
                    await self?.run(j)
                }
            }
        }
    }

    /// de-4: the helper once ready, for the agent's input (`DeviceService.hidLink`); nil: starting, fallen back or ended.
    var readyLink: (any SimHIDLink)? { lock.withLock { ended ? nil : hid } }

    /// Tests: until the inputs queued so far are done.
    func inputsDone() async { await lock.withLock { runner }?.value }

    /// One input: by the helper when it is ready and the input has HID events, else by `axe`. Veto 3: `ended` is checked
    /// before every event, and a send that fails because the session ended stops without fallback; only a helper that
    /// failed on its own drops the link and sends the input by `axe`, once (veto 5).
    private func run(_ j: Job) async {
        guard let at = lock.withLock({ () -> (sim: Simulator, link: (any SimHIDLink)?)? in
            guard !ended, let tools = self.sim else { return nil }
            if case .touch(.down, let x, let y) = j.input { touchDown = (x, y, Date()) }
            return (tools, hid)
        }) else { return }
        let tools = at.sim
        if let link = at.link, let events = SimHID.events(j.input) {
            var failed = false
            for e in events {
                guard !isEnded else { return }
                if await link.send(e) { continue }
                guard !isEnded else { return }
                dropHID(link)
                failed = true
                break
            }
            if !failed { return }
        }
        guard let args = lock.withLock({ axeArgs(j) }), !isEnded else { return }
        if let runAxe { await runAxe(tools, args) } else { _ = try? await tools.axe(args, udid: udid, timeout: .seconds(10)) }
    }

    /// Under `lock`: the `axe` arguments of `j`; a live touch has some only at its up (a tap or a swipe from its down).
    private func axeArgs(_ j: Job) -> [String]? {
        guard case .touch(let phase, let x, let y) = j.input else { return j.args }
        guard phase == .up, let d = touchDown else { return nil }
        touchDown = nil
        let g = SimGesture.classify(down: CGPoint(x: d.x, y: d.y), up: CGPoint(x: x, y: y), seconds: Date().timeIntervalSince(d.at))
        return Self.argv(g)
    }

    /// The helper is gone (failed, wedged or dead): `axe` from now on. `link` nil (its exit): whichever is current, or the
    /// one still starting (an exit right after `ready`, before `startHID` keeps it).
    private func dropHID(_ link: (any SimHIDLink)?) {
        let dropped: (any SimHIDLink)? = lock.withLock {
            if link == nil, hid == nil, let s = hidStarting { hidStarting = nil; return s }
            guard let cur = hid, link == nil || cur === link else { return nil }
            hid = nil
            return cur
        }
        guard let dropped else { return }
        dropped.terminate()
        setTransport("axe")
    }

    private func setTransport(_ t: String) {
        lock.withLock {
            guard !ended, transport != t else { return }
            transport = t
            for c in viewers.values { c.send(.deviceTransport(t)) }
        }
    }

    /// Launches the helper; it serves input once `ready` answers (in the background: `start` never waits for it, veto 1).
    private func startHID(_ launch: @Sendable (CGSize, @escaping @Sendable () -> Void) -> (any SimHIDLink)?, screen: CGSize) {
        guard let link = launch(screen, { [weak self] in self?.dropHID(nil) }) else { return setTransport("axe") }
        guard own({ hidStarting = link }) else { return link.terminate() }
        Task { [weak self] in
            let ok = await link.ready()
            let live = self?.lock.withLock { () -> Bool in
                guard let self, !self.ended, self.hidStarting === link else { return false }
                self.hidStarting = nil
                if ok { self.hid = link }
                return true
            } ?? false
            guard live else { link.terminate(); self?.setTransport("axe"); return }   // ended (no-op), or gone meanwhile
            self?.setTransport(ok ? "hid" : "axe")
        }
    }

    /// The `axe` arguments for `i` (`--udid` is added by `Simulator.axe`); nil when out of range or not typeable.
    static func argv(_ i: SimInput) -> [String]? {
        func n(_ v: Double, _ r: ClosedRange<Double> = 0...100_000) -> String? { r.contains(v) ? String(format: "%g", v) : nil }
        switch i {
        case .tap(let x, let y):
            guard let x = n(x), let y = n(y) else { return nil }
            return ["tap", "-x", x, "-y", y]
        case .swipe(let x1, let y1, let x2, let y2, let s):
            guard let x1 = n(x1), let y1 = n(y1), let x2 = n(x2), let y2 = n(y2), let s = n(s, 0...10) else { return nil }
            return ["swipe", "--start-x", x1, "--start-y", y1, "--end-x", x2, "--end-y", y2, "--duration", s]
        case .text(let t):
            guard !t.isEmpty, (try? SimText.validate(t)) != nil else { return nil }
            return ["type", "--", t]   // `--`: a text starting with "-" is text, not an option
        case .key(let u): return ["key", "\(u)"]
        case .touch(_, let x, let y): return n(x) != nil && n(y) != nil ? [] : nil   // no `axe` of its own: `axeArgs`
        case .button(let b): return IOSKeys.button(named: b).map { ["button", $0] }
        }
    }

    // MARK: startup

    /// describe-ui (screen size; AXe sometimes fails once, so twice) → meta → `axe stream-video`. Failure ends with `error`.
    func start(sim: Simulator, runDir: URL) async {
        guard own({ self.sim = sim }) else { return }
        guard let axe = sim.axe else { return end("error", Simulator.missingAXe.message) }
        var screen: CGSize?, failure = "axe describe-ui returned no screen size"
        for _ in 0..<2 where screen == nil {
            do throws(ProtocolError) {
                screen = AXeTree.parse(try await sim.axe(["describe-ui"], udid: udid, timeout: .seconds(30), cap: 32 << 20).stdoutData).screen
            } catch { failure = error.message }
            if isEnded { return }
        }
        guard let screen, screen.width >= 1, screen.height >= 1 else { return end("error", failure) }
        let f = StreamFrame.videoMeta(width: UInt32(screen.width.rounded()), height: UInt32(screen.height.rounded()))
        var stream = true
        guard own({
            meta = f; launch = (axe, runDir); stream = video
            for c in viewers.values { c.send(f) }
            if !video {   // input is ready; the screen comes from the panel's IOSurface
                state = "streaming"
                for c in viewers.values { c.send(.deviceStatus(state: state, message: nil)) }
            }
        }) else { return }
        if let hidLaunch { startHID(hidLaunch, screen: screen) }
        if stream { launchStream(axe: axe, runDir: runDir) }
    }

    private func launchStream(axe: URL, runDir: URL) {
        let id = lock.withLock { stream += 1; return stream }
        let reader = StreamReader()
        do throws(ProtocolError) {
            let p = try LongProcess(executable: axe, args: ["stream-video", "--format", "mjpeg", "--fps", "15", "--quality", "70",
                                                            "--scale", "0.5", "--udid", udid],
                                    env: ProcessInfo.processInfo.environment, runDir: runDir,
                                    onData: { [weak self] d in self?.feed(d, reader, stream: id) },
                                    onExit: { [weak self] code in self?.streamExited(code, stream: id) })
            guard own({ proc = p }) else { p.terminate(); return }
            watchMemory(p.pid, stream: id, axe: axe, runDir: runDir)
        } catch {
            end("error", error.message)
        }
    }

    /// Stdout thread of stream `id`.
    private func feed(_ d: Data, _ reader: StreamReader, stream id: Int) {
        for j in reader.mjpeg.feed(d) { deliver(StreamFrame.jpeg(j).line, stream: id) }
    }

    /// The first frame makes the session `streaming`. A viewer over `dropAbove` misses this one.
    private func deliver(_ line: Data, stream id: Int) {
        lock.withLock {
            guard !ended, stream == id else { return }
            last = line
            if state != "streaming" {
                state = "streaming"
                for c in viewers.values { c.send(.deviceStatus(state: state, message: nil)) }
            }
            for c in viewers.values where c.queuedBytes <= Self.dropAbove { c.send(line) }
        }
    }

    private func streamExited(_ code: Int32, stream id: Int) {
        let (current, streaming) = lock.withLock { (stream == id, state == "streaming") }
        guard current else { return }
        end(streaming ? "ended" : "error", "axe stream-video exited (\(code))")
    }

    // MARK: end

    func end(_ st: String, _ message: String?) {
        let gone: (LongProcess?, [any SimHIDLink])? = lock.withLock {
            guard !ended else { return nil }
            ended = true; state = st
            let f = StreamFrame.deviceStatus(state: st, message: message)
            for c in viewers.values { c.send(f); c.closeAfterFlush() }
            viewers = [:]
            defer { hid = nil; hidStarting = nil }
            return (proc, [hid, hidStarting].compactMap { $0 })
        }
        guard let gone else { return }
        gone.0?.terminate()   // queued inputs see `ended` and skip
        gone.1.forEach { $0.terminate() }   // a send in flight or a `ready` waiting gets false, and sees `ended`
        onEnd(self)
    }
}

/// One stream's parser, used on that stream's stdout thread only.
private final class StreamReader: @unchecked Sendable { var mjpeg = MJPEGReader() }
