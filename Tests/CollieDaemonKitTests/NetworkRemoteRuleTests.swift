import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n4: map remote (`Action.remote`), a rule's scope by target and `rule-add --file`. No mitmdump nor network: the
/// addon's own behaviour (matching by `collie_target`, the rewrite) is in AddonProtocolTests, run against a fake mitmproxy.
@Suite struct NetworkRemoteRuleTests {
    private func local(_ id: String, target: String? = nil, owner: UUID? = nil) -> MapRule {
        MapRule(id: id, name: nil, enabled: true, match: .init(host: "api.example.com"), action: .local(status: 500, headers: [], bodyB64: nil),
                owner: owner, target: target)
    }
    private func ids(_ file: Data) throws -> [String] {
        let o = try JSONSerialization.jsonObject(with: file) as? [String: Any]
        return (o?["rules"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }
    private func service() -> NetworkService {
        let dir = URL(fileURLWithPath: "/tmp/collie-remote-\(UUID().uuidString.prefix(8))")
        return NetworkService(rules: RuleStore(file: dir.appendingPathComponent("rules.json"), active: dir.appendingPathComponent("run/rules.json")),
                              startProxy: { _ throws(ProtocolError) in throw ProtocolError(code: .internal, message: "no proxy in these tests") },
                              device: { () throws(ProtocolError) in throw ProtocolError(code: .internal, message: "no device") },
                              onlineEmulators: { [] }, emit: { _, _, _ in })
    }

    // MARK: JSON

    @Test func remoteActionRoundTripsAsRemoteObject() throws {
        let a = MapRule.Action.remote(scheme: "http", host: "localhost", port: 3000, pathPrefix: "/v2")
        let json = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(a)) as? [String: Any]
        let r = json?["remote"] as? [String: Any]
        #expect(r?["host"] as? String == "localhost" && r?["port"] as? Int == 3000 && r?["scheme"] as? String == "http" && r?["pathPrefix"] as? String == "/v2")
        #expect(try JSONDecoder().decode(MapRule.Action.self, from: try JSONEncoder().encode(a)) == a)
        let partial = try JSONDecoder().decode(MapRule.Action.self, from: Data(#"{"remote":{"port":8080}}"#.utf8))
        #expect(partial == .remote(scheme: nil, host: nil, port: 8080, pathPrefix: nil))
    }

    @Test func oldJSONWithoutTargetOrOwnerDecodes() throws {
        let old = #"""
        [{"id":"a1","enabled":true,"match":{"host":"h"},"action":{"local":{"status":418,"headers":[],"bodyB64":"aGk="}},"delayMs":0},
         {"id":"b2","enabled":false,"match":{},"action":{"drop":{}},"delayMs":10}]
        """#
        let rules = try JSONDecoder().decode([MapRule].self, from: Data(old.utf8))
        #expect(rules.map(\.target) == [nil, nil] && rules.map(\.owner) == [nil, nil])
        #expect(rules[0].action == .local(status: 418, headers: [], bodyB64: "aGk=") && rules[1].action == .drop)
        // the shapes the pre-n4 synthesized Codable wrote are written again unchanged
        let again = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(rules[1].action)) as? [String: Any]
        #expect(again?.keys.sorted() == ["drop"])
    }

    @Test func unknownActionDecodesValidatesAndListsAsUnknown() throws {
        let newer = #"{"id":"n1","enabled":true,"match":{},"action":{"rewrite":{"x":1}},"delayMs":0,"target":"tv:9"}"#
        let r = try JSONDecoder().decode(MapRule.self, from: Data(newer.utf8))
        #expect(r.action == .unknown("rewrite") && r.target == "tv:9")
        #expect((try? MapRule.validate([r])) != nil)
        guard case .object(let o) = NetworkService.ruleJSON(r) else { Issue.record("not an object"); return }
        #expect(o["action"] == .string("unknown") && o["target"] == .string("tv:9"))
    }

    @Test func unknownActionDoesNotDropTheRulesFile() async throws {
        let dir = URL(fileURLWithPath: "/tmp/collie-remote-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("rules.json")
        try Data(#"""
        [{"id":"n1","enabled":true,"match":{},"action":{"rewrite":{}},"delayMs":0},
         {"id":"l1","enabled":true,"match":{},"action":{"local":{"status":200,"headers":[]}},"delayMs":0}]
        """#.utf8).write(to: file)
        let store = RuleStore(file: file, active: dir.appendingPathComponent("run/rules.json"))
        #expect(await store.all().map(\.id) == ["n1", "l1"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.contains(".bad-") })
    }

    // MARK: scope by target

    @Test func untargetedRuleIsInEverySessionFile() throws {
        let rules = [local("any001")]
        #expect(try ids(MapRule.activeFile(rules)) == ["any001"])
        #expect(try ids(MapRule.activeFile(rules, target: "term:" + UUID().uuidString)) == ["any001"])
    }

    @Test func targetedRuleReachesItsSessionAndNeverAnotherTerminal() throws {
        let a = "term:" + UUID().uuidString, b = "term:" + UUID().uuidString
        let rules = [local("emu001", target: "emulator-5554"), local("terma1", target: a), local("any001")]
        // the shared file (emulators, simulators, host): the addon skips another target's by collie_target
        #expect(try ids(MapRule.activeFile(rules)) == ["emu001", "any001"])
        #expect(try ids(MapRule.activeFile(rules, target: a)) == ["terma1", "any001"])
        #expect(try ids(MapRule.activeFile(rules, target: b)) == ["any001"])
    }

    @Test func mitmArgsCarryTheSessionTarget() {
        let args = MitmProcess.args(port: 1, confdir: URL(fileURLWithPath: "/c"), addon: URL(fileURLWithPath: "/a.py"),
                                    rules: URL(fileURLWithPath: "/r.json"), target: "sim:ABC", upstreamCA: URL(fileURLWithPath: "/u.pem"))
        #expect(args.contains("collie_target=sim:ABC") && args.contains("collie_rules=/r.json"))
        #expect(!MitmProcess.args(port: 1, confdir: URL(fileURLWithPath: "/c"), addon: URL(fileURLWithPath: "/a.py")).contains { $0.hasPrefix("collie_target") })
    }

    @Test func remoteKeepsUpstreamVerification() {
        // nothing in the addon or the args turns verification off; the trusted-CA bundle is still passed
        let args = MitmProcess.args(port: 1, confdir: URL(fileURLWithPath: "/c"), addon: URL(fileURLWithPath: "/a.py"),
                                    rules: URL(fileURLWithPath: "/r.json"), target: "host", upstreamCA: URL(fileURLWithPath: "/u.pem"))
        #expect(args.contains("ssl_verify_upstream_trusted_ca=/u.pem"))
        #expect(!args.contains { $0.contains("ssl_insecure") })
        #expect(!AddonScript.source.contains("ssl_insecure") && !AddonScript.source.contains("options.ssl") && !AddonScript.source.contains("options.update"))
    }

    // MARK: rule-add args

    @Test func remoteArgParsesURLAndHostPort() async throws {
        let s = service()
        #expect(try await s.makeRule(["remote": "https://localhost:3000/v2"], bodyFile: nil, serial: nil).action
                == .remote(scheme: "https", host: "localhost", port: 3000, pathPrefix: "/v2"))
        #expect(try await s.makeRule(["remote": "localhost:3000"], bodyFile: nil, serial: nil).action
                == .remote(scheme: nil, host: "localhost", port: 3000, pathPrefix: nil))
        #expect(try await s.makeRule(["remote": "http://127.0.0.1/"], bodyFile: nil, serial: nil).action
                == .remote(scheme: "http", host: "127.0.0.1", port: nil, pathPrefix: nil))
    }

    @Test func remoteRefusesBadDestinationsAndResponseArgs() async throws {
        let s = service()
        for bad in ["ftp://h", "http://h:99999", "http://h/x?y=1", "http://u:p@h", "/only/path"] {
            await #expect(throws: ProtocolError.self, "\(bad)") { _ = try await s.makeRule(["remote": .string(bad)], bodyFile: nil, serial: nil) }
        }
        for extra: [String: JSONValue] in [["drop": true], ["status": 404], ["body": "x"]] {
            await #expect(throws: ProtocolError.self) { _ = try await s.makeRule(extra.merging(["remote": "h:1"]) { a, _ in a }, bodyFile: nil, serial: nil) }
        }
        await #expect(throws: ProtocolError.self) { _ = try await s.makeRule(["remote": "h:1"], bodyFile: Data("x".utf8), serial: nil) }
        #expect(throws: MapRuleError.self) {
            try MapRule.validate([MapRule(id: "r", name: nil, enabled: true, match: .init(), action: .remote(scheme: nil, host: nil, port: nil, pathPrefix: nil))])
        }
    }

    @Test func ruleListShowsTargetOwnerAndActionKind() {
        let me = UUID()
        let r = MapRule(id: "rm0001", name: nil, enabled: true, match: .init(host: "api.prod.com"),
                        action: .remote(scheme: "http", host: "localhost", port: 3000, pathPrefix: nil), owner: me, target: "term:" + me.uuidString)
        guard case .object(let o) = NetworkService.ruleJSON(r), case .object(let remote)? = o["remote"] else { Issue.record("json"); return }
        #expect(o["action"] == .string("remote") && o["target"] == .string("term:" + me.uuidString) && o["owner"] == .string(me.uuidString))
        #expect(remote["host"] == .string("localhost") && remote["port"] == .number(3000) && remote["pathPrefix"] == nil)
        #expect(CommandRouter.cardText(r).contains("http://localhost:3000"))
    }

    // MARK: through the daemon

    private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
    }
    private func rows(_ r: Response) -> [[String: JSONValue]] {
        guard case .array(let a)? = r.result else { return [] }
        return a.compactMap { if case .object(let o) = $0 { o } else { nil } }
    }

    @Test func fileIsCopiedAtAddAndNeverReadAgain() async throws {
        try await withDaemon { d, p in
            let f = URL(fileURLWithPath: "/tmp/collie-rfile-\(UUID().uuidString.prefix(6)).json")
            defer { try? FileManager.default.removeItem(at: f) }
            try Data(#"{"mocked":true}"#.utf8).write(to: f)
            let add = try await admin(d, p, "network.rule-add", ["path": "/x", "file": .string(f.path)])
            #expect(add.ok, "\(add)")
            try Data("changed and much longer than before".utf8).write(to: f)   // the store has its own copy
            try FileManager.default.removeItem(at: f)
            let list = rows(try await admin(d, p, "network.rule-list"))
            #expect(list.count == 1 && list[0]["bodySize"] == .number(Double(#"{"mocked":true}"#.utf8.count)) && list[0]["action"] == .string("local"))
        }
    }

    @Test func fileTooLargeOrBothFlagsRefused() async throws {
        try await withDaemon { d, p in
            let big = URL(fileURLWithPath: "/tmp/collie-rbig-\(UUID().uuidString.prefix(6)).bin")
            defer { try? FileManager.default.removeItem(at: big) }
            try Data(count: MapRule.maxBody + 1).write(to: big)
            let r = try await admin(d, p, "network.rule-add", ["path": "/y", "file": .string(big.path)])
            #expect(r.error?.code == .invalidArgs && r.error?.message.contains("5 MiB") == true, "\(r)")
            let both = try await admin(d, p, "network.rule-add", ["path": "/y", "file": .string(big.path), "body-file": .string(big.path)])
            #expect(both.error?.code == .invalidArgs, "\(both)")
            #expect(rows(try await admin(d, p, "network.rule-list")).isEmpty)
        }
    }

    @Test func fileOutsideTheTerminalsProjectRefused() async throws {
        try await withDaemon { d, p in
            let s = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                args: ["name": "M", "preset": "shell", "cwd": "/tmp", "shepherd": true]), timeoutSeconds: 60)
            guard case .object(let o)? = s.result, case .string(let id)? = o["id"] else { Issue.record("\(s)"); return }
            let token = try await tokenOf(d, id)
            func call(_ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
                try await send(p, Request(id: "c", terminalId: id, token: token, command: cmd, args: args, cwd: "/tmp"), timeoutSeconds: 30)
            }
            #expect(try await call("panel.open", ["plugin": "network"]).ok)
            let outside = FileManager.default.temporaryDirectory.appendingPathComponent("collie-rout-\(UUID().uuidString.prefix(6)).json")
            defer { try? FileManager.default.removeItem(at: outside) }
            try Data("{}".utf8).write(to: outside)
            let r = try await call("network.rule-add", ["path": "/x", "file": .string(outside.path)])
            #expect(r.error?.code == .unauthorized && r.error?.message.contains("--file") == true, "\(r)")
        }
    }

    @Test func ruleAddTargetScopesTheRule() async throws {
        try await withDaemon { d, p in
            let add = try await admin(d, p, "network.rule-add", ["host": "api.prod.com", "remote": "http://localhost:3000", "target": "emulator-5554"])
            #expect(add.ok, "\(add)")
            let any = try await admin(d, p, "network.rule-add", ["host": "x.com", "drop": true])
            #expect(any.ok, "\(any)")
            let list = rows(try await admin(d, p, "network.rule-list"))
            #expect(list.map { $0["target"] } == [.string("emulator-5554"), nil])
            #expect(list.map { $0["action"] } == [.string("remote"), .string("drop")])
            let bad = try await admin(d, p, "network.rule-add", ["host": "x.com", "drop": true, "target": "tv:9"])
            #expect(bad.error?.code == .invalidArgs, "\(bad)")
        }
    }
}
