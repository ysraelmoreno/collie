import Testing
import Foundation
import CollieClient
import CollieCore
import CollieProtocol

/// A daemon as `collie mcp`'s poll sees it: `plugin.specs` (with `since`: just the version and reach when unchanged)
/// and `panel.list`. `modern: false` is a daemon from before `since` (no version, no reach: the full answer every time).
private final class FakeCatalog: @unchecked Sendable {
    private let lock = NSLock()
    private var _version = 7, _specs: [JSONValue] = [], _reach: [String] = [], _calls: [(String, [String: JSONValue])] = []
    private var _registered = 0
    let modern: Bool
    init(modern: Bool = true) { self.modern = modern }
    var version: Int { get { lock.withLock { _version } } set { lock.withLock { _version = newValue } } }
    var specs: [JSONValue] { get { lock.withLock { _specs } } set { lock.withLock { _specs = newValue } } }
    var reach: [String] { get { lock.withLock { _reach } } set { lock.withLock { _reach = newValue } } }
    var calls: [(String, [String: JSONValue])] { lock.withLock { _calls } }
    var registered: Int { lock.withLock { _registered } }
    func answer(_ command: String, _ args: [String: JSONValue]) -> JSONValue? {
        lock.withLock {
            _calls.append((command, args))
            let reach = JSONValue.array(_reach.map { .string($0) })
            switch command {
            case "plugin.specs":
                guard modern else { return .object(["plugins": .array(_specs)]) }
                if args["since"] == .number(Double(_version)) { return .object(["version": .number(Double(_version)), "unchanged": .bool(true), "reach": reach]) }
                return .object(["plugins": .array(_specs), "version": .number(Double(_version)), "reach": reach])
            case "panel.list": return .array(_reach.map { .object(["pluginId": .string($0)]) })
            default: return nil
            }
        }
    }
    func watch(base: Duration = .seconds(30)) -> MCPToolWatch {
        MCPToolWatch(base: base, call: { [self] in answer($0, $1) }, register: { [self] _ in lock.withLock { _registered += 1 } })
    }
}

/// The notas example's manifest, as `plugin.specs` carries it.
private let notas: JSONValue = try! JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/plugins/notas/collie-plugin.json")))

/// Simulated time: each wait adds its duration; past `budget` it throws, which ends the poll loop.
private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock(); private var _slept: [Duration] = []
    let budget: Duration
    init(budget: Duration) { self.budget = budget }
    var slept: [Duration] { lock.withLock { _slept } }
    func advance(_ d: Duration) throws {
        try lock.withLock {
            guard _slept.reduce(.zero, +) + d <= budget else { throw CancellationError() }
            _slept.append(d)
        }
    }
}

@Suite struct MCPToolWatchTests {
    @Test func unchangedVersionSkipsTheFullDownload() async {
        let d = FakeCatalog(); d.specs = [notas]
        let w = d.watch()
        #expect(await w.refreshPlugins())
        #expect(await w.wake() == false)
        #expect(await w.wake() == false)
        let polls = d.calls.dropFirst()
        #expect(polls.map(\.0) == ["plugin.specs", "plugin.specs"], "one round trip a wake, no panel.list: \(polls.map(\.0))")
        #expect(polls.allSatisfy { $0.1["since"] == .number(7) })
        #expect(d.registered == 1, "registered once, at the full download")
    }

    @Test func changedVersionDownloadsAndNotifies() async {
        let d = FakeCatalog()
        let w = d.watch()
        _ = await w.refreshPlugins()
        _ = await w.wake()
        d.specs = [notas]; d.version = 8   // installed
        #expect(await w.wake())
        #expect(d.registered == 2)
        #expect(await w.wake() == false)
        #expect(d.calls.last?.1["since"] == .number(8))
        d.version = 9   // bumped but the same list for this caller: nothing to tell the agent
        #expect(await w.wake() == false)
    }

    @Test func reachChangeNotifies() async {
        let d = FakeCatalog()
        let w = d.watch()
        _ = await w.refreshPlugins()
        #expect(await w.wake() == false)   // the first wake learns the reach
        d.reach = ["browser"]
        #expect(await w.wake())
        #expect(await w.wake() == false)
        #expect(!d.calls.contains { $0.0 == "panel.list" })
    }

    @Test func oldDaemonStillComparesManifestsAndAsksPanelList() async {
        let d = FakeCatalog(modern: false)
        let w = d.watch()
        _ = await w.refreshPlugins()
        #expect(await w.wake() == false)
        d.specs = [notas]
        #expect(await w.wake())
        d.reach = ["notas"]
        #expect(await w.wake())
        #expect(d.calls.contains { $0.0 == "panel.list" })
    }

    @Test func intervalBacksOffAndResets() async {
        let d = FakeCatalog()
        let w = d.watch()
        _ = await w.refreshPlugins()
        #expect(w.interval == .seconds(30))
        _ = await w.wake(); #expect(w.interval == .seconds(60))
        _ = await w.wake(); #expect(w.interval == .seconds(120))
        _ = await w.wake(); #expect(w.interval == .seconds(120), "capped")
        d.reach = ["browser"]
        _ = await w.wake(); #expect(w.interval == .seconds(30), "a change resets")
        _ = await w.wake(); #expect(w.interval == .seconds(60))
        w.touch(); #expect(w.interval == .seconds(30), "a tool call resets")
    }

    @Test func baseFromTheEnvironmentShortensEverything() {
        let w = FakeCatalog().watch(base: .milliseconds(100))
        #expect(w.interval == .milliseconds(100) && w.cap == .milliseconds(400))
        #expect(MCPToolWatch.base(env: ["COLLIE_MCP_POLL_MS": "100"]) == .milliseconds(100))
        #expect(MCPToolWatch.base(env: ["COLLIE_MCP_POLL_MS": "1"]) == .milliseconds(50))
        #expect(MCPToolWatch.base(env: [:]) == .seconds(30))
    }

    /// The measured effect: an idle terminal for 10 simulated minutes. Before: a wake every 10 s with plugin.specs
    /// and panel.list, 120 calls. Now: 30, 60, 120 s... and one call a wake.
    @Test func idleTenMinutesCostsAHandfulOfCalls() async {
        let d = FakeCatalog(); d.specs = [notas]
        let w = d.watch()
        _ = await w.refreshPlugins()
        let clock = FakeClock(budget: .seconds(600))
        var notified = 0
        await w.run(sleep: { try clock.advance($0) }, ready: { true }, notify: { notified += 1 })
        let polls = d.calls.count - 1
        #expect(clock.slept == [.seconds(30), .seconds(60), .seconds(120), .seconds(120), .seconds(120), .seconds(120)])
        #expect(polls == 6 && notified == 0, "\(polls) calls in 10 min (was 120)")
    }

    @Test func notReadyAsksNothing() async {
        let d = FakeCatalog()
        let w = d.watch()
        let clock = FakeClock(budget: .seconds(300))
        await w.run(sleep: { try clock.advance($0) }, ready: { false }, notify: {})
        #expect(d.calls.isEmpty && clock.slept.count == 10, "before initialize: the base interval, no calls")
    }
}
