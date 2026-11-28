import Testing
import Foundation
import os
import CollieCore
import CollieProtocol
import CollieNetwork
@testable import CollieDaemonKit

/// n19: `rule-add --from` by a terminal, of a flow of a session that is not its own `term:`, keeps only the response's
/// shape: allowlisted headers, the status, and a JSON body with every value omitted (anything else: empty).
/// Fakes only: proxies whose addon lines the test writes, a device that logs; nothing touches this Mac.
private final class FakeProxy: NetworkProxy, @unchecked Sendable {
    let port: Int
    let caCert: URL
    let upstreamCA = UpstreamCA(url: URL(fileURLWithPath: "/tmp/fake-up.pem"), mode: .system, certs: nil, reason: nil)
    let lines: AsyncStream<String>
    private let cont: AsyncStream<String>.Continuation
    init(port: Int, ca: URL) { self.port = port; caCert = ca; (lines, cont) = AsyncStream.makeStream(of: String.self) }
    func consumed(_ line: String) {}
    var dropped: Int { 0 }
    var exited: Int32? { nil }
    func send(_ line: String) { cont.yield(line) }
    func restart() async throws(ProtocolError) -> any NetworkProxy { FakeProxy(port: port, ca: caCert) }
    func stop() { cont.finish() }
}

private final class Proxies: @unchecked Sendable {
    let ca = URL(fileURLWithPath: "/tmp/collie-n19-ca-\(UUID().uuidString.prefix(8)).pem")
    private let state = OSAllocatedUnfairLock(initialState: (next: 44000, by: [String: FakeProxy]()))
    func start(_ target: String) -> FakeProxy {
        if !FileManager.default.fileExists(atPath: ca.path) { FileManager.default.createFile(atPath: ca.path, contents: Data("FAKE".utf8)) }
        return state.withLock { s in s.next += 1; let p = FakeProxy(port: s.next, ca: ca); s.by[target] = p; return p }
    }
    subscript(_ target: String) -> FakeProxy? { state.withLock { $0.by[target] } }
}

private struct LogDevice: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        .init(sdk: 37, hash: "c8750f0d", system: "mounted", user: "added", previousProxy: "null", restartSuggested: [])
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
}

private extension CommandRouter {
    func n19Insert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func n19Panel(leashedTo t: UUID) {
        let p = Panel(id: UUID(), name: "Rede", pluginId: "network", placement: .canvas, state: [:])
        ws.panels.append(p)
        ws.connections.append(Connection(a: t, b: p.id))
    }
}

