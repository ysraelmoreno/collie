import AppKit
import Foundation
import IOSurface
import Synchronization
import Testing
import CollieCore
import CollieProtocol
import CollieSimScreenKit
@testable import ColliePlugins

/// de-2: the iOS Simulator screen from its IOSurface (CollieSimScreen.xpc). The private side is a fake: no simulator and no
/// CoreSimulator in the loop.
@Suite struct SimScreenTests {
    private static let dev = "/Applications/Xcode.app/Contents/Developer"

    // MARK: main display

    @Test func mainDisplayIsTheLargestRenderable() {
        let ds = [SimDisplay(port: 0, width: 720, height: 480, renderable: true),          // external / CarPlay
                  SimDisplay(port: 1, width: 1170, height: 2532, renderable: true),        // the phone
                  SimDisplay(port: 2, width: 4000, height: 4000, renderable: false)]       // no IOSurface
        #expect(MainDisplay.pick(ds)?.port == 1)
        #expect(MainDisplay.pick([SimDisplay(port: 0, width: 1, height: 1, renderable: false)]) == nil)
    }

    // MARK: start check

    @Test func checkPicksSimScreenThenLegacy() {
        #expect(SimScreenCheck.run(FakeProbe(), developerDir: Self.dev) == .success(.screen))
        #expect(SimScreenCheck.run(FakeProbe(protocols: FakeProbe.legacyOnly), developerDir: Self.dev) == .success(.legacy))
    }

    @Test func checkRefusesAMissingSelectorAndRegistersNothing() throws {
        let backend = FakeBackend(), sink = Sink()
        let probe = FakeProbe(missingSelectors: ["devicesByUDID"])
        let s = SimScreenServer(probe: probe, backend: backend, sink: sink, developerDir: Self.dev)
        let e = try #require(throwing(SimScreenError.self) { () throws(SimScreenError) in try s.attach(udid: "U") })
        #expect(e.message.contains("-[SimDeviceSet devicesByUDID]"), "\(e.message)")
        #expect(backend.calls.isEmpty && !s.isAttached)
    }

    @Test func checkRefusesAMissingProtocolListingEveryName() throws {
        let backend = FakeBackend()
        let probe = FakeProbe(protocols: FakeProbe.all.filter { $0.key.p != "SimScreen" && $0.key.p != "SimDisplayRenderable" },
                              images: [SimScreenCheck.coreSimulator])
        let s = SimScreenServer(probe: probe, backend: backend, sink: Sink(), developerDir: Self.dev)
        let e = try #require(throwing(SimScreenError.self) { () throws(SimScreenError) in try s.attach(udid: "U") })
        for name in ["<SimDisplayRenderable> displaySize", "<SimScreen> unregisterScreenCallbacksWithUUID:",
                     "<SimDisplayRenderable> registerCallbackWithUUID:damageRectanglesCallback:",
                     "image \(SimScreenCheck.simulatorKit(developerDir: Self.dev))"] {
            #expect(e.message.contains(name), "\(name) in \(e.message)")
        }
        #expect(backend.calls.isEmpty)
    }

    /// The crash of de-0 came from a callback signature that did not match: a SimScreen whose register takes other than
    /// three blocks is not used (the legacy callbacks are).
    @Test func checkRefusesAnUnexpectedScreenSignature() {
        var p = FakeProbe.all
        p[("SimScreen", SimScreenCheck.screenRegister)] = "v48@0:8@16@24@?32@40"
        #expect(SimScreenCheck.run(FakeProbe(protocols: p), developerDir: Self.dev) == .success(.legacy))
        p = p.filter { $0.key.s != "registerCallbackWithUUID:damageRectanglesCallback:" }
        guard case .failure(let e) = SimScreenCheck.run(FakeProbe(protocols: p), developerDir: Self.dev) else { Issue.record("passed"); return }
        #expect(e.message.contains("expected 3 block arguments"), "\(e.message)")
    }

    // MARK: server

