import Foundation
@preconcurrency import IOSurface

// de-6a: the XPC contract of CollieEmuScreen.xpc (Contents/XPCServices). Its own module, with no gRPC in it, so the app
// can link it (de-6b) while the gRPC stays out of the app's closure (scripts/ci/architecture-rules.txt). The service's
// logic is CollieEmuScreenKit.

/// `NSXPCConnection(serviceName:)`: the app attaches an emulator serial at the panel's width in pixels; the service writes
/// the emulator's raw frames into two IOSurfaces of its own, sends them when they are made (and when the size changes),
/// and one `frame(_:)` per new frame naming the surface that is ready. No pixels cross XPC: the IOSurfaces do, as themselves.
public enum EmuScreenXPC {
    /// CFBundleIdentifier of Contents/XPCServices/CollieEmuScreen.xpc.
    public static let serviceName = "dev.collie.app.EmuScreen"
    public static let bundleName = "CollieEmuScreen.xpc"
    /// `frame(_:)` with no surface to show (one could not be made): sent anyway, so the app can count them and fall back.
    public static let noSurface = -1
    public static func serviceInterface() -> NSXPCInterface { NSXPCInterface(with: EmuScreenService.self) }
    public static func clientInterface() -> NSXPCInterface { NSXPCInterface(with: EmuScreenClient.self) }
}

/// The service's side, called by the app.
@objc public protocol EmuScreenService {
    /// Finds the emulator's gRPC, asks its status and opens the screen and input streams. `reply(nil, w, h)` = streaming,
    /// the device `w`×`h` pixels (the space of the touches); `reply(reason, 0, 0)` = nothing open (the panel falls back).
    func attach(_ serial: String, widthPx: Int, reply: @escaping @Sendable (String?, Int, Int) -> Void)
    /// The panel's scrcpy control messages (what it sends the daemon today), translated to the emulator's input events.
    func input(_ messages: Data)
    /// The app shows surface `index` now (after a `frame(index)`): the next frame goes to the other one.
    func consumed(_ index: Int)
    /// Cancels the streams, closes the link, drops the surfaces (also done when the connection goes away).
    func detach()
}

/// The app's side, called by the service.
@objc public protocol EmuScreenClient {
    /// The two surfaces frames alternate between (BGRA, the emulator's frame size), at the first frame and on a size change.
    func surfacesChanged(_ first: IOSurface, _ second: IOSurface)
    /// Surface `index` (0 or 1) holds a new frame; `EmuScreenXPC.noSurface` = a frame came but there is no surface.
    func frame(_ index: Int)
    /// The emulator's stream ended or failed after the attach: nothing more comes (the panel falls back).
    func ended(_ reason: String)
}
