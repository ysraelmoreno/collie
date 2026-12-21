import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// `collie memory engine report` (spec 2026-12-20 active recall §12): the live table from the event log, over INVENTED
/// events only. Every id and session below is made up for the test.
@Suite final class MemoryEngineReportTests {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
    private var tick = 0.0
    private func when() -> Date { tick += 1; return Date(timeIntervalSince1970: 1_000_000 + tick) }

    private func engine(_ moment: String, _ ids: [UUID], session: String? = "s1", bytes: Int? = nil, ms: Double? = nil) -> MemoryEvent {
        var ev = MemoryEvent(type: .engine, terminal: T.one, session: session, ids: ids, bytes: bytes, where: moment, ms: ms)
        ev.at = when(); return ev
    }
    /// The old engine's delivery at `place` (its stamp `engine: "old"`).
    private func old(_ place: String, _ ids: [UUID], session: String? = "s1", bytes: Int = 100) -> MemoryEvent {
        var ev = MemoryEvent(type: .injected, terminal: T.one, session: session, ids: ids, bytes: bytes, where: place)
        ev.engine = "old"; ev.moment = MemoryEvent.moment(forPlace: place); ev.at = when(); return ev
    }
    private func used(_ ids: [UUID], session: String = "s1", where kind: String? = nil) -> MemoryEvent {
        var ev = MemoryEvent(type: .used, terminal: T.one, session: session, ids: ids, where: kind, evidenced: ids, evidence: ids.map { _ in kind ?? "cite" })
        ev.at = when(); return ev
    }
    private func searched(_ ids: [UUID]) -> MemoryEvent {
        var ev = MemoryEvent(type: .searched, terminal: T.one, ids: ids, hits: ids.count, engine: "old", moment: "query")
        ev.at = when(); return ev
    }
    private enum T { static let one = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")! }

    @Test func deliveryAndSilenceByMoment() {
        let es = [engine("start", [a]), engine("start", []), engine("start", []), engine("edit", [b]), engine("failure", [])]
        let r = MemoryEngineReport.compute(es)
        #expect(r.start.requests == 3 && r.start.deliveryRate == 1.0 / 3 && r.start.silenceRate == 2.0 / 3)
        #expect(r.edit.deliveryRate == 1 && r.edit.silenceRate == 0)
        #expect(r.failure.deliveryRate == 0 && r.failure.silenceRate == 1)
        #expect(r.total.requests == 5 && r.total.deliveryRate == 2.0 / 5)
    }

    @Test func noEventsIsNoDataNeverZero() {
        let r = MemoryEngineReport.compute([])
        #expect(r.total.requests == 0 && r.total.deliveryRate == nil && r.total.silenceRate == nil)
        #expect(r.total.newBytes == nil && r.total.p50 == nil && r.total.overlap == nil && r.total.convergence == nil)
        #expect(r.captureRate == nil)
        let text = r.text(english: true)
        #expect(text.contains("no data") && !text.contains(" 0.0%"), "\(text)")
        #expect(r.text(english: false).contains("sem dado"))
    }

    @Test func bytesNewVersusOldPerRequestAndOnlyWhereTheNewOneCarriesThem() {
        // two requests with bytes (200 + 0 from the new engine) against 300 the old one delivered in the same session and
        // moment; a third request without bytes (an old log line) joins neither side
        let es = [engine("edit", [a], bytes: 200), engine("edit", [], bytes: 0), engine("edit", [b], session: "s9"),
                  old("rule", [a], bytes: 100), old("rule", [c], bytes: 200)]
        let r = MemoryEngineReport.compute(es)
        #expect(r.edit.bytesRequests == 2 && r.edit.newBytes == 100 && r.edit.oldBytes == 150, "\(r.edit)")
    }

    @Test func percentilesCountOnlyEventsThatCarryMs() {
        let ms: [Double] = (1...20).map(Double.init)
        var es = ms.map { engine("start", [a], ms: $0) }
        es.append(engine("start", [a]))   // an old line: no ms, not a zero
        let r = MemoryEngineReport.compute(es)
        #expect(r.start.msEvents == 20 && r.start.requests == 21)
        #expect(r.start.p50 == 10 && r.start.p95 == 19, "nearest rank: \(String(describing: r.start.p50)) \(String(describing: r.start.p95))")
        #expect(r.edit.p50 == nil && r.edit.msEvents == 0)
        #expect(r.text(english: true).contains("20 of 21"))
    }

