import Testing
import Foundation
import CollieProtocol
@testable import CollieApp

/// The Debug Mode panel (#27) exists only in an internal build: a normal build must not carry its types. The same
/// lookup (the runtime's, by mangled name: `CollieApp.DebugPanel`) finds them in an internal build, so the absence is
/// not an accident of the lookup.
@Test func debugPanelOnlyInInternalBuilds() {
    let found = _typeByName("9CollieApp10DebugPanelO") != nil   // outside #expect: its capture of an `Any.Type?` crashes
    #if COLLIE_INTERNAL
    #expect(found)
    #else
    #expect(!found)
    #endif
}

#if COLLIE_INTERNAL
import CollieCore

private typealias W = DebugPanel.Wire

private func span(_ id: String, _ name: String, ms: Double, ago: Double = 1_000, parent: String? = nil,
                  _ fields: [String: String] = [:]) -> DebugPanel.Span {
    DebugPanel.Span(id: id, parent: parent, name: name, ms: ms, agoMs: ago, fields: fields)
}

private func json(_ s: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) }

/// The prototype's scene, in real span names: a 16 s `memory stats` whose scan holds it, a context wrap, and the loop
/// waiting 910 s for the agent's turn inside attempt 7.
private let scene: [DebugPanel.Span] = [
    span("1", "cmd.memory.stats", ms: 16_200, ago: 20_000, ["caller": "terminal", "result": "wrapped"]),
    span("2", "ctx.wrap", ms: 18, ago: 19_990, parent: "1"),
    span("3", "memory.scan", ms: 15_500, ago: 19_900, parent: "1"),
    span("4", "cmd.result.get", ms: 40, ago: 5_000, ["caller": "terminal", "result": "ok"]),
    span("5", "ctx.wrap", ms: 12, ago: 4_990, parent: "4"),
    span("6", "cmd.memory.search", ms: 90, ago: 3_000, ["caller": "admin", "result": "error"]),
    span("7", "ctx.wrap", ms: 8, ago: 2_990, parent: "6"),
    span("10", "loop.attempt", ms: 961_000, ago: 30_000, ["attempt": "2"]),
    span("11", "loop.effect", ms: 300, ago: 40_000, parent: "10", ["effect": "summon"]),
    span("12", "ctx.packet", ms: 2, ago: 40_000, parent: "11"),
    span("13", "loop.effect", ms: 910_000, ago: 39_000, parent: "10", ["effect": "ask"]),
    span("14", "loop.effect", ms: 50_000, ago: 31_000, parent: "10", ["effect": "runCheck"]),
    span("15", "loop.effect", ms: 90, ago: 30_500, parent: "10", ["effect": "show"]),
]

