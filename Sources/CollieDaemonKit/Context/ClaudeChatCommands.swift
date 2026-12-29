import Foundation
import CollieCore
import CollieProtocol

/// `terminal.chat` (design 2026-12-28-terminal-chat-panel, slice 1): the app reads a Claude terminal's conversation as
/// structured entries, from the same vetted transcript `check` reads. The app alone: an agent has `check` for that.
extension CommandRouter {
    func terminalChatCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        guard try await principal(r, peer: peer) == nil else {
            throw ProtocolError(code: .unauthorized, message: tr("só o app lê a conversa de um terminal", "only the app reads a terminal's conversation"))
        }
        if r.command == "terminal.chat.list" {
            // ponytail: a terminal counts once its agent is claude or a Claude transcript was named by a hook
            return .array(ws.terminals.filter { Self.agentName($0) == "claude" || claudeChecks.path[$0.id] != nil }
                .map { .object(["id": .string($0.id.uuidString.lowercased()), "name": .string($0.name)]) })
        }
        let key = try need(r, "terminal")
        guard let t = ws.terminals.first(where: { $0.id.uuidString.caseInsensitiveCompare(key) == .orderedSame })
                ?? ws.terminals.first(where: { $0.name == key }) else {
            throw ProtocolError(code: .notFound, message: "No terminal '\(key)'")
        }
        guard Self.agentName(t) == "claude" || claudeChecks.path[t.id] != nil else {
            throw ProtocolError(code: .invalidArgs, message: tr("só terminais Claude têm conversa estruturada", "only Claude terminals have a structured conversation"))
        }
        var cursor: ClaudeCheck.Cursor?
        if let since = str(r, "since") {
            guard let c = ClaudeCheck.decode(since) else {
                throw ProtocolError(code: .invalidArgs, message: "since takes the `next` value a read returned")
            }
            cursor = c
        }
        let n = Int(try num(r, "lines", max: 5_000) ?? 300)
        let (url, held) = await claudeTranscript(t.id)
        guard let url else {
            let why = held.flatMap { h in ws.terminals.first { $0.id == h }?.name }.map { "held by \($0)" } ?? "starting"
            return .object(["entries": .array([]), "settled": .object([:]), "now": .string(held == nil ? "starting" : "unknown"),
                            "note": .string(why)])
        }
        let projects = await claudeProjectsDir(t), secrets = await auth.secrets(), at = Date()
        guard let read = ClaudeCheck.readChat(url, projects: projects, since: cursor, maxLines: n, secrets: secrets) else {
            return .object(["entries": .array([]), "settled": .object([:]), "now": .string("unknown"), "note": .string("unreadable")])
        }
        // `now` always from the plain tail: a window after `since` may not reach back to the open tool
        let tailView = ClaudeCheck.read(url, projects: projects, maxLines: 50, secrets: secrets, now: at)?.view
        let state = ClaudeCheck.now(claudeSignals(t.id), view: tailView ?? ClaudeCheck.View(lines: [], open: [], sidechain: 0),
                                    lastWrite: (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date, at: at)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let entries = try JSONDecoder().decode(JSONValue.self, from: enc.encode(read.chat.entries))
        return .object([
            "entries": entries,
            "settled": .object(read.chat.settled.mapValues { .string($0.rawValue) }),
            "next": .string(ClaudeCheck.encode(read.cursor)),
            "now": .string(state),
            "reset": .bool(read.reset),
            "sidechain": .number(Double(read.chat.sidechain)),
        ])
    }

    /// `tid`'s transcript may have grown: tell the open chat panels (`chat.changed {terminal}`), which re-read by `since`.
    /// Cheap with no chat panel open: one scan of the panel list.
    func chatTouched(_ tid: UUID) async {
        for p in ws.panels where p.pluginId == "chat" {
            await pluginEmitted(panel: p.id, name: "chat.changed", payload: .object(["terminal": .string(tid.uuidString.lowercased())]))
        }
    }
}
