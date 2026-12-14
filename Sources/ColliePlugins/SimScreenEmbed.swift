import Foundation
@preconcurrency import IOSurface
import CollieSimScreenKit

// de-2: the iOS panel's screen from the simulator's IOSurface (CollieSimScreen.xpc), and the way back to the daemon's
// `axe stream-video` when that path is not there or stops working.

/// What the embedded screen tells the panel.
enum SimScreenEvent {
    /// The display's surface (at start and when it changes); `scale` 0 = unknown.
    case surface(IOSurface, scale: Double)
    case frame
    /// Service missing, check failed, or the service went away.
    case failed(String)
}

/// The panel's view of CollieSimScreen.xpc (tests: a fake).
@MainActor protocol EmbeddedScreen: AnyObject {
    func start(udid: String, _ on: @escaping @MainActor @Sendable (SimScreenEvent) -> Void)
    func stop()
}

/// Which screen an iOS panel shows. Starts embedded when the service exists; one failure, or `maxFramesWithoutSurface`
/// frame notices without a surface, moves it to the daemon's stream for the panel's life.
struct SimScreenPath: Equatable {
    enum Mode: Equatable { case embedded, stream(reason: String) }
    enum Event: Equatable { case surface, frame, failed(String) }
    static let maxFramesWithoutSurface = 30
    static let missing = "CollieSimScreen.xpc missing"
    private(set) var mode: Mode
    private(set) var hasSurface = false
    private var bare = 0

    init(serviceAvailable: Bool) { mode = serviceAvailable ? .embedded : .stream(reason: Self.missing) }

    var isEmbedded: Bool { mode == .embedded }
    /// The daemon runs `axe stream-video` for this panel only on the stream path.
    var wantsDaemonVideo: Bool { !isEmbedded }
    /// The footer's transport: which path draws the screen.
    var transport: String { isEmbedded ? "iosurface" : "axe" }

    /// true when this event moved the panel to the stream.
    mutating func on(_ e: Event) -> Bool {
        guard isEmbedded else { return false }
        switch e {
        case .surface: hasSurface = true
        case .frame:
            guard !hasSurface else { return false }
            bare += 1
            if bare >= Self.maxFramesWithoutSurface { mode = .stream(reason: "no surface after \(bare) frames") }
        case .failed(let m): mode = .stream(reason: m)
        }
        return !isEmbedded
    }
}

enum SimScreenGeometry {
    /// The screen in points: surface pixels / the device type's scale; unknown scale = the daemon's `videoMeta` points.
    static func points(pixels: CGSize, scale: Double, meta: CGSize) -> CGSize {
        guard scale > 0, pixels.width > 0, pixels.height > 0 else { return meta }
        return CGSize(width: (pixels.width / scale).rounded(), height: (pixels.height / scale).rounded())
    }
}

/// CollieSimScreen.xpc over `NSXPCConnection(serviceName:)`. Only when the app bundle carries it (`swift run`, tests: nil).
@MainActor final class XPCSimScreen: EmbeddedScreen {
    private var conn: NSXPCConnection?

    static func make(bundle: Bundle = .main) -> XPCSimScreen? {
        let xpc = bundle.bundleURL.appendingPathComponent("Contents/XPCServices/\(SimScreenXPC.bundleName)")
        return FileManager.default.fileExists(atPath: xpc.path) ? XPCSimScreen() : nil
    }

    func start(udid: String, _ on: @escaping @MainActor @Sendable (SimScreenEvent) -> Void) {
        stop()
        let main: @Sendable (SimScreenEvent) -> Void = { e in DispatchQueue.main.async { on(e) } }
        let c = NSXPCConnection(serviceName: SimScreenXPC.serviceName)
        c.remoteObjectInterface = SimScreenXPC.serviceInterface()
        c.exportedInterface = SimScreenXPC.clientInterface()
        c.exportedObject = Receiver(main)
        c.interruptionHandler = { @Sendable in main(.failed("CollieSimScreen.xpc stopped")) }
        c.invalidationHandler = { @Sendable in main(.failed("CollieSimScreen.xpc unavailable")) }
        c.resume()
        conn = c
        let proxy = c.remoteObjectProxyWithErrorHandler { @Sendable e in main(.failed(e.localizedDescription)) } as? SimScreenService
        proxy?.attach(udid) { err in if let err { main(.failed(err)) } }
    }

    func stop() {
        guard let c = conn else { return }
        conn = nil
        c.interruptionHandler = nil; c.invalidationHandler = nil
        (c.remoteObjectProxy as? SimScreenService)?.detach()
        c.invalidate()
    }

    private final class Receiver: NSObject, SimScreenClient, Sendable {
        let on: @Sendable (SimScreenEvent) -> Void
        init(_ on: @escaping @Sendable (SimScreenEvent) -> Void) { self.on = on }
        func surfaceChanged(_ surface: IOSurface, scale: Double) { on(.surface(surface, scale: scale)) }
        func frame() { on(.frame) }
    }
}
