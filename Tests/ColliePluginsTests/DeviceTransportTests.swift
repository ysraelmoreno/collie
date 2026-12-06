import Testing
@testable import ColliePlugins

// de-4: the Device panel footer's path label (`DevicePath`), for each `transport` the panel can hear.
@Suite struct DeviceTransportTests {
    @Test func footerLabelForEachTransport() {
        let cases: [(ios: Bool, transport: String?, input: String?, path: DevicePath, text: String?)] = [
            (true, "iosurface", "hid", .embedded, nil),
            (true, "iosurface", "axe", .axe, "axe"),
            (true, "axe", "hid", .axe, "axe"),
            (true, "iosurface", nil, .axe, "axe"),
            (true, nil, nil, .axe, "axe"),
            (false, "grpc", nil, .grpc, "gRPC"),
            (false, "scrcpy", nil, .scrcpy, "scrcpy"),
            (false, nil, nil, .scrcpy, "scrcpy"),
            (false, "iosurface", nil, .embedded, nil),   // de-6b: the emulator through CollieEmuScreen.xpc
        ]
        for c in cases {
            let p = DevicePath.of(ios: c.ios, transport: c.transport, input: c.input)
            #expect(p == c.path, "\(c)")
            if let t = c.text { #expect(p.text == t) }
        }
        #expect(["embutido", "embedded"].contains(DevicePath.embedded.text))
        #expect(DevicePath.embedded.direct && DevicePath.grpc.direct, "the fast paths are green")
        #expect(!DevicePath.axe.direct && !DevicePath.scrcpy.direct)
    }
}
