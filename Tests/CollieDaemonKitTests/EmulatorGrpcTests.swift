import Testing
import Foundation
import Synchronization
import GRPCCore
import GRPCInProcessTransport
import GRPCProtobuf
import SwiftProtobuf
import CollieCore
import CollieDevice
import CollieEmulatorGrpc
@testable import CollieDaemonKit

// de-3: Android emulator screen and input over the emulator's gRPC, with scrcpy as the fallback.

/// A viewer that records what the session sends it, in order.
private final class Recorder: DeviceViewer {
    let frames: AsyncStream<StreamFrame>
    private let c: AsyncStream<StreamFrame>.Continuation
    init() { (frames, c) = AsyncStream.makeStream(of: StreamFrame.self) }
    func send(_ line: Data) { if let f = try? JSONDecoder().decode(StreamFrame.self, from: line.dropLast()) { c.yield(f) } }
    func send(_ f: StreamFrame) { c.yield(f) }
    var queuedBytes: Int { 0 }
    func closeAfterFlush() { c.finish() }
    func inputQueued(_ n: Int) {}
    func inputDone(_ n: Int) {}
}

/// The next `n` frames (fewer if the viewer was closed).
private func next(_ it: inout AsyncStream<StreamFrame>.Iterator, _ n: Int) async -> [StreamFrame] {
    var got: [StreamFrame] = []
    while got.count < n, let f = await it.next() { got.append(f) }
    return got
}

/// The scrcpy session an `EmulatorSession` falls back to: it tells a joining viewer so (a marker frame), records input.
private final class FakeFallback: ViewerSession {
    let panel = UUID()
    let inputs = Mutex<[Data]>([])
    let ends = Mutex(0)
    let onEnd: @Sendable () -> Void
    static let joined = StreamFrame.deviceStatus(state: "fake-scrcpy-joined", message: nil)
    init(onEnd: @escaping @Sendable () -> Void) { self.onEnd = onEnd }
    var isEnded: Bool { ends.withLock { $0 > 0 } }
    var viewerCount: Int { 1 }
    var pid: pid_t? { nil }
    var cleanup: Task<Void, Never>? { nil }
    func join(_ c: any DeviceViewer) -> Bool { c.send(Self.joined); return true }
    func leave(_ c: any DeviceViewer) -> Int { 0 }
    func input(_ d: Data, from c: any DeviceViewer) { inputs.withLock { $0.append(d) } }
    func end(_ st: String, _ message: String?) { ends.withLock { $0 += 1 } }
}

/// Holds the fallbacks made, so a test can look at them.
private final class Fallbacks: Sendable {
    let made = Mutex<[FakeFallback]>([])
    var make: @Sendable (_ onEnd: @escaping @Sendable () -> Void) -> any ViewerSession {
        { [self] onEnd in let f = FakeFallback(onEnd: onEnd); made.withLock { $0.append(f) }; return f }
    }
    var first: FakeFallback? { made.withLock { $0.first } }
}

private struct Boom: Error, CustomStringConvertible { var description: String { "boom" } }

/// An emulator link without gRPC: a size (or an error), some PNGs, then held open, ended or dropped.
private final class FakeLink: EmulatorLink {
    enum After: Sendable { case hold, drop }
    let size: Result<(width: Int, height: Int), Boom>
    let pngs: [Data]
    let after: After
    let inputs: AsyncStream<EmulatorInputEvent>
    private let inputsC: AsyncStream<EmulatorInputEvent>.Continuation
    private let hold: AsyncStream<Void>
    private let holdC: AsyncStream<Void>.Continuation
    let closed = Mutex(false)
    init(size: Result<(width: Int, height: Int), Boom> = .success((1440, 3040)), pngs: [Data] = [], after: After = .hold) {
        self.size = size; self.pngs = pngs; self.after = after
        (inputs, inputsC) = AsyncStream.makeStream(of: EmulatorInputEvent.self)
        (hold, holdC) = AsyncStream.makeStream(of: Void.self)
    }
    func screenSize() async throws -> (width: Int, height: Int) { try size.get() }
    func screenshots(width: UInt32, _ each: @escaping @Sendable (Data) async -> Void) async throws {
        for p in pngs { await each(p) }
        if after == .drop { throw Boom() }
        for await _ in hold {}   // until closed or cancelled
    }
    func input(_ events: AsyncStream<EmulatorInputEvent>) async throws { for await e in events { inputsC.yield(e) } }
    func close() { closed.withLock { $0 = true }; holdC.finish() }
}

