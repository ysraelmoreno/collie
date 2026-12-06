import AppKit
import AVFoundation
import CoreMedia
import ImageIO
@preconcurrency import IOSurface
import CollieCore
import CollieDevice
import CollieEmuScreenXPC
import CollieProtocol
import CollieTheme
import SwiftUI

/// H.264 (scrcpy, Annex B) → what `AVSampleBufferDisplayLayer` takes.
struct VideoFormat {
    static func description(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var f: CMFormatDescription?
        let st = sps.withUnsafeBytes { s in
            pps.withUnsafeBytes { p in
                guard let s = s.bindMemory(to: UInt8.self).baseAddress, let p = p.bindMemory(to: UInt8.self).baseAddress else { return OSStatus(-1) }
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: [s, p],
                                                                           parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4,
                                                                           formatDescriptionOut: &f)
            }
        }
        return st == noErr ? f : nil
    }

    /// One AVCC access unit, shown as soon as it decodes (live view: no clock).
    static func sampleBuffer(avcc: Data, format: CMVideoFormatDescription, pts: UInt64) -> CMSampleBuffer? {
        guard !avcc.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: avcc.count, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: avcc.count,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              avcc.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                                                   dataLength: avcc.count) }) == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: Int64(clamping: pts), timescale: 1_000_000),
                                        decodeTimeStamp: .invalid)
        var size = avcc.count
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb) == noErr,
              let sb else { return nil }
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(a) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(a, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }
}

/// Where a `video`-sized picture lands in `screen` (the frame's screen, `DeviceBezel.layout`; aspect fit, centered).
func videoRect(screen: CGRect, video: CGSize) -> CGRect {
    guard video.width > 0, video.height > 0, screen.width > 0, screen.height > 0 else { return .zero }
    return AVMakeRect(aspectRatio: video, insideRect: screen)
}

/// A view point (top-left origin) in video pixels; nil outside the picture (on the frame or the stage).
func devicePoint(_ p: CGPoint, screen: CGRect, video: CGSize) -> (x: Int32, y: Int32)? {
    let r = videoRect(screen: screen, video: video)
    guard r.width > 0, r.contains(p) else { return nil }
    return (Int32((p.x - r.minX) / r.width * video.width), Int32((p.y - r.minY) / r.height * video.height))
}

/// iOS live touch (de-1b): down, moves and up as they come, a move at most every `SimHID.moveInterval` (the held one goes
/// out with the next event, so it is never lost before the up). Clock injected.
struct SimLiveTouch {
    private var c = SimHIDCoalescer()
    mutating func event(_ phase: SimHIDEvent.Phase, _ p: CGPoint, at now: Double) -> [SimInput] {
        let r = c.offer(.touch(phase: phase, x: p.x, y: p.y), at: now)
        return [r.flushed, r.send].compactMap { e -> SimInput? in
            guard case .touch(let ph, let x, let y)? = e else { return nil }
            return .touch(phase: ph, x: x, y: y)
        }
    }
}

/// Scroll deltas (points; the panel scales wheel lines ×10) summed until the scroll pauses, then one swipe from the
/// center the way the content moved, at most 40% of the screen.
struct ScrollAccumulator {
    private var dx = 0.0, dy = 0.0
    mutating func add(dx: Double, dy: Double) { self.dx += dx; self.dy += dy }
    mutating func flush(at center: CGPoint, screen: CGSize) -> SimInput? {
        defer { dx = 0; dy = 0 }
        guard dx != 0 || dy != 0 else { return nil }
        let mx = screen.width * 0.4, my = screen.height * 0.4
        return .swipe(x1: center.x, y1: center.y, x2: center.x + min(max(dx, -mx), mx), y2: center.y + min(max(dy, -my), my), seconds: 0.3)
    }
}

/// Latest decoded JPEG: the reader thread fills it, main takes it. One main hop per burst, never one per frame.
private final class FrameSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var image: CGImage?
    /// true = it was empty (the caller schedules a `take`).
    func put(_ i: CGImage) -> Bool { lock.withLock { defer { image = i }; return image == nil } }
    func take() -> CGImage? { lock.withLock { defer { image = nil }; return image } }
}

