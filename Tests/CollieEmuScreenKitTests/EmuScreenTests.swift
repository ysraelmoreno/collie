import Foundation
@preconcurrency import IOSurface
import Synchronization
import Testing
import CollieDevice
import CollieEmulatorGrpc
import CollieEmuScreenXPC
@testable import CollieEmuScreenKit

// de-6a: CollieEmuScreen.xpc's logic with a fake gRPC link and real (small) IOSurfaces: no emulator, no real clock.

private struct Boom: Error {}

/// The emulator side: the test pushes frames, ends or fails the screen stream, and reads what reached the input stream.
private final class FakeLink: EmulatorLink {
    enum Screen { case frame(EmulatorRawFrame), fail }
    let size: (width: Int, height: Int)?
    let closes = Mutex(0)
    let widths = Mutex<[UInt32]>([])
    let screen: AsyncStream<Screen>, push: AsyncStream<Screen>.Continuation
    let inputs: AsyncStream<EmulatorInputEvent>, gotInput: AsyncStream<EmulatorInputEvent>.Continuation
    /// "screen-open", "delivered" (after each frame), "screen-done", "input-done"
    let log: AsyncStream<String>, note: AsyncStream<String>.Continuation

    init(size: (width: Int, height: Int)? = (1080, 2400)) {
        self.size = size
        (screen, push) = AsyncStream.makeStream(of: Screen.self)
        (inputs, gotInput) = AsyncStream.makeStream(of: EmulatorInputEvent.self)
        (log, note) = AsyncStream.makeStream(of: String.self)
    }

    func screenSize() async throws -> (width: Int, height: Int) {
        guard let size else { throw Boom() }
        return size
    }
    func screenshots(width: UInt32, _ each: @escaping @Sendable (Data) async -> Void) async throws {}
    func rawScreenshots(width: UInt32, _ each: @escaping @Sendable (EmulatorRawFrame) async -> Void) async throws {
        widths.withLock { $0.append(width) }
        note.yield("screen-open")
        defer { note.yield("screen-done") }
        for await s in screen {   // ends on cancellation
            switch s {
            case .frame(let f): await each(f); note.yield("delivered")
            case .fail: throw Boom()
            }
        }
    }
    func input(_ events: AsyncStream<EmulatorInputEvent>) async throws {
        for await e in events { gotInput.yield(e) }
        note.yield("input-done")
    }
    func close() { closes.withLock { $0 += 1 } }
}

/// The app side: every call, in order.
private final class Sink: EmuScreenSink {
    enum Call: Equatable { case surfaces(Int, Int), frame(Int), ended(String) }
    let calls: AsyncStream<Call>, c: AsyncStream<Call>.Continuation
    let made = Mutex<[IOSurface]>([])
    init() { (calls, c) = AsyncStream.makeStream(of: Call.self) }
    func surfaces(_ first: IOSurface, _ second: IOSurface) {
        made.withLock { $0 = [first, second] }
        c.yield(.surfaces(first.width, first.height))
    }
    func frame(_ index: Int) { c.yield(.frame(index)) }
    func ended(_ reason: String) { c.yield(.ended(reason)) }
}

private func next<T>(_ it: inout AsyncStream<T>.Iterator, _ n: Int = 1) async -> [T] {
    var got: [T] = []
    while got.count < n, let x = await it.next() { got.append(x) }
    return got
}

/// `w`×`h` RGB888, pixel i = (i, 2i, 3i) mod 256.
private func rgb(_ w: Int, _ h: Int, fill: UInt8? = nil) -> EmulatorRawFrame {
    var px: [UInt8] = []
    for i in 0..<w * h {
        if let fill { px += [fill, fill, fill] } else { px += [UInt8(i % 256), UInt8(2 * i % 256), UInt8(3 * i % 256)] }
    }
    return EmulatorRawFrame(width: w, height: h, bytesPerPixel: 3, pixels: Data(px))
}

