import Foundation
import CollieProtocol

// cd2-1: what leaves the daemon about a card. Never the agent's raw text: `wire()` writes the already cleaned values
// back as a valid v1 spec (the app parses it again), and the frame carries that.

extension AgentCardSpec {
    /// A v1 JSON of the cleaned values: `AgentCardSpec.parse(spec.wire()) == .success(spec)`. Keys sorted (stable bytes).
    public func wire() -> Data {
        var top: [String: JSONValue] = ["v": .number(1), "kind": .string(kind.rawValue), "title": .string(title)]
        switch kind {
        case .card: top["nodes"] = .array(nodes.map(\.wireValue))
        case .process:
            if let p = process {
                top["app"] = .string(p.app)
                top["show"] = .array(p.show.map { .string($0.rawValue) })
                top["logLines"] = .number(Double(p.logLines))
                top["actions"] = .array(p.actions.compactMap { a in AgentCardAction.table.first { $0.inProcess == a }.map { .string($0.name) } })
            }
        }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(JSONValue.object(top))) ?? Data()
    }
}

extension AgentCardNode {
    var wireValue: JSONValue {
        var o: [String: JSONValue] = ["id": .string(id)]
        func s(_ x: String) -> JSONValue { .string(x) }
        func n(_ x: Double) -> JSONValue { .number(x) }
        switch body {
        case .text(let t, let style):
            o["type"] = s("text"); o["text"] = s(t); o["style"] = s(style.rawValue)
        case .status(let label, let state, let detail):
            o["type"] = s("status"); o["label"] = s(label); o["state"] = s(state.rawValue)
            if let detail { o["detail"] = s(detail) }
        case .list(let items, let ordered):
            o["type"] = s("list"); o["items"] = .array(items.map(s)); o["ordered"] = .bool(ordered)
        case .table(let columns, let rows):
            o["type"] = s("table"); o["columns"] = .array(columns.map(s)); o["rows"] = .array(rows.map { .array($0.map(s)) })
        case .code(let code, let language):
            o["type"] = s("code"); o["code"] = s(code)
            if let language { o["language"] = s(language) }
        case .progress(let label, let value, let total):
            o["type"] = s("progress"); o["label"] = s(label); o["value"] = n(value); o["total"] = n(total)
        case .chart(let style, let series, let labels):
            o["type"] = s("chart"); o["style"] = s(style.rawValue)
            o["series"] = .array(series.map { .object(["name": s($0.name), "points": .array($0.points.map(n))]) })
            if !labels.isEmpty { o["labels"] = .array(labels.map(s)) }
        case .form(let fields, let submit):
            o["type"] = s("form"); o["submit"] = .object(["label": s(submit)])
            o["fields"] = .array(fields.map { f in
                var x: [String: JSONValue] = ["id": s(f.id), "label": s(f.label), "kind": s(f.kind.rawValue), "required": .bool(f.required)]
                if f.kind == .choice { x["options"] = .array(f.options.map(s)) }
                if let p = f.placeholder { x["placeholder"] = s(p) }
                return .object(x)
            })
        case .buttons(let buttons):
            o["type"] = s("buttons")
            o["actions"] = .array(buttons.map { b in
                var x: [String: JSONValue] = ["id": s(b.id), "label": s(b.label)]
                switch b.action {
                case .openURL(let url): x["do"] = s("open-url"); x["url"] = s(url.absoluteString)
                case .copy(let t): x["do"] = s("copy"); x["text"] = s(t)
                case .dismiss: x["do"] = s("dismiss")
                // only notify-agent reaches a card button (the parser builds no other case here)
                case .notifyAgent, .processStart, .processStop, .processRestart, .openAppURL: x["do"] = s("notify-agent")
                }
                return .object(x)
            })
        case .checklist(let items):
            o["type"] = s("checklist")
            o["items"] = .array(items.map { .object(["id": s($0.id), "label": s($0.label), "checked": .bool($0.checked)]) })
        }
        return .object(o)
    }
}