    @Test func serverRegistersOnTheMainDisplaySendsTheSurfaceAndUnregisters() throws {
        let backend = FakeBackend(), sink = Sink()
        let s = SimScreenServer(probe: FakeProbe(), backend: backend, sink: sink, developerDir: Self.dev)
        try s.attach(udid: "U")
        #expect(backend.calls == ["register 1 screen"])
        #expect(sink.log.withLock { $0 }.isEmpty)       // headless: no surface until a callback
        backend.fireFrame()                              // a frame without a surface still reaches the app (it counts them)
        #expect(sink.log.withLock { $0 } == ["frame"])
        backend.surface.withLock { $0 = surface(1170, 2532) }
        backend.fireFrame()                              // the surface shows up with a frame
        backend.fireFrame()
        backend.fireSurfaces()
        #expect(sink.log.withLock { $0 } == ["frame", "surface 1170x2532 @3.0", "frame", "frame", "surface 1170x2532 @3.0"])
        s.detach()
        #expect(backend.calls == ["register 1 screen", "unregister 1 screen"])
        backend.fireFrame()                              // late callback after detach: nothing
        #expect(sink.log.withLock { $0 }.count == 5)
    }

    /// Server and panel path together: the simulator draws frames but its surface never shows up, so after
    /// `maxFramesWithoutSurface` notices the panel is on the daemon's stream (attempt 1's server dropped those notices).
    @Test func framesWithoutASurfaceMoveThePanelToTheStream() throws {
        let backend = FakeBackend(), sink = PathSink()
        let s = SimScreenServer(probe: FakeProbe(), backend: backend, sink: sink, developerDir: Self.dev)
        try s.attach(udid: "U")
        for _ in 1..<SimScreenPath.maxFramesWithoutSurface { backend.fireFrame() }
        #expect(sink.path.withLock { $0 }.isEmbedded)
        backend.fireFrame()
        #expect(sink.path.withLock { $0 }.mode == .stream(reason: "no surface after \(SimScreenPath.maxFramesWithoutSurface) frames"))
        #expect(sink.moved.withLock { $0 } == 1)
    }

    // MARK: path

    @Test func pathFallsBackWithoutSurfaceOrOnFailure() {
        var p = SimScreenPath(serviceAvailable: true)
        #expect(p.isEmbedded && !p.wantsDaemonVideo && p.transport == "iosurface")
        var moved = (1..<SimScreenPath.maxFramesWithoutSurface).map { _ in p.on(.frame) }
        #expect(!moved.contains(true))
        let last = p.on(.frame)
        #expect(last && p.wantsDaemonVideo && p.transport == "axe")

        var q = SimScreenPath(serviceAvailable: true)
        moved = [q.on(.surface)] + (0..<100).map { _ in q.on(.frame) }
        #expect(!moved.contains(true))
        #expect(q.isEmbedded)
        let failed = q.on(.failed("CollieSimScreen.xpc stopped"))
        #expect(failed && q.mode == .stream(reason: "CollieSimScreen.xpc stopped"))
        let again = q.on(.surface)
        #expect(!again && !q.isEmbedded)   // once on the stream, for the panel's life

        #expect(SimScreenPath(serviceAvailable: false).mode == .stream(reason: SimScreenPath.missing))
    }

