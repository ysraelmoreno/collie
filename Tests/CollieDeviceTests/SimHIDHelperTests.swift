import Foundation
import Testing
@testable import CollieDevice

/// de-1a: the pure side of `collie-simhid` (Sources/CollieDevice/SimHID.swift). Fake send, timer and clock: no simulator.
struct SimHIDHelperTests {
    // MARK: protocol

    @Test func eventsRoundTripThroughJSON() throws {
        let all: [SimHIDEvent] = [.touch(phase: .down, x: 1.5, y: 2), .touch(phase: .move, x: 3, y: 4), .touch(phase: .up, x: 5, y: 6),
                                  .key(usage: 40, down: true), .key(usage: 40, down: false), .button(name: "home", down: true)]
        for e in all {
            #expect(try JSONDecoder().decode(SimHIDEvent.self, from: JSONEncoder().encode(e)) == e)
        }
    }

    @Test func replyWireFormatAndRoundTrip() throws {
        let line = { (r: SimHIDReply) in String(decoding: SimHID.line(r), as: UTF8.self) }
        #expect(line(.ready(xcode: "26.3 (17C529)")) == #"{"ready":true,"xcode":"26.3 (17C529)"}"# + "\n")
        #expect(line(.missing(["IndigoHIDMessageForButton"], xcode: "26.3")) == #"{"missing":["IndigoHIDMessageForButton"],"xcode":"26.3"}"# + "\n")
        #expect(line(.ok) == #"{"ok":true}"# + "\n")
        #expect(line(.error("send-timeout")) == #"{"error":"send-timeout"}"# + "\n")
        for r: SimHIDReply in [.ready(xcode: "x"), .missing(["a", "b"], xcode: "y"), .ok, .error("send-timeout")] {
            #expect(try JSONDecoder().decode(SimHIDReply.self, from: SimHID.line(r)) == r)
        }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(SimHIDReply.self, from: Data("{}".utf8)) }
    }

    // MARK: ratio

    @Test func ratioUsesTheScreenSizeInPoints() {
        let a = SimHID.ratio(x: 195, y: 422, width: 390, height: 844)
        #expect(a.x == 0.5 && a.y == 0.5)
        let b = SimHID.ratio(x: 195, y: 422, width: 780, height: 1688)
        #expect(b.x == 0.25 && b.y == 0.25)
    }

    @Test func ratioClipsToTheScreen() {
        let a = SimHID.ratio(x: -10, y: 900, width: 390, height: 844)
        #expect(a.x == 0 && a.y == 1)
        let b = SimHID.ratio(x: 10, y: .nan, width: 0, height: 844)
        #expect(b.x == 0 && b.y == 0)
    }

    // MARK: events

    @Test func tapIsDownThenUp() {
        #expect(SimHID.events(.tap(x: 10, y: 20)) == [.touch(phase: .down, x: 10, y: 20), .touch(phase: .up, x: 10, y: 20)])
    }

    @Test func swipeIsDownMovesUpEndingAtTheTarget() throws {
        let ev = try #require(SimHID.events(.swipe(x1: 0, y1: 100, x2: 0, y2: 0, seconds: 0.16)))
        #expect(ev.first == .touch(phase: .down, x: 0, y: 100))
        #expect(ev.last == .touch(phase: .up, x: 0, y: 0))
        let moves = ev.dropFirst().dropLast()
        #expect(moves.count == 10 && moves.allSatisfy(\.isMove))
        #expect(moves.last == .touch(phase: .move, x: 0, y: 0))
        // an instant swipe still moves once
        #expect(SimHID.events(.swipe(x1: 0, y1: 0, x2: 5, y2: 5, seconds: 0))?.count == 3)
    }

    @Test func keyAndButtonArePressAndReleaseTextStaysOnAxe() {
        #expect(SimHID.events(.key(40)) == [.key(usage: 40, down: true), .key(usage: 40, down: false)])
        #expect(SimHID.events(.button("lock")) == [.button(name: "lock", down: true), .button(name: "lock", down: false)])
        #expect(SimHID.events(.text("hi")) == nil)
    }

    // MARK: coalescer

    @Test func coalescerHoldsCloseMovesAndTheLastWins() {
        var c = SimHIDCoalescer()
        let m = { (y: Double) in SimHIDEvent.touch(phase: .move, x: 0, y: y) }
        #expect(c.offer(.touch(phase: .down, x: 0, y: 0), at: 0).send == .touch(phase: .down, x: 0, y: 0))
        #expect(c.offer(m(1), at: 0.005).send == nil)
        #expect(c.offer(m(2), at: 0.010).send == nil)
        #expect(c.dueTime == 0.016)
        #expect(c.due(at: 0.015) == nil)
        #expect(c.due(at: 0.016) == m(2))
        #expect(c.held == nil)
        // a move far enough from the last sent goes out at once
        #expect(c.offer(m(3), at: 0.040).send == m(3))
    }

    @Test func coalescerFlushesTheHeldMoveBeforeUp() {
        var c = SimHIDCoalescer()
        _ = c.offer(.touch(phase: .down, x: 0, y: 0), at: 0)
        _ = c.offer(.touch(phase: .move, x: 0, y: 7), at: 0.004)
        let r = c.offer(.touch(phase: .up, x: 0, y: 9), at: 0.008)
        #expect(r.flushed == .touch(phase: .move, x: 0, y: 7))
        #expect(r.send == .touch(phase: .up, x: 0, y: 9))
        #expect(c.held == nil)
    }

    // MARK: pump

    /// Fake send (completions held until `complete`), fake timers on a fake clock.
    final class Rig {
        var t = 0.0, seq = 0
        var timers: [(at: Double, seq: Int, fire: () -> Void)] = []
        var sent: [SimHIDEvent] = []
        var completions: [() -> Void] = []
        var out: [SimHIDReply] = []
        var exits: [Int32] = []
        lazy var pump = SimHIDPump(
            send: { [unowned self] e, done in sent.append(e); completions.append(done) },
            after: { [unowned self] d, fire in seq += 1; timers.append((t + d, seq, fire)) },
            now: { [unowned self] in t },
            write: { [unowned self] in out.append($0) },
            exit: { [unowned self] in exits.append($0) })

        func feed(_ e: SimHIDEvent) throws { pump.line(try JSONEncoder().encode(e)) }
        func complete(_ i: Int) { completions[i]() }
        func advance(_ d: Double) {
            t += d
            while let i = timers.indices.filter({ timers[$0].at <= t }).min(by: { (timers[$0].at, timers[$0].seq) < (timers[$1].at, timers[$1].seq) }) {
                timers.remove(at: i).fire()
            }
        }
    }

    @Test func okOnlyAfterTheSendCompletes() throws {
        let r = Rig()
        try r.feed(.touch(phase: .down, x: 1, y: 1))
        #expect(r.sent.count == 1)
        #expect(r.out.isEmpty)   // written, not completed
        r.complete(0)
        #expect(r.out == [.ok])
    }

    @Test func aSendThatNeverCompletesIsWedged() throws {
        let r = Rig()
        try r.feed(.touch(phase: .down, x: 1, y: 1))
        try r.feed(.touch(phase: .up, x: 1, y: 1))
        r.complete(1)   // the later one completes; the first never does: nothing goes out of order
        #expect(r.out.isEmpty)
        r.advance(1.9)
        #expect(r.exits.isEmpty)
        r.advance(0.2)
        #expect(r.out == [.error("send-timeout"), .ok])
        #expect(r.exits == [SimHID.exitWedged])
        // finished: nothing more is sent or answered
        try r.feed(.touch(phase: .down, x: 1, y: 1))
        r.complete(0)
        #expect(r.sent.count == 2 && r.out.count == 2 && r.exits.count == 1)
    }

    @Test func eofWaitsForPendingCompletions() throws {
        let r = Rig()
        try r.feed(.touch(phase: .down, x: 1, y: 1))
        try r.feed(.touch(phase: .up, x: 1, y: 1))
        r.pump.eof()
        r.complete(0)
        #expect(r.exits.isEmpty)
        r.complete(1)
        #expect(r.out == [.ok, .ok])
        #expect(r.exits == [0])
    }

    @Test func eofExitsAfterTheGraceWithoutCompletion() throws {
        let r = Rig()
        try r.feed(.touch(phase: .down, x: 1, y: 1))
        r.pump.eof()
        r.advance(SimHID.eofGrace / 2)
        #expect(r.exits.isEmpty)
        r.advance(SimHID.eofGrace / 2)
        #expect(r.exits == [0])   // before the 2 s send timeout: an orderly exit, not a wedge
    }

    @Test func eofSendsTheHeldMoveFirst() throws {
        let r = Rig()
        try r.feed(.touch(phase: .down, x: 0, y: 0))
        try r.feed(.touch(phase: .move, x: 0, y: 5))   // held: 0 ms after the down
        #expect(r.sent.count == 1)
        r.pump.eof()
        #expect(r.sent.last == .touch(phase: .move, x: 0, y: 5))
        r.complete(0); r.complete(1)
        #expect(r.out == [.ok, .ok] && r.exits == [0])
    }

    @Test func coalescedMovesAreAnsweredInOrderWithTheirSuccessor() throws {
        let r = Rig()
        try r.feed(.touch(phase: .down, x: 0, y: 0))
        r.complete(0)
        r.advance(0.004)
        try r.feed(.touch(phase: .move, x: 0, y: 1))
        try r.feed(.touch(phase: .move, x: 0, y: 2))
        #expect(r.sent.count == 1)
        r.advance(0.02)   // past 16 ms after the down: the held move goes, the last one wins
        #expect(r.sent == [.touch(phase: .down, x: 0, y: 0), .touch(phase: .move, x: 0, y: 2)])
        try r.feed(.touch(phase: .move, x: 0, y: 3))   // held again
        try r.feed(.touch(phase: .up, x: 0, y: 4))     // flushes it before the up
        #expect(r.sent.suffix(2) == [.touch(phase: .move, x: 0, y: 3), .touch(phase: .up, x: 0, y: 4)])
        r.complete(1); r.complete(2); r.complete(3)
        #expect(r.out == [.ok, .ok, .ok, .ok, .ok])   // one per stdin line
    }

    @Test func aBadLineIsAnsweredWithAnError() {
        let r = Rig()
        r.pump.line(Data("nope".utf8))
        #expect(r.out == [.error("bad-event")] && r.sent.isEmpty)
    }

    // MARK: bundle

    /// scripts/bundle-app.sh builds collie-simhid and copies it to Contents/Helpers; the helper signature check covers it.
    @Test func bundleCopiesTheHelperAndTheSignatureCheckIncludesIt() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sh = try String(contentsOf: root.appendingPathComponent("scripts/bundle-app.sh"), encoding: .utf8)
        #expect(sh.contains("for p in CollieApp collied collie collie-ctty collie-simhid CollieSimScreen CollieEmuScreen; do"))
        #expect(sh.contains(#"cp "$BIN/collied" "$BIN/collie" "$BIN/collie-ctty" "$BIN/collie-simhid" "$APP/Contents/Helpers/""#))
        let sig = try String(contentsOf: root.appendingPathComponent("Sources/CollieCore/CodeSignature.swift"), encoding: .utf8)
        #expect(sig.contains(#"["collied", "collie", "collie-ctty", "collie-simhid"].allSatisfy"#))
        let pkg = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        #expect(pkg.contains(#".executableTarget(name: "collie-simhid", dependencies: ["CollieDevice"])"#))
    }
}
