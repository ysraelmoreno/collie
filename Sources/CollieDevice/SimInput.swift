import Foundation
import CollieProtocol

/// One input action for a simulator, mapped by the daemon onto an `axe` invocation.
public enum SimInput: Codable, Equatable, Sendable {
    case tap(x: Double, y: Double)
    case swipe(x1: Double, y1: Double, x2: Double, y2: Double, seconds: Double)
    case text(String)
    case key(UInt8)
    case button(String)   // home, lock
    /// de-1b: one live touch phase from the panel (points); the helper sends it as it comes, `axe` makes a tap or a swipe
    /// of the down and the up (`SimGesture`).
    case touch(phase: SimHIDEvent.Phase, x: Double, y: Double)
}

/// iOS Simulator gesture (in points): a short, nearly still press is a tap; anything else one swipe. The panel's old
/// gesture-on-release rule, now the `axe` fallback of a live touch (de-1b).
public enum SimGesture {
    public static func classify(down: CGPoint, up: CGPoint, seconds: Double) -> SimInput {
        if hypot(up.x - down.x, up.y - down.y) < 8 && seconds < 0.5 { return .tap(x: up.x, y: up.y) }
        return .swipe(x1: down.x, y1: down.y, x2: up.x, y2: up.y, seconds: min(max(seconds, 0.1), 2))
    }
}

public enum SimText {
    /// `axe type` sends HID keycodes: US-keyboard ASCII (printable + newline) only.
    public static func validate(_ s: String) throws(ProtocolError) {
        guard s.unicodeScalars.allSatisfy({ ($0.value >= 0x20 && $0.value < 0x7F) || $0 == "\n" }) else {
            throw ProtocolError(code: .invalidArgs, message: "device.text on iOS supports US keyboard characters only; use the panel")
        }
    }
}
