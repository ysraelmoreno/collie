import Foundation
@preconcurrency import IOSurface
import Synchronization

// de-2: the iOS Simulator's screen as the simulator's own IOSurface, read by the XPC service CollieSimScreen.xpc (inside the
// app, Contents/XPCServices) so a crash in the private API never takes the app or the daemon down. This module is what the
// service and the app share, and every decision of the service that a test can reach without a simulator: the start check,
// the main display, the callback registration and its end. The private side (CoreSimulator, SimulatorKit) is behind
// `SimScreenProbe` and `SimScreenBackend`; the service's `main.swift` has the only real implementations.

/// The XPC contract (`NSXPCConnection(serviceName:)`): the app attaches a simulator; the service sends the surface when it
/// changes and one `frame()` per new frame. No pixels are copied: the IOSurface object crosses XPC as itself.
public enum SimScreenXPC {
    /// CFBundleIdentifier of Contents/XPCServices/CollieSimScreen.xpc (Resources/CollieSimScreen-Info.plist).
    public static let serviceName = "dev.collie.app.SimScreen"
    public static let bundleName = "CollieSimScreen.xpc"
    public static func serviceInterface() -> NSXPCInterface { NSXPCInterface(with: SimScreenService.self) }
    public static func clientInterface() -> NSXPCInterface { NSXPCInterface(with: SimScreenClient.self) }
}

/// The service's side, called by the app.
@objc public protocol SimScreenService {
    /// Checks the private API, finds the main display and registers the screen callbacks. `reply(nil)` = registered;
    /// `reply(message)` = nothing registered (the panel falls back to the daemon's stream).
    func attach(_ udid: String, reply: @escaping @Sendable (String?) -> Void)
    /// Unregisters the callbacks (also done when the connection goes away).
    func detach()
}

/// The app's side, called by the service.
@objc public protocol SimScreenClient {
    /// The display's surface, at attach and whenever it changes. `scale`: points per pixel of the device type; 0 = unknown.
    func surfaceChanged(_ surface: IOSurface, scale: Double)
    /// The surface has a new frame (redraw).
    func frame()
}

public struct SimScreenError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// One `ioPorts` entry: `renderable` = its descriptor conforms to `SimDisplayIOSurfaceRenderable`; size = `displaySize` (pixels).
public struct SimDisplay: Equatable, Sendable {
    public let port: Int
    public let width: Double
    public let height: Double
    public let renderable: Bool
    public init(port: Int, width: Double, height: Double, renderable: Bool) {
        self.port = port; self.width = width; self.height = height; self.renderable = renderable
    }
}

public enum MainDisplay {
    /// The phone's screen: the largest renderable display. The other renderable is the 720×480 external (CarPlay) one; the
    /// ROCK proxy descriptor has no `displayClass` (memory 630c7618), so size decides.
    public static func pick(_ displays: [SimDisplay]) -> SimDisplay? {
        displays.filter(\.renderable).max { $0.width * $0.height < $1.width * $1.height }
    }
}

/// What the start check asks of the runtime. Real: `dlopen` + the ObjC runtime (service `main.swift`); tests: a fake.
public protocol SimScreenProbe: Sendable {
    /// `dlopen`s the image; false when it does not load.
    func loads(_ path: String) -> Bool
    func hasClass(_ name: String) -> Bool
    func responds(_ className: String, _ selector: String, classMethod: Bool) -> Bool
    /// The method's type encoding in the protocol (required or optional); nil when the protocol or the method is missing.
    func protocolMethod(_ proto: String, _ selector: String) -> String?
}

/// The check before any callback is registered: images, classes, selectors and protocols (names verified in de-0,
/// spikes/device-embed/ios/RESULTADO.md). A miss = an error listing every missing name, and nothing registered.
public enum SimScreenCheck {
    /// Which registration the display takes: `SimScreen` (Xcode 26) or the older renderable callbacks.
    public enum API: Equatable, Sendable { case screen, legacy }

    public static let coreSimulator = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator"
    public static func simulatorKit(developerDir: String) -> String {
        developerDir + "/Library/PrivateFrameworks/SimulatorKit.framework/SimulatorKit"
    }
    /// (class, selector, class method)
    static let methods: [(String, String, Bool)] = [
        ("SimServiceContext", "sharedServiceContextForDeveloperDir:error:", true),
        ("SimServiceContext", "defaultDeviceSetWithError:", false),
        ("SimDeviceSet", "devicesByUDID", false),
        ("SimDevice", "io", false),
        ("SimDeviceIOClient", "ioPorts", false),
    ]
    static let renderable: [(String, String)] = [
        ("SimDisplayIOSurfaceRenderable", "framebufferSurface"),
        ("SimDisplayRenderable", "displaySize"),
    ]
    public static let screenRegister = "registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:"
    static let screen: [(String, String)] = [("SimScreen", screenRegister), ("SimScreen", "unregisterScreenCallbacksWithUUID:")]
    static let legacy: [(String, String)] = [
        ("SimDisplayIOSurfaceRenderable", "registerCallbackWithUUID:ioSurfacesChangeCallback:"),
        ("SimDisplayRenderable", "registerCallbackWithUUID:damageRectanglesCallback:"),
    ]

