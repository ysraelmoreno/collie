import Foundation

// de-1a: the pure side of `collie-simhid` (docs/superpowers/specs/device-embed/de-1a.md): the line protocol, the point ->
// ratio conversion, SimInput -> events, the 16 ms move coalescer and the helper's loop (SimHIDPump). The executable only
// adds the CoreSimulator/SimulatorKit calls; everything that decides lives here, tested with fakes (SimHIDHelperTests).

/// One line of `collie-simhid`'s stdin (JSON). Points of the simulator screen, top-left origin.
public enum SimHIDEvent: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case down, move, up }
    case touch(phase: Phase, x: Double, y: Double)
    case key(usage: UInt8, down: Bool)
    case button(name: String, down: Bool)   // home, lock (IOSKeys.button)

    var isMove: Bool { if case .touch(.move, _, _) = self { true } else { false } }
    var isTouch: Bool { if case .touch = self { true } else { false } }
}

/// One line of `collie-simhid`'s stdout: `{"ready":true,"xcode":…}` first, or `{"missing":[…],"xcode":…}` and exit
/// `SimHID.exitMissing`; then exactly one `{"ok":true}` or `{"error":reason}` per stdin line, in stdin order.
public enum SimHIDReply: Equatable, Sendable {
    case ready(xcode: String)
    case missing([String], xcode: String)
    case ok
    case error(String)
}

extension SimHIDReply: Codable {
    private enum K: String, CodingKey { case ready, missing, xcode, ok, error }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        if let m = try c.decodeIfPresent([String].self, forKey: .missing) {
            self = .missing(m, xcode: try c.decodeIfPresent(String.self, forKey: .xcode) ?? "")
        } else if try c.decodeIfPresent(Bool.self, forKey: .ready) == true {
            self = .ready(xcode: try c.decodeIfPresent(String.self, forKey: .xcode) ?? "")
        } else if let e = try c.decodeIfPresent(String.self, forKey: .error) {
            self = .error(e)
        } else if try c.decodeIfPresent(Bool.self, forKey: .ok) == true {
            self = .ok
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "not a collie-simhid reply"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        switch self {
        case .ready(let x): try c.encode(true, forKey: .ready); try c.encode(x, forKey: .xcode)
        case .missing(let m, let x): try c.encode(m, forKey: .missing); try c.encode(x, forKey: .xcode)
        case .ok: try c.encode(true, forKey: .ok)
        case .error(let e): try c.encode(e, forKey: .error)
        }
    }
}

public enum SimHID {
    /// Exit codes of `collie-simhid` (0: stdin closed and drained; 2: bad arguments).
    public static let exitMissing: Int32 = 3   // a framework, class, selector, symbol or the device is missing: use axe
    public static let exitWedged: Int32 = 4    // a send never completed: the HID client does not come back (veto 5)
    /// A send without completion after this is wedged (veto 5).
    public static let sendTimeout: Double = 2
    /// After stdin's EOF, pending completions get this long before the helper exits anyway (veto 4). Shorter than
    /// `sendTimeout`: the daemon closed stdin, so it is an orderly exit (0), not a wedge.
    public static let eofGrace: Double = 1
    /// SimulatorKit drops a drag closer than this to the previous one (de-0, `IndigoHIDMessageForMouseNSEvent`).
    public static let moveInterval: Double = 0.016
    /// `error` reasons.
    public static let sendTimeoutReason = "send-timeout", badEventReason = "bad-event"

    /// A point as a 0…1 ratio of the screen (points), clipped to the screen; an empty size gives 0.
    public static func ratio(x: Double, y: Double, width: Double, height: Double) -> (x: Double, y: Double) {
        func clip(_ v: Double, _ size: Double) -> Double { size > 0 && v.isFinite ? min(max(v / size, 0), 1) : 0 }
        return (clip(x, width), clip(y, height))
    }

    /// The HID events of one `SimInput`; nil for `text` (stays on `axe type`).
    public static func events(_ input: SimInput) -> [SimHIDEvent]? {
        switch input {
        case .tap(let x, let y):
            return [.touch(phase: .down, x: x, y: y), .touch(phase: .up, x: x, y: y)]
        case .swipe(let x1, let y1, let x2, let y2, let seconds):
            // one move per 16 ms of the gesture; the sender paces them (de-1b)
            // ponytail: capped at 300 moves (~5 s); a longer agent swipe just gets coarser steps
            let n = min(300, max(1, Int((seconds / moveInterval).rounded())))
            let moves = (1...n).map { i -> SimHIDEvent in
                let t = Double(i) / Double(n)
                return .touch(phase: .move, x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)
            }
            return [.touch(phase: .down, x: x1, y: y1)] + moves + [.touch(phase: .up, x: x2, y: y2)]
        case .key(let usage):
            return [.key(usage: usage, down: true), .key(usage: usage, down: false)]
        case .button(let name):
            return [.button(name: name, down: true), .button(name: name, down: false)]
        case .touch(let phase, let x, let y):
            return [.touch(phase: phase, x: x, y: y)]
        case .text:
            return nil
        }
    }

    /// One stdout line (JSON + newline).
    public static func line(_ r: SimHIDReply) -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        return ((try? enc.encode(r)) ?? Data(#"{"error":"encode"}"#.utf8)) + Data("\n".utf8)
    }
}

/// Moves closer than `SimHID.moveInterval` to the previous touch sent are held, the last one wins; the held move goes out
/// once the interval passes (`due`), or right before any other event (so nothing is lost before an `up`). Clock injected.
public struct SimHIDCoalescer: Sendable {
    public private(set) var held: SimHIDEvent?
    private var last = -Double.infinity

