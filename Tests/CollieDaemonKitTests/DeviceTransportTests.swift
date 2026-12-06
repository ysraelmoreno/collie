import Testing
import Foundation
import os
import Synchronization
import CollieCore
import CollieDevice
import CollieEmulatorGrpc
import CollieProtocol
@testable import CollieDaemonKit

// de-4 (docs/superpowers/specs/device-embed/de-4.md): the agent's device.tap/swipe/key through the embedded path, through
// `DeviceService.run` with fake xcrun/axe/adb scripts (per test dir, no env), an in-memory helper and an injected clock;
// and the simulator watcher's `simctl list` through `DeviceService.pollIOS`.

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures")
private let udid = "000BA2AE-04FB-42B0-A7CE-1CC4FCC3C163"

/// An in-memory collie-simhid: records events, answers `ready` as told, fails the send number `failAt`.
private final class FakeHID: SimHIDLink, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [SimHIDEvent] = []
    private var dead = false
    private let readyOK: Bool, failAt: Int?
    private let ended: AsyncStream<Void>, endedC: AsyncStream<Void>.Continuation
    init(ready: Bool = true, failAt: Int? = nil) {
        readyOK = ready; self.failAt = failAt
        (ended, endedC) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }
    /// Returns once `terminate` was called (false: cancelled first).
    func terminatedEvent() async -> Bool { for await _ in ended { return true }; return false }
    var events: [SimHIDEvent] { lock.withLock { sent } }
    var terminated: Bool { lock.withLock { dead } }
    func ready() async -> Bool { readyOK }
    func send(_ e: SimHIDEvent) async -> Bool {
        lock.withLock {
            guard !dead else { return false }
            sent.append(e)
            return sent.count - 1 != failAt
        }
    }
    func terminate() { lock.withLock { dead = true }; endedC.yield() }
}

/// The helpers a `DeviceService` launched (its `simHID`), each made by `make`.
private final class Launches: Sendable {
    let made = Mutex<[FakeHID]>([])
    let make: @Sendable () -> FakeHID
    init(_ make: @escaping @Sendable () -> FakeHID = { FakeHID() }) { self.make = make }
    var factory: SimHIDFactory { { [self] _, _, _ in let h = make(); made.withLock { $0.append(h) }; return h } }
    var all: [FakeHID] { made.withLock { $0 } }
}

/// A manual clock.
private final class TestClock: Sendable {
    let t = Mutex(ContinuousClock.now)
    var now: @Sendable () -> ContinuousClock.Instant { { [self] in t.withLock { $0 } } }
    func advance(_ d: Duration) { t.withLock { $0 += d } }
}

/// The poller's pause: each tick waits for `tick()` (a tick released early is kept), and `paused` hears each wait.
private final class Ticks: Sendable {
    private let state = Mutex<(credit: Int, waiting: CheckedContinuation<Void, Never>?)>((0, nil))
    private let paused: AsyncStream<Void>, pausedC: AsyncStream<Void>.Continuation
    init() { (paused, pausedC) = AsyncStream.makeStream(of: Void.self) }
    var pause: @Sendable (Duration) async -> Void {
        { [self] _ in
            pausedC.yield()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let go = state.withLock { s -> Bool in
                    if s.credit > 0 { s.credit -= 1; return true }
                    s.waiting = c; return false
                }
                if go { c.resume() }
            }
        }
    }
    func tick() {
        let c = state.withLock { s -> CheckedContinuation<Void, Never>? in
            if let w = s.waiting { s.waiting = nil; return w }
            s.credit += 1; return nil
        }
        c?.resume()
    }
    /// Returns once the poller finished a poll and waits for its next tick (false: cancelled first).
    func nextPause() async -> Bool { for await _ in paused { return true }; return false }
}

/// `op`'s result, or nil and an issue naming `what` if it has not come after `limit` yields: a deadline with no clock
/// and no sleep. `op` must end on cancellation (an `AsyncStream` wait does).
private func bounded<T: Sendable>(_ what: String, limit: Int = 1_000_000, _ op: @escaping @Sendable () async -> T) async -> T? {
    await withTaskGroup(of: T?.self) { g in
        g.addTask { await op() }
        g.addTask { for _ in 0..<limit { await Task.yield() }; return nil }
        let first = await g.next() ?? nil
        g.cancelAll()
        if first == nil { Issue.record("never came: \(what)") }
        return first
    }
}