private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
private let grpcStreaming = StreamFrame.deviceStatus(state: "streaming", message: nil, transport: "grpc")
private let grpcConnecting = StreamFrame.deviceStatus(state: "connecting", message: nil, transport: "grpc")

private func isScrcpyStatus(_ f: StreamFrame) -> String? {
    if case .deviceStatus(let st, let m, let t) = f, st == "connecting", t == "scrcpy" { m ?? "" } else { nil }
}

/// A temp dir with discovery files: name → contents.
private func discoveryDir(_ files: [String: String]) throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("collie-avd-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    for (n, c) in files { try c.write(to: d.appendingPathComponent(n), atomically: true, encoding: .utf8) }
    return d
}

private let iniWithToken = "emulator.version=36.5.10.0\nport.serial=5554\nport.adb=5555\ngrpc.port=8554\ngrpc.token=s3cret\ngrpc.jwks=/x/jwks\n"

// MARK: in-process emulator (only the three methods the panel uses)

private final class FakeEmulator: RegistrableRPCService, Sendable {
    let auth = Mutex<[String]>([])
    let inputs: AsyncStream<EmulatorInputEvent>
    private let inputsC: AsyncStream<EmulatorInputEvent>.Continuation
    let pngs: [Data]
    private let hold: AsyncStream<Void>
    let holdC: AsyncStream<Void>.Continuation
    init(pngs: [Data]) {
        self.pngs = pngs
        (inputs, inputsC) = AsyncStream.makeStream(of: EmulatorInputEvent.self)
        (hold, holdC) = AsyncStream.makeStream(of: Void.self)
    }
    private func saw(_ m: Metadata) { auth.withLock { $0 += m[stringValues: "authorization"].map { $0 } } }

    func registerMethods<Transport: ServerTransport>(with router: inout RPCRouter<Transport>) {
        typealias M = Android_Emulation_Control_EmulatorController.Method
        router.registerHandler(forMethod: M.getStatus.descriptor, deserializer: ProtobufDeserializer<Google_Protobuf_Empty>(),
                               serializer: ProtobufSerializer<Android_Emulation_Control_EmulatorStatus>()) { [self] req, _ in
            saw(req.metadata)
            var st = Android_Emulation_Control_EmulatorStatus()
            st.hardwareConfig.entry = [("hw.lcd.width", "1440"), ("hw.lcd.height", "3040"), ("hw.ramSize", "2048")].map {
                var e = Android_Emulation_Control_Entry(); e.key = $0.0; e.value = $0.1; return e
            }
            return StreamingServerResponse(single: ServerResponse(message: st))
        }
        router.registerHandler(forMethod: M.streamScreenshot.descriptor, deserializer: ProtobufDeserializer<Android_Emulation_Control_ImageFormat>(),
                               serializer: ProtobufSerializer<Android_Emulation_Control_Image>()) { [self] req, _ in
            saw(req.metadata)
            let hold = hold, pngs = pngs
            return StreamingServerResponse(of: Android_Emulation_Control_Image.self) { w in
                var empty = Android_Emulation_Control_Image()   // the emulator's first image may be empty
                empty.format.format = .png
                try await w.write(empty)
                for p in pngs {
                    var img = Android_Emulation_Control_Image()
                    img.format.format = .png; img.format.width = 360; img.format.height = 760; img.image = p
                    try await w.write(img)
                }
                for await _ in hold {}
                return [:]
            }
        }
        router.registerHandler(forMethod: M.streamInputEvent.descriptor, deserializer: ProtobufDeserializer<EmulatorInputEvent>(),
                               serializer: ProtobufSerializer<Google_Protobuf_Empty>()) { [self] req, _ in
            saw(req.metadata)
            for try await e in req.messages { inputsC.yield(e) }
            return StreamingServerResponse(single: ServerResponse(message: Google_Protobuf_Empty()))
        }
    }
}

@Suite struct EmulatorGrpcTests {
    // MARK: discovery