    @Test func geometryUsesTheRealScale() {
        #expect(SimScreenGeometry.points(pixels: CGSize(width: 1170, height: 2532), scale: 3, meta: .zero) == CGSize(width: 390, height: 844))
        #expect(SimScreenGeometry.points(pixels: CGSize(width: 750, height: 1334), scale: 2, meta: .zero) == CGSize(width: 375, height: 667))
        // unknown scale: the daemon's points
        #expect(SimScreenGeometry.points(pixels: CGSize(width: 750, height: 1334), scale: 0, meta: CGSize(width: 375, height: 667))
                == CGSize(width: 375, height: 667))
    }

    // MARK: bundle

    /// scripts/bundle-app.sh builds the service, copies it to Contents/XPCServices/CollieSimScreen.xpc with the plist whose
    /// identifier the app connects to, and signs it like the other binaries, before the app's own signature.
    @Test func bundleScriptBuildsCopiesAndSignsTheService() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sh = try String(contentsOf: root.appendingPathComponent("scripts/bundle-app.sh"), encoding: .utf8)
        #expect(sh.contains("for p in CollieApp collied collie collie-ctty collie-simhid CollieSimScreen CollieEmuScreen; do"))
        let copy = #"cp "$BIN/CollieSimScreen" "$XPC/Contents/MacOS/CollieSimScreen""#
        let sign = #"codesign --force -s "$SIGN" --options runtime ${TS[@]+"${TS[@]}"} "$XPC""#
        let app = #"codesign --force --deep -s "$SIGN" --options runtime ${TS[@]+"${TS[@]}"} "$APP""#
        #expect(sh.contains(#"XPC="$APP/Contents/XPCServices/\#(SimScreenXPC.bundleName)""#))
        #expect(sh.contains(#"cp Resources/CollieSimScreen-Info.plist "$XPC/Contents/Info.plist""#))
        let at = { (t: String) in sh.range(of: t)?.lowerBound }
        let (c, si, a) = (try #require(at(copy)), try #require(at(sign)), try #require(at(app)))
        #expect(c < si && si < a)
        let plist = try #require(NSDictionary(contentsOf: root.appendingPathComponent("Resources/CollieSimScreen-Info.plist")))
        #expect(plist["CFBundleIdentifier"] as? String == SimScreenXPC.serviceName)
        #expect(plist["CFBundlePackageType"] as? String == "XPC!" && plist["CFBundleExecutable"] as? String == "CollieSimScreen")
    }

    // MARK: panel

    /// Service there: `ui.device` without video (no axe stream-video), the surface on the image layer at the device's
    /// points (scale 2: 375×667), the footer says iosurface, and a tap maps on those points.
    @MainActor @Test func panelUsesTheSurfaceAndDoesNotAskForTheStream() async throws {
        let rig = PanelRig(), fake = FakeEmbedded()
        let v = DevicePanel(panel: rig.panel, host: rig.host, embedded: fake)
        defer { v.close() }
        v.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667 + DevicePanel.footerHeight)
        v.connect()
        #expect(await rig.opens.next() == false)
        #expect(fake.started == ["000BA2AE"])
        let s = surface(750, 1334)
        fake.send(.surface(s, scale: 2))
        #expect(v.screenPath.isEmbedded && v.screenPath.hasSurface)
        #expect(v.view.layer?.sublayers?.contains { ($0.contents as AnyObject?) === s } == true)
        let g = v.geometry.screen.size   // aspect of 375×667 points (scale 2), not of 1170×2532/3
        #expect(g.width > 0 && abs(g.width / g.height - 375.0 / 667) < 0.01, "\(g)")
        fake.send(.frame)
        #expect(v.screenPath.isEmbedded && fake.stopped == 0)
    }

    /// The service fails (or goes away): it stops and `ui.device` reopens asking for video.
    @MainActor @Test func panelFallsBackToTheStreamWhenTheServiceFails() async throws {
        let rig = PanelRig(), fake = FakeEmbedded()
        let v = DevicePanel(panel: rig.panel, host: rig.host, embedded: fake)
        defer { v.close() }
        v.connect()
        #expect(await rig.opens.next() == false)
        fake.send(.failed("CollieSimScreen: private API missing: <SimScreen> x"))
        #expect(v.screenPath.wantsDaemonVideo && fake.stopped == 1)
        #expect(await rig.opens.next() == true)
        v.close()
        #expect(fake.started.count == 1)   // never restarted on the stream path
    }

    /// The attach hangs (or nothing ever comes): at the deadline the service stops and `ui.device` reopens asking for video.
    @MainActor @Test func panelFallsBackWhenNoSurfaceArrivesByTheDeadline() async throws {
        let rig = PanelRig(), fake = FakeEmbedded(), timers = Timers()
        let v = DevicePanel(panel: rig.panel, host: rig.host, embedded: fake, after: timers.after)
        defer { v.close() }
        v.connect()
        #expect(await rig.opens.next() == false)
        #expect(timers.pending.map(\.0) == [DevicePanel.surfaceDeadline])
        timers.fire()
        #expect(v.screenPath.mode == .stream(reason: "no surface in \(DevicePanel.surfaceDeadline)") && fake.stopped == 1)
        #expect(await rig.opens.next() == true)
        #expect(timers.pending.isEmpty)   // the stream path sets no deadline
    }

    /// A surface before the deadline keeps the screen embedded; a deadline of an earlier connect does nothing.
    @MainActor @Test func panelDeadlineIsCancelledByASurfaceOrALaterConnect() async throws {
        let rig = PanelRig(), fake = FakeEmbedded(), timers = Timers()
        let v = DevicePanel(panel: rig.panel, host: rig.host, embedded: fake, after: timers.after)
        defer { v.close() }
        v.connect()
        #expect(await rig.opens.next() == false)
        fake.send(.surface(surface(750, 1334), scale: 2))
        timers.fire()
        #expect(v.screenPath.isEmbedded && fake.stopped == 0)

        v.reconnect()                       // a new connect: its own deadline; the surface of the earlier one does not count
        #expect(await rig.opens.next() == false)
        let stale = timers.pending
        #expect(stale.count == 1)
        v.reconnect()
        #expect(await rig.opens.next() == false)
        stale[0].1()                        // the second connect's deadline, after a third connect: ignored
        #expect(v.screenPath.isEmbedded)
        timers.fire()                       // the third's own: no surface for it, so the stream
        #expect(v.screenPath.wantsDaemonVideo)
    }

    @MainActor @Test func panelWithoutTheServiceAsksForTheStream() async throws {
        let rig = PanelRig()
        let v = DevicePanel(panel: rig.panel, host: rig.host, embedded: nil)
        defer { v.close() }
        v.connect()
        #expect(await rig.opens.next() == true)
        #expect(v.screenPath.mode == .stream(reason: SimScreenPath.missing))
    }
}

