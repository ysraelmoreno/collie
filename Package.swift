// swift-tools-version:6.2
import PackageDescription
import Foundation

let package = Package(
    name: "collie",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "collied", targets: ["collied"]),
        .executable(name: "collie", targets: ["collie"]),
        .executable(name: "CollieApp", targets: ["CollieApp"]),
        .executable(name: "collie-vizinho", targets: ["collie-vizinho"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.0"),
        // the app's updater (spec 2026-11-25): linked by CollieApp only (scripts/ci/architecture-rules.txt)
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
        // de-3: the Android emulator's gRPC (screen + input); linked by CollieEmulatorGrpc only, never the app
        // (scripts/ci/architecture-rules.txt). Generated code is committed (scripts/gen-emulator-grpc.sh): no protoc in the build.
        .package(url: "https://github.com/grpc/grpc-swift-2", exact: "2.4.4"),
        .package(url: "https://github.com/grpc/grpc-swift-nio-transport", exact: "2.13.3"),
        .package(url: "https://github.com/grpc/grpc-swift-protobuf", exact: "2.5.0"),
        .package(url: "https://github.com/apple/swift-protobuf", exact: "1.42.1"),
        .package(url: "https://github.com/jpsim/Yams", exact: "6.3.0"),
    ],
    targets: [
        .target(name: "CollieProtocol"),
        .target(name: "CollieCore", dependencies: ["CollieProtocol"]),
        .target(name: "CollieRunKit", dependencies: ["CollieProtocol"]),
        .target(name: "CollieDevice", dependencies: ["CollieProtocol"]),
        .target(name: "CollieNetwork"),
        .target(name: "CollieTerminal"),
        // the rendered screen (`check --screen`): SwiftTerm brings AppKit, so only collied links it, never the `collie` CLI
        // (enforced: scripts/ci/architecture-rules.txt)
        .target(name: "CollieScreen", dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")]),
        // the emulator_controller.proto client (generated) over HTTP/2
        .target(name: "CollieEmulatorGrpc", dependencies: [
            .product(name: "GRPCCore", package: "grpc-swift-2"),
            .product(name: "GRPCNIOTransportHTTP2Posix", package: "grpc-swift-nio-transport"),
            .product(name: "GRPCProtobuf", package: "grpc-swift-protobuf"),
            .product(name: "SwiftProtobuf", package: "swift-protobuf"),
        ], exclude: ["Proto/emulator_controller.proto"],
           // gRPC's C++ (BoringSSL): Xcode 26.6's release link leaves libc++ out unless it is named
           linkerSettings: [.linkedLibrary("c++")]),
        .target(name: "CollieDaemonKit", dependencies: ["CollieProtocol", "CollieCore", "CollieTerminal", "CollieDevice", "CollieNetwork", "CollieEmulatorGrpc", .product(name: "Yams", package: "Yams")]),
        .target(name: "CollieClient", dependencies: ["CollieCore", "CollieProtocol"]),
        .target(name: "CollieCanvas", dependencies: ["CollieCore"]),
        .target(name: "CollieTheme", dependencies: ["CollieCore"]),
        .target(name: "VizinhoKit"),
        // de-2: the iOS Simulator screen (IOSurface) contract and logic shared by the app and CollieSimScreen.xpc
        .target(name: "CollieSimScreenKit"),
        // de-6a: the Android emulator screen (raw gRPC frames into our IOSurfaces) and input of CollieEmuScreen.xpc.
        // The XPC contract is its own gRPC-free module so the app can link it (de-6b) without the gRPC (architecture-rules.txt).
        .target(name: "CollieEmuScreenXPC"),
        .target(name: "CollieEmuScreenKit", dependencies: ["CollieEmuScreenXPC", "CollieEmulatorGrpc"]),
        .target(name: "ColliePlugins", dependencies: ["CollieCore", "CollieProtocol", "CollieDevice", "CollieNetwork", "CollieTheme", "CollieSimScreenKit", "CollieEmuScreenXPC"]),
        .executableTarget(name: "collied", dependencies: ["CollieCore", "CollieDaemonKit", "CollieEmulatorGrpc", "CollieScreen"]),
        .executableTarget(name: "collie", dependencies: ["CollieClient", "CollieCore", "CollieProtocol", "CollieDaemonKit", "CollieRunKit"]),
        .executableTarget(name: "collie-ctty"),
        // de-1a: the iOS Simulator touch helper (Contents/Helpers, scripts/bundle-app.sh): SimulatorKit's HID client, the logic in CollieDevice
        .executableTarget(name: "collie-simhid", dependencies: ["CollieDevice"]),
        // the XPC service Contents/XPCServices/CollieSimScreen.xpc (scripts/bundle-app.sh): the only code calling CoreSimulator's screen API
        .executableTarget(name: "CollieSimScreen", dependencies: ["CollieSimScreenKit"]),
        // de-6a: the XPC service Contents/XPCServices/CollieEmuScreen.xpc: the emulator's gRPC straight to the panel, not via the daemon
        .executableTarget(name: "CollieEmuScreen", dependencies: ["CollieEmuScreenKit", "CollieEmuScreenXPC", "CollieEmulatorGrpc"]),
        .executableTarget(name: "collie-vizinho", dependencies: ["VizinhoKit"]),
        // checks the What's new art files (docs/whatsnew/*/*.art) for scripts/release-notes.sh: only the parser, no daemon
        .executableTarget(name: "collie-art", dependencies: ["CollieCore"]),
        .executableTarget(name: "CollieApp", dependencies: ["CollieClient", "CollieCanvas", "CollieCore", "ColliePlugins", "CollieProtocol", "CollieTheme", .product(name: "SwiftTerm", package: "SwiftTerm"), .product(name: "Sparkle", package: "Sparkle")],
                          // the framework sits in Contents/Frameworks (scripts/bundle-app.sh), the binary in Contents/MacOS
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "CollieThemeTests", dependencies: ["CollieTheme"]),
        .testTarget(name: "VizinhoKitTests", dependencies: ["VizinhoKit"]),
        .testTarget(name: "CollieAppTests", dependencies: ["CollieApp", .product(name: "SwiftTerm", package: "SwiftTerm")]),
        .testTarget(name: "CollieCanvasTests", dependencies: ["CollieCanvas"]),
        .testTarget(name: "CollieProtocolTests", dependencies: ["CollieProtocol"]),
        .testTarget(name: "CollieRunKitTests", dependencies: ["CollieRunKit", "CollieProtocol"]),
        .testTarget(name: "CollieDeviceTests", dependencies: ["CollieDevice", "CollieProtocol"]),
        .testTarget(name: "CollieNetworkTests", dependencies: ["CollieNetwork"]),
        .testTarget(name: "CollieCoreTests", dependencies: ["CollieCore"]),
        .testTarget(name: "CollieTerminalTests", dependencies: ["CollieTerminal", "collie-ctty"]),
        .testTarget(name: "CollieDaemonKitTests", dependencies: ["CollieDaemonKit", "CollieClient", "ColliePlugins", "CollieNetwork", "CollieScreen",
                                                                "CollieEmulatorGrpc", .product(name: "GRPCCore", package: "grpc-swift-2"),
                                                                .product(name: "GRPCInProcessTransport", package: "grpc-swift-2"),
                                                                .product(name: "GRPCProtobuf", package: "grpc-swift-protobuf"),
                                                                .product(name: "SwiftProtobuf", package: "swift-protobuf")]),
        .testTarget(name: "ColliePluginsTests", dependencies: ["ColliePlugins", "CollieCore", "CollieProtocol", "CollieDevice", "CollieNetwork", "CollieDaemonKit",
                                                               "CollieSimScreenKit", "CollieEmuScreenXPC"]),
        .testTarget(name: "CollieEmuScreenKitTests", dependencies: ["CollieEmuScreenKit", "CollieEmuScreenXPC", "CollieEmulatorGrpc", "CollieDevice",
                                                                    .product(name: "SwiftProtobuf", package: "swift-protobuf")]),
        .testTarget(name: "CollieClientTests", dependencies: ["CollieClient", "CollieCanvas", "CollieCore", "CollieProtocol", "CollieDaemonKit"]),
        .testTarget(name: "CollieIntegrationTests", dependencies: ["CollieDaemonKit", "CollieCore", "CollieProtocol"]),
    ],
    swiftLanguageModes: [.v6]
)

// Debug Mode (#27) is internal and never distributed: its code is compiled in only when COLLIE_INTERNAL=1 is set while
// this manifest is read (a local bundle or a test build that opts in). scripts/bundle-app.sh refuses it next to
// COLLIE_VERSION (a release), and the release checks its binaries (scripts/ci/check-no-internal.sh). Flipping it
// rebuilds these modules: scripts/dev/test-filter.sh gives an internal run its own .build-internal.
if ProcessInfo.processInfo.environment["COLLIE_INTERNAL"] == "1" {
    let internalTargets: Set = ["CollieCore", "CollieProtocol", "CollieDaemonKit", "collie", "CollieApp", "CollieCoreTests", "CollieProtocolTests",
                                 "CollieDaemonKitTests", "CollieAppTests"]
    for t in package.targets where internalTargets.contains(t.name) {
        t.swiftSettings = (t.swiftSettings ?? []) + [.define("COLLIE_INTERNAL")]
    }
}
