import Foundation
import Synchronization
import CollieCore
import CollieEmulatorGrpc

/// One Android emulator panel's live screen over the emulator's own gRPC (de-3): `streamScreenshot` as PNG at the panel's
/// width (`image` frames, like the iOS JPEGs) and one open `streamInputEvent` fed by the viewers' scrcpy control messages
/// (`EmulatorInput`). `videoMeta` is the device in pixels, the space the panel's touches come in.
/// gRPC that does not start or drops falls back, once, to scrcpy (`makeFallback`, a `DeviceSession`): the viewers move to
/// it after a `connecting` status naming the reason with `transport: "scrcpy"`; joiners after that go straight to it.
/// With no link (an emulator whose gRPC this slice cannot use) it falls back at `start`.
/// Ends once (panel closed, daemon stop, idle grace, or its fallback's end): status to the viewers, RPCs cancelled.
final class EmulatorSession: ViewerSession {
    let panel: UUID
    /// A viewer with more than this queued (unsent) skips images until it is back under (each PNG stands alone).
    static let dropAbove = 1 << 20
    /// The PNG's width (the emulator keeps the aspect ratio). de-0: PNG at 360 px was the fastest (140 ms median).
    /// ponytail: fixed, not the panel's live width; the app scales the image into the frame
    static let imageWidth: UInt32 = 360

    private struct State {
        var viewers: [ObjectIdentifier: any DeviceViewer] = [:]
        var size: (width: Int, height: Int)?
        var meta: StreamFrame?
        var last: Data?                     // the last image's line: a viewer joining mid-stream sees the screen at once
        var ended = false
        var fallback: (any ViewerSession)?
        var reason = ""                     // why it fell back
        var tasks: [Task<Void, Never>] = []
    }
    private let state = Mutex(State())
    private let link: (any EmulatorLink)?
    private let noLinkReason: String
    private let feed: AsyncStream<EmulatorInputEvent>.Continuation
    private let events: AsyncStream<EmulatorInputEvent>
    private let makeFallback: @Sendable (_ onEnd: @escaping @Sendable () -> Void) -> any ViewerSession
    private let onEnd: @Sendable (EmulatorSession) -> Void

    init(panel: UUID, link: (any EmulatorLink)?, noLinkReason: String = "",
         makeFallback: @escaping @Sendable (_ onEnd: @escaping @Sendable () -> Void) -> any ViewerSession,
         onEnd: @escaping @Sendable (EmulatorSession) -> Void) {
        self.panel = panel; self.link = link; self.noLinkReason = noLinkReason; self.makeFallback = makeFallback; self.onEnd = onEnd
        let (events, feed) = AsyncStream.makeStream(of: EmulatorInputEvent.self)
        self.events = events; self.feed = feed
    }

    var isEnded: Bool { state.withLock { $0.ended } }
    var viewerCount: Int { state.withLock { $0.fallback?.viewerCount ?? $0.viewers.count } }
    var pid: pid_t? { state.withLock { $0.fallback?.pid } }
    var cleanup: Task<Void, Never>? { state.withLock { $0.fallback?.cleanup } }
    /// "grpc" until it falls back, then "scrcpy".
    var transport: String { state.withLock { $0.fallback == nil ? "grpc" : "scrcpy" } }

    private static func status(_ st: String, _ message: String? = nil, _ transport: String) -> StreamFrame {
        .deviceStatus(state: st, message: message, transport: transport)
    }

    // MARK: viewers

    private enum Joined { case here, ended, moved(any ViewerSession, String) }

    func join(_ v: any DeviceViewer) -> Bool {
        let j: Joined = state.withLock { s in
            if s.ended { return .ended }
            if let fb = s.fallback { return .moved(fb, s.reason) }
            if let meta = s.meta {
                v.send(meta); v.send(Self.status("streaming", nil, "grpc"))
                if let last = s.last { v.send(last) }
            } else {
                v.send(Self.status("connecting", nil, "grpc"))
            }
            s.viewers[ObjectIdentifier(v)] = v
            return .here
        }
        switch j {
        case .here: return true
        case .ended: return false
        case .moved(let fb, let reason):
            v.send(Self.status("connecting", reason, "scrcpy"))
            return fb.join(v)
        }
    }

    func leave(_ v: any DeviceViewer) -> Int {
        let (fb, left): ((any ViewerSession)?, Int) = state.withLock { s in
            if s.fallback == nil { s.viewers[ObjectIdentifier(v)] = nil }
            return (s.fallback, s.viewers.count)
        }
        return fb?.leave(v) ?? left
    }

    /// Scrcpy control messages → `InputEvent`s on the open input stream; before the size is known they are dropped.
    func input(_ d: Data, from v: any DeviceViewer) {
        let (fb, size) = state.withLock { ($0.fallback, $0.size) }
        if let fb { return fb.input(d, from: v) }
        guard let size else { return }
        for e in EmulatorInput.events(d, screen: size) { feed.yield(e) }
    }