// MARK: fakes

private func surface(_ w: Int, _ h: Int) -> IOSurface {
    IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .pixelFormat: 0x42475241])!   // 'BGRA'
}

private func throwing<E: Error>(_ t: E.Type, _ body: () throws(E) -> Void) -> E? {
    do throws(E) { try body(); return nil } catch { return error }
}

private struct ProtoKey: Hashable { let p: String, s: String }
private extension Dictionary where Key == ProtoKey {
    subscript(_ k: (String, String)) -> Value? { get { self[ProtoKey(p: k.0, s: k.1)] } set { self[ProtoKey(p: k.0, s: k.1)] = newValue } }
}

private struct FakeProbe: SimScreenProbe {
    static let all: [ProtoKey: String] = [
        ProtoKey(p: "SimDisplayIOSurfaceRenderable", s: "framebufferSurface"): "@16@0:8",
        ProtoKey(p: "SimDisplayRenderable", s: "displaySize"): "{CGSize=dd}16@0:8",
        ProtoKey(p: "SimScreen", s: SimScreenCheck.screenRegister): "v56@0:8@16@24@?32@?40@?48",
        ProtoKey(p: "SimScreen", s: "unregisterScreenCallbacksWithUUID:"): "v24@0:8@16",
        ProtoKey(p: "SimDisplayIOSurfaceRenderable", s: "registerCallbackWithUUID:ioSurfacesChangeCallback:"): "v32@0:8@16@?24",
        ProtoKey(p: "SimDisplayRenderable", s: "registerCallbackWithUUID:damageRectanglesCallback:"): "v32@0:8@16@?24",
    ]
    static var legacyOnly: [ProtoKey: String] { all.filter { $0.key.p != "SimScreen" } }
    var protocols = Self.all
    var missingSelectors: Set<String> = []
    var images: Set<String> = [SimScreenCheck.coreSimulator, SimScreenCheck.simulatorKit(developerDir: "/Applications/Xcode.app/Contents/Developer")]
    func loads(_ path: String) -> Bool { images.contains(path) }
    func hasClass(_ name: String) -> Bool { true }
    func responds(_ className: String, _ selector: String, classMethod: Bool) -> Bool { !missingSelectors.contains(selector) }
    func protocolMethod(_ proto: String, _ selector: String) -> String? { protocols[(proto, selector)] }
}

