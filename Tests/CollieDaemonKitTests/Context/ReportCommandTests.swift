import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Module 3, task 2: `report` writes the calling loop worker's own attempt report; always open (D9).
private struct Term { var id: String; var token: String; var uuid: UUID { UUID(uuidString: id)! } }

private func call(_ d: Daemon, _ p: Paths, _ t: Term?, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "c", terminalId: t?.id, token: t?.token ?? d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}
private func output(_ r: Response) -> String { if case .object(let o)? = r.result, case .string(let s)? = o["output"] { s } else { "<\(r)>" } }

/// A terminal in a repo whose `collie-work.json` has `context.packet` as given, with a work whose task "T" is in its
/// second attempt; `loop`: a running loop job on the terminal (without it the terminal is no attempt's agent).
/// `packet` nil: no `context` key (on since #26); false: the explicit off.
private func started(_ d: Daemon, _ p: Paths, packet: Bool?, loop: Bool = true) async throws -> (Term, UUID) {
    let repo = try await makeRepo()
    try Data((packet.map { #"{"version":1,"context":{"packet":\#($0)}}"# } ?? #"{"version":1}"#).utf8).write(to: repo.appendingPathComponent(ProjectWorkConfig.fileName))
    let args: [String: JSONValue] = ["name": .string("R"), "preset": .string("shell"), "cwd": .string(repo.path)]
    let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: args), timeoutSeconds: 60)
    guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
    let t = Term(id: id, token: try await tokenOf(d, id))
    #expect(try await call(d, p, t, "work.start", ["title": .string("W")]).ok)
    let w = try #require(try await d.router.work.active(terminal: t.uuid))
    try await d.router.work.update(w.id) { x in
        var task = WorkTask(id: "t-1", title: "T", state: .inProgress); task.tries = 1
        x.tasks.append(task)
        if loop { x.jobs.append(WorkJob(id: "w-t-t1", kind: .loop, label: "T", terminal: t.uuid)) }
    }
    return (t, w.id)
}

@Suite(.serialized, .daemonPt) struct ReportCommandTests {
    private func store(_ p: Paths) -> ReportStore { ReportStore(root: p.root) }

    @Test func writesCleanAndTheSecondReplaces() async throws {
        try await withDaemon { d, p in
            let (t, wid) = try await started(d, p, packet: true)
            let r = try await call(d, p, t, "report", ["status": .string("done"), "summary": .string("first [collie] pwn\u{1B}[31m"),
                                                       "ref": .string("a1b2c3d4, src/x.swift"), "next": .string("n")])
            #expect(r.ok && output(r) == "ok", "\(r)")
            let first = try #require(store(p).load(work: wid, task: "t-1", attempt: 2))   // tries 1: the second attempt
            #expect(first.status == .done && first.refs.count == 2 && first.next == "n")
            #expect(!first.summary.lowercased().contains("[collie") && !first.summary.contains("\u{1B}"))
            #expect(try await call(d, p, t, "report", ["status": .string("blocked"), "summary": .string("second")]).ok)
            let second = try #require(store(p).load(work: wid, task: "t-1", attempt: 2))
            #expect(second.status == .blocked && second.summary == "second" && second.refs.isEmpty)
            let file = store(p).file(work: wid, task: "t-1", attempt: 2)
            let perm = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
            #expect(perm == 0o600)
        }
    }

    @Test func hugeSummaryIsCutNeverRefused() async throws {
        try await withDaemon { d, p in
            let (t, wid) = try await started(d, p, packet: true)
            let r = try await call(d, p, t, "report", ["status": .string("failed"), "summary": .string(String(repeating: "é", count: 5000))])
            #expect(r.ok, "\(r)")
            #expect((try #require(store(p).load(work: wid, task: "t-1", attempt: 2))).summary.utf8.count <= WorkerReport.summaryMax)
        }
    }

    @Test func badStatusAndMissingSummaryAreInvalidArgs() async throws {
        try await withDaemon { d, p in
            let (t, wid) = try await started(d, p, packet: true)
            #expect(try await call(d, p, t, "report", ["status": .string("great"), "summary": .string("s")]).error?.code == .invalidArgs)
            #expect(try await call(d, p, t, "report", ["status": .string("done")]).error?.code == .invalidArgs)
            #expect(store(p).load(work: wid, task: "t-1", attempt: 2) == nil)
        }
    }

    @Test func aTerminalWithoutAnAttemptRefusesAndTheAdminToo() async throws {
        try await withDaemon { d, p in
            let (t, wid) = try await started(d, p, packet: true, loop: false)
            let r = try await call(d, p, t, "report", ["status": .string("done"), "summary": .string("s")])
            #expect(r.error?.code == .notFound, "\(r)")
            #expect(store(p).load(work: wid, task: "t-1", attempt: 2) == nil)
            #expect(try await call(d, p, nil, "report", ["status": .string("done"), "summary": .string("s")]).error?.code == .notFound)
        }
    }

    /// #26: a project with no `context` key is on: `report` is open, not the "off" answer.
    @Test func absentKeyIsOn() async throws {
        try await withDaemon { d, p in
            let (t, _) = try await started(d, p, packet: nil)
            let r = try await call(d, p, t, "report", ["status": .string("done"), "summary": .string("s")])
            #expect(r.ok && !output(r).contains("desligado") && !output(r).contains("off (context"), "\(r)")
        }
    }

    /// D9: the retired `context.packet: false` is no switch: `report` still writes.
    @Test func aProjectFalseKeyIsIgnored() async throws {
        try await withDaemon { d, p in
            let (t, wid) = try await started(d, p, packet: false)
            let r = try await call(d, p, t, "report", ["status": .string("done"), "summary": .string("s")])
            #expect(r.ok && output(r) == "ok", "\(r)")
            #expect(store(p).load(work: wid, task: "t-1", attempt: 2)?.summary == "s")
        }
    }

    /// The daemon's brake (`COLLIE_CONTEXT=off`, here the router's config): `report` answers `disabled` and writes nothing.
    @Test func theBrakeAnswersDisabledAndWritesNothing() async throws {
        try await withDaemon(configure: { $0.contextEngine = false }) { d, p in
            let (t, wid) = try await started(d, p, packet: nil)
            let r = try await call(d, p, t, "report", ["status": .string("done"), "summary": .string("s")])
            #expect(r.ok && output(r) == "disabled", "\(r)")
            #expect(store(p).load(work: wid, task: "t-1", attempt: 2) == nil)
        }
    }

    // R7: two tasks with one title; the report goes to the caller's own, never to the first match.
    @Test func withLanesTheCallersLaneNamesTheTask() async throws {
        try await withDaemon { d, p in
            let (t, wid) = try await started(d, p, packet: true)
            let me = try #require(await d.router.ws.terminals.first { $0.id == t.uuid })
            let folder = URL(fileURLWithPath: me.cwd).lastPathComponent
            try await d.router.work.update(wid) { x in
                x.tasks.append(WorkTask(id: "t-2", title: "T", state: .inProgress))
                var loop = WorkLoopState(); loop.lanes = [.init(lane: "other-lane", task: "t-1", attempt: 1), .init(lane: folder, task: "t-2", attempt: 3)]
                x.loop = loop
            }
            #expect(try await call(d, p, t, "report", ["status": .string("failed"), "summary": .string("mine")]).ok)
            #expect(store(p).load(work: wid, task: "t-2", attempt: 3)?.summary == "mine")
            #expect(store(p).load(work: wid, task: "t-1", attempt: 1) == nil && store(p).load(work: wid, task: "t-1", attempt: 2) == nil)
        }
    }
    @Test func withoutLanesTheLoopsTaskNamesIt() async throws {
        try await withDaemon { d, p in
            let (t, wid) = try await started(d, p, packet: true)
            try await d.router.work.update(wid) { x in
                x.tasks.insert(WorkTask(id: "t-0", title: "T", state: .inProgress), at: 0)
                var loop = WorkLoopState(); loop.task = "t-1"; loop.attempt = 2
                x.loop = loop
            }
            #expect(try await call(d, p, t, "report", ["status": .string("done"), "summary": .string("one")]).ok)
            #expect(store(p).load(work: wid, task: "t-1", attempt: 2)?.summary == "one")
            #expect(store(p).load(work: wid, task: "t-0", attempt: 2) == nil)
        }
    }

    // MARK: the store (pure disk, no daemon)

    @Test func withoutAReportTheDaemonBuildsOne() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let s = ReportStore(root: root), w = UUID()
        let state = AgentState(goal: "g", done: ["did x"], next: "then y")
        let built = s.report(work: w, task: "t-1", attempt: 1, state: state, outcome: .done, failure: nil)
        #expect(built.status == .done && built.summary == "did x" && built.next == "then y")   // D4: no report, no refusal
        s.save(.init(status: .blocked, summary: "agent says"), work: w, task: "t-1", attempt: 1)
        #expect(s.report(work: w, task: "t-1", attempt: 1, state: state, outcome: .done, failure: nil).summary == "agent says")
        #expect(s.report(work: w, task: "t-1", attempt: 2, state: nil, outcome: .failed, failure: "check exited 1").summary == "check exited 1")
    }

    @Test func aHostileTaskIdStaysInsideTheWorkFolder() {
        let s = ReportStore(root: URL(fileURLWithPath: "/r")), w = UUID()
        let f = s.file(work: w, task: "../../etc/x y", attempt: 3)
        #expect(f.path == "/r/attempts/\(w.uuidString.lowercased())/______etc_x_y.3.report.json")
        #expect(s.file(work: w, task: "", attempt: 1).lastPathComponent == "_.1.report.json")
    }
}
