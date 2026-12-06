import Accelerate
import Foundation
@preconcurrency import IOSurface
import Synchronization
import CollieEmulatorGrpc
import CollieEmuScreenXPC

// de-6a: every decision of CollieEmuScreen.xpc that a test can reach without an emulator: the start check, the frame into
// our IOSurfaces (two, alternating), the flow control, the input translation and its move pacing, the end. The gRPC is
// behind `EmulatorLink` (de-3); the service's Runtime.swift only wires the real link and the XPC proxy.

public struct EmuScreenError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// The names this service uses of the generated proto: a regenerated proto missing one = an error naming each, nothing opened.
public enum EmuScreenCheck {
    public static let fields = ["format", "width"]                                       // ImageFormat
    public static let methods = ["getStatus", "streamScreenshot", "streamInputEvent"]   // EmulatorController
    public static func run(fields have: Set<String>, methods rpc: Set<String>) -> EmuScreenError? {
        let missing = fields.filter { !have.contains($0) }.map { "ImageFormat.\($0)" }
                    + methods.filter { !rpc.contains($0) }.map { "EmulatorController.\($0)" }
        return missing.isEmpty ? nil : EmuScreenError("CollieEmuScreen: proto missing " + missing.joined(separator: ", "))
    }
}

/// A raw emulator frame into a BGRA IOSurface of the same size, by vImage (no per-pixel loop in Swift).
public enum FrameWriter {
    /// 'BGRA' (kCVPixelFormatType_32BGRA), what a CALayer shows as is.
    static let bgra: UInt32 = 0x4247_5241

    public static func makeSurface(width: Int, height: Int) -> IOSurface? {
        IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: bgra])
    }

    /// false: a frame whose size or byte count does not fit the surface (nothing written).
    public static func write(_ f: EmulatorRawFrame, into s: IOSurface) -> Bool {
        let bpp = f.bytesPerPixel
        guard bpp == 3 || bpp == 4, f.width > 0, f.height > 0, s.width == f.width, s.height == f.height,
              f.pixels.count % f.height == 0 else { return false }
        let row = f.pixels.count / f.height   // rows may come padded
        guard row >= f.width * bpp else { return false }
        guard s.lock(options: [], seed: nil) == KERN_SUCCESS else { return false }
        defer { s.unlock(options: [], seed: nil) }
        var dst = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(f.height), width: vImagePixelCount(f.width), rowBytes: s.bytesPerRow)
        let err: vImage_Error = f.pixels.withUnsafeBytes { raw in
            var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw.baseAddress), height: vImagePixelCount(f.height),
                                    width: vImagePixelCount(f.width), rowBytes: row)
            return bpp == 3 ? vImageConvert_RGB888toBGRA8888(&src, nil, 255, &dst, false, vImage_Flags(kvImageNoFlags))
                            : vImagePermuteChannels_ARGB8888(&src, &dst, [2, 1, 0, 3], vImage_Flags(kvImageNoFlags))
        }
        return err == kvImageNoError
    }
}

/// Touch moves at most one per `interval`: a move inside it is held (a newer one replaces it) and goes out with the next
/// event that is not a move, or the `up` (so the release is never lost and lands where the finger was). No timer: the
/// events' own pace drives it; the time comes from the caller's clock.
public struct MoveCoalescer: Sendable {
    public static let interval: Duration = .milliseconds(16)
    private var pressed = false
    private var lastMove: Duration?
    private var held: EmulatorInputEvent?
    public init() {}

    public mutating func push(_ e: EmulatorInputEvent, at t: Duration) -> [EmulatorInputEvent] {
        guard case .touchEvent(let te)? = e.type, let p = te.touches.first else { return flush() + [e] }   // key, text, wheel
        if p.pressure == 0 { pressed = false; lastMove = nil; return flush() + [e] }                       // up
        if !pressed { pressed = true; lastMove = nil; held = nil; return [e] }                             // down
        if let l = lastMove, t - l < Self.interval { held = e; return [] }                                 // move, too soon
        held = nil; lastMove = t
        return [e]
    }

