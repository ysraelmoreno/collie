import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private let t0: TimeInterval = 1_797_760_800   // 2026-12-20T10:00:00Z

private func call(_ raw: String, terminal: UUID, at: TimeInterval, agent: String = "claude", id: String = "m") -> LedgerEntry {
    LedgerEntry(TokenTurn(messageId: id, at: at, model: "claude-opus-5-5", input: 10, output: 20, cacheRead: 300, cacheWrite: 40,
                          toolOut: 5, userTurn: 1, sidechain: false), session: raw, agent: agent, paddock: "collie", terminal: terminal)
}

private extension CommandRouter {
    func tkInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
}

private struct Term { var rec: TerminalRecord; var token: String }

private func term(_ d: Daemon, _ name: String) async -> Term {
    let rec = TerminalRecord(id: UUID(), name: name, preset: .shell, command: nil, cwd: "/tmp", isShepherd: false)
    await d.router.tkInsert(rec)
    return Term(rec: rec, token: await d.router.auth.issue(for: rec.id))
}
private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args))
}
private func asTerm(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "t", terminalId: t.rec.id.uuidString, token: t.token, command: cmd, args: args))
}
private func obj(_ r: Response) -> [String: JSONValue] { if case .object(let o)? = r.result { o } else { [:] } }

/// Token cost visualizer, Task 6: `tokens.*` and the `token_usage` MCP tool.
@Suite struct TokenCommandsTests {
    @Test func reportJSONSchemaIsStable() async throws {
        try await withDaemon { d, p in
            let dev = await term(d, "dev")
            await d.router.tokenCapture.ledger.append([call("sess-A", terminal: dev.rec.id, at: t0)])
            let r = try await admin(d, p, "tokens.report", ["session": .string("dev")])
            #expect(r.ok, "\(r)")
            let o = obj(r)
            #expect(Set(o.keys) == ["schema", "session", "agent", "model", "turns", "totals", "relativeIndex", "window", "windowLimit",
                                    "windowFraction", "heaviest", "cacheMisses", "bigToolOutputs", "comparison", "balance", "usage"], "\(o.keys)")
            #expect(o["schema"] == .number(1) && o["balance"] == .null && o["session"] == .string(TokenLedger.sessionKey(raw: "sess-A")))
            if case .object(let c)? = o["comparison"] { #expect(Set(c.keys) == ["baseSessions", "medianIndex", "ratio", "state"]) }
            else { Issue.record("no comparison") }
        }
    }

    @Test func anyTerminalCanRead() async throws {
        try await withDaemon { d, p in
            let a = await term(d, "a"), b = await term(d, "b")
            await d.router.tokenCapture.ledger.append([call("sess-a", terminal: a.rec.id, at: t0), call("sess-b", terminal: b.rec.id, at: t0 + 60)])
            let mine = try await asTerm(p, a, "tokens.report")   // no session: the caller's own latest, not the newest overall
            #expect(mine.ok && obj(mine)["session"] == .string(TokenLedger.sessionKey(raw: "sess-a")), "\(mine)")
            let raw = try await asTerm(p, a, "tokens.report", ["session": .string("sess-b")])   // a raw Claude session id
            #expect(raw.ok && obj(raw)["session"] == .string(TokenLedger.sessionKey(raw: "sess-b")), "\(raw)")
            let latest = try await admin(d, p, "tokens.report")   // the app: the latest overall
            #expect(obj(latest)["session"] == .string(TokenLedger.sessionKey(raw: "sess-b")))
            let list = try await asTerm(p, b, "tokens.list")
            if case .array(let rows)? = list.result { #expect(rows.count == 2) } else { Issue.record("\(list)") }
            let tool = try await asTerm(p, a, "token.usage")
            if case .string(let s)? = obj(tool)["output"] { #expect(s.split(separator: "\n").count <= 14, "\(s)") } else { Issue.record("\(tool)") }
        }
    }

    @Test func clearAndPauseRefuseATerminal() async throws {
        try await withDaemon { d, p in
            let t = await term(d, "dev")
            for (cmd, args) in [("tokens.clear", [:]), ("tokens.pause", ["on": JSONValue.string("on")])] as [(String, [String: JSONValue])] {
                let r = try await asTerm(p, t, cmd, args)
                #expect(!r.ok && r.error?.code == .unauthorized, "\(cmd) \(r)")
            }
            #expect(await d.router.tokenCapture.ledger.paused == false)
        }
    }

    @Test func pauseStopsTheLedger() async throws {
        try await withDaemon { d, p in
            let l = await d.router.tokenCapture.ledger, tid = UUID()
            let on = try await admin(d, p, "tokens.pause", ["on": .bool(true)])
            #expect(on.ok, "\(on)")
            await l.append([call("s", terminal: tid, at: t0)])
            #expect(await l.entries(since: nil).isEmpty)
            let off = try await admin(d, p, "tokens.pause", ["on": .string("off")])
            #expect(off.ok, "\(off)")
            await l.append([call("s", terminal: tid, at: t0)])
            #expect(await l.entries(since: nil).count == 1)
            let cleared = try await admin(d, p, "tokens.clear")
            #expect(cleared.ok, "\(cleared)")
            #expect(await l.entries(since: nil).isEmpty)
        }
    }

    @Test func unknownSessionIsAnError() async throws {
        try await withDaemon { d, p in
            await d.router.tokenCapture.ledger.append([call("s", terminal: UUID(), at: t0)])
            let r = try await admin(d, p, "tokens.report", ["session": .string("nope")])
            #expect(!r.ok && r.error?.code == .notFound, "\(r)")
        }
    }

    @Test func textFormHasNoMoneyWord() throws {
        var e = [call("s", terminal: UUID(), at: t0, id: "1"), call("s", terminal: UUID(), at: t0 + 1, id: "2")]
        e[1].toolOut = 9_000
        let ctx = ContextMetrics.Entry(at: t0, channel: "commandOutput", where: "output", source: "check", agent: "claude", model: nil,
                                       paddock: ContextMetrics.hash("collie"), bytesIn: 4_000, bytesOut: 400, tokensIn: 1_000, tokensOut: 100,
                                       wrapped: true, budgetOn: true, ref: "r-1")
        let real = try #require(TokenReportMath.make(session: e[0].session, ledger: e, context: [ctx], events: [], now: Date()))
        var none = real; none.usage = "sem-dados"
        for rep in [real, none] {
            let s = TokenReportText.text(rep)
            #expect(s.split(separator: "\n").count <= 14, "\(s)")
            for w in ["$", "preço", "price", "USD", "R$", "custo em", "dólar", "dollar"] { #expect(!s.localizedCaseInsensitiveContains(w), "\(w): \(s)") }
            #expect(s.contains(tr("medido", "measured")) && s.contains(tr("estimado", "estimated")), "\(s)")
        }
        #expect(TokenReportText.text(none).contains(tr("sem dados de uso do agente", "no usage data from the agent")))
        #expect(!TokenReportText.text(real).contains(tr("sem dados de uso do agente", "no usage data from the agent")))
    }
}
