import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2Posix
import SwiftProtobuf

public typealias EmulatorInputEvent = Android_Emulation_Control_InputEvent

/// What a panel needs of a running emulator's gRPC endpoint (de-3); `EmulatorGrpcLink` is the real one, tests bring fakes.
public protocol EmulatorLink: Sendable {
    /// The display in device pixels (`getStatus` → `hw.lcd.width`/`hw.lcd.height`). Also proves the endpoint and the token.
    func screenSize() async throws -> (width: Int, height: Int)
    /// `streamScreenshot` as PNG scaled to `width`: `each` gets every non-empty image, in order. Returns when the emulator
    /// ends the stream, throws when it fails.
    func screenshots(width: UInt32, _ each: @escaping @Sendable (Data) async -> Void) async throws
    /// de-6a: `streamScreenshot` as raw pixels (RGB888 asked; RGBA8888 also taken) scaled to `width`, for CollieEmuScreen.xpc.
    func rawScreenshots(width: UInt32, _ each: @escaping @Sendable (EmulatorRawFrame) async -> Void) async throws
    /// One open `streamInputEvent`, fed by `events` until it finishes.
    func input(_ events: AsyncStream<EmulatorInputEvent>) async throws
    /// Idempotent.
    func close()
}

/// One raw `streamScreenshot` image: rows packed tight, `bytesPerPixel` 3 (RGB888) or 4 (RGBA8888), channels in that order.
public struct EmulatorRawFrame: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let bytesPerPixel: Int
    public let pixels: Data
    public init(width: Int, height: Int, bytesPerPixel: Int, pixels: Data) {
        self.width = width; self.height = height; self.bytesPerPixel = bytesPerPixel; self.pixels = pixels
    }
}

extension EmulatorLink {
    /// ponytail: the daemon's links (de-3 fakes) never stream raw; only `EmulatorGrpcLink` does.
    public func rawScreenshots(width: UInt32, _ each: @escaping @Sendable (EmulatorRawFrame) async -> Void) async throws {
        throw RPCError(code: .unimplemented, message: "raw screenshots not offered by this link")
    }
}

/// What CollieEmuScreen.xpc uses of the generated code, read from it (de-6a start check): the `ImageFormat` fields set and
/// the `EmulatorController` methods called. A regenerated proto that loses one fails the check, not a stream.
public enum EmulatorProto {
    public static func imageFormatFields() -> Set<String> {
        var f = Android_Emulation_Control_ImageFormat()
        f.format = .rgb888; f.width = 1   // set, so the JSON names them (defaults are left out)
        guard let json = try? f.jsonUTF8Data(),
              let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return [] }
        return Set(o.keys)
    }
    public static func methods() -> Set<String> {
        Set(Android_Emulation_Control_EmulatorController.Method.descriptors.map(\.method))
    }
}

/// One emulator's `EmulatorController` over a transport, every call carrying `authorization: Bearer <token>`.
public final class EmulatorGrpcLink<Transport: ClientTransport>: EmulatorLink {
    private let grpc: GRPCClient<Transport>
    private let metadata: Metadata
    private let connections: Task<Void, Never>

    public init(transport: Transport, token: String) {
        let grpc = GRPCClient(transport: transport)
        self.grpc = grpc
        metadata = ["authorization": "Bearer \(token)"]
        connections = Task { try? await grpc.runConnections() }
    }

    private var service: Android_Emulation_Control_EmulatorController.Client<Transport> { .init(wrapping: grpc) }

    public func screenSize() async throws -> (width: Int, height: Int) {
        let st = try await service.getStatus(Google_Protobuf_Empty(), metadata: metadata)
        let hw = Dictionary(st.hardwareConfig.entry.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        guard let w = hw["hw.lcd.width"].flatMap(Int.init), let h = hw["hw.lcd.height"].flatMap(Int.init), w > 0, h > 0 else {
            throw RPCError(code: .failedPrecondition, message: "the emulator reported no hw.lcd.width/height")
        }
        return (w, h)
    }

    public func screenshots(width: UInt32, _ each: @escaping @Sendable (Data) async -> Void) async throws {
        var f = Android_Emulation_Control_ImageFormat()
        f.format = .png   // inline PNG, no MMAP (de-0: MMAP is buggy on Apple Silicon in some emulator versions)
        f.width = width
        try await service.streamScreenshot(f, metadata: metadata) { response in
            // the first image may be empty (0x0) until the screen changes
            for try await img in response.messages where img.format.width > 0 && !img.image.isEmpty { await each(img.image) }
        }
    }

    public func rawScreenshots(width: UInt32, _ each: @escaping @Sendable (EmulatorRawFrame) async -> Void) async throws {
        var f = Android_Emulation_Control_ImageFormat()
        f.format = .rgb888   // 3 bytes a pixel: the least to move; no PNG to encode in the emulator, no MMAP
        f.width = width
        try await service.streamScreenshot(f, metadata: metadata) { response in
            for try await img in response.messages where img.format.width > 0 && img.format.height > 0 && !img.image.isEmpty {
                let bpp: Int
                switch img.format.format {
                case .rgb888: bpp = 3
                case .rgba8888: bpp = 4
                default: continue
                }
                await each(EmulatorRawFrame(width: Int(img.format.width), height: Int(img.format.height), bytesPerPixel: bpp, pixels: img.image))
            }
        }
    }

    public func input(_ events: AsyncStream<EmulatorInputEvent>) async throws {
        _ = try await service.streamInputEvent(metadata: metadata, requestProducer: { w in
            for await e in events { try await w.write(e) }
        })
    }

    public func close() {
        grpc.beginGracefulShutdown()
        connections.cancel()
    }
}

extension EmulatorGrpcLink where Transport == HTTP2ClientTransport.Posix {
    /// The emulator's endpoint on this machine (`grpc.port` of its discovery file), plaintext as the emulator serves it.
    public static func local(port: Int, token: String) throws -> EmulatorGrpcLink {
        EmulatorGrpcLink(transport: try HTTP2ClientTransport.Posix(target: .ipv4(address: "127.0.0.1", port: port),
                                                                     transportSecurity: .plaintext), token: token)
    }
}