    private mutating func flush() -> [EmulatorInputEvent] {
        defer { held = nil }
        return held.map { [$0] } ?? []
    }
}

/// Where the server sends what it makes (the XPC client proxy; tests: a recorder).
public protocol EmuScreenSink: AnyObject, Sendable {
    func surfaces(_ first: IOSurface, _ second: IOSurface)
    func frame(_ index: Int)
    func ended(_ reason: String)
}

/// One attached emulator: check → discovery → link → `getStatus` → the raw screen stream into two alternating IOSurfaces
/// (the one the app shows is never written) and one open input stream. Flow control: while the app has not consumed the
/// last notice, a new frame overwrites the ready surface and sends nothing (the last wins, no queue). Every frame is
/// announced, with a surface or `EmuScreenXPC.noSurface`. `detach` (or the stream's end) cancels the RPCs and closes the
/// link once; callbacks after it do nothing.
public final class EmuScreenServer: Sendable {
    public typealias Discover = @Sendable (String) -> EmulatorDiscovery.Found
    public typealias Connect = @Sendable (EmulatorEndpoint) throws -> any EmulatorLink

    private struct State {
        var generation = 0
        var link: (any EmulatorLink)?
        var size: (width: Int, height: Int)?
        var feed: AsyncStream<EmulatorInputEvent>.Continuation?
        var tasks: [Task<Void, Never>] = []
        var coalescer = MoveCoalescer()
        var surfaces: [IOSurface] = []   // none or two
        var inUse: Int?                   // the app shows it: never written
        var ready: Int?                   // announced, not consumed yet
        var dropped = 0
    }
    private let state = Mutex(State())
    private let sink: any EmuScreenSink
    private let discover: Discover
    private let connect: Connect
    private let proto: (fields: Set<String>, methods: Set<String>)
    private let makeSurface: @Sendable (Int, Int) -> IOSurface?
    private let now: @Sendable () -> Duration