/// BGRA bytes of pixel (x, y).
private func pixel(_ s: IOSurface, _ x: Int, _ y: Int) -> [UInt8] {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    let p = s.baseAddress.advanced(by: y * s.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
    return [p[0], p[1], p[2], p[3]]
}

private final class Clock: Sendable {
    let t = Mutex(Duration.zero)
    func advance(_ ms: Int) { t.withLock { $0 += .milliseconds(ms) } }
}

private func server(_ sink: Sink, link: FakeLink? = FakeLink(), clock: Clock = Clock(),
                    found: EmulatorDiscovery.Found = .grpc(EmulatorEndpoint(port: 8554, token: "t")),
                    discover: EmuScreenServer.Discover? = nil,
                    proto: (fields: Set<String>, methods: Set<String>)? = nil,
                    makeSurface: (@Sendable (Int, Int) -> IOSurface?)? = nil) -> EmuScreenServer {
    let all = (fields: Set(EmuScreenCheck.fields), methods: Set(EmuScreenCheck.methods))
    return EmuScreenServer(sink: sink, discover: discover ?? { _ in found },
                           connect: { _ in guard let link else { throw Boom() }; return link },
                           proto: proto ?? all,
                           makeSurface: makeSurface ?? { FrameWriter.makeSurface(width: $0, height: $1) },
                           now: { clock.t.withLock { $0 } })
}

@Suite struct EmuScreenTests {
    // MARK: frame → IOSurface

    @Test func rawFramesBecomeBGRAWithTheirSizeAndRows() throws {
        let s = try #require(FrameWriter.makeSurface(width: 3, height: 2))
        #expect(s.width == 3 && s.height == 2 && s.bytesPerRow >= 12)
        #expect(FrameWriter.write(rgb(3, 2), into: s))
        #expect(pixel(s, 0, 0) == [0, 0, 0, 255])
        #expect(pixel(s, 2, 0) == [6, 4, 2, 255])     // i = 2: R 2, G 4, B 6 → B G R A
        #expect(pixel(s, 1, 1) == [12, 8, 4, 255])    // i = 4: the second row starts at the surface's own row stride
        // RGBA8888, with each row padded by 4 bytes
        let rgba = Data([1, 2, 3, 9, 4, 5, 6, 9, 7, 8, 9, 9, 0, 0, 0, 0,
                         10, 11, 12, 9, 13, 14, 15, 9, 16, 17, 18, 9, 0, 0, 0, 0])
        #expect(FrameWriter.write(EmulatorRawFrame(width: 3, height: 2, bytesPerPixel: 4, pixels: rgba), into: s))
        #expect(pixel(s, 1, 0) == [6, 5, 4, 9] && pixel(s, 2, 1) == [18, 17, 16, 9])
    }

    @Test func aFrameThatDoesNotFitWritesNothing() throws {
        let s = try #require(FrameWriter.makeSurface(width: 3, height: 2))
        #expect(!FrameWriter.write(rgb(2, 2), into: s))                                                  // other size
        #expect(!FrameWriter.write(EmulatorRawFrame(width: 3, height: 2, bytesPerPixel: 3, pixels: Data(count: 7)), into: s))
        #expect(!FrameWriter.write(EmulatorRawFrame(width: 3, height: 2, bytesPerPixel: 2, pixels: Data(count: 12)), into: s))
    }

    // MARK: surfaces and flow control

    @Test func twoSurfacesAlternateAndTheShownOneIsNeverWritten() async throws {
        let sink = Sink(), link = FakeLink(), s = server(sink, link: link)
        var calls = sink.calls.makeAsyncIterator()
        #expect(try await s.attach(serial: "emulator-5554", widthPx: 300) == (1080, 2400))
        link.push.yield(.frame(rgb(2, 2, fill: 10)))
        #expect(await next(&calls, 2) == [.surfaces(2, 2), .frame(0)])
        s.consumed(0)                                   // the app shows 0
        link.push.yield(.frame(rgb(2, 2, fill: 20)))
        #expect(await next(&calls) == [.frame(1)])
        let surf = sink.made.withLock { $0 }
        #expect(pixel(surf[0], 0, 0)[0] == 10 && pixel(surf[1], 0, 0)[0] == 20)
        s.consumed(1)
        link.push.yield(.frame(rgb(2, 2, fill: 30)))
        #expect(await next(&calls) == [.frame(0)])
        #expect(pixel(surf[1], 0, 0)[0] == 20, "the surface the app shows is not written")
        #expect(link.widths.withLock { $0 } == [300])
    }

    @Test func newSurfacesWhenTheFrameSizeChanges() async throws {
        let sink = Sink(), link = FakeLink(), s = server(sink, link: link)
        var calls = sink.calls.makeAsyncIterator()
        _ = try await s.attach(serial: "emulator-5554", widthPx: 4)
        link.push.yield(.frame(rgb(4, 8)))
        #expect(await next(&calls, 2) == [.surfaces(4, 8), .frame(0)])
        s.consumed(0)
        link.push.yield(.frame(rgb(8, 4)))   // rotated
        #expect(await next(&calls, 2) == [.surfaces(8, 4), .frame(0)])
        #expect(s.surfaces.map(\.width) == [8, 8])
    }

    @Test func everyFrameIsAnnouncedEvenWithoutASurface() async throws {
        let sink = Sink(), link = FakeLink(), s = server(sink, link: link, makeSurface: { _, _ in nil })
        var calls = sink.calls.makeAsyncIterator()
        _ = try await s.attach(serial: "emulator-5554", widthPx: 2)
        for _ in 0..<3 { link.push.yield(.frame(rgb(2, 2))) }
        #expect(await next(&calls, 3) == Array(repeating: .frame(EmuScreenXPC.noSurface), count: 3))
        // a broken frame (bytes do not fit) is announced the same way, never silently skipped
        let ok = Sink(), link2 = FakeLink(), s2 = server(ok, link: link2)
        var calls2 = ok.calls.makeAsyncIterator()
        _ = try await s2.attach(serial: "emulator-5554", widthPx: 2)
        link2.push.yield(.frame(EmulatorRawFrame(width: 2, height: 2, bytesPerPixel: 3, pixels: Data(count: 5))))
        #expect(await next(&calls2, 2) == [.surfaces(2, 2), .frame(EmuScreenXPC.noSurface)])
    }

    @Test func aLateAppGetsOnlyTheLastFrame() async throws {
        let sink = Sink(), link = FakeLink(), s = server(sink, link: link)
        var calls = sink.calls.makeAsyncIterator(), log = link.log.makeAsyncIterator()
        _ = try await s.attach(serial: "emulator-5554", widthPx: 2)
        link.push.yield(.frame(rgb(2, 2, fill: 1)))
        #expect(await next(&calls, 2) == [.surfaces(2, 2), .frame(0)])
        // not consumed: the next two overwrite surface 0 and send nothing
        link.push.yield(.frame(rgb(2, 2, fill: 2)))
        link.push.yield(.frame(rgb(2, 2, fill: 3)))
        #expect(await next(&log, 4) == ["screen-open", "delivered", "delivered", "delivered"])
        s.consumed(0)
        link.push.yield(.frame(rgb(2, 2, fill: 4)))
        #expect(await next(&calls) == [.frame(1)])     // no queued .frame(0)s came before it
        #expect(s.dropped == 2)
        let surf = sink.made.withLock { $0 }
        #expect(pixel(surf[0], 0, 0)[0] == 3, "surface 0 holds the last frame before the app took it")
    }

    // MARK: attach failures

    @Test func attachWithoutATokenRepliesWithTheReasonAndOpensNothing() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("emuscreen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "port.serial=5554\ngrpc.port=8554\ngrpc.jwks=/x\n".write(to: dir.appendingPathComponent("pid_42.ini"), atomically: true, encoding: .utf8)
        let sink = Sink(), link = FakeLink()
        let s = server(sink, link: link, discover: { EmulatorDiscovery.find(serial: $0, dirs: [dir], alive: { _ in true }) })
        let e = await #expect(throws: EmuScreenError.self) { try await s.attach(serial: "emulator-5554", widthPx: 300) }
        #expect(e?.message.contains("grpc.token") == true, "\(String(describing: e))")
        #expect(!s.isAttached && s.surfaces.isEmpty && link.widths.withLock { $0 }.isEmpty)
        let none = await #expect(throws: EmuScreenError.self) {
            try await server(Sink(), found: .notEmulator).attach(serial: "R58M12", widthPx: 1)
        }
        #expect(none?.message.contains("not an emulator") == true)
    }

    @Test func getStatusFailingRepliesWithTheReasonAndClosesTheLink() async {
        let sink = Sink(), link = FakeLink(size: nil), s = server(sink, link: link)
        let e = await #expect(throws: EmuScreenError.self) { try await s.attach(serial: "emulator-5554", widthPx: 300) }
        #expect(e?.message.hasPrefix("getStatus failed") == true)
        #expect(link.closes.withLock { $0 } == 1 && !s.isAttached && link.widths.withLock { $0 }.isEmpty)
        let c = await #expect(throws: EmuScreenError.self) { try await server(Sink(), link: nil).attach(serial: "emulator-5554", widthPx: 1) }
        #expect(c?.message.hasPrefix("gRPC client failed") == true)
    }

    @Test func theProtoCheckRefusesAMissingFieldListingEachName() async {
        #expect(EmuScreenCheck.run(fields: Set(EmuScreenCheck.fields), methods: Set(EmuScreenCheck.methods)) == nil)
        let link = FakeLink(), asked = Mutex(0)
        let s = server(Sink(), link: link, discover: { _ in asked.withLock { $0 += 1 }; return .notEmulator },
                       proto: (fields: ["format"], methods: ["getStatus", "streamScreenshot"]))
        let e = await #expect(throws: EmuScreenError.self) { try await s.attach(serial: "emulator-5554", widthPx: 1) }
        #expect(e?.message.contains("ImageFormat.width") == true && e?.message.contains("EmulatorController.streamInputEvent") == true)
        #expect(asked.withLock { $0 } == 0 && link.closes.withLock { $0 } == 0, "nothing looked up, nothing opened")
        // the generated code has every name used
        #expect(EmuScreenCheck.run(fields: EmulatorProto.imageFormatFields(), methods: EmulatorProto.methods()) == nil)
    }

    // MARK: input

    @Test func scrcpyTouchesAndKeysReachTheInputStreamTranslated() async throws {
        let link = FakeLink(size: (1440, 3040)), clock = Clock(), s = server(Sink(), link: link, clock: clock)
        _ = try await s.attach(serial: "emulator-5554", widthPx: 300)
        var got = link.inputs.makeAsyncIterator()
        s.input(Scrcpy.touch(.down, x: 360, y: 760, width: 720, height: 1520))
        clock.advance(20)
        s.input(Scrcpy.touch(.move, x: 362, y: 800, width: 720, height: 1520) + Scrcpy.touch(.up, x: 362, y: 800, width: 720, height: 1520))
        s.input(Scrcpy.key(.down, keycode: 3) + Scrcpy.key(.up, keycode: 3) + Scrcpy.text("olá"))
        let ev = await next(&got, 6)
        #expect(ev.prefix(3).map { $0.touchEvent.touches.map { [$0.x, $0.y, $0.pressure] } } == [[[720, 1520, 1]], [[724, 1600, 1]], [[724, 1600, 0]]])
        #expect(ev[3].keyEvent.key == "GoHome" && ev[3].keyEvent.eventType == .keydown && ev[4].keyEvent.eventType == .keyup)
        #expect(ev[5].keyEvent.text == "olá")
    }

    @Test func movesGoOutAtMostOneEvery16msAndTheUpIsNeverLost() async throws {
        let link = FakeLink(size: (100, 100)), clock = Clock(), s = server(Sink(), link: link, clock: clock)
        _ = try await s.attach(serial: "emulator-5554", widthPx: 100)
        var got = link.inputs.makeAsyncIterator()
        func touch(_ a: Scrcpy.Action, _ x: Int32) -> Data { Scrcpy.touch(a, x: x, y: 0, width: 100, height: 100) }
        s.input(touch(.down, 0))
        s.input(touch(.move, 1))            // t 0: the first move goes
        clock.advance(5); s.input(touch(.move, 2))    // held
        clock.advance(5); s.input(touch(.move, 3))    // replaces it
        clock.advance(10); s.input(touch(.move, 4))   // t 20: 16 ms after the last sent: goes, the held one is dropped
        clock.advance(1); s.input(touch(.move, 5))    // held...
        s.input(touch(.up, 6))                        // ...and goes out right before the up
        let ev = await next(&got, 5)
        #expect(ev.map { $0.touchEvent.touches[0].x } == [0, 1, 4, 5, 6])
        #expect(ev.map { $0.touchEvent.touches[0].pressure } == [1, 1, 1, 1, 0])
        // a key also flushes a held move first
        var c = MoveCoalescer()
        let down = EmulatorInput.events(touch(.down, 0), screen: (100, 100))[0], mv = EmulatorInput.events(touch(.move, 9), screen: (100, 100))[0]
        _ = c.push(down, at: .zero); _ = c.push(mv, at: .zero)
        #expect(c.push(mv, at: .milliseconds(1)).isEmpty)
        #expect(c.push(EmulatorInput.key("GoBack", down: true), at: .milliseconds(2)).count == 2)
    }

    // MARK: end

    @Test func detachCancelsTheStreamsAndClosesTheLinkOnce() async throws {
        let sink = Sink(), link = FakeLink(), s = server(sink, link: link)
        var log = link.log.makeAsyncIterator()
        _ = try await s.attach(serial: "emulator-5554", widthPx: 2)
        #expect(await next(&log) == ["screen-open"])
        link.push.yield(.frame(rgb(2, 2)))
        #expect(await next(&log) == ["delivered"])
        s.detach()
        #expect(Set(await next(&log, 2)) == ["screen-done", "input-done"])
        s.detach()
        #expect(link.closes.withLock { $0 } == 1 && !s.isAttached && s.surfaces.isEmpty)
        s.input(Scrcpy.key(.down, keycode: 3))   // after the end: dropped, nothing crashes
    }

    @Test func aDroppedStreamTellsTheAppOnceAndClosesTheLinkOnce() async throws {
        let sink = Sink(), link = FakeLink(), s = server(sink, link: link)
        var calls = sink.calls.makeAsyncIterator()
        _ = try await s.attach(serial: "emulator-5554", widthPx: 2)
        link.push.yield(.fail)
        let got = await next(&calls)
        guard case .ended(let why)? = got.first else { Issue.record("expected ended, got \(got)"); return }
        #expect(why.hasPrefix("gRPC dropped"))
        s.detach()
        #expect(link.closes.withLock { $0 } == 1 && !s.isAttached)
        // attaching again closes the first link (once) and streams on a new one
        let links = [FakeLink(), FakeLink()], n = Mutex(0)
        let s2 = EmuScreenServer(sink: Sink(), discover: { _ in .grpc(EmulatorEndpoint(port: 1, token: "t")) },
                                 connect: { _ in links[n.withLock { i in defer { i += 1 }; return i }] },
                                 proto: (Set(EmuScreenCheck.fields), Set(EmuScreenCheck.methods)), now: { .zero })
        _ = try await s2.attach(serial: "emulator-5554", widthPx: 2)
        _ = try await s2.attach(serial: "emulator-5554", widthPx: 2)
        #expect(links.map { $0.closes.withLock { $0 } } == [1, 0] && s2.isAttached)
    }
}