/// A `DeviceService` on xcrun/axe/adb scripts that log to the test's dir (`simctl list` shows `udid` booted; `adb
/// devices -l` shows an emulator and a physical device).
private struct Rig {
    let dir = URL(fileURLWithPath: "/tmp/collie-de4-\(UUID().uuidString.prefix(8))")
    let svc: DeviceService
    let clock = TestClock()
    let ticks = Ticks()
    let ios = Panel(id: UUID(), name: "i", pluginId: "device", placement: .canvas, state: ["serial": .string(udid), "platform": .string("ios")])

    init(hid: SimHIDFactory?) throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("reports"), withIntermediateDirectories: true)
        let xcrun = dir.appendingPathComponent("xcrun"), axe = dir.appendingPathComponent("axe"), adb = dir.appendingPathComponent("adb")
        let sims = dir.appendingPathComponent("sims.json")
        try #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-3":[{"udid":"\#(udid)","name":"iPhone 16e","state":"Booted","isAvailable":true}]}}"#
            .write(to: sims, atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        echo "$*" >> '\(dir.path)/xcrun.log'
        [ "$2" = list ] && cat '\(sims.path)'
        exit 0
        """.write(to: xcrun, atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        echo "$*" >> '\(dir.path)/axe.log'
        [ "$1" = describe-ui ] && cat '\(fixtures.appendingPathComponent("ios/describe-ui.json").path)'
        exit 0
        """.write(to: axe, atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        echo "$*" >> '\(dir.path)/adb.log'
        case "$*" in
          "devices -l") printf 'List of devices attached\\nemulator-5554 device product:x\\nR5CT90 device usb:1\\n' ;;
        esac
        exit 0
        """.write(to: adb, atomically: true, encoding: .utf8)
        for f in [xcrun, axe, adb] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path) }
        let dir = dir
        svc = DeviceService(root: dir, runDir: dir, adb: { adb }, xcrun: xcrun, axe: { axe }, crashReports: dir.appendingPathComponent("reports"),
                            simHID: hid, now: clock.now, pause: ticks.pause) { _, _, _ in }
    }
    private func log(_ name: String) -> [String] {
        ((try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    /// The `axe` input invocations (describe-ui left out).
    var axeInput: [String] { log("axe.log").filter { !$0.hasPrefix("describe-ui") } }
    var simctlLists: Int { log("xcrun.log").filter { $0.hasPrefix("simctl list") }.count }
    var adb: [String] { log("adb.log") }
    func run(_ c: String, _ a: [String: JSONValue], panel: Panel? = nil) async throws -> JSONValue {
        try await svc.run(c, panel: panel ?? ios, args: a, cwd: nil)
    }
    func cleanup() async { await svc.stop(); ticks.tick(); try? FileManager.default.removeItem(at: dir) }
}

extension DeviceService {
    /// Tests: `s` as its panel's session, as `attach` would have made it.
    func adoptForTest(_ s: any ViewerSession) { sessions[s.panel] = s }
    /// Tests: the iOS panels the watcher sees, as `watch(panels:)` sets them, without starting its poll loop.
    func watchIOSForTest(_ panels: [Panel]) {
        watchedIOS = Dictionary(uniqueKeysWithValues: panels.compactMap { p in
            if case .string(let s)? = p.state["serial"] { (p.id, s) } else { nil }
        })
    }
    var agentHIDCount: Int { agentHID.count }
    var polling: Bool { poller != nil }
}

private func n(_ v: Int) -> JSONValue { .number(Double(v)) }
private let agentInputs: [(String, [String: JSONValue])] = [
    ("device.tap", ["x": n(100), "y": n(200)]),
    ("device.swipe", ["x1": n(10), "y1": n(20), "x2": n(10), "y2": n(400), "ms": n(48)]),
    ("device.key", ["key": .string("Enter")]),
    ("device.key", ["key": .string("Home")]),
]

/// A viewer that hands over the session's frames, in order.
private final class Viewer: DeviceViewer {
    let frames: AsyncStream<StreamFrame>
    private let c: AsyncStream<StreamFrame>.Continuation
    init() { (frames, c) = AsyncStream.makeStream(of: StreamFrame.self) }
    func send(_ line: Data) {}
    func send(_ f: StreamFrame) { c.yield(f) }
    var queuedBytes: Int { 0 }
    func closeAfterFlush() { c.finish() }
    func inputQueued(_ n: Int) {}
    func inputDone(_ n: Int) {}
}

/// An emulator's gRPC without gRPC: a size, a screen stream held open, and the input events it got.
private final class FakeEmulator: EmulatorLink {
    let inputs: AsyncStream<EmulatorInputEvent>
    private let inputsC: AsyncStream<EmulatorInputEvent>.Continuation
    private let hold: AsyncStream<Void>
    private let holdC: AsyncStream<Void>.Continuation
    init() {
        (inputs, inputsC) = AsyncStream.makeStream(of: EmulatorInputEvent.self)
        (hold, holdC) = AsyncStream.makeStream(of: Void.self)
    }
    func screenSize() async throws -> (width: Int, height: Int) { (1080, 2400) }
    func screenshots(width: UInt32, _ each: @escaping @Sendable (Data) async -> Void) async throws { for await _ in hold {} }
    func input(_ events: AsyncStream<EmulatorInputEvent>) async throws { for await e in events { inputsC.yield(e) } }
    func close() { holdC.finish() }
}

/// An emulator panel's gRPC session, streaming (its viewer saw `streaming` over grpc).
private func streamingEmulator(panel: UUID, link: FakeEmulator) async -> EmulatorSession? {
    let s = EmulatorSession(panel: panel, link: link, makeFallback: { _ in DeviceSession(panel: panel, serial: "emulator-5554", onEnd: { _ in }) },
                            onEnd: { _ in })
    let v = Viewer()
    _ = s.join(v)
    s.start()
    let streaming = await bounded("the emulator session's streaming over grpc") {
        for await f in v.frames { if case .deviceStatus("streaming", _, "grpc") = f { return true } }
        return false
    }
    guard streaming == true else { s.end("ended", nil); return nil }
    return s
}

/// The (x, y, pressure) of the next `n` touch events.
private func touches(_ link: FakeEmulator, _ n: Int) async -> [[Int32]] {
    await bounded("\(n) touch events on the emulator's input stream") {
        var out: [[Int32]] = []
        for await e in link.inputs {
            if let t = e.touchEvent.touches.first { out.append([t.x, t.y, t.pressure]) }
            if out.count == n { break }
        }
        return out
    } ?? []
}

@Suite struct DeviceTransportTests {
    // MARK: iOS: the agent's input

    @Test func iosTapSwipeKeyAndButtonGoThroughTheHelperWhenReady() async throws {
        let l = Launches()
        let r = try Rig(hid: l.factory); defer { Task { await r.cleanup() } }
        for (c, a) in agentInputs { _ = try await r.run(c, a) }
        #expect(r.axeInput.isEmpty, "nothing by axe: \(r.axeInput)")
        #expect(l.all.count == 1, "one agent helper, kept between inputs")
        let ev = try #require(l.all.first).events
        #expect(ev.prefix(2) == [.touch(phase: .down, x: 100, y: 200), .touch(phase: .up, x: 100, y: 200)])
        #expect(ev.contains(.touch(phase: .down, x: 10, y: 20)) && ev.contains(.touch(phase: .up, x: 10, y: 400)))
        #expect(ev.contains { if case .touch(.move, _, _) = $0 { true } else { false } }, "the swipe's moves")
        #expect(ev.suffix(4) == [.key(usage: 40, down: true), .key(usage: 40, down: false),
                                 .button(name: "home", down: true), .button(name: "home", down: false)])
    }

    @Test func iosInputGoesByAxeWhenTheHelperIsNotReadyOrNotBundled() async throws {
        for hid in [Launches { FakeHID(ready: false) }.factory, nil] {
            let r = try Rig(hid: hid); defer { Task { await r.cleanup() } }
            for (c, a) in agentInputs { _ = try await r.run(c, a) }
            let axe = r.axeInput
            #expect(axe.count == 4, "\(axe)")
            #expect(axe.first?.hasPrefix("tap -x 100 -y 200") == true)
            #expect(axe.contains { $0.hasPrefix("swipe --start-x 10") })
            #expect(axe.contains { $0.hasPrefix("key 40") })
            #expect(axe.contains { $0.hasPrefix("button home") })
            #expect(await r.svc.agentHIDCount == 0)
        }
    }

    @Test func aHelperFailingMidwayIsDroppedAndTheInputGoesByAxeOnce() async throws {
        let l = Launches { FakeHID(failAt: 1) }
        let r = try Rig(hid: l.factory); defer { Task { await r.cleanup() } }
        _ = try await r.run("device.tap", ["x": n(5), "y": n(6)])
        #expect(r.axeInput.filter { $0.hasPrefix("tap -x 5 -y 6") }.count == 1)
        #expect(l.all.first?.terminated == true)
        #expect(await r.svc.agentHIDCount == 0)
    }

    @Test func aPanelSessionWithoutAReadyHelperSendsByAxeAndLaunchesNoSecondHelper() async throws {
        let l = Launches()
        let r = try Rig(hid: l.factory); defer { Task { await r.cleanup() } }
        let s = SimSession(panel: r.ios.id, udid: udid, onEnd: { _ in })   // not started: no helper ready
        await r.svc.adoptForTest(s)
        _ = try await r.run("device.tap", ["x": n(7), "y": n(8)])
        #expect(l.all.isEmpty)
        #expect(r.axeInput.first?.hasPrefix("tap -x 7 -y 8") == true)
        s.end("ended", nil)
    }

    @Test func theAgentHelperStopsAfterItsIdleTime() async throws {
        let l = Launches()
        let r = try Rig(hid: l.factory); defer { Task { await r.cleanup() } }
        await r.svc.watchIOSForTest([r.ios])
        _ = try await r.run("device.tap", ["x": n(1), "y": n(2)])
        let first = try #require(l.all.first)
        r.clock.advance(DeviceService.agentHIDIdle - .seconds(1))
        await r.svc.pollIOS()
        #expect(!first.terminated, "used within the idle time: kept")
        r.clock.advance(.seconds(1))
        await r.svc.pollIOS()
        #expect(first.terminated)
        #expect(await r.svc.agentHIDCount == 0)
        _ = try await r.run("device.tap", ["x": n(1), "y": n(2)])
        #expect(l.all.count == 2, "the next input launches a new one")
    }

    /// Veto 1/2 (attempt 2): with no panel open the poller runs for the agent's helper alone and stops it after the idle time.
    @Test func withNoPanelOpenTheAgentHelperStopsAfterItsIdleTimeByThePoller() async throws {
        let l = Launches()
        let r = try Rig(hid: l.factory); defer { Task { await r.cleanup() } }
        await r.svc.watch(panels: [])
        #expect(await !r.svc.polling)
        _ = try await r.run("device.tap", ["x": n(1), "y": n(2)])
        let first = try #require(l.all.first)
        let lists = r.simctlLists   // the tap's own `requireBooted`
        #expect(await r.svc.polling, "the agent's helper keeps the poller")
        #expect(await bounded("the poller's first poll") { await r.ticks.nextPause() } == true)
        r.clock.advance(DeviceService.agentHIDIdle - .seconds(1)); r.ticks.tick()
        #expect(await bounded("the poll at idle - 1 s") { await r.ticks.nextPause() } == true)
        #expect(!first.terminated, "used within the idle time: kept")
        r.clock.advance(.seconds(1)); r.ticks.tick()
        #expect(await bounded("the agent's helper terminated") { await first.terminatedEvent() } == true)
        #expect(await r.svc.agentHIDCount == 0)
        #expect(await !r.svc.polling, "no panel and no helper: the poller stops")
        #expect(r.simctlLists == lists, "the poller ran no simctl list with no panel")
    }

    @Test func theAgentHelperOutlivesClosedPanelsUntilItsIdleTimeOrStop() async throws {
        let l = Launches()
        let r = try Rig(hid: l.factory); defer { Task { await r.cleanup() } }
        _ = try await r.run("device.tap", ["x": n(1), "y": n(2)])
        let first = try #require(l.all.first)
        await r.svc.watch(panels: [])
        #expect(!first.terminated, "closing panels does not stop it: only the idle time does")
        await r.svc.stop()
        #expect(first.terminated, "stop ends it")
    }

    // MARK: iOS: the simulator watcher

    @Test func withTheEmbeddedPathTheWatcherListsEvery15sWhileAnIOSPanelIsOpen() async throws {
        let r = try Rig(hid: Launches().factory); defer { Task { await r.cleanup() } }
        await r.svc.watchIOSForTest([r.ios])
        await r.svc.pollIOS()
        #expect(r.simctlLists == 1)
        for _ in 0..<7 { r.clock.advance(.seconds(2)); await r.svc.pollIOS() }   // 14 s of 2 s ticks
        #expect(r.simctlLists == 1)
        r.clock.advance(.seconds(1)); await r.svc.pollIOS()                       // 15 s
        #expect(r.simctlLists == 2)
        r.clock.advance(.seconds(15)); await r.svc.pollIOS()
        #expect(r.simctlLists == 3)
    }

    @Test func withNoIOSPanelTheWatcherRunsNoSimctl() async throws {
        for hid in [Launches().factory, nil] {
            let r = try Rig(hid: hid); defer { Task { await r.cleanup() } }
            await r.svc.watch(panels: [])
            for _ in 0..<3 { await r.svc.pollIOS(); r.clock.advance(.seconds(20)) }
            #expect(r.simctlLists == 0)
        }
    }

    @Test func withoutTheHelperTheWatcherKeepsListingEveryTick() async throws {
        let r = try Rig(hid: nil); defer { Task { await r.cleanup() } }
        await r.svc.watchIOSForTest([r.ios])
        for _ in 0..<3 { await r.svc.pollIOS(); r.clock.advance(.seconds(2)) }
        #expect(r.simctlLists == 3)
    }

    // MARK: Android

    @Test func emulatorTapAndSwipeGoOverGrpcNotAdb() async throws {
        let r = try Rig(hid: nil); defer { Task { await r.cleanup() } }
        let panel = Panel(id: UUID(), name: "e", pluginId: "device", placement: .canvas, state: ["serial": .string("emulator-5554")])
        let link = FakeEmulator()
        let s = try #require(await streamingEmulator(panel: panel.id, link: link))
        defer { s.end("ended", nil) }
        await r.svc.adoptForTest(s)
        _ = try await r.run("device.tap", ["x": n(100), "y": n(200)], panel: panel)
        #expect(await touches(link, 2) == [[100, 200, 1], [100, 200, 0]])
        _ = try await r.run("device.swipe", ["x1": n(0), "y1": n(0), "x2": n(0), "y2": n(320), "ms": n(64)], panel: panel)
        let sw = await touches(link, 6)   // 4 steps of 16 ms: 5 points pressed, then the release
        #expect(sw.count == 6 && sw.first == [0, 0, 1] && sw.last == [0, 320, 0], "\(sw)")
        #expect(!r.adb.contains { $0.contains("input tap") || $0.contains("input swipe") }, "\(r.adb)")
    }

    @Test func physicalDeviceTapStaysOnAdb() async throws {
        let r = try Rig(hid: nil); defer { Task { await r.cleanup() } }
        let panel = Panel(id: UUID(), name: "p", pluginId: "device", placement: .canvas, state: ["serial": .string("R5CT90")])
        _ = try await r.run("device.tap", ["x": n(100), "y": n(200)], panel: panel)
        #expect(r.adb.contains { $0.hasSuffix("shell input tap 100 200") }, "\(r.adb)")
    }

    @Test func anEmulatorSessionNotStreamingRefusesTheAgentTouch() {
        let s = EmulatorSession(panel: UUID(), link: FakeEmulator(), makeFallback: { _ in DeviceSession(panel: UUID(), serial: "x", onEnd: { _ in }) },
                                onEnd: { _ in })
        #expect(!s.agentTouch([(1, 2)]), "no size yet: adb or the helper")
        s.end("ended", nil)
        #expect(!s.agentTouch([(1, 2)]))
    }
}