/// The Device plug-in's view: the phone's screen from `ui.device` (H.264 → `AVSampleBufferDisplayLayer`) and input back
/// as scrcpy control messages. iOS Simulator panels (`state["platform"] == "ios"`) send `SimInput` JSON (points) instead,
/// and show the simulator's IOSurface from CollieSimScreen.xpc (de-2; `ui.device` then runs with `video: false`), or the
/// daemon's JPEGs (`axe stream-video`) when that service is missing or fails (`SimScreenPath`). Android emulator panels
/// (`emulator-<port>`) show the IOSurfaces of CollieEmuScreen.xpc and send their scrcpy messages to it (de-6b; no
/// `ui.device` at all), or `ui.device` (the daemon's gRPC, else scrcpy) when it is missing or fails (`EmuScreenPath`). Agent commands (`device.*`) run in the daemon, not here. The stream is open while the view
/// is in a window (culled or closed: the daemon ends the session 5 s after its last viewer).
@MainActor public final class DevicePanel: PluginPanelView {
    let panel: Panel
    let host: PanelHostContext
    let ios: Bool
    /// From the daemon (`state["frame"]`); missing or unknown → `bare`.
    let frameKind: DeviceFrame.Kind
    private let screen: Screen
    private var stream: StreamClient?
    private var gen = 0            // bumped per connect/disconnect: a stale reader or open never touches state
    private var closed = false
    private var retried = false    // one silent reconnect when the session ended as we joined
    private var format: CMVideoFormatDescription?
    private var videoSize = CGSize.zero { didSet { if videoSize != oldValue { screen.needsLayout = true } } }
    private var needKey = false
    private var touching = false
    private let sendQueue = DispatchQueue(label: "collie.device.send")
    private var live = SimLiveTouch()   // iOS: the touch being sent
    private var scrolled = ScrollAccumulator()
    private var scrollTick = 0
    private let embedded: EmbeddedScreen?
    private(set) var screenPath: SimScreenPath
    private var embeddedOn = false
    private var surfacePixels = CGSize.zero, surfaceScale = 0.0
    private var metaPoints = CGSize.zero
    /// The connect generation whose embedded start delivered a surface (the deadline below checks it).
    private var surfaceGen = -1
    /// Runs `body` after the embedded start's deadline (tests: fired by hand).
    private let after: @MainActor (Duration, @escaping @MainActor () -> Void) -> Void
    /// No surface this long after the embedded start (attach hung in CoreSimulator, or nothing ever came) = the stream.
    static let surfaceDeadline = Duration.seconds(5)
    /// Android emulator (de-6b): the screen service, its path, and the attach's state.
    private let emu: EmbeddedEmuScreen?
    private(set) var emuPath: EmuScreenPath
    private var emuOn = false
    private var emuSurfaces: [IOSurface] = []
    private var emuDevice = CGSize.zero   // the device in pixels, from the attach (the touches' space)
    private var emuWidth = 0              // widthPx of the running attach
    private var resizeTick = 0
    /// The panel's width stays this long before the attach reopens at the new width (one reattach per settled change).
    static let resizeSettle = Duration.milliseconds(300)

    public var view: NSView { screen }
    /// The footer's path label and detail, as shown.
    var footerPath: (label: DevicePath, detail: String) { screen.path }
    /// The footer under the stage (icon row 32 + padding, then the state/transport line, with room): fixed, so the
    /// stage and the touch mapping never depend on font metrics.
    static let footerHeight: CGFloat = 72

    public convenience required init(panel: Panel, host: PanelHostContext) {
        let ios = panel.state["platform"] == .string("ios")
        self.init(panel: panel, host: host, embedded: ios ? XPCSimScreen.make() : nil, emu: ios ? nil : XPCEmuScreen.make())
    }

    /// `embedded`: the iOS screen service; `emu`: the Android emulator's (nil = the daemon's stream from the start).
    init(panel: Panel, host: PanelHostContext, embedded: EmbeddedScreen?, emu: EmbeddedEmuScreen? = nil,
         after: @escaping @MainActor (Duration, @escaping @MainActor () -> Void) -> Void = { d, body in
             // a deadline is a time by nature (nothing to wait on when the service hangs): a one-shot run-loop timer
             let secs = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
             Timer.scheduledTimer(withTimeInterval: secs, repeats: false) { _ in MainActor.assumeIsolated { body() } }
         }) {
        self.panel = panel; self.host = host; self.after = after
        ios = panel.state["platform"] == .string("ios")
        self.embedded = ios ? embedded : nil
        let udid = if case .string(let v)? = panel.state["serial"], !v.isEmpty { true } else { false }
        screenPath = SimScreenPath(serviceAvailable: ios && embedded != nil && udid)
        let serial = if case .string(let v)? = panel.state["serial"] { v } else { "" }
        let emulator = !ios && EmuScreenPath.isEmulator(serial)
        self.emu = emulator ? emu : nil
        emuPath = EmuScreenPath(unavailable: !emulator ? "not an emulator" : emu == nil ? EmuScreenPath.missing : nil)
        frameKind = if case .string(let v)? = panel.state["frame"], let k = DeviceFrame.Kind(rawValue: v) { k } else { .bare }
        screen = Screen(ios: ios)
        screen.owner = self
        if ios { screen.transport = screenPath.transport }
        if emulator { screen.transport = emuPath.isEmbedded ? "iosurface" : nil; screen.note = emuPath.reason }
    }

