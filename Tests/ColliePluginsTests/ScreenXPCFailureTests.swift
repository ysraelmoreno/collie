import Testing
@testable import ColliePlugins

/// The test bundle carries no XPC service, so the connection fails for real and NSXPCConnection runs our callbacks on its
/// own queue: a main-actor callback traps there (crash of 1.2.1 when the service could not be reached).
@MainActor struct ScreenXPCFailureTests {
    @Test func simulatorServiceFailureReachesThePanel() async {
        let screen = XPCSimScreen()
        let (events, sink) = AsyncStream.makeStream(of: String.self)
        screen.start(udid: "none") { if case .failed(let m) = $0 { sink.yield(m) } }
        var it = events.makeAsyncIterator()
        #expect(await it.next() != nil)
        screen.stop()
    }

    @Test func emulatorServiceFailureReachesThePanel() async {
        let screen = XPCEmuScreen()
        let (events, sink) = AsyncStream.makeStream(of: String.self)
        screen.start(serial: "none", widthPx: 360) { if case .failed(let m) = $0 { sink.yield(m) } }
        var it = events.makeAsyncIterator()
        #expect(await it.next() != nil)
        screen.stop()
    }
}
