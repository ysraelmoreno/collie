import Foundation
@preconcurrency import IOSurface
import CollieEmuScreenXPC

// de-6b: the Android emulator panel's screen and input straight from CollieEmuScreen.xpc (the emulator's gRPC in the
// service, raw frames into its IOSurfaces), and the chain back: the daemon's gRPC session, then scrcpy (both as today).

/// What the emulator screen service tells the panel.
enum EmuScreenEvent {
    /// The attach worked: the device is `width`×`height` pixels (the space of the touches).
    case attached(width: Int, height: Int)
    /// The two surfaces the frames alternate between (at the first frame and on a size change).
    case surfaces(IOSurface, IOSurface)
    /// Surface `index` holds a new frame; `EmuScreenXPC.noSurface` = a frame came with no surface to show.
    case frame(Int)
    /// The attach answered with a reason, the stream ended, or the service went away.
    case failed(String)
}

/// The panel's view of CollieEmuScreen.xpc (tests: a fake).
@MainActor protocol EmbeddedEmuScreen: AnyObject {
    func start(serial: String, widthPx: Int, _ on: @escaping @MainActor @Sendable (EmuScreenEvent) -> Void)
    /// The panel's scrcpy control messages (`in`), to the emulator's input stream.
    func input(_ messages: Data)
    /// The panel shows surface `index` now.
    func consumed(_ index: Int)
    func stop()
}

/// Which screen an Android emulator panel shows: embedded (the service) or the daemon's (`ui.device`: gRPC, else scrcpy).
/// One failure, or `maxFramesWithoutSurface` frame notices in a row with no surface to show, moves it to the daemon for
/// the panel's life.
struct EmuScreenPath: Equatable {
    enum Mode: Equatable { case embedded, daemon(reason: String) }
    static let maxFramesWithoutSurface = 30
    static let missing = "CollieEmuScreen.xpc missing"
    private(set) var mode: Mode
    private var bare = 0

    /// nil = embedded; otherwise why not.
    init(unavailable reason: String?) { mode = reason.map { .daemon(reason: $0) } ?? .embedded }

    var isEmbedded: Bool { mode == .embedded }
    var reason: String? { if case .daemon(let r) = mode { r } else { nil } }

    /// `emulator-<port>`: the serials the service attaches (a physical device has none of its gRPC).
    static func isEmulator(_ serial: String) -> Bool {
        serial.hasPrefix("emulator-") && Int(serial.dropFirst("emulator-".count)) != nil
    }

    /// A frame was shown: the count of notices without a surface starts over.
    mutating func shown() { bare = 0 }
    /// true when this notice without a surface moved the panel to the daemon.
    mutating func bareFrame() -> Bool {
        guard isEmbedded else { return false }
        bare += 1
        if bare >= Self.maxFramesWithoutSurface { mode = .daemon(reason: "no surface after \(bare) frames") }
        return !isEmbedded
    }
    mutating func fail(_ reason: String) { if isEmbedded { mode = .daemon(reason: reason) } }
}

/// CollieEmuScreen.xpc over `NSXPCConnection(serviceName:)`. Only when the app bundle carries it (`swift run`, tests: nil).
@MainActor final class XPCEmuScreen: EmbeddedEmuScreen {
    private var conn: NSXPCConnection?

    static func make(bundle: Bundle = .main) -> XPCEmuScreen? {
        let xpc = bundle.bundleURL.appendingPathComponent("Contents/XPCServices/\(EmuScreenXPC.bundleName)")
        return FileManager.default.fileExists(atPath: xpc.path) ? XPCEmuScreen() : nil
    }

    func start(serial: String, widthPx: Int, _ on: @escaping @MainActor @Sendable (EmuScreenEvent) -> Void) {
        stop()
        let main: @Sendable (EmuScreenEvent) -> Void = { e in DispatchQueue.main.async { on(e) } }
        let c = NSXPCConnection(serviceName: EmuScreenXPC.serviceName)
        c.remoteObjectInterface = EmuScreenXPC.serviceInterface()
        c.exportedInterface = EmuScreenXPC.clientInterface()
        c.exportedObject = Receiver(main)
        c.interruptionHandler = { @Sendable in main(.failed("CollieEmuScreen.xpc stopped")) }
        c.invalidationHandler = { @Sendable in main(.failed("CollieEmuScreen.xpc unavailable")) }
        c.resume()
        conn = c
        let proxy = c.remoteObjectProxyWithErrorHandler { @Sendable e in main(.failed(e.localizedDescription)) } as? EmuScreenService
        proxy?.attach(serial, widthPx: widthPx) { reason, w, h in main(reason.map { .failed($0) } ?? .attached(width: w, height: h)) }
    }

    private var service: EmuScreenService? { conn?.remoteObjectProxy as? EmuScreenService }
    func input(_ messages: Data) { service?.input(messages) }
    func consumed(_ index: Int) { service?.consumed(index) }

    func stop() {
        guard let c = conn else { return }
        conn = nil
        c.interruptionHandler = nil; c.invalidationHandler = nil
        (c.remoteObjectProxy as? EmuScreenService)?.detach()
        c.invalidate()
    }

    private final class Receiver: NSObject, EmuScreenClient, Sendable {
        let on: @Sendable (EmuScreenEvent) -> Void
        init(_ on: @escaping @Sendable (EmuScreenEvent) -> Void) { self.on = on }
        func surfacesChanged(_ first: IOSurface, _ second: IOSurface) { on(.surfaces(first, second)) }
        func frame(_ index: Int) { on(.frame(index)) }
        func ended(_ reason: String) { on(.failed(reason)) }
    }
}
