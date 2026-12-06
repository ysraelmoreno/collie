import Darwin
import Foundation
@preconcurrency import IOSurface
import ObjectiveC
import Synchronization
import CollieSimScreenKit

// de-2: the XPC service CollieSimScreen.xpc (Contents/XPCServices, scripts/bundle-app.sh). The only code that touches
// CoreSimulator/SimulatorKit for the screen: a crash here ends this process, the app sees the connection drop and the panel
// falls back to the daemon's `axe stream-video`. The decisions live in CollieSimScreenKit (tested with fakes); this file is
// the ObjC runtime calls (names verified in de-0, spikes/device-embed/ios/RESULTADO.md and probe.m).

/// `objc_msgSend`, cast per call shape (arm64: one entry point for struct returns too).
private let msgSend: UnsafeMutableRawPointer? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend")   // RTLD_DEFAULT

private func send(_ o: AnyObject, _ sel: String) -> AnyObject? {
    typealias F = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    guard let msgSend else { return nil }
    return unsafeBitCast(msgSend, to: F.self)(o, NSSelectorFromString(sel))?.takeUnretainedValue()
}

private func send(_ o: AnyObject, _ sel: String, _ a: AnyObject?) -> AnyObject? {
    typealias F = @convention(c) (AnyObject, Selector, AnyObject?) -> Unmanaged<AnyObject>?
    guard let msgSend else { return nil }
    return unsafeBitCast(msgSend, to: F.self)(o, NSSelectorFromString(sel), a)?.takeUnretainedValue()
}

