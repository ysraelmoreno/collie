import Testing
import Foundation
import Darwin
import os
import CollieCore
import CollieDevice
import CollieProtocol
@testable import CollieDaemonKit

// de-1b (docs/superpowers/specs/device-embed/de-1b.md): SimSession's input through collie-simhid, with a fake helper
// script (Tests/Fixtures/fake-simhid.sh) or an in-memory link, and a manual clock for the `ready` deadline.

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures")
private let fakeHelper = fixtures.appendingPathComponent("fake-simhid.sh")
private let tools = Simulator(xcrun: fixtures.appendingPathComponent("fake-xcrun.sh"), axe: fixtures.appendingPathComponent("fake-axe.sh"))

/// Deadlines that pass only on `fire()` (and at once after it).
private final class HIDDeadlineClock: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (fired: false, pending: [@Sendable () -> Void]()))
    func after(_: Duration, _ f: @escaping @Sendable () -> Void) {
        if state.withLock({ s in if !s.fired { s.pending.append(f) }; return s.fired }) { f() }
    }
    func fire() {
        state.withLock { s in s.fired = true; defer { s.pending = [] }; return s.pending }.forEach { $0() }
    }
}

/// An in-memory helper: records events, fails or blocks the send number it is told to.
private final class FakeLink: SimHIDLink, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [SimHIDEvent] = []
    private var blocked: CheckedContinuation<Bool, Never>?
    private var dead = false
    private let readyOK: Bool, failAt: Int?, blockAt: Int?
    let blockedNow: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation
    init(ready: Bool = true, failAt: Int? = nil, blockAt: Int? = nil) {
        readyOK = ready; self.failAt = failAt; self.blockAt = blockAt
        (blockedNow, signal) = AsyncStream.makeStream(of: Void.self)
    }
    var events: [SimHIDEvent] { lock.withLock { sent } }
    var terminated: Bool { lock.withLock { dead } }
    func ready() async -> Bool { readyOK }
    func send(_ e: SimHIDEvent) async -> Bool {
        let n: Int? = lock.withLock { guard !dead else { return nil }; sent.append(e); return sent.count - 1 }
        guard let n else { return false }
        if n == failAt { return false }
        guard n == blockAt else { return true }
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let gone = lock.withLock { if !dead { blocked = c }; return dead }
            if gone { c.resume(returning: false) }
            signal.yield()
        }
    }
    /// Lets the blocked send through.
    func release() { lock.withLock { defer { blocked = nil }; return blocked }?.resume(returning: true) }
    func terminate() {
        let c = lock.withLock { dead = true; defer { blocked = nil }; return blocked }
        c?.resume(returning: false)
    }
}

/// The `axe` invocations the session ran (`runAxe`).
private final class AxeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    var all: [[String]] { lock.withLock { calls } }
    func run(_: Simulator, _ a: [String]) async { lock.withLock { calls.append(a) } }
}

private final class Recorder: DeviceViewer, @unchecked Sendable {
    private let lock = NSLock()
    private var got: [String] = []
    private let stream: AsyncStream<String>.Continuation
    private var it: AsyncStream<String>.Iterator
    init() { let (s, c) = AsyncStream.makeStream(of: String.self); stream = c; it = s.makeAsyncIterator() }
    var transports: [String] { lock.withLock { got } }
    /// The next `deviceTransport` (one reader).
    func nextTransport() async -> String? { var i = it; defer { it = i }; return await i.next() }
    func send(_ line: Data) {}
    func send(_ f: StreamFrame) {
        guard case .deviceTransport(let t) = f else { return }
        lock.withLock { got.append(t) }
        stream.yield(t)
    }
    var queuedBytes: Int { 0 }
    func closeAfterFlush() {}
    func inputQueued(_ n: Int) {}
    func inputDone(_ n: Int) {}
}

