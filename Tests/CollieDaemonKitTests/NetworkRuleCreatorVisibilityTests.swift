import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n13: an untargeted rule an agent made (`creator`) mocks that agent's `term:`: another terminal with a network panel
/// never sees, switches, removes, clears nor (by card) turns it on. Its creator keeps it; the owner (admin) sees all.
/// Fakes only: no proxy ever starts, no device, nothing of the real Mac.
private struct NoDevice: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        throw ProtocolError(code: .unavailable, message: "no device in n13 tests")
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
}

private func ids(_ r: Response) -> Set<String> {
    guard case .array(let a)? = r.result else { return [] }
    return Set(a.compactMap { if case .object(let o) = $0, case .string(let id)? = o["id"] { id } else { nil } })
}

@Suite(.serialized) struct NetworkRuleCreatorVisibilityTests {
    typealias Agent = (String, [String: JSONValue]) async throws -> Response
    let a = UUID(), b = UUID()

    private func rule(_ id: String, creator: UUID? = nil, owner: UUID? = nil, target: String? = nil, on: Bool = false) -> MapRule {
        var r = MapRule(id: id, name: nil, enabled: on, match: .init(host: "api.\(id).com"), action: .drop)
        r.creator = creator; r.owner = owner; r.target = target
        return r
    }

    /// Rules: `ra` (untargeted, by A), `rb` (untargeted, by B), `p1` (the owner's, untargeted, no creator).
    /// Terminals A and B, each leashed to its own network panel.
    private func withAgents(extra: [MapRule] = [], _ body: (Daemon, Paths, _ a: Agent, _ b: Agent) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-n13-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = NetworkService(pollInterval: .seconds(3600),
                                     rules: RuleStore(file: dir.appendingPathComponent("rules/all.json"), active: dir.appendingPathComponent("run/rules.json")),
                                     startProxy: { _ throws(ProtocolError) in throw ProtocolError(code: .unavailable, message: "no proxy in n13 tests") },
                                     device: { NoDevice() }, onlineEmulators: { [] }, emit: { _, _, _ in })
        try await withDaemon(configure: { c in c.networkService = { _ in service }; c.ruleCardWait = 1 }) { d, p in
            for r in [rule("ra", creator: a), rule("rb", creator: b), rule("p1")] + extra { _ = try await d.router.network.rules.add(r) }
            var agents: [Agent] = []
            for (id, name) in [(a, "A"), (b, "B")] {
                await d.router.n13Insert(TerminalRecord(id: id, name: name, preset: .shell, command: nil, cwd: "/tmp", isShepherd: true))
                await d.router.n13Panel(leashedTo: id)
                let token = await d.router.auth.issue(for: id)
                agents.append { cmd, args in
                    try await send(p, Request(id: "t", terminalId: id.uuidString, token: token, command: cmd, args: args, cwd: "/tmp"),
                                    timeoutSeconds: 30)
                }
            }
            try await body(d, p, agents[0], agents[1])
        }
    }

