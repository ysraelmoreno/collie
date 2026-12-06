import Foundation
import CollieSimScreenKit

// de-2: the XPC service CollieSimScreen.xpc (Contents/XPCServices, scripts/bundle-app.sh). The only code that touches
// CoreSimulator/SimulatorKit for the screen (Runtime.swift): a crash here ends this process, the app sees the connection drop
// and the panel falls back to the daemon's `axe stream-video`. The decisions live in CollieSimScreenKit (tested with fakes).

let delegate = Listener()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()   // never returns