private func runDir() throws -> URL {
    let d = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("collie-simhid-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: d.appendingPathComponent("terminals"), withIntermediateDirectories: true)
    return d
}

private func helper(_ mode: String, clock: HIDDeadlineClock, onGone: @escaping @Sendable () -> Void = {}) throws -> SimHIDProcess {
    try SimHIDProcess(executable: fakeHelper, udid: mode, width: 390, height: 844, runDir: try runDir(), after: { clock.after($0, $1) },
                      onGone: onGone)
}

/// A started session (`video: false`: no stream) with `link` as its helper, a viewer, and its `axe` log.
private func session(_ link: (any SimHIDLink)?, tried: Bool = true) async throws -> (SimSession, Recorder, AxeLog) {
    let launch: @Sendable (@escaping @Sendable () -> Void) -> (any SimHIDLink)? = { _ in link }
    return try await session(launch: tried ? launch : nil)
}

/// Same, the helper made by `launch` with the session's `onGone`.
private func session(launch: (@Sendable (@escaping @Sendable () -> Void) -> (any SimHIDLink)?)?) async throws -> (SimSession, Recorder, AxeLog) {
    let log = AxeLog(), viewer = Recorder()
    var hid: (@Sendable (CGSize, @escaping @Sendable () -> Void) -> (any SimHIDLink)?)?
    if let launch { hid = { _, gone in launch(gone) } }
    let s = SimSession(panel: UUID(), udid: "U", video: false, hid: hid, runAxe: { await log.run($0, $1) }, onEnd: { _ in })
    _ = s.join(viewer)
    await s.start(sim: tools, runDir: try runDir())
    if launch != nil { #expect(await viewer.nextTransport() != nil, "the helper's path is announced") }
    return (s, viewer, log)
}

private func send(_ s: SimSession, _ i: SimInput) { s.input(try! JSONEncoder().encode(i), from: Recorder()) }
private func gone(_ p: SimHIDProcess, _ pid: pid_t?) async -> Bool {
    await p.exited()
    return pid.map { kill($0, 0) != 0 } ?? true
}

struct SimHIDSessionTests {
    // MARK: SimHIDProcess against the fake helper (veto 2)

    @Test func missingAndExitThreeIsNotReady() async throws {
        let clock = HIDDeadlineClock(); defer { clock.fire() }
        let p = try helper("missing", clock: clock)
        #expect(await p.ready() == false)
        #expect(await p.send(.key(usage: 4, down: true)) == false, "a link that never got ready sends nothing")
    }

    @Test func readyThenExitRunsOnGone() async throws {
        let clock = HIDDeadlineClock(); defer { clock.fire() }
        let (goneStream, goneC) = AsyncStream.makeStream(of: Void.self)
        let p = try helper("readyexit", clock: clock, onGone: { goneC.yield() })
        #expect(await p.ready() == true)
        var it = goneStream.makeAsyncIterator()
        #expect(await it.next() != nil, "the exit after ready reaches onGone")
        #expect(await p.send(.key(usage: 4, down: true)) == false)
    }

    /// Veto 1: a helper stuck before `ready` is killed at the deadline.
    @Test func neverAnswersDeadlineKillsIt() async throws {
        let clock = HIDDeadlineClock(); defer { clock.fire() }
        let p = try helper("silent", clock: clock)
        let pid = p.pid
        async let ready = p.ready()
        clock.fire()
        #expect(await ready == false)
        #expect(await gone(p, pid), "the deadline terminates the helper")
    }

    @Test func okRepliesAreDelivered() async throws {
        let clock = HIDDeadlineClock(); defer { clock.fire() }
        let p = try helper("ok", clock: clock)
        defer { p.terminate() }
        #expect(await p.ready())
        #expect(await p.send(.touch(phase: .down, x: 1, y: 2)))
        #expect(await p.send(.touch(phase: .up, x: 1, y: 2)))
    }

    /// Veto 5: `error send-timeout` is a dead helper, not a delivered event.
    @Test func sendTimeoutReplyIsNotDelivered() async throws {
        let clock = HIDDeadlineClock(); defer { clock.fire() }
        let p = try helper("timeout", clock: clock)
        let pid = p.pid
        #expect(await p.ready())
        #expect(await p.send(.touch(phase: .down, x: 1, y: 2)) == false)
        #expect(await gone(p, pid))
    }

    // MARK: SimSession with the helper

    /// (a) through the session: the helper that is missing a symbol leaves input on axe, and says so.
    @Test func missingHelperSessionUsesAxe() async throws {
        let clock = HIDDeadlineClock(); defer { clock.fire() }
        let p = try helper("missing", clock: clock)
        let (s, viewer, log) = try await session(p)
        defer { s.end("ended", nil) }
        #expect(viewer.transports == ["axe"])
        send(s, .tap(x: 10, y: 20)); await s.inputsDone()
        #expect(log.all == [["tap", "-x", "10", "-y", "20"]])
    }

    /// (b) through the session: ready, then the helper exits: the panel goes to axe and so does the next input.
    @Test func helperExitAfterReadyGoesToAxe() async throws {
        let clock = HIDDeadlineClock(); defer { clock.fire() }
        let (s, viewer, log) = try await session(launch: { gone in try? helper("readyexit", clock: clock, onGone: gone) })
        defer { s.end("ended", nil) }
        // "hid" then "axe", or "axe" alone when the exit beat the session keeping the link
        var last = viewer.transports.last
        while last != "axe", let t = await viewer.nextTransport() { last = t }
        #expect(last == "axe", "\(viewer.transports)")
        send(s, .key(4)); await s.inputsDone()
        #expect(log.all == [["key", "4"]], "\(log.all)")
    }

    /// Veto 1 through the session: `end` before `ready` kills the helper still starting.
    @Test func endCancelsAStartWithoutReady() async throws {
        let clock = HIDDeadlineClock(); defer { clock.fire() }
        let p = try helper("silent", clock: clock)
        let log = AxeLog()
        let s = SimSession(panel: UUID(), udid: "U", video: false, hid: { _, _ in p }, runAxe: { await log.run($0, $1) }, onEnd: { _ in })
        await s.start(sim: tools, runDir: try runDir())
        let pid = p.pid
        s.end("ended", nil)
        #expect(await gone(p, pid), "end kills the helper that never said ready")
    }

    @Test func routesByEventKind() async throws {
        let link = FakeLink()
        let (s, viewer, log) = try await session(link)
        defer { s.end("ended", nil) }
        #expect(viewer.transports == ["hid"])
        for i: SimInput in [.tap(x: 1, y: 2), .key(4), .button("home"), .text("hi"), .swipe(x1: 0, y1: 0, x2: 0, y2: 32, seconds: 0.032)] {
            send(s, i)
        }
        await s.inputsDone()
        #expect(log.all == [["type", "--", "hi"]], "only text goes by axe")
        #expect(link.events == [.touch(phase: .down, x: 1, y: 2), .touch(phase: .up, x: 1, y: 2),
                                .key(usage: 4, down: true), .key(usage: 4, down: false),
                                .button(name: "home", down: true), .button(name: "home", down: false),
                                .touch(phase: .down, x: 0, y: 0), .touch(phase: .move, x: 0, y: 16), .touch(phase: .move, x: 0, y: 32),
                                .touch(phase: .up, x: 0, y: 32)])
    }

    /// Veto 5: a send the helper gave up on goes by axe once, the panel says axe, and the link is not used again.
    @Test func failedSendGoesByAxeOnce() async throws {
        let link = FakeLink(failAt: 1)   // the tap's up
        let (s, viewer, log) = try await session(link)
        defer { s.end("ended", nil) }
        send(s, .tap(x: 5, y: 6)); send(s, .key(4))
        await s.inputsDone()
        #expect(log.all == [["tap", "-x", "5", "-y", "6"], ["key", "4"]], "\(log.all)")
        #expect(viewer.transports == ["hid", "axe"])
        #expect(link.terminated && link.events.count == 2)
    }

    /// Veto 3: `end()` while a swipe is half sent: nothing goes by axe after the end.
    @Test func endMidSwipeSendsNothingByAxe() async throws {
        let link = FakeLink(blockAt: 3)
        let (s, _, log) = try await session(link)
        send(s, .swipe(x1: 0, y1: 0, x2: 0, y2: 160, seconds: 0.16))
        var it = link.blockedNow.makeAsyncIterator()
        _ = await it.next()
        s.end("ended", nil)
        await s.inputsDone()
        #expect(log.all.isEmpty, "\(log.all)")
        #expect(link.events.count == 4, "the swipe stops where the end found it")
    }

    /// Veto 7: a flood of live moves behind a blocked step never pushes out the up.
    @Test func floodOfMovesKeepsTheUp() async throws {
        let link = FakeLink(blockAt: 0)
        let (s, _, _) = try await session(link)
        defer { s.end("ended", nil) }
        send(s, .touch(phase: .down, x: 1, y: 1))
        var it = link.blockedNow.makeAsyncIterator()
        _ = await it.next()
        for k in 0..<200 { send(s, .touch(phase: .move, x: 1, y: Double(k))) }
        send(s, .touch(phase: .up, x: 1, y: 199))
        link.release()
        await s.inputsDone()
        #expect(link.events == [.touch(phase: .down, x: 1, y: 1), .touch(phase: .move, x: 1, y: 199), .touch(phase: .up, x: 1, y: 199)],
                "the moves collapse into the last one; the up arrives")
    }

    /// A live touch without the helper: axe gets one tap (or swipe) at the up, from its down.
    @Test func liveTouchOnAxeIsOneGesture() async throws {
        let (s, viewer, log) = try await session(nil, tried: false)
        defer { s.end("ended", nil) }
        #expect(viewer.transports.isEmpty, "no helper tried: no transport frame")
        send(s, .touch(phase: .down, x: 10, y: 20)); send(s, .touch(phase: .move, x: 11, y: 21)); send(s, .touch(phase: .up, x: 11, y: 21))
        await s.inputsDone()
        #expect(log.all == [["tap", "-x", "11", "-y", "21"]], "\(log.all)")
    }

    /// The flow log (d5/c3): a live touch counts on its down, a tap only for an up near its down, as on Android.
    @Test func liveTouchCountsOnTheDown() throws {
        func d(_ i: SimInput) -> Data { try! JSONEncoder().encode(i) }
        #expect(DeviceService.viewerChangesScreen(d(.touch(phase: .down, x: 1, y: 1)), ios: true))
        #expect(!DeviceService.viewerChangesScreen(d(.touch(phase: .move, x: 1, y: 1)), ios: true))
        #expect(!DeviceService.viewerChangesScreen(d(.touch(phase: .up, x: 1, y: 1)), ios: true))
        #expect(DeviceService.viewerChangesScreen(d(.tap(x: 1, y: 1)), ios: true))
        var down: (x: Int32, y: Int32)?
        #expect(DeviceService.panelTap(d(.touch(phase: .down, x: 100, y: 200)), ios: true, down: &down) == nil)
        #expect(DeviceService.panelTap(d(.touch(phase: .up, x: 104, y: 198)), ios: true, down: &down) == "104,198")
        _ = DeviceService.panelTap(d(.touch(phase: .down, x: 100, y: 200)), ios: true, down: &down)
        #expect(DeviceService.panelTap(d(.touch(phase: .up, x: 100, y: 600)), ios: true, down: &down) == nil, "a drag")
    }
}