    private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
    }

    @Test func anotherAgentDoesNotListTheRuleAndTheSymmetryHolds() async throws {
        try await withAgents { _, _, agentA, agentB in
            let lb = try await agentB("network.rule-list", [:])
            #expect(lb.error == nil && ids(lb) == ["rb", "p1"], "\(lb)")
            let la = try await agentA("network.rule-list", [:])
            #expect(la.error == nil && ids(la) == ["ra", "p1"], "\(la)")
        }
    }

    @Test func anotherAgentGetsNotFoundOnEnableDisableRemove() async throws {
        try await withAgents { d, _, _, agentB in
            for cmd in ["network.rule-enable", "network.rule-disable", "network.rule-remove"] {
                let r = try await agentB(cmd, ["id": "ra"])
                #expect(r.error?.code == .notFound, "\(cmd): \(r)")
            }
            let ra = try await d.router.network.rules.rule("ra")
            #expect(ra.enabled == false && ra.creator == a)
        }
    }

    @Test func anotherAgentCannotDisableItOnceTheOwnerTurnedItOn() async throws {
        try await withAgents { d, p, _, agentB in
            _ = try await admin(d, p, "network.rule-enable", ["id": "ra"])
            let r = try await agentB("network.rule-disable", ["id": "ra"])
            #expect(r.error?.code == .notFound, "\(r)")
            #expect(try await d.router.network.rules.rule("ra").enabled == true)
            // still applies on A's own session, never on B's
            let fileA = MapRule.activeFile(await d.router.network.rules.all(), target: NetTarget.terminal(a).id)
            let fileB = MapRule.activeFile(await d.router.network.rules.all(), target: NetTarget.terminal(b).id)
            #expect(String(decoding: fileA, as: UTF8.self).contains("\"ra\"") && !String(decoding: fileB, as: UTF8.self).contains("\"ra\""))
        }
    }

    @Test func anotherAgentsRuleClearKeepsIt() async throws {
        try await withAgents { d, _, _, agentB in
            let r = try await agentB("network.rule-clear", [:])
            #expect(r.error == nil, "\(r)")
            #expect(Set(await d.router.network.rules.all().map(\.id)) == ["ra"])
        }
    }

    @Test func theCreatorStillSwitchesAndRemovesItsOwn() async throws {
        try await withAgents { d, p, agentA, _ in
            _ = try await admin(d, p, "network.rule-enable", ["id": "ra"])
            let off = try await agentA("network.rule-disable", ["id": "ra"])
            #expect(off.error == nil, "\(off)")
            #expect(try await d.router.network.rules.rule("ra").enabled == false)
            let rm = try await agentA("network.rule-remove", ["id": "ra"])
            #expect(rm.error == nil, "\(rm)")
            #expect(Set(await d.router.network.rules.all().map(\.id)) == ["rb", "p1"])
        }
    }

    @Test func theAdminSeesEveryRuleWithItsCreator() async throws {
        try await withAgents { d, p, _, _ in
            let r = try await admin(d, p, "network.rule-list")
            #expect(ids(r) == ["ra", "rb", "p1"], "\(r)")
            guard case .array(let rows)? = r.result else { Issue.record("no list"); return }
            var creators: [String: JSONValue] = [:]
            for case .object(let o) in rows { if case .string(let id)? = o["id"] { creators[id] = o["creator"] ?? .null } }
            #expect(creators["ra"] == .string(a.uuidString) && creators["rb"] == .string(b.uuidString) && creators["p1"] == .null)
        }
    }

    @Test func aRuleAddedByOneAgentIsHiddenFromTheOther() async throws {
        try await withAgents { d, _, agentA, agentB in
            let add = try await agentB("network.rule-add", ["host": "api.new.com", "drop": true, "disabled": true])
            guard case .object(let o)? = add.result, case .string(let id)? = o["id"] else { Issue.record("\(add)"); return }
            #expect(try await d.router.network.rules.rule(id).creator == b)
            #expect(!ids(try await agentA("network.rule-list", [:])).contains(id))
            #expect(try await agentA("network.rule-enable", ["id": .string(id)]).error?.code == .notFound)
            #expect(ids(try await agentB("network.rule-list", [:])).contains(id))
        }
    }

    @Test func ownedAndTermTargetedRulesStayAsInN9() async throws {
        let owned = rule("oa", owner: a, target: NetTarget.terminal(a).id, on: true)
        let aimed = rule("ta", target: NetTarget.terminal(a).id)
        try await withAgents(extra: [owned, aimed]) { _, _, agentA, agentB in
            let lb = try await agentB("network.rule-list", [:])
            #expect(ids(lb) == ["rb", "p1"], "\(lb)")
            #expect(try await agentB("network.rule-disable", ["id": "oa"]).error?.code == .notFound)
            #expect(try await agentB("network.rule-enable", ["id": "ta"]).error?.code == .notFound)
            #expect(ids(try await agentA("network.rule-list", [:])).isSuperset(of: ["ra", "p1", "oa", "ta"]))
        }
    }
}

private extension CommandRouter {
    func n13Insert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func n13Panel(leashedTo t: UUID) {
        let p = Panel(id: UUID(), name: "Rede", pluginId: "network", placement: .canvas, state: [:])
        ws.panels.append(p)
        ws.connections.append(Connection(a: t, b: p.id))
    }
}