    @Test func overlapAndNewOnlyAreBySessionAndMoment() {
        // s1 edit: old gave a, b; new gives b, c -> overlap 1/2, one new-only. s2 edit: old gave d, new gives nothing.
        // s1's start must not mix into its edit.
        let es = [old("rule", [a, b]), engine("edit", [b, c]), old("start", [e], session: "s1"), engine("start", [e]),
                  old("rule", [d], session: "s2"), engine("edit", [], session: "s2")]
        let r = MemoryEngineReport.compute(es)
        #expect(r.edit.overlap == 1.0 / 3, "old a,b,d -> only b is also new: \(String(describing: r.edit.overlap))")
        #expect(r.edit.newOnly == 1)
        #expect(r.start.overlap == 1 && r.start.newOnly == 0)
    }

    @Test func theNewStartPairsWithTheOldPromptDelivery() {
        // the new engine's `start` fires per prompt; the old one's per-prompt delivery has moment `prompt`
        let es = [old("prompt", [a, b]), engine("start", [a])]
        let r = MemoryEngineReport.compute(es)
        #expect(r.start.overlap == 0.5 && r.total.overlap == 0.5, "\(r.start) \(r.total)")
    }

    @Test func theNewStartStillPairsWithTheOldChecklistAndBytesCountBoth() {
        let es = [old("checklist", [a, b]), old("prompt", [c]), engine("start", [a, c], bytes: 50)]
        let r = MemoryEngineReport.compute(es)
        #expect(r.start.overlap == 2.0 / 3, "\(r.start)")
        #expect(r.start.oldBytes == 200, "checklist 100 + prompt 100 against one request: \(String(describing: r.start.oldBytes))")
    }

    @Test func overlapWithoutOldDeliveryIsNoData() {
        let r = MemoryEngineReport.compute([engine("edit", [a])])
        #expect(r.edit.overlap == nil && r.edit.newOnly == 1)
    }

    @Test func noiseCutAndUsePreservedUseTheOldOnesEvidence() {
        // old gave a, b, c, d in s1 (start). a, b were used (evidence in the session); c, d were not.
        // new would give a and c: preserves 1 of 2 used; cuts 1 of 2 unused (d).
        let es = [old("start", [a, b, c, d]), used([a]), used([b], where: "get"), engine("start", [a, c])]
        let r = MemoryEngineReport.compute(es)
        #expect(r.start.usePreserved == 0.5 && r.start.noiseCut == 0.5, "\(r.start)")
    }

    @Test func useProxiesAreNoDataWithoutTheCases() {
        // nothing the old one delivered had evidence: nothing to preserve; nothing unused either when all were used
        let none = MemoryEngineReport.compute([old("start", [a]), engine("start", [a])])
        #expect(none.start.usePreserved == nil && none.start.noiseCut == 0)
        let all = MemoryEngineReport.compute([old("start", [a]), used([a]), engine("start", [])])
        #expect(all.start.noiseCut == nil && all.start.usePreserved == 0)
    }

    @Test func convergenceCountsOnlyLaterSearchesOfNewOnlyIdsInTheSameSession() {
        // new-only: c, d. The agent searches c afterwards (same terminal: same session); d never. A search before the
        // engine event does not count, nor does a search in another session.
        let early = searched([c])
        let es = [old("start", [a]), early, engine("start", [a, c, d]), searched([c]), used([d], session: "other", where: "get")]
        let r = MemoryEngineReport.compute(es)
        #expect(r.start.newOnly == 2 && r.start.convergence == 0.5, "\(r.start)")
    }

    @Test func convergenceCountsAGetInTheSession() {
        let es = [engine("start", [c]), used([c], where: "get")]
        #expect(MemoryEngineReport.compute(es).start.convergence == 1)
    }

    @Test func captureRateIsAgentSavesOverThoseAndAcceptedProposals() {
        var save = MemoryEvent(type: .created, ids: [a], source: "agent"); save.at = when()
        var save2 = MemoryEvent(type: .created, ids: [b], source: "agent"); save2.at = when()
        var sweep = MemoryEvent(type: .sweep, ids: [c, d], hits: 2, source: "sweep"); sweep.at = when()
        var accepted = MemoryEvent(type: .created, ids: [c], source: "user"); accepted.at = when()   // the owner accepted c, not d
        var owner = MemoryEvent(type: .created, ids: [e], source: "user"); owner.at = when()   // the owner's own save: not a proposal
        let r = MemoryEngineReport.compute([save, save2, sweep, accepted, owner])
        #expect(r.agentSaves == 2 && r.acceptedProposals == 1 && r.captureRate == 2.0 / 3)
        #expect(MemoryEngineReport.compute([sweep]).captureRate == nil, "no save and nothing accepted: no data, not 0")
    }

