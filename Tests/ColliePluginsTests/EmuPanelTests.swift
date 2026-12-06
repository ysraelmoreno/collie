import AppKit
import Foundation
import IOSurface
import Testing
import CollieCore
import CollieDevice
import CollieEmuScreenXPC
import CollieProtocol
@testable import ColliePlugins

/// de-6b: the Android emulator panel on CollieEmuScreen.xpc (IOSurface), and the chain back to the daemon's gRPC (then
/// scrcpy). The service is a fake; the deadline and the resize settle run on a scheduler fired by hand (no real time).
@MainActor @Suite struct EmuPanelTests {
    /// Service there and it delivers: no `ui.device`, the surfaces on the image layer frame by frame (acked), the footer
    /// says embutido.
    @Test func panelUsesTheServiceSurfaceAndNeverOpensTheDaemon() async throws {
        let rig = EmuRig(), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        v.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800 + DevicePanel.footerHeight)
        v.connect()
        #expect(fake.started.map(\.serial) == ["emulator-5554"])
        let (a, b) = (surface(540, 1200), surface(540, 1200))
        fake.send(.attached(width: 1080, height: 2400))
        fake.send(.surfaces(a, b))
        fake.send(.frame(0))
        #expect(rig.layer(v, holds: a))
        fake.send(.frame(1))
        #expect(rig.layer(v, holds: b))
        fake.send(.frame(1))                     // same surface rewritten: still shown (redrawn in place)
        #expect(rig.layer(v, holds: b) && fake.consumed == [0, 1, 1])
        #expect(v.emuPath.isEmbedded && fake.stopped == 0)
        for _ in 0..<20 { await Task.yield() }
        #expect(rig.opened == 0, "ui.device must not open while embedded (no EmulatorSession/DeviceSession)")
    }

    @Test func noServiceInTheBundleOpensTheDaemon() async throws {
        let rig = EmuRig()
        let v = rig.panel(nil)
        defer { v.close() }
        v.connect()
        #expect(await rig.opens.next() == true)
        #expect(v.emuPath.reason == EmuScreenPath.missing)
        #expect(v.footerPath.detail.contains(EmuScreenPath.missing))
    }

    /// A physical device has no emulator gRPC: the service is never tried, nothing to explain in the footer.
    @Test func physicalDeviceNeverStartsTheService() async throws {
        let rig = EmuRig(serial: "R58M12345"), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        v.connect()
        #expect(await rig.opens.next() == true)
        #expect(fake.started.isEmpty && v.footerPath.label == .scrcpy && v.footerPath.detail == "scrcpy")
    }

    /// The attach answers with a reason (no grpc.token: an emulator started from the command line): the service stops,
    /// `ui.device` opens as today, and the reason is in the footer.
    @Test func attachWithAReasonFallsBackAndShowsIt() async throws {
        let rig = EmuRig(), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        v.connect()
        fake.send(.failed("no grpc.token for emulator-5554"))
        #expect(fake.stopped == 1 && v.emuPath.reason == "no grpc.token for emulator-5554")
        #expect(await rig.opens.next() == true)
        #expect(v.footerPath.label == .scrcpy && v.footerPath.detail.contains("no grpc.token for emulator-5554"))
        v.close()
        #expect(fake.started.count == 1)   // never restarted on the daemon's path
    }

    @Test func noSurfaceByTheDeadlineFallsBack() async throws {
        let rig = EmuRig(), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        v.connect()
        fake.send(.attached(width: 1080, height: 2400))
        #expect(rig.timers.pending.map(\.0) == [DevicePanel.surfaceDeadline])
        rig.timers.fire(DevicePanel.surfaceDeadline)
        #expect(v.emuPath.reason == "no surface in \(DevicePanel.surfaceDeadline)" && fake.stopped == 1)
        #expect(await rig.opens.next() == true)
    }

    /// A shown frame cancels the deadline; a deadline of an earlier connection does nothing.
    @Test func deadlineIsCancelledByAFrameOrALaterConnect() async throws {
        let rig = EmuRig(), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        v.connect()
        fake.send(.surfaces(surface(8, 8), surface(8, 8)))
        fake.send(.frame(0))
        rig.timers.fire(DevicePanel.surfaceDeadline)
        #expect(v.emuPath.isEmbedded && fake.stopped == 0)
        v.reconnect()
        let stale = rig.timers.pending
        v.reconnect()
        stale.forEach { $0.1() }              // the second connection's deadline, after a third: ignored
        #expect(v.emuPath.isEmbedded && fake.started.count == 3)
    }

    @Test func thirtyNoticesWithoutASurfaceFallBack() async throws {
        let rig = EmuRig(), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        v.connect()
        for _ in 1..<EmuScreenPath.maxFramesWithoutSurface { fake.send(.frame(EmuScreenXPC.noSurface)) }
        #expect(v.emuPath.isEmbedded)
        fake.send(.frame(EmuScreenXPC.noSurface))
        #expect(v.emuPath.reason == "no surface after \(EmuScreenPath.maxFramesWithoutSurface) frames" && fake.stopped == 1)
        #expect(await rig.opens.next() == true)
    }

    /// The service died (interrupted), went away (invalidated) or its stream ended: the daemon, for the panel's life.
    @Test func serviceGoneFallsBack() async throws {
        for reason in ["CollieEmuScreen.xpc stopped", "CollieEmuScreen.xpc unavailable"] {
            let rig = EmuRig(), fake = FakeEmu()
            let v = rig.panel(fake)
            v.connect()
            fake.send(.surfaces(surface(8, 8), surface(8, 8)))
            fake.send(.frame(0))
            fake.send(.failed(reason))
            #expect(v.emuPath.reason == reason && fake.stopped == 1)
            #expect(await rig.opens.next() == true)
            fake.send(.frame(0))                // late notice of the dead attach: nothing
            #expect(fake.consumed == [0])
            v.close()
        }
    }

    /// The scrcpy touch goes to the service (not the daemon), in the device's pixels from the attach.
    @Test func touchGoesToTheServiceInDevicePixels() async throws {
        let rig = EmuRig(), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        v.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800 + DevicePanel.footerHeight)
        v.connect()
        fake.send(.attached(width: 1080, height: 2400))
        let r = videoRect(screen: v.geometry.screen, video: CGSize(width: 1080, height: 2400))
        let p = CGPoint(x: r.minX + 540.5 / 1080 * r.width, y: r.minY + 1200.5 / 2400 * r.height)   // device pixel (540, 1200)
        v.mouse(.down, at: p); v.mouse(.up, at: p)
        #expect(fake.inputs == [Scrcpy.touch(.down, x: 540, y: 1200, width: 1080, height: 2400),
                                Scrcpy.touch(.up, x: 540, y: 1200, width: 1080, height: 2400)])
        #expect(rig.opened == 0)
    }

    /// A tap at the device's last pixel stays inside its 1080×2400 space (not the surface's size).
    @Test func touchGeometryIsTheDeviceSizeNotTheSurfaces() async throws {
        let rig = EmuRig(), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        v.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800 + DevicePanel.footerHeight)
        v.connect()
        fake.send(.attached(width: 1080, height: 2400))
        fake.send(.surfaces(surface(360, 800), surface(360, 800)))   // frames at the panel's width, smaller than the device
        fake.send(.frame(0))
        let r = videoRect(screen: v.geometry.screen, video: CGSize(width: 1080, height: 2400))
        v.mouse(.down, at: CGPoint(x: r.maxX - 0.01, y: r.maxY - 0.01))
        #expect(fake.inputs == [Scrcpy.touch(.down, x: 1079, y: 2399, width: 1080, height: 2400)])
    }

    /// The attach asks for the stage's width in pixels; a resize reattaches once, after the width settles.
    @Test func settledWidthChangeReattachesOnce() async throws {
        let rig = EmuRig(), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        v.view.frame = CGRect(x: 0, y: 0, width: 300, height: 800 + DevicePanel.footerHeight)
        v.connect()
        #expect(fake.started.map(\.width) == [600])     // 300 points × 2 (no window: the default backing scale)
        v.view.layout()
        #expect(rig.timers.pending(DevicePanel.resizeSettle) == 0)   // same width: nothing
        for w in [320.0, 360, 400] {                    // a drag: several layouts
            v.view.frame.size.width = w
            v.view.layout()
        }
        #expect(fake.started.count == 1)
        rig.timers.fire(DevicePanel.resizeSettle)
        #expect(fake.started.map(\.width) == [600, 800] && fake.stopped == 1)
        #expect(v.emuPath.isEmbedded)
    }

    /// The width never asks past the device's pixels once known.
    @Test func widthIsCappedAtTheDevice() async throws {
        let rig = EmuRig(), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        v.view.frame = CGRect(x: 0, y: 0, width: 800, height: 800 + DevicePanel.footerHeight)
        v.connect()
        fake.send(.attached(width: 1080, height: 2400))
        #expect(v.emuWidthPx == 1080)
    }

    @Test func footerLabelForEachPath() async throws {
        let rig = EmuRig(), fake = FakeEmu()
        let v = rig.panel(fake)
        defer { v.close() }
        #expect(v.footerPath.label == .embedded && ["embutido", "embedded"].contains(v.footerPath.label.text))
        #expect(v.footerPath.label.direct)
        v.connect()
        fake.send(.failed("CollieEmuScreen.xpc stopped"))
        #expect(v.footerPath.label == .scrcpy)    // until the daemon's status says grpc
        #expect(DevicePath.of(ios: false, transport: "grpc", input: nil).text == "gRPC")
        #expect(DevicePath.of(ios: false, transport: "iosurface", input: nil) == .embedded)
        #expect(DevicePath.of(ios: true, transport: "iosurface", input: nil) == .axe)   // iOS still needs the hid touch too
    }

    @Test func pathCountsOnlyNoticesInARow() {
        var p = EmuScreenPath(unavailable: nil)
        var moved = (1..<EmuScreenPath.maxFramesWithoutSurface).map { _ in p.bareFrame() }
        p.shown()
        moved += (1..<EmuScreenPath.maxFramesWithoutSurface).map { _ in p.bareFrame() }
        #expect(!moved.contains(true))
        let last = p.bareFrame()
        #expect(last && !p.isEmbedded)
        p.fail("later")
        #expect(p.reason == "no surface after \(EmuScreenPath.maxFramesWithoutSurface) frames")
        #expect(EmuScreenPath.isEmulator("emulator-5554") && !EmuScreenPath.isEmulator("emulator-x") && !EmuScreenPath.isEmulator("R58M"))
    }

    // MARK: bundle

    /// scripts/bundle-app.sh builds CollieEmuScreen, copies it to Contents/XPCServices/CollieEmuScreen.xpc with the plist
    /// the app connects to, and signs it like the other binaries, before the app's own signature.
    @Test func bundleScriptBuildsCopiesAndSignsTheService() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sh = try String(contentsOf: root.appendingPathComponent("scripts/bundle-app.sh"), encoding: .utf8)
        #expect(sh.contains("collie-simhid CollieSimScreen CollieEmuScreen; do swift build -c release --product \"$p\""))
        let dir = #"XPC="$APP/Contents/XPCServices/\#(EmuScreenXPC.bundleName)""#
        let copy = #"cp "$BIN/CollieEmuScreen" "$XPC/Contents/MacOS/CollieEmuScreen""#
        let plistLine = #"cp Resources/CollieEmuScreen-Info.plist "$XPC/Contents/Info.plist""#
        let sign = #"codesign --force -s "$SIGN" --options runtime ${TS[@]+"${TS[@]}"} "$XPC""#
        let app = #"codesign --force --deep -s "$SIGN" --options runtime ${TS[@]+"${TS[@]}"} "$APP""#
        let d = try #require(sh.range(of: dir)), c = try #require(sh.range(of: copy)), pl = try #require(sh.range(of: plistLine))
        let si = try #require(sh.range(of: sign, range: pl.upperBound..<sh.endIndex)), a = try #require(sh.range(of: app))
        #expect(d.lowerBound < c.lowerBound && c.lowerBound < pl.lowerBound && si.lowerBound < a.lowerBound)
        let plist = try #require(NSDictionary(contentsOf: root.appendingPathComponent("Resources/CollieEmuScreen-Info.plist")))
        #expect(plist["CFBundleIdentifier"] as? String == EmuScreenXPC.serviceName)
        #expect(plist["CFBundlePackageType"] as? String == "XPC!" && plist["CFBundleExecutable"] as? String == "CollieEmuScreen")
    }
}