@Suite struct DebugPanelDecodeTests {
    @Test func decodesTheDaemonsAnswers() throws {
        let spans: DebugPanel.Spans = try DebugPanel.decode(try json("""
            {"spans":[{"id":"7","parent":"3","name":"ctx.wrap","ms":0.412,"agoMs":1200.5,"fields":{"source":"result.get"}},
                      {"id":"3","name":"cmd.result.get","ms":2,"agoMs":1201,"fields":{"caller":"admin","result":"ok"}}]}
            """))
        #expect(spans.spans.map(\.id) == ["7", "3"])
        #expect(spans.spans[0].parent == "3" && spans.spans[1].parent == nil)
        #expect(spans.spans[1].isCommand && spans.spans[1].command == "result.get")

        let status: DebugPanel.Status = try DebugPanel.decode(try json("""
            {"on":true,"samplerHz":1,"spans":{"count":3,"bytes":900,"dropped":0,"maxCount":20000,"maxBytes":1572864},
             "samples":{"count":1,"bytes":96,"dropped":0,"maxCount":3600,"maxBytes":524288},"counters":{"ctx.wrap":3},"gauges":{"terminals":2}}
            """))
        #expect(status.on && status.spans.maxCount == 20_000 && status.gauges["terminals"] == 2)

        // numbers travel as doubles in a JSONValue: the sample's Ints must still decode
        let sample = JSONValue.object(["at": .number(5_000_000_000), "cpuPercent": .number(4.1), "residentBytes": .number(190_840_832),
                                       "threads": .number(22), "fds": .number(62), "children": .object(["t1": .number(3)]),
                                       "dirBytes": .object([:]), "procs": .array([])])
        let samples: DebugPanel.Samples = try DebugPanel.decode(.object(["samples": .array([sample])]))
        #expect(samples.samples.first?.residentBytes == 190_840_832 && samples.samples.first?.threads == 22)

        let top: DebugPanel.Top = try DebugPanel.decode(try json("""
            {"sample":{},"processes":[{"pid":10,"name":"collied","cpuPercent":2.5,"residentBytes":1000,"threads":9,"fds":30,"self":true},
                                      {"pid":11,"name":"claude","terminal":"ABCD","cpuPercent":40,"residentBytes":5000,"threads":12,"fds":40}],
             "slowest":[{"name":"cmd.ask","count":2,"totalMs":30.5,"maxMs":20}],"subsystems":[{"name":"cmd","count":4,"totalMs":31}]}
            """))
        #expect(top.processes.map(\.pid) == [10, 11] && top.processes[0].isDaemon == true && top.processes[1].terminal == "ABCD")
        #expect(top.subsystems.first?.maxMs == nil)

        let trace: DebugPanel.Trace = try DebugPanel.decode(try json("""
            {"tree":{"id":"1","name":"cmd.work.run","ms":10,"agoMs":50,"fields":{},"children":[
                {"id":"2","parent":"1","name":"ctx.packet","ms":1,"agoMs":49,"fields":{},"children":[]}]}}
            """))
        #expect(trace.tree.flattened().map { "\($0.node.name)@\($0.depth)" } == ["cmd.work.run@0", "ctx.packet@1"])
    }

    @Test func debugOffIsTheDaemonsUnknownCommand() {
        #expect(DebugPanel.isDebugOff(ProtocolError(code: .invalidArgs, message: "Unknown command 'debug.status'")))
        #expect(DebugPanel.isDebugOff(RestartHint.wrap(ProtocolError(code: .invalidArgs, message: "Unknown command 'debug.status'"))))
        #expect(!DebugPanel.isDebugOff(ProtocolError(code: .invalidArgs, message: "'by' must be cpu, rss, fds or threads")))
        #expect(!DebugPanel.isDebugOff(ProtocolError(code: .internal, message: "connection refused")))
    }
}

@Suite struct DebugPanelMapTests {
    @Test func enginesByProbeNameAndByCommand() {
        #expect(DebugPanel.engine(span: "cmd.memory.stats") == .router)
        #expect(DebugPanel.engine(span: "loop.effect") == .loop)
        #expect(DebugPanel.engine(span: "session.turnEnd") == .sessions)
        #expect(DebugPanel.engine(span: "ctx.state.write") == .context)
        #expect(DebugPanel.engine(command: "memory.search") == .memory)
        #expect(DebugPanel.engine(command: "memory.dream") == .dreaming)
        #expect(DebugPanel.engine(command: "work.run") == .loop)
        #expect(DebugPanel.engine(command: "result.get") == .context)
        #expect(DebugPanel.engine(command: "turn.completed") == .sessions)
        #expect(DebugPanel.engine(command: "panel.list") == .router)
    }

    @Test func wiresFromParentsAndDispatch() {
        let a = DebugPanel.attribute(scene)
        #expect(a[W(.app, .router)]?.map(\.id).sorted() == ["1", "4", "6"])
        // result.get counts once on router → context: its own ctx.wrap is the same call
        #expect(a[W(.router, .context)]?.map(\.id).sorted() == ["2", "4", "7"])
        #expect(a[W(.router, .memory)]?.map(\.id).sorted() == ["1", "6"])   // memory.scan under memory stats: the dispatch already counts it
        #expect(a[W(.loop, .sessions)]?.map(\.id).sorted() == ["11", "13"])
        #expect(a[W(.loop, .context)]?.map(\.id) == ["12"])   // ctx.packet built inside the summon effect
        #expect(a[W(.router, .loop)] == nil)
    }