private final class FakeBackend: SimScreenBackend {
    let state = Mutex<(calls: [String], frame: (@Sendable () -> Void)?, surfaces: (@Sendable () -> Void)?)>(([], nil, nil))
    let surface = Mutex<IOSurface?>(nil)
    var calls: [String] { state.withLock { $0.calls } }
    func displays(udid: String) throws(SimScreenError) -> [SimDisplay] {
        [SimDisplay(port: 0, width: 720, height: 480, renderable: true), SimDisplay(port: 1, width: 1170, height: 2532, renderable: true)]
    }
    func scale(udid: String) -> Double { 3 }
    func register(_ d: SimDisplay, api: SimScreenCheck.API, id: UUID, frame: @escaping @Sendable () -> Void, surfaces: @escaping @Sendable () -> Void) {
        state.withLock { $0.calls.append("register \(d.port) \(api)"); $0.frame = frame; $0.surfaces = surfaces }
    }
    func unregister(_ d: SimDisplay, api: SimScreenCheck.API, id: UUID) { state.withLock { $0.calls.append("unregister \(d.port) \(api)") } }
    func surface(_ d: SimDisplay) -> IOSurface? { surface.withLock { $0 } }
    func fireFrame() { state.withLock { $0.frame }?() }
    func fireSurfaces() { state.withLock { $0.surfaces }?() }
}

private final class Sink: SimScreenSink {
    let log = Mutex<[String]>([])
    func surface(_ s: IOSurface, scale: Double) { log.withLock { $0.append("surface \(s.width)x\(s.height) @\(scale)") } }
    func frame() { log.withLock { $0.append("frame") } }
}

/// A sink that feeds the panel's path, as the XPC client does.
private final class PathSink: SimScreenSink {
    let path = Mutex(SimScreenPath(serviceAvailable: true))
    let moved = Mutex(0)
    func surface(_ s: IOSurface, scale: Double) { _ = path.withLock { $0.on(.surface) } }
    func frame() { if path.withLock({ $0.on(.frame) }) { moved.withLock { $0 += 1 } } }
}

/// The panel's deadline scheduler, fired by hand (no real time in the test).
@MainActor private final class Timers {
    var pending: [(Duration, @MainActor () -> Void)] = []
    var after: @MainActor (Duration, @escaping @MainActor () -> Void) -> Void {
        { [unowned self] d, body in pending.append((d, body)) }
    }
    /// Runs and removes every pending deadline.
    func fire() { let p = pending; pending = []; p.forEach { $0.1() } }
}

@MainActor private final class FakeEmbedded: EmbeddedScreen {
    var started: [String] = [], stopped = 0
    private var on: (@MainActor @Sendable (SimScreenEvent) -> Void)?
    func start(udid: String, _ on: @escaping @MainActor @Sendable (SimScreenEvent) -> Void) { started.append(String(udid.prefix(8))); self.on = on }
    func stop() { stopped += 1; on = nil }
    func send(_ e: SimScreenEvent) { on?(e) }
}

/// An iOS panel whose `openStream` records each `ui.device` open's video wish (true unless `video: false`) and refuses it.
private struct PanelRig {
    let panel = Panel(id: UUID(), name: "iphone", pluginId: "device", placement: .canvas,
                      state: ["platform": .string("ios"), "serial": .string("000BA2AE-04FB-42B0-A7CE-1CC4FCC3C163")])
    let opens: Opens
    let host: PanelHostContext
    init() {
        let (stream, cont) = AsyncStream<Bool>.makeStream()
        opens = Opens(stream: stream)
        host = PanelHostContext(panel: panel, root: URL(fileURLWithPath: NSTemporaryDirectory()), workspaceId: nil,
                                call: { _, _ throws(ProtocolError) in .null }, emit: { _, _ in },
                                openStream: { c, a throws(ProtocolError) in
                                    if c == "ui.device" { cont.yield(a["video"] != .bool(false)) }
                                    throw ProtocolError(code: .unavailable, message: "test")
                                })
    }
    final class Opens: @unchecked Sendable {
        private var it: AsyncStream<Bool>.Iterator
        init(stream: AsyncStream<Bool>) { it = stream.makeAsyncIterator() }
        func next() async -> Bool? { await it.next() }
    }
}