    @Test func textStatesTheProxiesAndTheLimits() {
        let t = MemoryEngineReport.compute([engine("start", [a])]).text(english: true)
        #expect(t.contains("proxies") && t.contains("MemoryQuality"))
        #expect(!t.lowercased().contains("debug"))
        let pt = MemoryEngineReport.compute([engine("start", [a])]).text(english: false)
        #expect(pt.contains("proxies") && pt.contains("MemoryQuality") && !pt.lowercased().contains("debug"))
    }

    /// A line written before `ms` and `bytes` were stamped on `.engine` still decodes, with both absent.
    @Test func oldEngineLinesDecode() throws {
        let line = #"{"at":"2026-12-20T10:00:00Z","ids":["00000000-0000-0000-0000-0000000000B1"],"session":"s1","type":"engine","where":"start"}"#
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let ev = try dec.decode(MemoryEvent.self, from: Data(line.utf8))
        #expect(ev.type == .engine && ev.ms == nil && ev.bytes == nil && ev.where == "start" && ev.ids?.count == 1)
    }

    @Test func newLinesRoundTripMsAndBytes() throws {
        let ev = engine("edit", [a], bytes: 321, ms: 12.5)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(MemoryEvent.self, from: enc.encode(ev))
        #expect(back.bytes == 321 && back.ms == 12.5)
    }

    @Test func sinceDefaultsAreTheStatsOnes() {
        let now = Date(timeIntervalSince1970: 2_000_000), weekAgo = Date(timeIntervalSince1970: 2_000_000 - 604_800)
        #expect(MemoryEngineReport.window("7d", now: now) == weekAgo)
        #expect(MemoryEngineReport.window(nil, now: now) == weekAgo)
        #expect(MemoryEngineReport.window("nonsense", now: now) == nil)
    }
}

/// Who may call `memory.engine`: a terminal reads the report and nothing else; the rest stays admin-only.
@Suite(.serialized) struct MemoryEngineReportCommandTests {
    private func call(_ d: Daemon, _ p: Paths, terminal: (id: String, token: String)?, _ args: [String: JSONValue]) async throws -> Response {
        let req = terminal.map { Request(id: "r", terminalId: $0.id, token: $0.token, command: "memory.engine", args: args) }
            ?? Request(id: "r", token: d.adminToken, command: "memory.engine", args: args)
        return try await UnixSocketClient.send(req, to: p.socket, timeoutSeconds: 60)
    }

    @Test func aTerminalReadsTheReportAndNothingElse() async throws {
        try await withDaemon { d, p in
            let spawn = try await UnixSocketClient.send(Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                                                 args: ["name": .string("rep"), "preset": .string("shell")]), to: p.socket, timeoutSeconds: 60)
            guard case .object(let o)? = spawn.result, case .string(let id)? = o["id"] else { Issue.record("spawn"); return }
            let me = (id: id, token: try await tokenOf(d, id))

            let report = try await call(d, p, terminal: me, ["action": .string("report")])
            #expect(report.ok, "\(report)")
            if case .object(let r)? = report.result { #expect(r["output"] != nil && r["total"] != nil) } else { Issue.record("no object") }

            for args: [String: JSONValue] in [["action": .string("mode")], ["action": .string("status")], ["action": .string("sync")],
                                               ["action": .string("links")], ["action": .string("recall")], ["action": .string("tick")],
                                               ["action": .string("state")], ["action": .string("nonsense")], ["action": .string("Report")], [:]] {
                let denied = try await call(d, p, terminal: me, args)
                #expect(!denied.ok && denied.error?.code == .unauthorized && denied.error?.message.contains("admin-only") == true, "\(args)")
            }

            let admin = try await call(d, p, terminal: nil, ["action": .string("report")])
            #expect(admin.ok)
            let status = try await call(d, p, terminal: nil, ["action": .string("status")])
            #expect(status.ok)
        }
    }
}
