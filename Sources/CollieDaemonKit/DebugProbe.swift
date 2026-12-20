import CollieCore
import CollieProtocol

/// Debug Mode's probe shim (#27): the one Debug Mode file every build compiles, so a probe stays one line wherever it
/// sits. Without `COLLIE_INTERNAL` (every distributed build) each call is an inlined no-op: the body runs as it is,
/// handles are always nil and no field is ever built. With it, the calls go to `Debug.shared` (Debug/), where an off
/// recorder costs one atomic load. Probes carry ids, names and sizes, never prompt, memory or file text.
enum Debug {
    #if COLLIE_INTERNAL
    typealias Handle = DebugRecorder.Handle
    #else
    struct Handle: Sendable, Equatable { let id: UInt64 }
    #endif

    /// `DaemonConfig.debug`'s default: an internal build started with `COLLIE_DEBUG=1`; always false otherwise.
    static var enabledAtStart: Bool {
        #if COLLIE_INTERNAL
        DebugGate.enabled
        #else
        false
        #endif
    }

    /// The span a probe off the task (a dispatch queue) nests under: the one open on the calling task; nil without Debug Mode.
    static var current: UInt64? {
        #if COLLIE_INTERNAL
        DebugRecorder.current
        #else
        nil
        #endif
    }

    @inline(__always)
    static func begin(_ name: @autoclosure () -> String, parent: UInt64? = nil, _ fields: @autoclosure () -> [String: String] = [:]) -> Handle? {
        #if COLLIE_INTERNAL
        guard shared.isOn else { return nil }
        return shared.begin(name(), parent: parent, fields: fields())
        #else
        nil
        #endif
    }

    @inline(__always)
    static func end(_ h: Handle?, _ more: @autoclosure () -> [String: String] = [:]) {
        #if COLLIE_INTERNAL
        shared.end(h, more())
        #endif
    }

    @inline(__always)
    static func mark(_ name: @autoclosure () -> String, parent: UInt64? = nil, _ fields: @autoclosure () -> [String: String] = [:]) {
        #if COLLIE_INTERNAL
        guard shared.isOn else { return }
        shared.mark(name(), parent: parent, fields: fields())
        #endif
    }

    /// `body` timed as one span; spans begun inside nest under it.
    @inline(__always)
    static func span<T, E: Error>(_ name: @autoclosure () -> String, parent: UInt64? = nil, _ fields: @autoclosure () -> [String: String] = [:],
                                  isolation: isolated (any Actor)? = #isolation, _ body: () async throws(E) -> T) async throws(E) -> T {
        #if COLLIE_INTERNAL
        guard shared.isOn else { return try await body() }
        return try await shared.span(name(), parent: parent, fields: fields(), body)
        #else
        try await body()
        #endif
    }

    /// The synchronous `span`.
    @inline(__always)
    static func measure<T, E: Error>(_ name: @autoclosure () -> String, _ fields: @autoclosure () -> [String: String] = [:],
                                     _ body: () throws(E) -> T) throws(E) -> T {
        #if COLLIE_INTERNAL
        guard shared.isOn else { return try body() }
        return try shared.measure(name(), fields: fields(), body)
        #else
        try body()
        #endif
    }

    /// One command's span (`cmd.<name>`): caller kind and the terminal's name (the one its id claims: the token is
    /// checked later, by the command), then bytes in and out and the result kind.
    @inline(__always)
    static func command(_ req: Request, terminal: @autoclosure () -> String? = nil, isolation: isolated (any Actor)? = #isolation,
                        _ body: () async -> Response) async -> Response {
        #if COLLIE_INTERNAL
        guard let h = begin("cmd." + req.command, ["caller": req.terminalId == nil ? "admin" : "terminal"].merging(terminal().map { ["terminal": $0] } ?? [:]) { a, _ in a })
        else { return await body() }
        let out = await DebugRecorder.$current.withValue(h.id) { await body() }
        end(h, CommandRouter.debugFields(req, out))
        return out
        #else
        await body()
        #endif
    }

    /// An enum case's name without its payload (`turnEnded(source: …)` → `turnEnded`): payloads can hold text.
    static func caseName(_ value: Any) -> String {
        let s = String(describing: value)
        return String(s.prefix { $0 != "(" }.suffix(80))
    }
}