    /// The API to register with, or the missing names (`"image <path>"`, `"class C"`, `"-[C sel]"`/`"+[C sel]"`, `"<P> sel"`).
    public static func run(_ p: some SimScreenProbe, developerDir: String) -> Result<API, SimScreenError> {
        var missing: [String] = []
        for path in [coreSimulator, simulatorKit(developerDir: developerDir)] where !p.loads(path) { missing.append("image \(path)") }
        for c in Set(methods.map(\.0)).sorted() where !p.hasClass(c) { missing.append("class \(c)") }
        for (c, s, cm) in methods where p.hasClass(c) && !p.responds(c, s, classMethod: cm) { missing.append("\(cm ? "+" : "-")[\(c) \(s)]") }
        func absent(_ list: [(String, String)]) -> [String] { list.filter { p.protocolMethod($0.0, $0.1) == nil }.map { "<\($0.0)> \($0.1)" } }
        missing += absent(renderable)
        // the three callbacks are blocks: an encoding with another count is a signature this code was not written for
        let screenMissing = absent(screen) + (p.protocolMethod("SimScreen", screenRegister).map { blockArgs($0) == 3 } == false
                                              ? ["<SimScreen> \(screenRegister): expected 3 block arguments"] : [])
        let legacyMissing = absent(legacy)
        let api: API? = screenMissing.isEmpty ? .screen : legacyMissing.isEmpty ? .legacy : nil
        if api == nil { missing += screenMissing + legacyMissing }
        guard let api, missing.isEmpty else {
            return .failure(SimScreenError("CollieSimScreen: private API missing: " + missing.joined(separator: ", ")))
        }
        return .success(api)
    }

    /// Block arguments (`@?`) in an ObjC type encoding.
    static func blockArgs(_ types: String) -> Int { types.components(separatedBy: "@?").count - 1 }
}

/// The private display side: CoreSimulator's device, its ports and the callback registration.
public protocol SimScreenBackend: Sendable {
    func displays(udid: String) throws(SimScreenError) -> [SimDisplay]
    /// Points per pixel of the device type (`mainScreenScale`); 0 = unknown.
    func scale(udid: String) -> Double
    /// Registers `frame` and `surfaces` as **zero-argument blocks** (`^{}`): with `^(id, id)` SimRenderServer crashed and
    /// CoreSimulator shut the device down (de-0). Both run on one serial queue.
    func register(_ d: SimDisplay, api: SimScreenCheck.API, id: UUID, frame: @escaping @Sendable () -> Void,
                  surfaces: @escaping @Sendable () -> Void)
    func unregister(_ d: SimDisplay, api: SimScreenCheck.API, id: UUID)
    /// `framebufferSurface`; nil until a consumer is registered (memory 630c7618).
    func surface(_ d: SimDisplay) -> IOSurface?
}

/// Where the service sends what it reads (the XPC client proxy; tests: a recorder).
public protocol SimScreenSink: AnyObject, Sendable {
    func surface(_ s: IOSurface, scale: Double)
    func frame()
}

/// One attached simulator: check → main display → register → surface to the sink (at once if there is one, then on every
/// surface change) and a `frame()` per frame, with or without a surface; `detach` unregisters. Callbacks after `detach` do nothing.
public final class SimScreenServer: Sendable {
    private struct Attached { let display: SimDisplay; let api: SimScreenCheck.API; let id: UUID; let scale: Double; var sent = false }
    private let state = Mutex<Attached?>(nil)
    private let probe: any SimScreenProbe
    private let backend: any SimScreenBackend
    private let sink: any SimScreenSink
    private let developerDir: String

    public init(probe: any SimScreenProbe, backend: any SimScreenBackend, sink: any SimScreenSink, developerDir: String) {
        self.probe = probe; self.backend = backend; self.sink = sink; self.developerDir = developerDir
    }

    public var isAttached: Bool { state.withLock { $0 != nil } }

    public func attach(udid: String) throws(SimScreenError) {
        guard !isAttached else { throw SimScreenError("CollieSimScreen: already attached") }
        let api = try SimScreenCheck.run(probe, developerDir: developerDir).get()
        guard let d = MainDisplay.pick(try backend.displays(udid: udid)) else {
            throw SimScreenError("CollieSimScreen: simulator \(udid) has no IOSurface display")
        }
        let a = Attached(display: d, api: api, id: UUID(), scale: backend.scale(udid: udid))
        state.withLock { $0 = a }
        backend.register(d, api: api, id: a.id, frame: { [weak self] in self?.frame() }, surfaces: { [weak self] in self?.surfacesChanged() })
        surfacesChanged()   // another consumer may have made it already: no callback would come for it
    }

    func surfacesChanged() {
        guard let a = state.withLock({ $0 }), let s = backend.surface(a.display) else { return }
        guard state.withLock({ cur -> Bool in
            guard cur?.id == a.id else { return false }
            cur?.sent = true; return true
        }) else { return }
        sink.surface(s, scale: a.scale)
    }

    func frame() {
        guard let a = state.withLock({ $0 }) else { return }
        if !a.sent { surfacesChanged() }   // headless: the surface can show up with the first frame
        // sent even before any surface: the app counts frames without one (`SimScreenPath`) and falls back to the stream
        guard state.withLock({ $0?.id == a.id }) else { return }
        sink.frame()
    }

    public func detach() {
        guard let a = state.withLock({ cur -> Attached? in defer { cur = nil }; return cur }) else { return }
        backend.unregister(a.display, api: a.api, id: a.id)
    }
}