    @Test func discoveryFindsPortAndToken() throws {
        let d = try discoveryDir(["pid_4242.ini": iniWithToken, "pid_77.ini": "port.serial=5556\ngrpc.port=8556\ngrpc.token=other\n"])
        defer { try? FileManager.default.removeItem(at: d) }
        #expect(EmulatorDiscovery.find(serial: "emulator-5554", dirs: [d], alive: { _ in true })
                == .grpc(EmulatorEndpoint(port: 8554, token: "s3cret")))
        #expect(EmulatorDiscovery.find(serial: "emulator-5556", dirs: [URL(fileURLWithPath: "/nonexistent"), d], alive: { _ in true })
                == .grpc(EmulatorEndpoint(port: 8556, token: "other")))
    }

    @Test func discoveryWithoutFileIsScrcpy() throws {
        let d = try discoveryDir([:]); defer { try? FileManager.default.removeItem(at: d) }
        guard case .noGrpc(let why) = EmulatorDiscovery.find(serial: "emulator-5554", dirs: [d], alive: { _ in true }) else {
            Issue.record("expected scrcpy"); return
        }
        #expect(why.contains("5554"))
    }

    @Test func discoveryWrongPortIsScrcpy() throws {
        let d = try discoveryDir(["pid_4242.ini": iniWithToken]); defer { try? FileManager.default.removeItem(at: d) }
        guard case .noGrpc = EmulatorDiscovery.find(serial: "emulator-5560", dirs: [d], alive: { _ in true }) else {
            Issue.record("a file of another console port must not match"); return
        }
    }

    @Test func discoveryDeadProcessIsScrcpy() throws {
        let d = try discoveryDir(["pid_4242.ini": iniWithToken]); defer { try? FileManager.default.removeItem(at: d) }
        var asked: [pid_t] = []
        let r = EmulatorDiscovery.find(serial: "emulator-5554", dirs: [d], alive: { asked.append($0); return false })
        #expect(asked == [4242])
        guard case .noGrpc(let why) = r else { Issue.record("a dead emulator's file must not be used"); return }
        #expect(why.contains("4242"))
        #expect(EmulatorDiscovery.alive(getpid()))
    }

    @Test func discoveryWithoutTokenOrGrpcPortIsScrcpy() throws {
        let d = try discoveryDir(["pid_1.ini": "port.serial=5554\ngrpc.port=8554\ngrpc.jwks=/x/jwks\n",   // command line: JWT
                                  "pid_2.ini": "port.serial=5556\nport.adb=5557\n"])                        // no -grpc at all
        defer { try? FileManager.default.removeItem(at: d) }
        guard case .noGrpc(let jwt) = EmulatorDiscovery.find(serial: "emulator-5554", dirs: [d], alive: { _ in true }),
              case .noGrpc(let none) = EmulatorDiscovery.find(serial: "emulator-5556", dirs: [d], alive: { _ in true }) else {
            Issue.record("expected scrcpy for both"); return
        }
        #expect(jwt.contains("JWT"))
        #expect(none.contains("without gRPC"))
    }

    @Test func physicalDeviceIsNotAnEmulator() throws {
        let d = try discoveryDir(["pid_4242.ini": iniWithToken]); defer { try? FileManager.default.removeItem(at: d) }
        #expect(EmulatorDiscovery.find(serial: "R58M12ABCDE", dirs: [d], alive: { _ in true }) == .notEmulator)
        #expect(EmulatorDiscovery.find(serial: "192.168.0.7:5555", dirs: [d], alive: { _ in true }) == .notEmulator)
        #expect(EmulatorDiscovery.defaultDirs(home: "/Users/u", tmp: "/tmp/x/").map(\.path)
                == ["/Users/u/Library/Caches/TemporaryItems/avd/running", "/tmp/x/avd/running", "/Users/u/.android/avd/running"])
    }

    // MARK: scrcpy control messages → InputEvent

    @Test func touchTranslatesAndScalesToDevicePixels() {
        let screen = (width: 1440, height: 3040)
        let msgs = Scrcpy.touch(.down, x: 360, y: 760, width: 720, height: 1520) + Scrcpy.touch(.move, x: 362, y: 800, width: 720, height: 1520)
            + Scrcpy.touch(.up, x: 362, y: 800, width: 720, height: 1520)
        let ev = EmulatorInput.events(msgs, screen: screen)
        #expect(ev.map { $0.touchEvent.touches.map { [$0.x, $0.y, $0.pressure] } } == [[[720, 1520, 1]], [[724, 1600, 1]], [[724, 1600, 0]]])
        // rotated: the message is landscape, the device's size follows it
        let land = EmulatorInput.events(Scrcpy.touch(.down, x: 1520, y: 360, width: 1520, height: 720), screen: screen)
        #expect(land.first?.touchEvent.touches.first.map { [$0.x, $0.y] } == [3040, 720])
    }

    @Test func keysTextBackAndScrollTranslate() {
        let msgs = Scrcpy.key(.down, keycode: 3) + Scrcpy.key(.up, keycode: 3) + Scrcpy.backOrScreenOn(.down) + Scrcpy.backOrScreenOn(.up)
            + Scrcpy.text("olá") + Scrcpy.key(.down, keycode: 9999) + Scrcpy.key(.down, keycode: 187)
            + Scrcpy.scroll(x: 1, y: 2, width: 10, height: 10, h: 0, v: 16)
        let ev = EmulatorInput.events(msgs, screen: (1440, 3040))
        #expect(ev.count == 7, "\(ev)")   // the unknown keycode is dropped
        guard ev.count == 7 else { return }
        #expect([0, 1, 2, 3].map { ev[$0].keyEvent.key } == ["GoHome", "GoHome", "GoBack", "GoBack"])
        #expect([0, 1, 2, 3].map { ev[$0].keyEvent.eventType } == [.keydown, .keyup, .keydown, .keyup])
        #expect(ev[4].keyEvent.text == "olá")
        #expect(ev[5].keyEvent.key == "AppSwitch")
        #expect(ev[6].wheelEvent.dy == 120 && ev[6].wheelEvent.dx == 0)
        // the reset-video message and a cut message stop the walk without inventing events
        #expect(EmulatorInput.events(Scrcpy.resetVideo(), screen: (1, 1)).isEmpty)
        #expect(EmulatorInput.events(Scrcpy.touch(.down, x: 1, y: 1, width: 2, height: 2).prefix(20), screen: (1, 1)).isEmpty)
    }

    // MARK: session

    @Test func pngFramesBecomeImageFramesAndInputGoesToTheStream() async {
        let link = FakeLink(pngs: [png, png + Data([9])])
        let fbs = Fallbacks()
        let s = EmulatorSession(panel: UUID(), link: link, makeFallback: fbs.make, onEnd: { _ in })
        let v = Recorder(); var it = v.frames.makeAsyncIterator()
        #expect(s.join(v))
        s.start()
        #expect(await next(&it, 5) == [grpcConnecting, .videoMeta(width: 1440, height: 3040), grpcStreaming, .image(png), .image(png + Data([9]))])
        #expect(s.transport == "grpc")
        // a viewer joining mid-stream gets the size, the status and the last image at once
        let late = Recorder(); var lateIt = late.frames.makeAsyncIterator()
        #expect(s.join(late))
        #expect(await next(&lateIt, 3) == [.videoMeta(width: 1440, height: 3040), grpcStreaming, .image(png + Data([9]))])
        s.input(Scrcpy.touch(.down, x: 1440, y: 3040, width: 1440, height: 3040) + Scrcpy.text("a"), from: v)
        var inputs = link.inputs.makeAsyncIterator()
        let first = await inputs.next(), second = await inputs.next()
        #expect(first?.touchEvent.touches.first?.x == 1440)
        #expect(second?.keyEvent.text == "a")
        s.end("ended", "Panel closed")
        #expect(await next(&it, 1) == [.deviceStatus(state: "ended", message: "Panel closed", transport: "grpc")])
        #expect(link.closed.withLock { $0 })
        #expect(fbs.first == nil, "a clean end is not a fallback")
    }

    @Test func startFailureFallsBackToScrcpy() async {
        let fbs = Fallbacks()
        let s = EmulatorSession(panel: UUID(), link: FakeLink(size: .failure(Boom())), makeFallback: fbs.make, onEnd: { _ in })
        let v = Recorder(); var it = v.frames.makeAsyncIterator()
        #expect(s.join(v))
        s.start()
        let got = await next(&it, 3)
        #expect(got.first == grpcConnecting)
        #expect(got.dropFirst().first.flatMap(isScrcpyStatus)?.contains("boom") == true, "\(got)")
        #expect(got.last == FakeFallback.joined)
        #expect(s.transport == "scrcpy")
        // input and new viewers now go to scrcpy
        s.input(Scrcpy.key(.down, keycode: 3), from: v)
        #expect(fbs.first?.inputs.withLock { $0 } == [Scrcpy.key(.down, keycode: 3)])
        let late = Recorder(); var lateIt = late.frames.makeAsyncIterator()
        #expect(s.join(late))
        let lateGot = await next(&lateIt, 2)
        #expect(lateGot.first.flatMap(isScrcpyStatus) != nil && lateGot.last == FakeFallback.joined)
    }

    @Test func dropMidStreamFallsBackToScrcpyOnce() async {
        let link = FakeLink(pngs: [png], after: .drop)
        let fbs = Fallbacks()
        let ended = Mutex(0)
        let s = EmulatorSession(panel: UUID(), link: link, makeFallback: fbs.make, onEnd: { _ in ended.withLock { $0 += 1 } })
        let v = Recorder(); var it = v.frames.makeAsyncIterator()
        #expect(s.join(v))
        s.start()
        let got = await next(&it, 6)
        #expect(Array(got.prefix(4)) == [grpcConnecting, .videoMeta(width: 1440, height: 3040), grpcStreaming, .image(png)])
        #expect(got.count == 6 && got[4...].first.flatMap(isScrcpyStatus)?.contains("dropped") == true, "\(got)")
        #expect(got.last == FakeFallback.joined)
        #expect(fbs.made.withLock { $0.count } == 1)
        #expect(link.closed.withLock { $0 })
        // the scrcpy session's own end ends the emulator session (and the service forgets it)
        fbs.first?.onEnd()
        #expect(s.isEnded)
        #expect(ended.withLock { $0 } == 1)
        s.end("ended", nil)
        #expect(fbs.first?.ends.withLock { $0 } == 1, "the end reaches the (idempotent) scrcpy session once, not again")
    }

    @Test func emulatorWithoutGrpcStaysOnScrcpyWithTheReason() async {
        let fbs = Fallbacks()
        let s = EmulatorSession(panel: UUID(), link: nil, noLinkReason: "emulator gRPC wants JWT: scrcpy", makeFallback: fbs.make, onEnd: { _ in })
        let v = Recorder(); var it = v.frames.makeAsyncIterator()
        #expect(s.join(v))
        s.start()
        let got = await next(&it, 3)
        #expect(got.dropFirst().first.flatMap(isScrcpyStatus) == "emulator gRPC wants JWT: scrcpy", "\(got)")
        #expect(got.last == FakeFallback.joined)
        #expect(s.transport == "scrcpy")
    }

    // MARK: the real client against an in-process emulator

    @Test func grpcLinkSendsTheTokenAndStreamsImagesAndInput() async throws {
        let emu = FakeEmulator(pngs: [png])
        let inproc = InProcessTransport()
        let server = GRPCServer(transport: inproc.server, services: [emu])
        let serving = Task { try await server.serve() }
        defer { emu.holdC.finish(); server.beginGracefulShutdown(); serving.cancel() }
        let link = EmulatorGrpcLink(transport: inproc.client, token: "s3cret")
        let fbs = Fallbacks()
        let s = EmulatorSession(panel: UUID(), link: link, makeFallback: fbs.make, onEnd: { _ in })
        let v = Recorder(); var it = v.frames.makeAsyncIterator()
        #expect(s.join(v))
        s.start()
        // the empty first image is skipped; the PNG is passed through untouched
        #expect(await next(&it, 4) == [grpcConnecting, .videoMeta(width: 1440, height: 3040), grpcStreaming, .image(png)])
        s.input(Scrcpy.touch(.down, x: 10, y: 20, width: 1440, height: 3040), from: v)
        var inputs = emu.inputs.makeAsyncIterator()
        let e = await inputs.next()
        #expect(e?.touchEvent.touches.first.map { [$0.x, $0.y, $0.pressure] } == [10, 20, 1])
        #expect(emu.auth.withLock { $0 } == ["Bearer s3cret", "Bearer s3cret", "Bearer s3cret"])   // status, screen, input
        s.end("ended", nil)
        #expect(fbs.first == nil)
    }

    @Test func imageFrameRoundTrips() throws {
        for f: StreamFrame in [.image(png), .deviceStatus(state: "connecting", message: "why", transport: "scrcpy"),
                               .deviceStatus(state: "streaming", message: nil)] {
            #expect(try JSONDecoder().decode(StreamFrame.self, from: f.line.dropLast()) == f)
        }
        #expect(String(decoding: StreamFrame.deviceStatus(state: "streaming", message: nil).line, as: UTF8.self).contains("transport") == false)
    }
}
