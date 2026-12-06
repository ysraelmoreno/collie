import Foundation

// de-6a: the XPC service CollieEmuScreen.xpc (Contents/XPCServices; bundled in de-6b). The emulator's gRPC straight to the
// panel (Runtime.swift): raw frames into IOSurfaces, the panel's touches to `streamInputEvent`, nothing through the daemon.
// The decisions live in CollieEmuScreenKit (tested with fakes).

let delegate = Listener()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()   // never returns