// MARK: fakes

private func surface(_ w: Int, _ h: Int) -> IOSurface {
    IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .pixelFormat: 0x42475241])!   // 'BGRA'
}

@MainActor private final class FakeEmu: EmbeddedEmuScreen {
    var started: [(serial: String, width: Int)] = [], stopped = 0
    var inputs: [Data] = [], consumed: [Int] = []
    private var on: (@MainActor @Sendable (EmuScreenEvent) -> Void)?
    func start(serial: String, widthPx: Int, _ on: @escaping @MainActor @Sendable (EmuScreenEvent) -> Void) {
        started.append((serial, widthPx)); self.on = on
    }
    func input(_ messages: Data) { inputs.append(messages) }
    func consumed(_ index: Int) { consumed.append(index) }
    func stop() { stopped += 1 }   // keeps `on`: a late notice from the old attach must be ignored by the panel
    func send(_ e: EmuScreenEvent) { on?(e) }
}

/// The panel's scheduler, fired by hand.
@MainActor private final class Timers {
    var pending: [(Duration, @MainActor () -> Void)] = []
    var after: @MainActor (Duration, @escaping @MainActor () -> Void) -> Void { { [unowned self] d, body in pending.append((d, body)) } }
    func pending(_ d: Duration) -> Int { pending.filter { $0.0 == d }.count }
    /// Runs and removes the pending callbacks of duration `d`.
    func fire(_ d: Duration) {
        let due = pending.filter { $0.0 == d }
        pending.removeAll { $0.0 == d }
        due.forEach { $0.1() }
    }
}

