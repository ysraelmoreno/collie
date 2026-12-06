import Foundation
@preconcurrency import IOSurface
import os
import Synchronization
import CollieEmulatorGrpc
import CollieEmuScreenKit
import CollieEmuScreenXPC

// de-6a: the real wiring of CollieEmuScreen.xpc: the emulator's discovery files, its gRPC endpoint and the XPC proxy.
// Not in main.swift: its top-level code is main-actor isolated.

/// One app connection: its client proxy and, once attached, its server.
final class Connection: NSObject, EmuScreenService, EmuScreenSink, Sendable {
    private let client: OSAllocatedUnfairLock<(any EmuScreenClient)?>   // the XPC proxy (thread-safe, not Sendable)
    private let server = Mutex<EmuScreenServer?>(nil)

    init(client: (any EmuScreenClient)?) { self.client = OSAllocatedUnfairLock(uncheckedState: client) }

    func attach(_ serial: String, widthPx: Int, reply: @escaping @Sendable (String?, Int, Int) -> Void) {
        detach()
        let dirs = EmulatorDiscovery.defaultDirs(home: NSHomeDirectory(), tmp: NSTemporaryDirectory())
        let s = EmuScreenServer(sink: self, discover: { EmulatorDiscovery.find(serial: $0, dirs: dirs) },
                                connect: { try EmulatorGrpcLink.local(port: $0.port, token: $0.token) })
        server.withLock { $0 = s }   // before the start: a detach meanwhile reaches it
        Task {
            do throws(EmuScreenError) {
                let size = try await s.attach(serial: serial, widthPx: widthPx)
                reply(nil, size.width, size.height)
            } catch { reply(error.message, 0, 0) }
        }
    }

    func input(_ messages: Data) { server.withLock { $0 }?.input(messages) }
    func consumed(_ index: Int) { server.withLock { $0 }?.consumed(index) }
    func detach() { server.withLock { cur -> EmuScreenServer? in defer { cur = nil }; return cur }?.detach() }

    /// The connection went away: cancel the RPCs, close the link, and drop the proxy (it holds the connection).
    func close() { detach(); client.withLockUnchecked { $0 = nil } }

    func surfaces(_ first: IOSurface, _ second: IOSurface) { client.withLockUnchecked { $0 }?.surfacesChanged(first, second) }
    func frame(_ index: Int) { client.withLockUnchecked { $0 }?.frame(index) }
    func ended(_ reason: String) { client.withLockUnchecked { $0 }?.ended(reason) }
}

final class Listener: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        c.exportedInterface = EmuScreenXPC.serviceInterface()
        c.remoteObjectInterface = EmuScreenXPC.clientInterface()
        let conn = Connection(client: c.remoteObjectProxy as? EmuScreenClient)
        c.exportedObject = conn
        c.invalidationHandler = { conn.close() }
        c.interruptionHandler = { conn.close() }
        c.resume()
        return true
    }
}
