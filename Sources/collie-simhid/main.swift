import CoreGraphics
import Darwin
import Foundation
import ObjectiveC
import CollieDevice

// de-1a: `collie-simhid --udid U --width W --height H` (W×H: the screen in points). One long process per simulator, run by the
// daemon (de-1b), copied to Contents/Helpers (scripts/bundle-app.sh). Loads CoreSimulator and SimulatorKit with dlopen,
// checks every class, selector and symbol BEFORE opening the SimDeviceLegacyHIDClient (missing = `{"missing":[…]}` and exit
// SimHID.exitMissing: the daemon uses axe), then says `{"ready":true,"xcode":…}` and feeds stdin to SimHIDPump (the loop,
// tested in SimHIDHelperTests). Names verified in de-0 (spikes/device-embed/ios/RESULTADO.md, probe.m). Everything runs on
// the main queue: stdin lines, send completions and timers.

func out(_ r: SimHIDReply) { FileHandle.standardOutput.write(SimHID.line(r)) }

var args: [String: String] = [:]
var it = CommandLine.arguments.dropFirst().makeIterator()
while let k = it.next() { if k.hasPrefix("--"), let v = it.next() { args[String(k.dropFirst(2))] = v } }
guard let udid = args["udid"], let uuid = NSUUID(uuidString: udid),
      let width = args["width"].flatMap(Double.init), let height = args["height"].flatMap(Double.init), width > 0, height > 0 else {
    FileHandle.standardError.write(Data("usage: collie-simhid --udid <UDID> --width <points> --height <points>\n".utf8))
    exit(2)
}

/// The active Xcode (`DEVELOPER_DIR`, `xcode-select -p`), else the default install: SimulatorKit lives inside it.
func developerDir() -> String {
    if let d = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !d.isEmpty { return d }
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select"); p.arguments = ["-p"]; p.standardOutput = pipe
    if (try? p.run()) != nil {
        p.waitUntilExit()
        let d = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if p.terminationStatus == 0, !d.isEmpty { return d }
    }
    return "/Applications/Xcode.app/Contents/Developer"
}

let devDir = developerDir()
let xcode: String = {
    let plist = NSDictionary(contentsOfFile: URL(fileURLWithPath: devDir).deletingLastPathComponent().appendingPathComponent("version.plist").path)
    let v = plist?["CFBundleShortVersionString"] as? String ?? "?", b = plist?["ProductBuildVersion"] as? String ?? "?"
    return "\(v) (\(b))"
}()

func bail(_ missing: [String]) -> Never { out(.missing(missing, xcode: xcode)); exit(SimHID.exitMissing) }

// MARK: the check, before anything is called

let hidClassName = "_TtC12SimulatorKit24SimDeviceLegacyHIDClient"
let sendSelector = "sendWithMessage:freeWhenDone:completionQueue:completion:"
var missing: [String] = []
for path in ["/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",
             devDir + "/Library/PrivateFrameworks/SimulatorKit.framework/SimulatorKit"] where dlopen(path, RTLD_NOW) == nil {
    missing.append(path)
}
let methods: [(cls: String, sel: String, classMethod: Bool)] = [
    ("SimServiceContext", "sharedServiceContextForDeveloperDir:error:", true),
    ("SimServiceContext", "defaultDeviceSetWithError:", false),
    ("SimDeviceSet", "devicesByUDID", false),
    (hidClassName, "initWithDevice:error:", false),
    (hidClassName, sendSelector, false),
]
for m in methods {
    guard let c = NSClassFromString(m.cls) else { if !missing.contains(m.cls) { missing.append(m.cls) }; continue }
    let s = NSSelectorFromString(m.sel)
    if (m.classMethod ? class_getClassMethod(c, s) : class_getInstanceMethod(c, s)) == nil { missing.append("\(m.cls) \(m.sel)") }
}
let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
let mouseSym = dlsym(rtldDefault, "IndigoHIDMessageForMouseNSEvent")
let keySym = dlsym(rtldDefault, "IndigoHIDMessageForKeyboardArbitrary")
let buttonSym = dlsym(rtldDefault, "IndigoHIDMessageForButton")
let msgSendSym = dlsym(rtldDefault, "objc_msgSend")
for (name, sym) in [("IndigoHIDMessageForMouseNSEvent", mouseSym), ("IndigoHIDMessageForKeyboardArbitrary", keySym),
                    ("IndigoHIDMessageForButton", buttonSym), ("objc_msgSend", msgSendSym)] where sym == nil {
    missing.append(name)
}
guard missing.isEmpty, let mouseSym, let keySym, let buttonSym, let msgSendSym else { bail(missing) }