/// `-sel:error:` with a nil error pointer.
private func sendWithError(_ o: AnyObject, _ sel: String, _ a: AnyObject?) -> AnyObject? {
    typealias F = @convention(c) (AnyObject, Selector, AnyObject?, UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>?
    typealias G = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>?
    guard let msgSend else { return nil }
    let s = NSSelectorFromString(sel)
    return a == nil ? unsafeBitCast(msgSend, to: G.self)(o, s, nil)?.takeUnretainedValue()
                    : unsafeBitCast(msgSend, to: F.self)(o, s, a, nil)?.takeUnretainedValue()
}

private func conforms(_ o: AnyObject, _ proto: String) -> Bool {
    typealias F = @convention(c) (AnyObject, Selector, Protocol) -> Bool
    guard let msgSend, let p = NSProtocolFromString(proto) else { return false }
    return unsafeBitCast(msgSend, to: F.self)(o, NSSelectorFromString("conformsToProtocol:"), p)
}

/// The active Xcode (`xcode-select -p`), else the default install: SimulatorKit lives inside it.
private func developerDir() -> String {
    if let d = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !d.isEmpty { return d }
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select"); p.arguments = ["-p"]; p.standardOutput = out
    if (try? p.run()) != nil {
        p.waitUntilExit()
        let d = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if p.terminationStatus == 0, !d.isEmpty { return d }
    }
    return "/Applications/Xcode.app/Contents/Developer"
}

struct RuntimeProbe: SimScreenProbe {
    func loads(_ path: String) -> Bool { dlopen(path, RTLD_NOW) != nil }
    func hasClass(_ name: String) -> Bool { NSClassFromString(name) != nil }
    func responds(_ className: String, _ selector: String, classMethod: Bool) -> Bool {
        guard let c = NSClassFromString(className) else { return false }
        let s = NSSelectorFromString(selector)
        return classMethod ? class_getClassMethod(c, s) != nil : class_getInstanceMethod(c, s) != nil
    }
    func protocolMethod(_ proto: String, _ selector: String) -> String? {
        guard let p = NSProtocolFromString(proto) else { return nil }
        for required in [true, false] {
            if let t = protocol_getMethodDescription(p, NSSelectorFromString(selector), required, true).types { return String(cString: t) }
        }
        return nil
    }
}

/// CoreSimulator: `SimServiceContext` → default set → `devicesByUDID[udid]` → `io.ioPorts[i].descriptor`.
/// The ObjC objects live under the mutex (they are not Sendable; every use is a message send).
final class CoreSimBackend: SimScreenBackend {
    private struct Objects { var device: AnyObject?; var descriptors: [Int: AnyObject] = [:] }
    private let objects = Mutex(Objects())
    private let developerDir: String
    private let queue = DispatchQueue(label: "dev.collie.simscreen.callbacks")

    init(developerDir: String) { self.developerDir = developerDir }

    func displays(udid: String) throws(SimScreenError) -> [SimDisplay] {
        guard let uuid = NSUUID(uuidString: udid) else { throw SimScreenError("CollieSimScreen: '\(udid)' is not a simulator UDID") }
        guard let ctxClass = NSClassFromString("SimServiceContext"),
              let ctx = sendWithError(ctxClass, "sharedServiceContextForDeveloperDir:error:", developerDir as NSString),
              let set = sendWithError(ctx, "defaultDeviceSetWithError:", nil),
              let byUDID = send(set, "devicesByUDID") as? NSDictionary,
              let device = byUDID[uuid] as AnyObject?,
              let io = send(device, "io"), let ports = send(io, "ioPorts") as? NSArray else {
            throw SimScreenError("CollieSimScreen: simulator \(udid) not found in CoreSimulator")
        }
        var out: [SimDisplay] = [], descs: [Int: AnyObject] = [:]
        for (i, port) in ports.enumerated() {
            guard let desc = send(port as AnyObject, "descriptor") else { continue }
            // the descriptors are ROCK proxies: they answer NO to respondsToSelector:, but conformsToProtocol: works (de-0)
            let r = conforms(desc, "SimDisplayIOSurfaceRenderable")
            var size = CGSize.zero
            if r, let msgSend {
                typealias F = @convention(c) (AnyObject, Selector) -> CGSize
                size = unsafeBitCast(msgSend, to: F.self)(desc, NSSelectorFromString("displaySize"))
            }
            descs[i] = desc
            out.append(SimDisplay(port: i, width: size.width, height: size.height, renderable: r))
        }
        objects.withLock { $0 = Objects(device: device, descriptors: descs) }
        return out
    }

    func scale(udid: String) -> Double {
        guard let device = objects.withLock({ $0.device }), let type = send(device, "deviceType"), let msgSend,
              let c = object_getClass(type), class_getInstanceMethod(c, NSSelectorFromString("mainScreenScale")) != nil else { return 0 }
        typealias F = @convention(c) (AnyObject, Selector) -> Float
        return Double(unsafeBitCast(msgSend, to: F.self)(type, NSSelectorFromString("mainScreenScale")))
    }

    private func descriptor(_ d: SimDisplay) -> AnyObject? { objects.withLock { $0.descriptors[d.port] } }

    func register(_ d: SimDisplay, api: SimScreenCheck.API, id: UUID, frame: @escaping @Sendable () -> Void,
                  surfaces: @escaping @Sendable () -> Void) {
        guard let desc = descriptor(d), let msgSend else { return }
        let q = queue
        // zero-argument blocks only: SimRenderServer invokes the remote block with OUR signature (ROCKBlockProxy)
        let onFrame: @convention(block) () -> Void = { q.async(execute: frame) }
        let onSurfaces: @convention(block) () -> Void = { q.async(execute: surfaces) }
        let onProperties: @convention(block) () -> Void = { q.async(execute: surfaces) }   // size/rotation: read the surface again
        switch api {
        case .screen:
            typealias F = @convention(c) (AnyObject, Selector, NSUUID, AnyObject, AnyObject, AnyObject, AnyObject) -> Void
            unsafeBitCast(msgSend, to: F.self)(desc, NSSelectorFromString(SimScreenCheck.screenRegister), id as NSUUID, q,
                                               onFrame as AnyObject, onSurfaces as AnyObject, onProperties as AnyObject)
        case .legacy:
            typealias F = @convention(c) (AnyObject, Selector, NSUUID, AnyObject) -> Void
            let f = unsafeBitCast(msgSend, to: F.self)
            f(desc, NSSelectorFromString("registerCallbackWithUUID:ioSurfacesChangeCallback:"), id as NSUUID, onSurfaces as AnyObject)
            f(desc, NSSelectorFromString("registerCallbackWithUUID:damageRectanglesCallback:"), id as NSUUID, onFrame as AnyObject)
        }
    }

    func unregister(_ d: SimDisplay, api: SimScreenCheck.API, id: UUID) {
        guard let desc = descriptor(d) else { return }
        switch api {
        case .screen: _ = send(desc, "unregisterScreenCallbacksWithUUID:", id as NSUUID)
        case .legacy:   // not verified in de-0: only when the protocol declares it
            if RuntimeProbe().protocolMethod("SimDisplayRenderable", "unregisterCallbackWithUUID:") != nil {
                _ = send(desc, "unregisterCallbackWithUUID:", id as NSUUID)
            }
        }
    }

    func surface(_ d: SimDisplay) -> IOSurface? { descriptor(d).flatMap { send($0, "framebufferSurface") as? IOSurface } }
}

/// One app connection: its client proxy and, once attached, its server.
final class Connection: NSObject, SimScreenService, SimScreenSink, Sendable {
    private let client: Mutex<(any SimScreenClient)?>
    private let server = Mutex<SimScreenServer?>(nil)

    init(client: (any SimScreenClient)?) { self.client = Mutex(client) }

    func attach(_ udid: String, reply: @escaping @Sendable (String?) -> Void) {
        let dir = developerDir()
        let s = SimScreenServer(probe: RuntimeProbe(), backend: CoreSimBackend(developerDir: dir), sink: self, developerDir: dir)
        do throws(SimScreenError) {
            detach()
            try s.attach(udid: udid)
            server.withLock { $0 = s }
            reply(nil)
        } catch { reply(error.message) }
    }

    func detach() { server.withLock { cur -> SimScreenServer? in defer { cur = nil }; return cur }?.detach() }

    /// The connection went away: unregister, and drop the proxy (it holds the connection).
    func close() { detach(); client.withLock { $0 = nil } }

    func surface(_ s: IOSurface, scale: Double) { client.withLock { $0 }?.surfaceChanged(s, scale: scale) }
    func frame() { client.withLock { $0 }?.frame() }
}

final class Listener: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        c.exportedInterface = SimScreenXPC.serviceInterface()
        c.remoteObjectInterface = SimScreenXPC.clientInterface()
        let conn = Connection(client: c.remoteObjectProxy as? SimScreenClient)
        c.exportedObject = conn
        c.invalidationHandler = { conn.close() }
        c.interruptionHandler = { conn.close() }
        c.resume()
        return true
    }
}

let delegate = Listener()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()   // never returns