    public func handle(_ command: String, _ args: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        throw ProtocolError(code: .unavailable, message: "device commands run in the daemon")
    }

    public func close() {
        closed = true; disconnect()
        screen.display.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        screen.image.contents = nil
    }

    // MARK: stream

    fileprivate func windowChanged() { if screen.window != nil { connect() } else { disconnect() } }

    func reconnect() { disconnect(); connect() }

    func connect() {
        guard !closed, stream == nil, !emuOn else { return }
        gen += 1
        let g = gen, open = host.openStream, id = panel.id
        screen.status(tr("Conectando…", "Connecting…"), retry: false)
        if emu != nil && emuPath.isEmbedded { return startEmu(g) }   // no ui.device: no EmulatorSession/DeviceSession in the daemon
        var args: [String: JSONValue] = ["panel": .string(id.uuidString)]
        if ios && !screenPath.wantsDaemonVideo { args["video"] = .bool(false); startEmbedded(g) }   // input only: no axe stream-video
        Task { [weak self] in
            do throws(ProtocolError) {
                let s = try await open("ui.device", args)
                guard let self, self.gen == g else { s.close(); return }
                self.stream = s
                let slot = FrameSlot()
                Self.read(s, slot) { [weak self] f in self?.frame(f, g) } show: { [weak self] in
                    guard let self, self.gen == g, let i = slot.take(), !(self.ios && self.screenPath.isEmbedded) else { return }
                    // the meta (points) comes once, at session start: follow a rotation by the frame's orientation
                    let v = self.videoSize
                    if (i.width > i.height) != (v.width > v.height) { self.videoSize = CGSize(width: v.height, height: v.width) }
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    self.screen.image.contents = i
                    CATransaction.commit()
                }
            } catch {
                guard let self, self.gen == g else { return }
                self.screen.status(error.message, retry: true)
            }
        }
    }

    private func disconnect() {
        gen += 1
        stream?.close(); stream = nil
        touching = false
        if embeddedOn { embeddedOn = false; embedded?.stop() }
        if emuOn { emuOn = false; emu?.stop() }
    }

    // MARK: embedded screen (iOS, de-2)

    private func startEmbedded(_ g: Int) {
        guard let embedded, !embeddedOn, case .string(let udid)? = panel.state["serial"] else { return }
        embeddedOn = true
        embedded.start(udid: udid) { [weak self] e in self?.embeddedEvent(e, g) }
        // the attach reply, the surface or the frames may never come: a later connect (new gen) or a surface cancels it
        after(Self.surfaceDeadline) { [weak self] in
            guard let self, self.gen == g, self.embeddedOn, self.screenPath.isEmbedded, self.surfaceGen != g else { return }
            self.fallBack("no surface in \(Self.surfaceDeadline)")
        }
    }

    private func embeddedEvent(_ e: SimScreenEvent, _ g: Int) {
        guard g == gen, embeddedOn else { return }
        switch e {
        case .surface(let s, let scale):
            _ = screenPath.on(.surface); surfaceGen = g
            surfacePixels = CGSize(width: s.width, height: s.height); surfaceScale = scale
            videoSize = SimScreenGeometry.points(pixels: surfacePixels, scale: surfaceScale, meta: metaPoints)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            screen.image.contents = s
            CATransaction.commit()
            screen.status(nil, retry: false)
        case .frame:
            if screenPath.on(.frame) { return fallBack(nil) }
            guard screenPath.hasSurface else { return }
            // the layer keeps showing the surface's first contents unless told they changed
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let changed = NSSelectorFromString("setContentsChanged")
            if screen.image.responds(to: changed) { _ = screen.image.perform(changed) }
            else { let c = screen.image.contents; screen.image.contents = nil; screen.image.contents = c }
            CATransaction.commit()
        case .failed(let m): fallBack(m)
        }
    }

    // MARK: embedded screen (Android emulator, de-6b)

    /// The attach's width: the stage's in real pixels (the screen never gets wider), at most the device's once known.
    var emuWidthPx: Int {
        let px = Int((screen.stage.width * (screen.window?.backingScaleFactor ?? 2)).rounded())
        return emuDevice.width > 0 ? min(px, Int(emuDevice.width)) : px
    }

    private func startEmu(_ g: Int) {
        guard let emu, case .string(let serial)? = panel.state["serial"] else { return }
        emuOn = true; emuSurfaces = []
        emuWidth = emuWidthPx
        emu.start(serial: serial, widthPx: emuWidth) { [weak self] e in self?.emuEvent(e, g) }
        after(Self.surfaceDeadline) { [weak self] in   // as iOS: a later connect (new gen) or a shown frame cancels it
            guard let self, self.gen == g, self.emuOn, self.emuPath.isEmbedded, self.surfaceGen != g else { return }
            self.emuFallBack("no surface in \(Self.surfaceDeadline)")
        }
    }