    @Test func statsAndHealth() {
        #expect(DebugPanel.quantile([1, 2, 3, 4, 100], 0.95) == 100)
        #expect(DebugPanel.quantile([], 0.5) == 0)
        #expect(DebugPanel.Health.of(p95: 499) == .ok && DebugPanel.Health.of(p95: 500) == .slow && DebugPanel.Health.of(p95: 5_000) == .over)
        #expect(DebugPanel.Health.of(p95: 910_000, agent: true) == .slow)   // the agent's time is a wait, never red
        let s = DebugPanel.stat([span("a", "cmd.x", ms: 10, ago: 59_000, ["result": "error"]), span("b", "cmd.x", ms: 20, ago: 80_000)])
        #expect(s.rate == 1 && s.errors == 1 && s.health == .ok)
        #expect(DebugPanel.stat([]).health == .idle)
    }

    @Test func bottleneckIsTheStallOverTheDaemonsWorkAndNeverTheAgent() throws {
        let ss = DebugPanel.stalls(scene)
        let wait = try #require(ss.first { $0.agent })
        #expect(wait.engine == .loop && wait.wire == W(.loop, .sessions) && wait.stall == 910_000)
        #expect(wait.work == 390)   // summon + show; the check is an outside process's time
        #expect(wait.total == 961_000)
        let b = try #require(DebugPanel.bottleneck(ss))
        #expect(b.span == "memory.scan" && b.engine == .memory && b.wire == W(.router, .memory))
        #expect(b.stall == 15_500 && b.total == 16_200 && b.work == 700 && b.command?.id == "1")
        #expect(ss.first?.agent == true)   // ranked first by ratio, still not the bottleneck
    }

    @Test func aCommandWithNoProbeInsideIsUnbroken() throws {
        let b = try #require(DebugPanel.bottleneck(DebugPanel.stalls([span("1", "cmd.memory.stats", ms: 2_000)])))
        #expect(b.unbroken && b.engine == .memory && b.work == 0 && b.span == "cmd.memory.stats")
    }

    @Test func noBottleneckBelowTheFloorOrForAWaitByDesign() {
        #expect(DebugPanel.bottleneck(DebugPanel.stalls([span("1", "cmd.list", ms: 120)])) == nil)
        let ss = DebugPanel.stalls([span("1", "cmd.wait", ms: 60_000), span("2", "cmd.list", ms: 3)])
        #expect(ss.first?.command?.id == "2")
    }

    @Test func criticalPathInStartOrder() throws {
        let p = DebugPanel.criticalPath(scene[0], in: scene)
        #expect(p.hops.map(\.engine) == [.context, .memory])
        #expect(p.hops.map(\.ms) == [18, 15_500])
        #expect(p.nodes == [.app, .router, .context, .memory])
        #expect(p.wires == [W(.app, .router), W(.router, .context), W(.router, .memory)])
        let m = DebugPanel.map(scene)
        #expect(m.path?.command.id == "1" && m.bottleneck?.engine == .memory && m.wait?.engine == .loop)
        #expect(m.nodes[.memory]?.health == .over)
        #expect(m.notes[.dreaming] == "no probes")
        #expect(m.drawn.prefix(DebugPanel.Wire.known.count) == DebugPanel.Wire.known[...])
    }
}

@Suite struct DebugPanelRoutingTests {
    @Test func commandFilterAlternation() {
        #expect(DebugPanel.matches("memory.stats", filter: "memory*|ask"))
        #expect(DebugPanel.matches("ask", filter: "memory* | ask"))
        #expect(!DebugPanel.matches("result.get", filter: "memory*|ask"))
        #expect(DebugPanel.matches("memory.stats", filter: "STAT"))
        #expect(DebugPanel.matches("anything", filter: " | "))
        let rows = DebugPanel.commands(scene, filter: "memory*", slowOnly: true)
        #expect(rows.map(\.id) == ["1"])
        #expect(DebugPanel.commands(scene, filter: "", slowOnly: false).map(\.id) == ["6", "4", "1"])   // newest first
    }

    @Test func aWiresJumpFiltersByTheCommandsThatTravelledIt() {
        let a = DebugPanel.attribute(scene)
        #expect(DebugPanel.filter(for: W(.router, .context), calls: a[W(.router, .context)] ?? [], all: scene) == "memory.search|memory.stats|result.get")
        #expect(DebugPanel.filter(for: W(.loop, .context), calls: a[W(.loop, .context)] ?? [], all: scene) == "")
    }