    public init(sink: any EmuScreenSink, discover: @escaping Discover, connect: @escaping Connect,
                proto: (fields: Set<String>, methods: Set<String>) = (EmulatorProto.imageFormatFields(), EmulatorProto.methods()),
                makeSurface: @escaping @Sendable (Int, Int) -> IOSurface? = { FrameWriter.makeSurface(width: $0, height: $1) },
                now: @escaping @Sendable () -> Duration = { .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))) }) {
        self.sink = sink; self.discover = discover; self.connect = connect; self.proto = proto
        self.makeSurface = makeSurface; self.now = now
    }

    public var isAttached: Bool { state.withLock { $0.link != nil } }
    /// Frames overwritten before the app consumed them (flow control).
    public var dropped: Int { state.withLock { $0.dropped } }
    public var surfaces: [IOSurface] { state.withLock { $0.surfaces } }

    /// The device size in pixels once streaming; throws the reason with nothing open.
    public func attach(serial: String, widthPx: Int) async throws(EmuScreenError) -> (width: Int, height: Int) {
        detach()
        let gen = state.withLock { $0.generation }
        if let e = EmuScreenCheck.run(fields: proto.fields, methods: proto.methods) { throw e }
        let ep: EmulatorEndpoint
        switch discover(serial) {
        case .notEmulator: throw EmuScreenError("CollieEmuScreen: \(serial) is not an emulator")
        case .noGrpc(let why): throw EmuScreenError(why)
        case .grpc(let found): ep = found
        }
        let link: any EmulatorLink
        do { link = try connect(ep) } catch { throw EmuScreenError("gRPC client failed (\(error))") }
        let size: (width: Int, height: Int)
        do { size = try await link.screenSize() } catch {
            link.close()
            throw EmuScreenError("getStatus failed (\(String(describing: error).prefix(200)))")
        }
        let (events, feed) = AsyncStream.makeStream(of: EmulatorInputEvent.self)
        let live = state.withLock { s -> Bool in
            guard s.generation == gen else { return false }   // detached while starting
            s.link = link; s.size = size; s.feed = feed
            return true
        }
        guard live else { link.close(); throw EmuScreenError("CollieEmuScreen: detached while attaching") }
        let input = Task { _ = try? await link.input(events) }
        let deliver: @Sendable (EmulatorRawFrame) -> Void = { [weak self] f in self?.deliver(f, gen) }
        let end: @Sendable (String) -> Void = { [weak self] why in self?.end(gen, why) }
        let screen = Task {
            do {
                try await link.rawScreenshots(width: UInt32(max(1, widthPx))) { deliver($0) }
                end("gRPC screen stream ended")
            } catch {
                end("gRPC dropped (\(String(describing: error).prefix(200)))")
            }
        }
        let cancel = state.withLock { s -> Bool in
            guard s.generation == gen else { return true }
            s.tasks = [input, screen]
            return false
        }
        if cancel { input.cancel(); screen.cancel() }
        return size
    }

    private enum Out { case none, frame(Int, (IOSurface, IOSurface)?), dropped }

    func deliver(_ f: EmulatorRawFrame, _ gen: Int) {
        let out: Out = state.withLock { s in
            guard s.generation == gen, s.link != nil else { return .none }
            var made: (IOSurface, IOSurface)?
            if s.surfaces.first.map({ $0.width != f.width || $0.height != f.height }) ?? true {
                s.surfaces = []; s.inUse = nil; s.ready = nil
                if let a = makeSurface(f.width, f.height), let b = makeSurface(f.width, f.height) { s.surfaces = [a, b]; made = (a, b) }
            }
            guard s.surfaces.count == 2 else { return .frame(EmuScreenXPC.noSurface, nil) }
            // ponytail: two surfaces, so the ready one is rewritten while the app may be taking it (a torn frame at worst);
            // a third surface if that shows
            let target = s.ready ?? (s.inUse == 0 ? 1 : 0)
            guard FrameWriter.write(f, into: s.surfaces[target]) else { return .frame(EmuScreenXPC.noSurface, made) }
            if s.ready != nil { s.dropped += 1; return .dropped }
            s.ready = target
            return .frame(target, made)
        }
        guard case .frame(let i, let made) = out else { return }
        if let (a, b) = made { sink.surfaces(a, b) }
        sink.frame(i)
    }

    public func consumed(_ index: Int) {
        state.withLock { s in
            guard s.ready == index else { return }   // a stale ack (surfaces changed since) changes nothing
            s.inUse = index; s.ready = nil
        }
    }

    /// Scrcpy control messages → the emulator's input events (moves paced by `MoveCoalescer`); dropped before streaming.
    public func input(_ d: Data) {
        state.withLock { s in
            guard let size = s.size, let feed = s.feed else { return }
            let t = now()
            for e in EmulatorInput.events(d, screen: size) {
                for out in s.coalescer.push(e, at: t) { feed.yield(out) }
            }
        }
    }

    private func end(_ gen: Int, _ reason: String) {
        guard stop(gen) else { return }
        sink.ended(reason)
    }

    public func detach() { _ = stop(nil) }

    /// Once per attach: cancel, finish the input, close the link, drop the surfaces. false: already stopped (or another gen).
    private func stop(_ gen: Int?) -> Bool {
        let taken = state.withLock { s -> (link: any EmulatorLink, tasks: [Task<Void, Never>], feed: AsyncStream<EmulatorInputEvent>.Continuation?)? in
            if let gen, gen != s.generation { return nil }
            s.generation += 1
            guard let link = s.link else { return nil }
            defer { s = State(generation: s.generation, dropped: s.dropped) }
            return (link, s.tasks, s.feed)
        }
        guard let taken else { return false }
        for t in taken.tasks { t.cancel() }
        taken.feed?.finish()
        taken.link.close()
        return true
    }
}