    private func emuEvent(_ e: EmuScreenEvent, _ g: Int) {
        guard g == gen, emuOn, emuPath.isEmbedded else { return }
        switch e {
        case .attached(let w, let h):
            emuDevice = CGSize(width: w, height: h)
            videoSize = emuDevice
        case .surfaces(let a, let b): emuSurfaces = [a, b]
        case .frame(let i):
            guard emuSurfaces.indices.contains(i) else { if emuPath.bareFrame() { emuFallBack(nil) }; return }
            emuPath.shown(); surfaceGen = g
            let s = emuSurfaces[i]
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if (screen.image.contents as AnyObject?) !== s { screen.image.contents = s }
            else {   // the same surface written again: the layer keeps its first contents unless told they changed
                let changed = NSSelectorFromString("setContentsChanged")
                if screen.image.responds(to: changed) { _ = screen.image.perform(changed) }
                else { screen.image.contents = nil; screen.image.contents = s }
            }
            CATransaction.commit()
            emu?.consumed(i)
            if screen.hasStatus { screen.status(nil, retry: false) }
        case .failed(let m): emuFallBack(m)
        }
    }

    /// To `ui.device` (the daemon's gRPC, else scrcpy) for the panel's life, the reason in the footer.
    private func emuFallBack(_ reason: String?) {
        if let reason { emuPath.fail(reason) }
        NSLog("Collie device panel %@: daemon stream (%@)", panel.id.uuidString, emuPath.reason ?? "")
        screen.image.contents = nil
        emuSurfaces = []
        screen.transport = nil   // the daemon's status says which (grpc; none = scrcpy)
        screen.note = emuPath.reason
        reconnect()
    }

    /// The stage changed size: reattach at the new width once it has settled (`resizeSettle`).
    fileprivate func stageChanged() {
        guard emuOn, emuPath.isEmbedded, emuWidthPx != emuWidth else { return }
        resizeTick += 1
        let t = resizeTick
        after(Self.resizeSettle) { [weak self] in
            guard let self, t == self.resizeTick, self.emuOn, self.emuPath.isEmbedded, self.emuWidthPx != self.emuWidth else { return }
            self.reconnect()
        }
    }

    /// To the daemon's stream for the panel's life: the service stops and `ui.device` reopens asking for video.
    private func fallBack(_ reason: String?) {
        if let reason { _ = screenPath.on(.failed(reason)) }
        if case .stream(let r) = screenPath.mode { NSLog("Collie device panel %@: daemon stream (%@)", panel.id.uuidString, r) }
        screen.image.contents = nil
        surfacePixels = .zero
        if metaPoints != .zero { videoSize = metaPoints }
        screen.transport = screenPath.transport
        reconnect()
    }