/// An Android panel whose `openStream` counts and records each `ui.device` open (and refuses it).
@MainActor private final class EmuRig {
    let model: Panel
    let timers = Timers()
    let opens: Opens
    private let count = Counter()
    let host: PanelHostContext
    var opened: Int { count.n }

    init(serial: String = "emulator-5554") {
        model = Panel(id: UUID(), name: "pixel", pluginId: "device", placement: .canvas,
                      state: ["platform": .string("android"), "serial": .string(serial)])
        let (stream, cont) = AsyncStream<Bool>.makeStream()
        opens = Opens(stream: stream)
        let count = count
        host = PanelHostContext(panel: model, root: URL(fileURLWithPath: NSTemporaryDirectory()), workspaceId: nil,
                                call: { _, _ throws(ProtocolError) in .null }, emit: { _, _ in },
                                openStream: { c, a throws(ProtocolError) in
                                    if c == "ui.device" { count.bump(); cont.yield(a["video"] != .bool(false)) }
                                    throw ProtocolError(code: .unavailable, message: "test")
                                })
    }

    func panel(_ emu: EmbeddedEmuScreen?) -> DevicePanel {
        DevicePanel(panel: model, host: host, embedded: nil, emu: emu, after: timers.after)
    }

    func layer(_ v: DevicePanel, holds s: IOSurface) -> Bool {
        func all(_ l: CALayer) -> [CALayer] { [l] + (l.sublayers ?? []).flatMap(all) }
        return v.view.layer.map(all)?.contains { ($0.contents as AnyObject?) === s } == true
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var v = 0
        var n: Int { lock.withLock { v } }
        func bump() { lock.withLock { v += 1 } }
    }
    final class Opens: @unchecked Sendable {
        private var it: AsyncStream<Bool>.Iterator
        init(stream: AsyncStream<Bool>) { it = stream.makeAsyncIterator() }
        func next() async -> Bool? { await it.next() }
    }
}
