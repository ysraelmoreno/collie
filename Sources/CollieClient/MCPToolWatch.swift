import Foundation
import Synchronization
import CollieCore
import CollieProtocol

/// What `collie mcp` knows of the daemon's external plug-ins and of the panels its terminal reaches, and the idle poll
/// that tells the agent (`notifications/tools/list_changed`) when either changes.
/// One wake is one round trip: `plugin.specs` `since` the catalog version held answers just the version and the reach
/// while nothing changed; the manifests come only when the version moved. A daemon from before `since` answers whole
/// and without reach: the manifests are compared as before and `panel.list` gives the reach.
/// The interval starts at `base` and doubles up to `cap` while nothing changes; a change or a tool call (`touch`)
/// brings it back to `base`.
public final class MCPToolWatch: Sendable {
    public typealias Call = @Sendable (_ command: String, _ args: [String: JSONValue]) async -> JSONValue?
    public let base: Duration, cap: Duration
    private let call: Call, register: @Sendable ([PluginManifest]) -> Void, net: Bool
    private struct State {
        var specs: [PluginManifest]?, version: Double?, lastReach: Set<String>?, current: Duration
        var tail: Task<Void, Never>?
    }
    private let state: Mutex<State>

    /// `net`: a `summon --net` terminal gets the network tools for its own session, panel or not.
    public init(base: Duration = .seconds(30), net: Bool = false, call: @escaping Call,
                register: @escaping @Sendable ([PluginManifest]) -> Void = PluginManifest.register) {
        self.base = base; cap = base * 4; state = Mutex(State(specs: nil, version: nil, lastReach: nil, current: base, tail: nil))
        self.net = net; self.call = call; self.register = register
    }

    /// The base interval: 30 s, or `COLLIE_MCP_POLL_MS` (tests shorten it), never under 50 ms.
    public static func base(env: [String: String]) -> Duration {
        .milliseconds(max(50, env["COLLIE_MCP_POLL_MS"].flatMap(Int.init) ?? 30_000))
    }

    public var interval: Duration { state.withLock { $0.current } }
    public var hasSpecs: Bool { state.withLock { $0.specs != nil } }
    /// A tool call: the agent is active, the next sleep is the base one.
    public func touch() { state.withLock { $0.current = base } }

    /// The full manifests into this process's registry; true when they changed since the last fetch. No answer:
    /// nothing changes.
    public func refreshPlugins() async -> Bool { await serially { await self.fetch([:]) }.catalog }

    /// Plug-in ids of the panels this terminal reaches (the daemon applies the leashes); an error reaches none.
    /// `remember`: what `tools/list` gave the agent, the base the poll compares with.
    public func reach(remember: Bool = false) async -> Set<String> {
        let now = await panelReach()
        if remember { state.withLock { $0.lastReach = now } }
        return now
    }

    /// One poll; true: the agent's tool list changed.
    public func wake() async -> Bool {
        let since = state.withLock { $0.version }
        let r = await serially { await self.fetch(since.map { ["since": .number($0)] } ?? [:]) }
        let now: Set<String> = if let reached = r.reach { reached } else { await panelReach() }
        return state.withLock { s in
            let changed = r.catalog || (s.lastReach != nil && s.lastReach != now)
            s.lastReach = now
            s.current = changed ? base : min(s.current * 2, cap)
            return changed
        }
    }

    /// Sleeps the current interval and wakes, until `sleep` throws (cancelled). Not `ready` (before `initialize`):
    /// nothing is asked.
    public func run(sleep: (Duration) async throws -> Void, ready: () -> Bool, notify: () -> Void) async {
        while (try? await sleep(interval)) != nil {
            guard ready() else { continue }
            if await wake() { notify() }
        }
    }

    /// One fetch at a time, in order (each starts after the previous one registered): an older reply never lands last.
    private func serially<T: Sendable>(_ body: @escaping @Sendable () async -> T) async -> T {
        let t: Task<T, Never> = state.withLock { s in
            let prev = s.tail
            let t = Task { await prev?.value; return await body() }
            s.tail = Task { _ = await t.value }
            return t
        }
        return await t.value
    }

    private func fetch(_ args: [String: JSONValue]) async -> (catalog: Bool, reach: Set<String>?) {
        guard case .object(let o)? = await call("plugin.specs", args) else { return (false, nil) }
        var reach: Set<String>?
        if case .array(let ids)? = o["reach"] {
            reach = netReach.union(ids.compactMap { if case .string(let s) = $0 { s } else { nil } })
        }
        let v: Double? = if case .number(let n)? = o["version"] { n } else { nil }
        if o["unchanged"] == .bool(true) { return (false, reach) }
        guard let ms = PluginManifest.fromSpecs(.object(o)) else { return (false, reach) }
        register(ms)
        let changed = state.withLock { s in defer { s.specs = ms; s.version = v }; return (s.specs ?? []) != ms }
        return (changed, reach)
    }

    private var netReach: Set<String> { net ? ["network"] : [] }
    private func panelReach() async -> Set<String> {
        guard case .array(let ps)? = await call("panel.list", [:]) else { return netReach }
        return netReach.union(ps.compactMap { if case .object(let o) = $0, case .string(let id)? = o["pluginId"] { id } else { nil } })
    }
}