    /// Read on its own thread (long-lived blocking read, as `DaemonClient` does for events); frames hop to main in order.
    /// nil = the stream ended. Whole images (JPEG, PNG) decode here into `slot` and main shows the newest (`show`).
    private nonisolated static func read(_ s: StreamClient, _ slot: FrameSlot, _ deliver: @escaping @MainActor @Sendable (StreamFrame?) -> Void,
                                         show: @escaping @MainActor @Sendable () -> Void) {
        // Typed on purpose: release (whole-module) builds inferred `@MainActor` for an untyped closure here, and its
        // executor check trapped on this thread at the first iOS frame.
        let decode: @Sendable (Data) -> Void = { d in   // a whole JPEG (iOS) or PNG (Android emulator over gRPC)
            guard let src = CGImageSourceCreateWithData(d as CFData, nil),
                  let i = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { return }
            if slot.put(i) { DispatchQueue.main.async { MainActor.assumeIsolated { show() } } }
        }
        let loop: @Sendable () -> Void = {
            while let f = try? s.nextBlocking(timeoutSeconds: 1e9) {
                switch f {
                case .jpeg(let d), .image(let d): decode(d)
                default: DispatchQueue.main.async { MainActor.assumeIsolated { deliver(f) } }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { deliver(nil) } }
        }
        Thread(block: loop).start()
    }

    // ponytail: AnnexB → sample buffer runs on main (~30 small packets/s); move to the reader thread if it shows up in profiles
    private func frame(_ f: StreamFrame?, _ g: Int) {
        guard g == gen else { return }
        switch f {
        case nil:   // closed by the daemon (after `ended`/`error`, or it went away)
            stream = nil; touching = false
            if !screen.hasStatus { screen.status(tr("Aparelho desconectado", "Device disconnected"), retry: true) }
        case .deviceStatus(let state, let message, let t)?:
            if !ios { screen.transport = t }   // de-4: "grpc" from an emulator session; scrcpy sends none
            switch state {
            case "connecting": screen.status(tr("Conectando…", "Connecting…"), retry: false)
            case "streaming":
                retried = false
                if !(ios && screenPath.isEmbedded && !screenPath.hasSurface) { screen.status(nil, retry: false) }   // embedded: the surface clears it
            case "ended" where message == nil && !retried:   // ended as we joined: the next viewer gets a new session
                retried = true
                Task { [weak self] in self?.reconnect() }
            case "ended": screen.status(tr("Aparelho desconectado", "Device disconnected"), retry: true)
            default: screen.status(message ?? tr("Erro no aparelho", "Device error"), retry: true)
            }
        case .deviceTransport(let t)?: screen.input = t
        case .videoMeta(let w, let h)?:   // iOS: the screen in points (no SPS follows)
            let m = CGSize(width: Int(w), height: Int(h))
            if ios { metaPoints = m; videoSize = SimScreenGeometry.points(pixels: surfacePixels, scale: surfaceScale, meta: m) }
            else if videoSize == .zero { videoSize = m }
        case .video(let d, let pts, let config, let key)?:
            if config {   // SPS/PPS: a new format (also after a rotation); the next keyframe starts it
                screen.image.contents = nil   // the emulator's gRPC fell back to scrcpy: its last image goes
                guard let ps = AnnexB.parameterSets(d), let f = VideoFormat.description(sps: ps.sps, pps: ps.pps) else { return }
                format = f
                let dim = CMVideoFormatDescriptionGetDimensions(f)
                videoSize = CGSize(width: Int(dim.width), height: Int(dim.height))
                needKey = true
                return
            }
            let r = screen.display.sampleBufferRenderer
            if r.status == .failed { r.flush(); needKey = true }
            if needKey { guard key else { return }; needKey = false }
            guard let format, let sb = VideoFormat.sampleBuffer(avcc: AnnexB.avcc(d), format: format, pts: pts) else { return }
            r.enqueue(sb)
        default: break
        }
    }

    // MARK: input

    private func send(_ messages: Data...) {
        if emuOn, let emu { return messages.forEach(emu.input) }   // embedded: to the service, not the daemon
        guard let s = stream else { return }
        sendQueue.async { for m in messages { try? s.sendBlocking(.in(m), timeoutSeconds: 2) } }
    }

    private var size: (w: UInt16, h: UInt16) { (UInt16(clamping: Int(videoSize.width)), UInt16(clamping: Int(videoSize.height))) }

    private func send(_ input: SimInput) { if let d = try? JSONEncoder().encode(input) { send(d) } }

    /// The frame's screen in the view (top-left origin): the touch mapping's rectangle.
    var geometry: DeviceBezel.Geometry { DeviceBezel.resolve(kind: frameKind, area: screen.stage, video: videoSize) }

    func mouse(_ a: Scrcpy.Action, at p: CGPoint) {
        let area = geometry.screen
        var p = p
        if a != .down {   // a drag that leaves the picture stays on its edge
            guard touching else { return }
            let r = videoRect(screen: area, video: videoSize)
            p = CGPoint(x: min(max(p.x, r.minX), r.maxX - 0.5), y: min(max(p.y, r.minY), r.maxY - 0.5))
        }
        guard let d = devicePoint(p, screen: area, video: videoSize) else { return }   // on the frame or the stage: nothing
        touching = a != .up
        guard ios else { return send(Scrcpy.touch(a, x: d.x, y: d.y, width: size.w, height: size.h)) }
        let r = videoRect(screen: area, video: videoSize)   // points: round (devicePoint truncates to a pixel index)
        let pt = CGPoint(x: min(max(((p.x - r.minX) / r.width * videoSize.width).rounded(), 0), videoSize.width - 1),
                       y: min(max(((p.y - r.minY) / r.height * videoSize.height).rounded(), 0), videoSize.height - 1))   // not past the last point
        for i in live.event(a == .down ? .down : a == .up ? .up : .move, pt, at: ProcessInfo.processInfo.systemUptime) { send(i) }
    }

    fileprivate func scroll(_ e: NSEvent, at p: CGPoint) {
        if ios {   // trackpad deltas are points; a wheel's are lines
            guard videoSize != .zero else { return }
            let k = e.hasPreciseScrollingDeltas ? 1.0 : 10.0
            scrolled.add(dx: e.scrollingDeltaX * k, dy: e.scrollingDeltaY * k)
            scrollTick += 1
            let t = scrollTick
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, t == self.scrollTick, let s = self.scrolled.flush(at: CGPoint(x: self.videoSize.width / 2, y: self.videoSize.height / 2),
                                                                                  screen: self.videoSize) else { return }
                self.send(s)
            }
            return
        }
        guard let d = devicePoint(p, screen: geometry.screen, video: videoSize) else { return }
        send(Scrcpy.scroll(x: d.x, y: d.y, width: size.w, height: size.h, h: Float(e.scrollingDeltaX / 10), v: Float(e.scrollingDeltaY / 10)))
    }