    public init() {}

    /// What goes out now, in order: the held move it flushes (non-move events only), then the event itself (nil: held).
    /// A move sent now supersedes the held one.
    public mutating func offer(_ e: SimHIDEvent, at now: Double) -> (flushed: SimHIDEvent?, send: SimHIDEvent?) {
        if e.isMove {
            guard now - last >= SimHID.moveInterval else { held = e; return (nil, nil) }
            held = nil; last = now
            return (nil, e)
        }
        let f = held
        held = nil
        if e.isTouch { last = now }
        return (f, e)
    }

    /// When the held move may go out.
    public var dueTime: Double? { held == nil ? nil : last + SimHID.moveInterval }

    /// The held move, if its interval passed.
    public mutating func due(at now: Double) -> SimHIDEvent? {
        guard let h = held, now - last >= SimHID.moveInterval else { return nil }
        held = nil; last = now
        return h
    }

    /// The held move, now (stdin's EOF).
    public mutating func take() -> SimHIDEvent? { defer { held = nil }; return held }
}

/// The loop of `collie-simhid`, with the send, the timer, the clock, stdout and exit injected. Not thread-safe: every call
/// (lines, completions, timers) on one queue. Rules (de-1a, vetoes 4-6):
/// - `ok` only when the send completes, never on the write; one reply per stdin line, in stdin order (a coalesced move
///   is answered with the move that superseded it);
/// - a send without completion within `SimHID.sendTimeout`: every unanswered line gets `error send-timeout`, then exit
///   `SimHID.exitWedged` (a wedged client does not come back);
/// - stdin's EOF: the held move goes out, then exit 0 once nothing is pending, or after `SimHID.eofGrace` anyway.
public final class SimHIDPump {
    public typealias Send = (SimHIDEvent, @escaping () -> Void) -> Void
    private let send: Send
    private let after: (Double, @escaping () -> Void) -> Void
    private let now: () -> Double
    private let write: (SimHIDReply) -> Void
    private let exit: (Int32) -> Void

    private var coalescer = SimHIDCoalescer()
    private var heldLines: [Int] = []          // the lines answered by the held move (it and the moves it replaced)
    private var replies: [Int: SimHIDReply] = [:]
    private var head = 0, nextLine = 0, nextSend = 0
    private var inFlight: Set<Int> = []
    private var closed = false, finished = false

    public init(send: @escaping Send, after: @escaping (Double, @escaping () -> Void) -> Void, now: @escaping () -> Double,
                write: @escaping (SimHIDReply) -> Void, exit: @escaping (Int32) -> Void) {
        self.send = send; self.after = after; self.now = now; self.write = write; self.exit = exit
    }

    /// One stdin line.
    public func line(_ data: Data) {
        guard !finished, !closed else { return }
        let id = nextLine
        nextLine += 1
        guard let e = try? JSONDecoder().decode(SimHIDEvent.self, from: data) else {
            answer([id], .error(SimHID.badEventReason)); return
        }
        let wasHeld = coalescer.held != nil
        let r = coalescer.offer(e, at: now())
        if let f = r.flushed { dispatch(f, takeHeld()) }
        if let s = r.send {
            dispatch(s, takeHeld() + [id])
        } else {
            heldLines.append(id)
            if !wasHeld { armHold() }
        }
    }

    /// stdin closed.
    public func eof() {
        guard !finished, !closed else { return }
        closed = true
        if let h = coalescer.take() { dispatch(h, takeHeld()) }
        finishIfDrained()
        if !finished { after(SimHID.eofGrace) { [weak self] in self?.finish(0) } }
    }

    private func takeHeld() -> [Int] { defer { heldLines = [] }; return heldLines }

    private func armHold() {
        guard let due = coalescer.dueTime else { return }
        after(max(0, due - now())) { [weak self] in self?.holdFired() }
    }

    private func holdFired() {
        guard !finished else { return }
        if let h = coalescer.due(at: now()) { dispatch(h, takeHeld()) } else if coalescer.held != nil { armHold() }
    }

    private func dispatch(_ e: SimHIDEvent, _ lines: [Int]) {
        let n = nextSend
        nextSend += 1
        inFlight.insert(n)
        after(SimHID.sendTimeout) { [weak self] in self?.timedOut(n) }   // armed first: a synchronous completion still counts
        send(e) { [weak self] in self?.completed(n, lines) }
    }

    private func completed(_ n: Int, _ lines: [Int]) {
        guard !finished, inFlight.remove(n) != nil else { return }
        answer(lines, .ok)
        finishIfDrained()
    }

    private func timedOut(_ n: Int) {
        guard !finished, inFlight.contains(n) else { return }
        answer(Array(head..<nextLine).filter { replies[$0] == nil }, .error(SimHID.sendTimeoutReason))
        finish(SimHID.exitWedged)
    }

    private func answer(_ lines: [Int], _ r: SimHIDReply) {
        for l in lines { replies[l] = r }
        while let r = replies.removeValue(forKey: head) { write(r); head += 1 }
    }

    private func finishIfDrained() { if closed && inFlight.isEmpty && coalescer.held == nil { finish(0) } }

    private func finish(_ code: Int32) {
        guard !finished else { return }
        finished = true
        exit(code)
    }
}