    /// de-4: an agent touch along `path` (device pixels: what `adb shell input` takes): pressed at each point, released at
    /// the last, on the open input stream. false (the caller uses adb or the helper): gRPC not streaming (no size yet,
    /// fallen back, ended). ponytail: the points go out at once, unpaced; a swipe's `ms` is not kept (pace them if the
    /// emulator reads a fast swipe as a fling).
    func agentTouch(_ path: [(x: Int, y: Int)]) -> Bool {
        guard let last = path.last, state.withLock({ !$0.ended && $0.fallback == nil && $0.size != nil }) else { return false }
        func touch(_ x: Int, _ y: Int, pressure: Int32) -> EmulatorInputEvent {
            var t = Android_Emulation_Control_Touch()
            t.x = Int32(x); t.y = Int32(y); t.identifier = 0; t.pressure = pressure
            var te = Android_Emulation_Control_TouchEvent(); te.touches = [t]
            var e = EmulatorInputEvent(); e.touchEvent = te
            return e
        }
        for p in path { feed.yield(touch(p.x, p.y, pressure: 1)) }
        feed.yield(touch(last.x, last.y, pressure: 0))
        return true
    }

    /// de-4: a swipe's points for `agentTouch`: one per 16 ms of `ms` (at least the two ends, at most 300 steps).
    static func swipePath(_ x1: Int, _ y1: Int, _ x2: Int, _ y2: Int, ms: Int) -> [(x: Int, y: Int)] {
        let n = min(300, max(1, ms / 16))
        return (0...n).map { i in (x1 + (x2 - x1) * i / n, y1 + (y2 - y1) * i / n) }
    }

    // MARK: stream

    func start() {
        guard let link else { return fallBack(noLinkReason) }
        let t = Task { [self] in
            let size: (width: Int, height: Int)
            do { size = try await link.screenSize() } catch {
                return fallBack("gRPC did not start (\(Self.describe(error))): scrcpy")
            }
            let meta = StreamFrame.videoMeta(width: UInt32(size.width), height: UInt32(size.height))
            let live: Bool = state.withLock { s in
                guard !s.ended, s.fallback == nil else { return false }
                s.size = size; s.meta = meta
                for v in s.viewers.values { v.send(meta); v.send(Self.status("streaming", nil, "grpc")) }
                return true
            }
            guard live else { return }
            let events = events
            let input = Task { try? await link.input(events) }
            defer { input.cancel() }
            do {
                try await link.screenshots(width: Self.imageWidth) { [weak self] png in self?.deliver(png) }
                fallBack("gRPC screen stream ended: scrcpy")
            } catch {
                fallBack("gRPC dropped (\(Self.describe(error))): scrcpy")
            }
        }
        state.withLock { $0.tasks.append(t) }
        if isEnded { t.cancel() }
    }

    private static func describe(_ e: any Error) -> String { String(describing: e).prefix(200).description }

    private func deliver(_ png: Data) {
        let line = StreamFrame.image(png).line
        state.withLock { s in
            guard !s.ended, s.fallback == nil else { return }
            s.last = line
            for v in s.viewers.values where v.queuedBytes <= Self.dropAbove { v.send(line) }
        }
    }

    /// Once: the viewers move to a new scrcpy session. Nothing after the end (the end cancels the RPCs, which throw here).
    private func fallBack(_ reason: String) {
        guard state.withLock({ !$0.ended && $0.fallback == nil }) else { return }
        let fb = makeFallback { [weak self] in self?.end("ended", nil) }
        let moved: [any DeviceViewer]? = state.withLock { s in
            guard !s.ended, s.fallback == nil else { return nil }
            s.fallback = fb; s.reason = reason; s.last = nil
            defer { s.viewers = [:] }
            return Array(s.viewers.values)
        }
        guard let moved else { return fb.end("ended", nil) }
        stopGrpc()
        for v in moved {
            v.send(Self.status("connecting", reason, "scrcpy"))
            if !fb.join(v) { v.send(.deviceStatus(state: "ended", message: nil)); v.closeAfterFlush() }
        }
    }

    private func stopGrpc() {
        for t in state.withLock({ $0.tasks }) { t.cancel() }
        feed.finish()
        link?.close()
    }

    // MARK: end

    func end(_ st: String, _ message: String?) {
        let fb: (any ViewerSession)?? = state.withLock { s in
            guard !s.ended else { return nil }
            s.ended = true
            let f = Self.status(st, message, s.fallback == nil ? "grpc" : "scrcpy")
            for v in s.viewers.values { v.send(f); v.closeAfterFlush() }
            s.viewers = [:]
            return .some(s.fallback)
        }
        guard let fb else { return }
        stopGrpc()
        fb?.end(st, message)
        onEnd(self)
    }
}