    fileprivate func key(_ a: Scrcpy.Action, _ code: Int32, repeat r: Bool = false) { send(Scrcpy.key(a, keycode: code, repeat: r ? 1 : 0)) }
    fileprivate func press(_ code: Int32) { send(Scrcpy.key(.down, keycode: code), Scrcpy.key(.up, keycode: code)) }
    fileprivate func back() { send(Scrcpy.backOrScreenOn(.down), Scrcpy.backOrScreenOn(.up)) }
    fileprivate func text(_ s: String) {
        guard !s.isEmpty else { return }
        guard ios else { return send(Scrcpy.text(s)) }
        if (try? SimText.validate(s)) != nil { send(.text(s)) }   // the simulator types US-keyboard ASCII only
    }
    /// iOS: true when the key went as a HID usage.
    fileprivate func simKey(_ macKeyCode: UInt16) -> Bool {
        guard ios, let u = IOSKeys.usage(macKeyCode: macKeyCode) else { return false }
        send(.key(u)); return true
    }
    fileprivate func home() { if ios { send(.button("home")) } else { press(3) } }
    fileprivate func lock() { send(.button("lock")) }
}

/// The stage (theme gradient) with the device frame (`DeviceBezelLayers`) around the video layer (iOS: an image
/// layer), a blurred status overlay with **Reconectar** over the frame's screen, and a footer: icon pills
/// (Voltar / Início / Recentes; iOS: Início / Bloquear), then the link state and the transport (adb; iOS: the screen's path and the touch's, de-1b).
/// Typing goes through the input system (`NSTextInputClient`) so dead keys compose accents; mapped keys go as keycodes.
@MainActor private final class Screen: NSView, @preconcurrency NSTextInputClient {
    weak var owner: DevicePanel?
    let display = AVSampleBufferDisplayLayer()
    let image = CALayer()
    private let ios: Bool
    private let backdrop = CAGradientLayer()
    private let bezel = DeviceBezelLayers()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: tr("Reconectar", "Reconnect"), target: nil, action: nil)
    private let overlay = NSVisualEffectView()
    private let stack = NSStackView()
    private let homeKey = NSButton(title: "", target: nil, action: nil)   // the `classic` frame's round home button
    private var bar: NSHostingView<DeviceFooter>!
    private var buttons: [DeviceFooter.Action] = []
    private var link = DeviceFooter.Link.connecting
    /// iOS: which path draws the screen (`SimScreenPath.transport`); Android: the status's `transport` (de-4); nil = the platform's tool.
    var transport: String? { didSet { if transport != oldValue { bar?.rootView = footer() } } }
    /// iOS (de-1b): the input's path from `deviceTransport` ("hid" | "axe"); nil: no helper was tried.
    var input: String? { didSet { if input != oldValue { bar?.rootView = footer() } } }
    /// Android emulator (de-6b): why the screen is not embedded (in the footer's detail); nil = nothing to say.
    var note: String? { didSet { if note != oldValue { bar?.rootView = footer() } } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var barHeight: CGFloat { DevicePanel.footerHeight }
    /// Top-left, above the footer: where the frame is centered (`DeviceBezel.layout`'s `area`).
    var stage: CGRect { CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - barHeight)) }
    var hasStatus: Bool { !overlay.isHidden }

    init(ios: Bool) {
        self.ios = ios
        super.init(frame: .zero)
        wantsLayer = true
        display.videoGravity = .resizeAspect
        image.contentsGravity = .resizeAspect
        backdrop.type = .radial   // the prototype's radial-gradient(120% 80% at 50% 0%, surface-2, bg)
        backdrop.startPoint = CGPoint(x: 0.5, y: 0); backdrop.endPoint = CGPoint(x: 1.7, y: 0.8)
        for l in [backdrop, bezel.back, ios ? image : display, bezel.front] { layer?.addSublayer(l) }
        if !ios { display.addSublayer(image) }   // Android emulator over gRPC: whole images over the (empty) video layer
        label.textColor = CollieColor.text; label.alignment = .center
        retry.target = self; retry.action = #selector(reconnect)
        stack.orientation = .vertical; stack.alignment = .centerX
        stack.addArrangedSubview(label); stack.addArrangedSubview(retry)
        overlay.material = .hudWindow; overlay.blendingMode = .withinWindow; overlay.state = .active
        overlay.wantsLayer = true; overlay.layer?.masksToBounds = true
        overlay.addSubview(stack)
        homeKey.isBordered = false; homeKey.wantsLayer = true; homeKey.toolTip = tr("Início", "Home")
        homeKey.setAccessibilityLabel(tr("Início", "Home")); homeKey.target = self; homeKey.action = #selector(home)
        homeKey.layer?.borderWidth = 1.5
        homeKey.layer?.borderColor = CGColor(srgbRed: 0x2F / 255, green: 0x33 / 255, blue: 0x3D / 255, alpha: 1)
        homeKey.isHidden = true
        addSubview(homeKey)
        addSubview(overlay)
        buttons = ios
            ? [.init(title: tr("Início", "Home"), symbol: "circle") { [weak self] in self?.home() },
               .init(title: tr("Bloquear", "Lock"), symbol: "lock") { [weak self] in self?.lock() }]
            : [.init(title: tr("Voltar", "Back"), symbol: "chevron.left") { [weak self] in self?.back() },
               .init(title: tr("Início", "Home"), symbol: "circle") { [weak self] in self?.home() },
               .init(title: tr("Recentes", "Recents"), symbol: "square") { [weak self] in self?.recents() }]
        bar = NSHostingView(rootView: footer())
        addSubview(bar)
        applyChrome()
        status(tr("Conectando…", "Connecting…"), retry: false)
    }

    /// The footer's path label and its detail (tooltip).
    var path: (label: DevicePath, detail: String) {
        let screen = transport ?? (ios ? "axe" : "scrcpy")
        let detail = (input.map { "\(screen) · \(tr("toque", "touch")) \($0)" } ?? screen) + (note.map { " · \($0)" } ?? "")
        return (DevicePath.of(ios: ios, transport: transport, input: input), detail)
    }

    private func footer() -> DeviceFooter {
        let p = path
        return DeviceFooter(buttons: buttons, path: p.label, detail: p.detail, link: link)
    }

    /// `cgColor` resolves under the view's appearance, again on theme change (as the canvas nodes).
    private func applyChrome() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            backdrop.colors = [CollieColor.raised.cgColor, CollieColor.background.cgColor]
            layer?.backgroundColor = CollieColor.background.cgColor
        }
        needsLayout = true   // the frameless outline takes the theme's border
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyChrome() }
    required init?(coder: NSCoder) { fatalError() }

    /// nil = streaming; with **Reconectar** = offline; anything else = connecting.
    func status(_ text: String?, retry showRetry: Bool) {
        overlay.isHidden = text == nil
        label.stringValue = text ?? ""
        retry.isHidden = !showRetry
        let l: DeviceFooter.Link = text == nil ? .live : showRetry ? .off : .connecting
        if l != link { link = l; bar.rootView = footer() }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let g = owner?.geometry ?? DeviceBezel.resolve(kind: .bare, area: stage, video: .zero)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        backdrop.frame = stage
        var border = CGColor(gray: 0.5, alpha: 1)
        effectiveAppearance.performAsCurrentDrawingAppearance { border = CollieColor.border.cgColor }
        bezel.apply(g, video: ios ? image : display, bareBorder: border)
        if !ios { image.frame = display.bounds }
        CATransaction.commit()
        if let h = DeviceBezel.homeButton(g) {
            homeKey.frame = h; homeKey.layer?.cornerRadius = h.width / 2; homeKey.isHidden = false
        } else { homeKey.isHidden = true }
        bar.frame = CGRect(x: 0, y: bounds.height - barHeight, width: bounds.width, height: barHeight)
        // the overlay covers only the frame's screen (before the first frame: the stage)
        let cover = g.screen.width > 0 ? g.screen : stage
        overlay.frame = cover; overlay.layer?.cornerRadius = g.screen.width > 0 ? g.screenRadius : 0
        let w = max(0, min(cover.width - 24, 320)), h = stack.fittingSize.height
        stack.frame = CGRect(x: (cover.width - w) / 2, y: (cover.height - h) / 2, width: w, height: h)
        owner?.stageChanged()
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); owner?.windowChanged() }

    @objc private func reconnect() { owner?.reconnect() }
    @objc private func back() { owner?.back() }
    @objc private func home() { owner?.home() }
    @objc private func lock() { owner?.lock() }
    @objc private func recents() { owner?.press(187) }

    // MARK: mouse

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self); owner?.mouse(.down, at: point(e)) }
    override func mouseDragged(with e: NSEvent) { owner?.mouse(.move, at: point(e)) }
    override func mouseUp(with e: NSEvent) { owner?.mouse(.up, at: point(e)) }
    override func scrollWheel(with e: NSEvent) { owner?.scroll(e, at: point(e)) }

    // MARK: keyboard

    override func keyDown(with e: NSEvent) {
        if e.modifierFlags.contains(.command) { return super.keyDown(with: e) }
        if !hasMarkedText(), owner?.simKey(e.keyCode) == true { return }
        if !hasMarkedText(), owner?.ios != true, let k = AndroidKeys.keycode(macKeyCode: e.keyCode) { return owner?.key(.down, k, repeat: e.isARepeat) ?? () }
        if e.modifierFlags.contains(.control) { return }
        interpretKeyEvents([e])
    }
    override func keyUp(with e: NSEvent) {
        if owner?.ios != true, let k = AndroidKeys.keycode(macKeyCode: e.keyCode), !e.modifierFlags.contains(.command) { owner?.key(.up, k) }
    }

    // Only composed text matters: no document behind it, so ranges are empty.
    private var marked = ""
    func insertText(_ string: Any, replacementRange: NSRange) {
        marked = ""
        let s = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        owner?.text(String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }))
    }
    override func doCommand(by selector: Selector) {}   // unmapped commands (e.g. ctrl-…): nothing to send
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }
    func unmarkText() { marked = "" }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        window?.convertToScreen(convert(owner?.geometry.screen ?? stage, to: nil)) ?? .zero
    }
}