private func settle(_ what: String, within: Duration = .seconds(10), _ cond: () async -> Bool) async -> Bool {
    let end = ContinuousClock.now + within
    while ContinuousClock.now < end {
        if await cond() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    let ok = await cond()
    if !ok { Issue.record("timed out after \(within) waiting for: \(what)") }
    return ok
}

private let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJhbmEifQ.c2lnbmF0dXJl"
/// The values a sweep looks for: none may reach the rule, `rule-list` or the card.
private let secrets = ["sid-s3cr3t", "abc-opaque", "AMZSIG123", "xkey-9f", jwt, "ana-real", "42424242", "item-real", "xyz-csrf", "tok-in-path"]
private let jsonBody = #"{"jwt":"\#(jwt)","auth":"\#(jwt)","bearer":"abc-opaque","data":{"bearer":"\#(jwt)","user":"ana-real","n":42424242,"ok":true,"none":null},"items":[{"id":"item-real","price":9.5},"\#(jwt)",7],"flag":false}"#
private let htmlBody = #"<html><head><meta name="csrf-token" content="xyz-csrf"></head><body><form><input name="csrf_token" value="xyz-csrf"></form></body></html>"#

private func request(_ id: String, path: String = "/me") -> String {
    #"{"type":"request","id":"\#(id)","ts":1730000000.1,"method":"GET","url":"https://api.example.com\#(path)","httpVersion":"HTTP/1.1","headers":[],"body":null,"tls":null}"#
}
private func response(_ id: String, body: String, type: String) -> String {
    let b64 = Data(body.utf8).base64EncodedString()
    let headers = [("Set-Cookie", "sid=sid-s3cr3t; HttpOnly"), ("Authorization", "bearer abc-opaque"),
                   ("Location", "https://s3.example.com/o?X-Amz-Signature=AMZSIG123&X-Amz-Expires=60"), ("x-api-key", "xkey-9f"),
                   ("X-Request-Id", "tok-in-path"), ("Content-Type", type), ("Cache-Control", "no-store"), ("Vary", "Accept"),
                   ("Content-Language", "pt-BR"), ("Access-Control-Allow-Origin", "*")]
        .map { #"{"name":"\#($0.0)","value":"\#($0.1)"}"# }.joined(separator: ",")
    return #"{"type":"response","id":"\#(id)","ts":1730000000.3,"status":201,"headers":[\#(headers)],"body":{"size":\#(body.utf8.count),"truncated":false,"contentEncoding":null,"data":"\#(b64)"}}"#
}

@Suite(.serialized) struct NetworkFromFlowShapeOnlyTests {
    typealias Agent = (id: UUID, token: String, term: String, root: URL)
    static let emu = "emulator-5554"

    /// Agent A (`--net`, a panel, its project in a temp dir), the emulator attached by the owner: `fj1` (JSON) and `fh1`
    /// (HTML) on the emulator, `fa1` (JSON) on `term:A`.
    private func withRig(_ body: (Daemon, Paths, Agent) async throws -> Void) async throws {
        let proxies = Proxies()
        let d0 = URL(fileURLWithPath: "/tmp/collie-n19-rules-\(UUID().uuidString.prefix(8))")
        let root = URL(fileURLWithPath: "/tmp/collie-n19-proj-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let realRoot = URL(fileURLWithPath: SignedAppCheck.realPath(root))
        defer { try? FileManager.default.removeItem(at: d0); try? FileManager.default.removeItem(at: root) }
        try await withDaemon(configure: { c in
            c.networkService = { emit in
                NetworkService(pollInterval: .seconds(3600), rules: RuleStore(file: d0.appendingPathComponent("all.json"), active: d0.appendingPathComponent("run/rules.json")),
                               startProxy: { t throws(ProtocolError) in proxies.start(t) }, device: { LogDevice() },
                               onlineEmulators: { [Self.emu] }, emit: emit)
            }
            c.ruleCardWait = 1
        }) { d, p in
            var rec = TerminalRecord(id: UUID(), name: "A", preset: .shell, command: nil, cwd: realRoot.path, isShepherd: true)
            rec.net = true
            rec.projectRoot = realRoot.path
            await d.router.n19Insert(rec)
            _ = try await d.router.network.terminalEnv(rec.id, ca: nil)
            await d.router.n19Panel(leashedTo: rec.id)
            let a: Agent = (rec.id, await d.router.auth.issue(for: rec.id), NetTarget.terminal(rec.id).id, realRoot)
            _ = try await admin(d, p, "network.attach", ["serial": .string(Self.emu)])
            proxies[Self.emu]?.send(request("fj1")); proxies[Self.emu]?.send(response("fj1", body: jsonBody, type: "application/json"))
            proxies[Self.emu]?.send(request("fh1", path: "/login")); proxies[Self.emu]?.send(response("fh1", body: htmlBody, type: "text/html; charset=utf-8"))
            proxies[a.term]?.send(request("fa1")); proxies[a.term]?.send(response("fa1", body: jsonBody, type: "application/json"))
            #expect(await settle("flows stored") {
                let j = try? await d.router.network.get(Self.emu, id: "fj1"), h = try? await d.router.network.get(Self.emu, id: "fh1")
                let o = try? await d.router.network.get(a.term, id: "fa1")
                return j != nil && h != nil && o != nil
            })
            try await body(d, p, a)
        }
    }

    private func call(_ p: Paths, _ a: Agent, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "t", terminalId: a.id.uuidString, token: a.token, command: cmd, args: args, cwd: a.root.path), timeoutSeconds: 30)
    }

    private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 30)
    }

    private func added(_ r: Response) -> String? {
        if case .object(let o)? = r.result, case .string(let id)? = o["id"] { id } else { nil }
    }

    private func copy(_ d: Daemon, _ p: Paths, _ a: Agent, _ flow: String) async throws -> MapRule? {
        let r = try await call(p, a, "network.rule-add", ["from": .string(flow), "serial": .string(Self.emu), "disabled": true])
        guard let id = added(r) else { Issue.record("\(r)"); return nil }
        return try await d.router.network.rules.rule(id)
    }

    /// The rule as stored on disk plus its decoded body.
    private func text(_ rule: MapRule) -> String {
        String(decoding: (try? JSONEncoder().encode(rule)) ?? Data(), as: UTF8.self) + String(decoding: rule.body ?? Data(), as: UTF8.self)
    }

    private func headers(_ rule: MapRule) -> [Header] {
        if case .local(_, let hs, _) = rule.action { hs } else { [] }
    }

    private func ids(_ file: Data) -> [String] {
        struct F: Decodable { var rules: [MapRule] }
        return ((try? JSONDecoder().decode(F.self, from: file))?.rules ?? []).map(\.id)
    }

    @Test func onlyAllowlistedHeadersAndTheStatusAreKept() async throws {
        try await withRig { d, p, a in
            guard let rule = try await copy(d, p, a, "fj1") else { return }
            let names = Set(headers(rule).map { $0.name.lowercased() })
            #expect(names == ["content-type", "cache-control", "vary", "content-language", "access-control-allow-origin"], "\(names)")
            #expect(headers(rule).first { $0.name == "Content-Type" }?.value == "application/json")
            if case .local(let status, _, _) = rule.action { #expect(status == 201) } else { Issue.record("not local: \(rule.action)") }
            #expect(rule.copiedFrom == Self.emu && rule.creator == a.id && rule.target == nil)
        }
    }

    @Test func aJSONBodyKeepsItsShapeWithEveryValueOmitted() async throws {
        try await withRig { d, p, a in
            guard let rule = try await copy(d, p, a, "fj1") else { return }
            let o = try #require(try JSONSerialization.jsonObject(with: rule.body ?? Data()) as? [String: Any])
            #expect(Set(o.keys) == ["jwt", "auth", "bearer", "data", "items", "flag"])
            #expect(o["jwt"] as? String == "<omitido>" && o["auth"] as? String == "<omitido>" && o["bearer"] as? String == "<omitido>")
            let data = try #require(o["data"] as? [String: Any])
            #expect(data["bearer"] as? String == "<omitido>" && data["user"] as? String == "<omitido>")
            #expect((data["n"] as? NSNumber)?.intValue == 0 && data["ok"] as? Bool == true && data["none"] is NSNull)
            let items = try #require(o["items"] as? [Any])
            #expect(items.count == 3 && items[1] as? String == "<omitido>" && (items[2] as? NSNumber)?.intValue == 0)
            let first = try #require(items[0] as? [String: Any])
            #expect(first["id"] as? String == "<omitido>" && (first["price"] as? NSNumber)?.doubleValue == 0)
            #expect(o["flag"] as? Bool == false)
        }
    }

    @Test func anHTMLBodyIsDroppedAndItsTypeKept() async throws {
        try await withRig { d, p, a in
            guard let rule = try await copy(d, p, a, "fh1") else { return }
            #expect(rule.body?.isEmpty == true)
            #expect(headers(rule).first { $0.name == "Content-Type" }?.value == "text/html; charset=utf-8")
            let list = String(decoding: try JSONEncoder().encode(try await call(p, a, "network.rule-list").result), as: UTF8.self)
            let card = CommandRouter.cardText(rule)
            for s in [text(rule), list, card] { #expect(!s.contains("xyz-csrf"), "\(s)") }
        }
    }

    @Test func noValueOfTheOriginalFlowAppearsInTheRuleNorItsListNorItsCard() async throws {
        try await withRig { d, p, a in
            for flow in ["fj1", "fh1"] {
                guard let rule = try await copy(d, p, a, flow) else { return }
                let mine = String(decoding: try JSONEncoder().encode(try await call(p, a, "network.rule-list").result), as: UTF8.self)
                let app = String(decoding: try JSONEncoder().encode(try await admin(d, p, "network.rule-list").result), as: UTF8.self)
                for where_ in [text(rule), mine, app, CommandRouter.cardText(rule)] {
                    for s in secrets { #expect(!where_.contains(s), "\(s) in \(where_)") }
                }
            }
        }
    }

    @Test func theCardAndRuleListSayItIsShapeOnly() async throws {
        try await withRig { d, p, a in
            guard let rule = try await copy(d, p, a, "fj1") else { return }
            let card = CommandRouter.cardText(rule)
            #expect(card.count <= 300)
            #expect(card.contains(NetworkService.copiedNote(Self.emu)), "\(card)")
            #expect(card.contains("copiada de \(Self.emu)") || card.contains("copied from \(Self.emu)"))
            let r = try await call(p, a, "network.rule-list")
            guard case .array(let rows)? = r.result, case .object(let row)? = rows.first(where: { if case .object(let o) = $0 { o["id"] == .string(rule.id) } else { false } })
            else { Issue.record("\(r)"); return }
            #expect(row["copied"] == .string(NetworkService.copiedNote(Self.emu)) && row["copiedFrom"] == .string(Self.emu))
        }
    }

    @Test func itsOwnTermFlowAndTheOwnerKeepTheRealBody() async throws {
        try await withRig { d, p, a in
            let own = try await call(p, a, "network.rule-add", ["from": "fa1", "target": .string(a.term)])
            guard let oid = added(own) else { Issue.record("\(own)"); return }
            let mine = try await d.router.network.rules.rule(oid)
            #expect(mine.copiedFrom == nil && text(mine).contains("ana-real") && text(mine).contains("sid-s3cr3t"))
            #expect(ids(MapRule.activeFile(await d.router.network.rules.all(), target: a.term)).contains(oid))
            let adm = try await admin(d, p, "network.rule-add", ["from": "fh1", "serial": .string(Self.emu), "disabled": true])
            guard let aid = added(adm) else { Issue.record("\(adm)"); return }
            let theirs = try await d.router.network.rules.rule(aid)
            #expect(theirs.copiedFrom == nil && text(theirs).contains("xyz-csrf") && text(theirs).contains("AMZSIG123"))
        }
    }

    @Test func theTerminalsOwnFileGivesTheBody() async throws {
        try await withRig { d, p, a in
            let f = a.root.appendingPathComponent("mine.json")
            try Data(#"{"user":"mock"}"#.utf8).write(to: f)
            let r = try await call(p, a, "network.rule-add", ["from": "fj1", "serial": .string(Self.emu), "file": .string(f.path), "disabled": true])
            guard let id = added(r) else { Issue.record("\(r)"); return }
            let rule = try await d.router.network.rules.rule(id)
            #expect(rule.body == Data(#"{"user":"mock"}"#.utf8) && rule.copiedFrom == Self.emu)
            #expect(!headers(rule).contains { $0.name.lowercased() == "set-cookie" })
        }
    }

    @Test func anOldMaskedCopiedRuleDecodesAndStaysOutOfItsCreatorsTerm() throws {
        let creator = UUID()
        let old = #"{"id":"cd34ef","enabled":true,"match":{"host":"api.example.com","query":{}},"action":{"local":{"status":200,"headers":[{"name":"Set-Cookie","value":"••• (masked; --reveal on your own term:)"}],"bodyB64":"e30="}},"delayMs":0,"creator":"\#(creator.uuidString)","copiedFrom":"emulator-5554"}"#
        let r = try JSONDecoder().decode(MapRule.self, from: Data(old.utf8))
        #expect(r.copiedFrom == "emulator-5554" && r.creator == creator && r.target == nil)
        #expect(!ids(MapRule.activeFile([r], target: "term:" + creator.uuidString)).contains("cd34ef"))
        #expect(ids(MapRule.activeFile([r])).contains("cd34ef"))
        #expect(CommandRouter.cardText(r).contains(NetworkService.copiedNote("emulator-5554")))
    }

    @Test func shapeOnlyOnItsOwn() {
        #expect(NetworkService.shapeOnly(Data("a=1&session_id=s3cr3t".utf8)).isEmpty)
        #expect(NetworkService.shapeOnly(Data([0xff, 0xfe, 0x00, 0x81])).isEmpty)
        #expect(String(decoding: NetworkService.shapeOnly(Data(#"["x",1,true,null]"#.utf8)), as: UTF8.self) == #"["<omitido>",0,true,null]"#)
        #expect(String(decoding: NetworkService.shapeOnly(Data(#""eyJ.a.b""#.utf8)), as: UTF8.self) == #""<omitido>""#)
        #expect(NetworkService.isShapeHeader("Access-Control-Allow-Credentials") && !NetworkService.isShapeHeader("X-Api-Key")
                && !NetworkService.isShapeHeader("Location") && !NetworkService.isShapeHeader("Set-Cookie"))
    }
}
