import Foundation

/// A running emulator's gRPC endpoint on this machine, with the Bearer token of `-grpc-use-token` (Android Studio).
public struct EmulatorEndpoint: Equatable, Sendable {
    public let port: Int
    public let token: String
    public init(port: Int, token: String) { self.port = port; self.token = token }
}

/// Which screen an Android serial gets (de-3): the emulator's gRPC, or scrcpy (a physical device, or an emulator
/// whose gRPC this slice cannot use, with the reason for the panel's status). Shared by the daemon (de-3) and
/// CollieEmuScreen.xpc (de-6a).
public enum EmulatorDiscovery {
    public enum Found: Equatable, Sendable {
        case notEmulator
        case grpc(EmulatorEndpoint)
        case noGrpc(String)
    }

    /// Where the emulator writes `pid_<pid>.ini` while it runs: seen at ~/Library/Caches/TemporaryItems/avd/running
    /// (de-0, emulator 36.5); `$TMPDIR` and `~/.android` are where other versions put it.
    public static func defaultDirs(home: String, tmp: String) -> [URL] {
        [URL(fileURLWithPath: home).appendingPathComponent("Library/Caches/TemporaryItems/avd/running"),
         URL(fileURLWithPath: tmp).appendingPathComponent("avd/running"),
         URL(fileURLWithPath: home).appendingPathComponent(".android/avd/running")]
    }

    /// The emulator runs as the user, so `kill(pid, 0)` succeeds while it lives; EPERM means the pid was reused.
    public static func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    /// `emulator-<console port>` → the discovery file whose `port.serial` matches and whose process lives.
    public static func find(serial: String, dirs: [URL], alive: (pid_t) -> Bool = EmulatorDiscovery.alive) -> Found {
        guard serial.hasPrefix("emulator-"), let console = Int(serial.dropFirst("emulator-".count)) else { return .notEmulator }
        var gone: pid_t?
        for dir in dirs {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix("pid_") && name.hasSuffix(".ini") {
                guard let pid = pid_t(name.dropFirst(4).dropLast(4)),
                      let text = try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) else { continue }
                let kv = parse(text)
                guard kv["port.serial"].flatMap(Int.init) == console else { continue }
                guard alive(pid) else { gone = pid; continue }   // a crashed emulator leaves its file behind
                guard let port = kv["grpc.port"].flatMap(Int.init), port > 0 else {
                    return .noGrpc("emulator without gRPC (started without -grpc): scrcpy")
                }
                guard let token = kv["grpc.token"], !token.isEmpty else {
                    // started outside Android Studio: the default is JWT (grpc.jwks), not supported in this slice
                    return .noGrpc("emulator gRPC wants JWT (no grpc.token; open it from Android Studio for gRPC): scrcpy")
                }
                return .grpc(EmulatorEndpoint(port: port, token: token))
            }
        }
        if let gone { return .noGrpc("emulator process \(gone) is gone: scrcpy") }
        return .noGrpc("no running-emulator file for console port \(console): scrcpy")
    }

    /// `key=value` lines; the first `=` splits.
    public static func parse(_ ini: String) -> [String: String] {
        var kv: [String: String] = [:]
        for line in ini.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            kv[String(line[..<eq]).trimmingCharacters(in: .whitespaces)] = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
        }
        return kv
    }
}

/// The panel's scrcpy control messages (`Scrcpy.touch`/`key`/`text`/`scroll`/`backOrScreenOn`, what the app already sends)
/// as the emulator's `InputEvent`s. Touch coordinates are scaled from the message's screen size to the device's.
public enum EmulatorInput {
    /// Android keycodes the panel sends (`AndroidKeys`) → W3C key names the emulator understands (KeyboardEvent.key).
    public static let keys: [Int32: String] = [
        3: "GoHome", 4: "GoBack", 187: "AppSwitch", 26: "Power", 24: "AudioVolumeUp", 25: "AudioVolumeDown",
        66: "Enter", 160: "Enter", 23: "Enter", 67: "Backspace", 112: "Delete", 61: "Tab", 111: "Escape", 62: " ",
        19: "ArrowUp", 20: "ArrowDown", 21: "ArrowLeft", 22: "ArrowRight", 122: "Home", 123: "End", 92: "PageUp", 93: "PageDown",
        82: "ContextMenu",
    ]

    /// Every whole message in `d`, in order; an unknown or cut message stops the walk (what was read still goes).
    /// ponytail: a keycode outside `keys` is dropped (the panel sends only those today)
    public static func events(_ d: Data, screen: (width: Int, height: Int)) -> [EmulatorInputEvent] {
        let b = [UInt8](d)
        var out: [EmulatorInputEvent] = [], i = 0
        func be(_ at: Int, _ n: Int) -> UInt64 { b[at..<at + n].reduce(0) { $0 << 8 | UInt64($1) } }
        func i32(_ at: Int) -> Int32 { Int32(truncatingIfNeeded: be(at, 4)) }
        while i < b.count {
            switch b[i] {
            case 2 where i + 32 <= b.count:   // touch: action, pointer u64, x, y i32, w, h u16, pressure u16, buttons
                let action = b[i + 1], x = Int(i32(i + 10)), y = Int(i32(i + 14))
                let w = Int(be(i + 18, 2)), h = Int(be(i + 20, 2))
                // the device's size in the message's orientation (a rotated screen comes with w > h)
                let (dw, dh) = (w > h) == (screen.width > screen.height) ? (screen.width, screen.height) : (screen.height, screen.width)
                var t = Android_Emulation_Control_Touch()
                t.x = Int32(w > 0 ? x * dw / w : x); t.y = Int32(h > 0 ? y * dh / h : y)
                t.identifier = 0
                t.pressure = action == 1 ? 0 : 1   // 0 = released
                var te = Android_Emulation_Control_TouchEvent(); te.touches = [t]
                var e = EmulatorInputEvent(); e.touchEvent = te
                out.append(e); i += 32
            case 0 where i + 14 <= b.count:   // key: action, keycode, repeat, meta
                if let name = keys[i32(i + 2)] { out.append(key(name, down: b[i + 1] == 0)) }
                i += 14
            case 4 where i + 2 <= b.count:    // back (or screen on)
                out.append(key("GoBack", down: b[i + 1] == 0)); i += 2
            case 1 where i + 5 <= b.count:    // text: u32 length + UTF-8
                let n = Int(be(i + 1, 4))
                guard i + 5 + n <= b.count else { return out }
                var k = Android_Emulation_Control_KeyboardEvent(); k.text = String(decoding: b[i + 5..<i + 5 + n], as: UTF8.self)
                var e = EmulatorInputEvent(); e.keyEvent = k
                out.append(e); i += 5 + n
            case 3 where i + 21 <= b.count:   // scroll: x, y, w, h, h/v i16 fixed point of v/16
                var wh = Android_Emulation_Control_WheelEvent()
                wh.dx = Int32(Int16(truncatingIfNeeded: be(i + 13, 2))) * 120 / 0x7FFF   // ±1 notch per full step
                wh.dy = Int32(Int16(truncatingIfNeeded: be(i + 15, 2))) * 120 / 0x7FFF
                var e = EmulatorInputEvent(); e.wheelEvent = wh
                out.append(e); i += 21
            default:
                return out
            }
        }
        return out
    }

    public static func key(_ name: String, down: Bool) -> EmulatorInputEvent {
        var k = Android_Emulation_Control_KeyboardEvent()
        k.key = name
        k.eventType = down ? .keydown : .keyup
        var e = EmulatorInputEvent(); e.keyEvent = k
        return e
    }
}