    @Test func tabsByKeyAndDrawerWidth() {
        #expect(DebugPanel.Tab.forKey("1") == .overview && DebugPanel.Tab.forKey("8") == .timeline)
        #expect(DebugPanel.Tab.forKey("9") == nil && DebugPanel.Tab.forKey("d") == nil)
        #expect(DebugPanel.clamp(200, content: 1_000) == 380)
        #expect(DebugPanel.clamp(2_000, content: 1_000) == 968)
        #expect(DebugPanel.clamp(500, content: 300) == 380)
        #expect(DebugPanel.maxWidth(content: 1_400) == 1_368)
    }
}

/// The daemon side of the model, from fixtures: every call is recorded on `calls`.
@MainActor private final class FakeDaemon {
    let calls: AsyncStream<String>
    private let sink: AsyncStream<String>.Continuation
    var off = false
    init() { (calls, sink) = AsyncStream<String>.makeStream() }

    func call(_ cmd: String, _ args: [String: JSONValue]) throws(ProtocolError) -> JSONValue {
        sink.yield(cmd)
        if off { throw RestartHint.wrap(ProtocolError(code: .invalidArgs, message: "Unknown command '\(cmd)'")) }
        let ring: JSONValue = .object(["count": .number(1), "bytes": .number(1), "dropped": .number(0), "maxCount": .number(9), "maxBytes": .number(9)])
        switch cmd {
        case "debug.status": return .object(["on": .bool(true), "spans": ring, "samples": ring, "counters": .object([:]), "gauges": .object([:])])
        case "debug.spans":
            return .object(["spans": .array(scene.map { s in
                var o: [String: JSONValue] = ["id": .string(s.id), "name": .string(s.name), "ms": .number(s.ms), "agoMs": .number(s.agoMs),
                                              "fields": .object(s.fields.mapValues(JSONValue.string))]
                if let p = s.parent { o["parent"] = .string(p) }
                return .object(o)
            })])
        case "debug.samples": return .object(["samples": .array([])])
        default: throw ProtocolError(code: .notFound, message: cmd)
        }
    }
}

@Suite @MainActor struct DebugPanelModelTests {
    @Test func pollsOnlyWhileOpen() async {
        let d = FakeDaemon()
        let (ticks, tick) = AsyncStream<Void>.makeStream()
        let m = DebugPanelModel(call: { c, a throws(ProtocolError) in try d.call(c, a) }, ticks: { ticks })
        #expect(!m.polling)
        m.isOpen = true
        #expect(m.polling)
        var seen: [String] = []
        for await c in d.calls {
            seen.append(c)
            if seen.count == 3 { tick.yield() }   // the first poll ran at once: the next tick polls again
            if seen.count == 6 { break }
        }
        #expect(seen == ["debug.status", "debug.spans", "debug.samples", "debug.status", "debug.spans", "debug.samples"])
        #expect(m.phase == .live && m.spans.count == scene.count && m.map.bottleneck?.span == "memory.scan")
        m.isOpen = false
        #expect(!m.polling)
    }

    @Test func debugOffIsAState() async {
        let d = FakeDaemon()
        d.off = true
        let m = DebugPanelModel(call: { c, a throws(ProtocolError) in try d.call(c, a) }, ticks: { AsyncStream { _ in } })
        await m.tick()
        #expect(m.phase == .off)
    }

    @Test func escClosesTheInnermostLayer() {
        let d = FakeDaemon()
        let m = DebugPanelModel(call: { c, a throws(ProtocolError) in try d.call(c, a) }, ticks: { AsyncStream { _ in } })
        m.isOpen = true
        m.detail = .wire(W(.router, .memory))
        #expect(m.escape() && m.detail == nil && m.isOpen)
        #expect(m.escape() && !m.isOpen && !m.polling)
        #expect(!m.escape())
    }

    @Test func wireJumpAndTraceRouting() async {
        let d = FakeDaemon()
        let m = DebugPanelModel(call: { c, a throws(ProtocolError) in try d.call(c, a) }, ticks: { AsyncStream { _ in } })
        await m.tick()
        m.detail = .wire(W(.router, .memory))
        m.jump(to: W(.router, .memory))
        #expect(m.tab == .commands && m.commandFilter == "memory.search|memory.stats" && m.detail == nil)
        m.openTrace("1")
        #expect(m.tab == .trace && m.traceId == "1")
    }
}
#endif