// MARK: the device and the HID client

typealias Send0 = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
typealias SendErr = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>?
typealias SendObjErr = @convention(c) (AnyObject, Selector, AnyObject, UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>?
typealias SendMessage = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer, Bool, AnyObject?, AnyObject?) -> Void
let send0 = unsafeBitCast(msgSendSym, to: Send0.self)
let sendErr = unsafeBitCast(msgSendSym, to: SendErr.self)
let sendObjErr = unsafeBitCast(msgSendSym, to: SendObjErr.self)
let sendMessage = unsafeBitCast(msgSendSym, to: SendMessage.self)

guard let ctxClass = NSClassFromString("SimServiceContext"),
      let ctx = sendObjErr(ctxClass, NSSelectorFromString("sharedServiceContextForDeveloperDir:error:"), devDir as NSString, nil)?.takeUnretainedValue(),
      let set = sendErr(ctx, NSSelectorFromString("defaultDeviceSetWithError:"), nil)?.takeUnretainedValue(),
      let byUDID = send0(set, NSSelectorFromString("devicesByUDID"))?.takeUnretainedValue() as? NSDictionary,
      let device = byUDID[uuid] as AnyObject? else { bail(["SimDevice \(udid)"]) }
guard let hidClass = NSClassFromString(hidClassName),
      let allocated = send0(hidClass, NSSelectorFromString("alloc"))?.takeUnretainedValue(),
      // init consumes the alloc'ed object and returns +1
      let hid = sendObjErr(allocated, NSSelectorFromString("initWithDevice:error:"), device, nil)?.takeRetainedValue() else {
    bail(["\(hidClassName) initWithDevice:error: returned nil"])
}

// MARK: Indigo messages

typealias MouseFn = @convention(c) (UnsafeMutablePointer<CGPoint>, UnsafeMutablePointer<CGPoint>?, UInt32, UInt, Int, CGSize) -> UnsafeMutableRawPointer?
typealias KeyFn = @convention(c) (UInt32, UInt32) -> UnsafeMutableRawPointer?
typealias ButtonFn = @convention(c) (Int32, Int32, Int32) -> UnsafeMutableRawPointer?
let mouse = unsafeBitCast(mouseSym, to: MouseFn.self)
let keyboard = unsafeBitCast(keySym, to: KeyFn.self)
let button = unsafeBitCast(buttonSym, to: ButtonFn.self)

/// nil: nothing to send (SimulatorKit drops a drag too close to the previous one; an unknown button).
func message(_ e: SimHIDEvent) -> UnsafeMutableRawPointer? {
    switch e {
    case .touch(let phase, let x, let y):
        // the point clipped to the screen (SimHID.ratio), in points: Indigo divides by the size itself (de-0)
        let r = SimHID.ratio(x: x, y: y, width: width, height: height)
        var p = CGPoint(x: r.x * width, y: r.y * height)
        let type: UInt = switch phase { case .down: 1; case .up: 2; case .move: 6 }   // NSEvent leftMouseDown/Up/Dragged
        return mouse(&p, nil, 0x32, type, 0, CGSize(width: width, height: height))
    case .key(let usage, let down):
        return keyboard(UInt32(usage), down ? 1 : 2)
    case .button(let name, let down):
        // ponytail: sources home 0x0 / lock 0x1, target 0x33: verified names, values not measured on the device
        guard let source: Int32 = ["home": 0, "lock": 1][name] else { return nil }
        return button(source, down ? 1 : 2, 0x33)
    }
}

// MARK: the loop

let pump = SimHIDPump(
    send: { e, done in
        guard let m = message(e) else { done(); return }
        // ponytail: the completion's argument is ignored (its type is not verified); completion = delivered
        let completion: @convention(block) (UnsafeRawPointer?) -> Void = { _ in MainActor.assumeIsolated { done() } }
        sendMessage(hid, NSSelectorFromString(sendSelector), m, true, DispatchQueue.main, completion as AnyObject)
    },
    after: { seconds, fire in
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + seconds)
        t.setEventHandler { t.cancel(); MainActor.assumeIsolated { fire() } }   // the handler keeps the source alive until cancel
        t.resume()
    },
    now: { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 },
    write: out,
    exit: { exit($0) })

out(.ready(xcode: xcode))
Thread {
    while let l = readLine() {
        DispatchQueue.main.async { MainActor.assumeIsolated { pump.line(Data(l.utf8)) } }
    }
    DispatchQueue.main.async { MainActor.assumeIsolated { pump.eof() } }
}.start()
dispatchMain()