/// de-4: the path the panel's screen and touch take, as the footer labels it: `embutido` (iOS IOSurface + collie-simhid;
/// Android emulator: CollieEmuScreen.xpc's IOSurface and input, de-6b), `axe` (iOS, either part on AXe), `gRPC` (the
/// daemon's emulator session), `scrcpy` (a physical device, or the emulator's last fallback).
enum DevicePath: Equatable {
    case embedded, axe, grpc, scrcpy

    /// iOS: embedded only when the screen is `iosurface` and the touch `hid`; Android: `iosurface` (the panel's own
    /// service, screen and touch together), else the daemon status's `transport`.
    static func of(ios: Bool, transport: String?, input: String?) -> DevicePath {
        if ios { return transport == "iosurface" && input == "hid" ? .embedded : .axe }
        return transport == "iosurface" ? .embedded : transport == "grpc" ? .grpc : .scrcpy
    }

    var text: String {
        switch self {
        case .embedded: tr("embutido", "embedded")
        case .axe: "axe"
        case .grpc: "gRPC"
        case .scrcpy: "scrcpy"
        }
    }
    /// The fast path (no process per touch, no video encode): shown in green.
    var direct: Bool { self == .embedded || self == .grpc }
}

/// The Device panel's footer (`DeviceFooter`): icon pills, centered, then the link state (a colored dot) and the path
/// (`DevicePath`, text and color; the per-part detail in its tooltip). The serial is in the panel's header already.
private struct DeviceFooter: View {
    enum Link { case live, connecting, off }
    struct Action { let title: String; let symbol: String; let run: @MainActor () -> Void }
    let buttons: [Action]
    let path: DevicePath
    let detail: String
    let link: Link
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                ForEach(buttons.indices, id: \.self) { i in Pill(action: buttons[i]) }
            }
            .padding(.top, 8).padding(.bottom, 4)
            .opacity(link == .off ? 0.4 : 1).disabled(link == .off)
            HStack {
                HStack(spacing: 7) {
                    StatusDot(color: color, pulse: link == .connecting && !reduceMotion).id(link)
                    Text(label)
                }
                Spacer()
                Text(path.text)
                    .foregroundStyle(path.direct ? Color(nsColor: .systemGreen) : Color.collieTextSecondary)
                    .help(detail).accessibilityLabel(detail)
            }
            .font(.collieMono(11)).foregroundStyle(Color.collieTextSecondary)
            .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity).frame(height: DevicePanel.footerHeight, alignment: .top).clipped()
        .background(Color.collieBackground)
    }

    private var label: String { switch link { case .live: tr("ao vivo", "live"); case .connecting: tr("conectando", "connecting"); case .off: "offline" } }
    private var color: Color {
        switch link {
        case .live: Color(nsColor: .systemGreen)
        case .connecting: Color(nsColor: CollieColor.attention)
        case .off: Color.collieMuted
        }
    }

    private struct Pill: View {
        let action: Action
        @State private var hover = false
        var body: some View {
            Button(action: action.run) {
                Image(systemName: action.symbol).font(.system(size: 15, weight: .medium))
                    .frame(width: 44, height: 32)
                    .background(Capsule().fill(hover ? Color.collieRaised : Color.clear))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain).foregroundStyle(Color.collieText)
            .help(action.title).accessibilityLabel(action.title)
            .onHover { hover = $0 }
        }
    }

    private struct StatusDot: View {
        let color: Color, pulse: Bool
        @State private var dim = false
        var body: some View {
            Circle().fill(color).frame(width: 7, height: 7)
                .background(Circle().fill(color.opacity(0.22)).frame(width: 13, height: 13))
                .opacity(pulse && dim ? 0.35 : 1)
                .animation(pulse ? .easeInOut(duration: 0.6).repeatForever(autoreverses: true) : nil, value: dim)
                .onAppear { dim = true }
        }
    }
}