/// cd4-1: the state of a `kind: "process"` card's App, as the daemon resolved it (in the creator's paddock). Every text
/// is cleaned here (and again on the way in): nothing raw from the service reaches the app.
public struct AgentCardProcessStatus: Codable, Sendable, Equatable {
    public static let maxReason = 200, maxLogLine = 300, maxLog = 50
    /// `missing`: no `.collie/apps/<id>/` (or it does not load); `pending`: not approved, or its pin moved (the approval
    /// card is up); `approved`; `noService`: approved, but it declares no `service.start` (no process actions).
    public enum Approval: String, Codable, Sendable, CaseIterable { case missing, pending, approved, noService }
    /// `AppService.Phase`'s names.
    public enum Phase: String, Codable, Sendable, CaseIterable { case stopped, starting, running, failed }

    public let approval: Approval
    public let phase: Phase
    /// Why it failed (≤ 200 characters, one line).
    public let reason: String?
    /// The port of the App's `serviceOrigin`.
    public let port: Int?
    /// The last lines of the service's log (each ≤ 300 characters, one line; at most 50).
    public let log: [String]
    /// The App declares `service.start` (only then `process.restart`).
    public let restartable: Bool

    public init(approval: Approval, phase: Phase = .stopped, reason: String? = nil, port: Int? = nil, log: [String] = [], restartable: Bool = false) {
        self.approval = approval; self.phase = phase; self.port = port; self.restartable = restartable
        self.reason = reason.map { AgentCardText.clean($0, limit: Self.maxReason, lines: 1) }
        self.log = log.suffix(Self.maxLog).map { AgentCardText.clean($0, limit: Self.maxLogLine, lines: 1) }
    }

    private enum K: String, CodingKey { case approval, phase, reason, port, log, restartable }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        self.init(approval: try c.decode(Approval.self, forKey: .approval), phase: try c.decode(Phase.self, forKey: .phase),
                  reason: try c.decodeIfPresent(String.self, forKey: .reason), port: try c.decodeIfPresent(Int.self, forKey: .port),
                  log: try c.decodeIfPresent([String].self, forKey: .log) ?? [], restartable: try c.decodeIfPresent(Bool.self, forKey: .restartable) ?? false)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(approval, forKey: .approval); try c.encode(phase, forKey: .phase)
        try c.encodeIfPresent(reason, forKey: .reason); try c.encodeIfPresent(port, forKey: .port)
        try c.encode(log, forKey: .log); try c.encode(restartable, forKey: .restartable)
    }
}

/// cd2-1: a card agents show, as the app gets it (`agentCard` upsert on show and on each applied update). `spec` is
/// `AgentCardSpec.wire()`: the app parses it again; `createdAt` orders the stack.
public struct AgentCardFrame: Codable, Sendable, Equatable {
    public static let maxCreatorName = 60
    public let id: UUID
    /// The terminal that showed it.
    public let createdBy: UUID
    /// The terminal's name, cleaned (≤ 60 characters, one line).
    public let creatorName: String
    public let paddock: UUID
    public let createdAt: Date
    public let spec: String
    /// cd4-1: a `kind: "process"` card's App state (nil: a `kind: "card"`, or not resolved yet).
    public let process: AgentCardProcessStatus?

    public init(id: UUID, createdBy: UUID, creatorName: String, paddock: UUID, createdAt: Date, spec: String, process: AgentCardProcessStatus? = nil) {
        self.id = id; self.createdBy = createdBy; self.paddock = paddock; self.createdAt = createdAt; self.spec = spec
        self.creatorName = AgentCardText.clean(creatorName, limit: Self.maxCreatorName, lines: 1)
        self.process = process
    }

    private enum K: String, CodingKey { case id, createdBy, creatorName, paddock, createdAt, spec, process }
    /// The name is cleaned again on the way in (a frame is input to the app too).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), createdBy: try c.decode(UUID.self, forKey: .createdBy),
                  creatorName: try c.decode(String.self, forKey: .creatorName), paddock: try c.decode(UUID.self, forKey: .paddock),
                  createdAt: try c.decode(Date.self, forKey: .createdAt), spec: try c.decode(String.self, forKey: .spec),
                  process: try c.decodeIfPresent(AgentCardProcessStatus.self, forKey: .process))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(id, forKey: .id); try c.encode(createdBy, forKey: .createdBy); try c.encode(creatorName, forKey: .creatorName)
        try c.encode(paddock, forKey: .paddock); try c.encode(createdAt, forKey: .createdAt); try c.encode(spec, forKey: .spec)
        try c.encodeIfPresent(process, forKey: .process)
    }
}
