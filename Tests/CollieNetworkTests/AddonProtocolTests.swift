import Testing
import Foundation
@testable import CollieNetwork

@Suite struct AddonProtocolTests {
    @Test func decodesMappedBy() {
        let req = #"{"type":"request","id":"a","ts":1,"method":"GET","url":"http://h/","mappedBy":"abc123"}"#
        let res = #"{"type":"response","id":"a","ts":2,"status":418,"headers":[],"mappedBy":"abc123"}"#
        guard case .request(let r)? = FlowEvent.decode(line: req), case .response(let s)? = FlowEvent.decode(line: res)
        else { Issue.record("not decoded"); return }
        #expect(r.mappedBy == "abc123" && s.mappedBy == "abc123")
        guard case .request(let plain)? = FlowEvent.decode(line: #"{"type":"request","id":"b","ts":1,"method":"GET","url":"http://h/"}"#)
        else { Issue.record("not decoded"); return }
        #expect(plain.mappedBy == nil)
    }

    // MARK: n4: the addon against a fake mitmproxy (python3, no mitmdump, no network)

    /// Runs `AddonScript.source`'s `request` hook on one simulated request with `rules` and `collie_target` = `target`;
    /// returns the request after the hook, whether the flow was killed and the made-up response's status.
    private func run(_ rules: [MapRule], target: String, method: String = "POST", scheme: String = "https", host: String = "api.prod.com",
                     port: Int = 443, path: String = "/v1/items?q=1") throws -> [String: Any] {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("collie-addon-\(UUID().uuidString.prefix(8))")
        let pkg = dir.appendingPathComponent("fake/mitmproxy")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("from . import ctx, http\n".utf8).write(to: pkg.appendingPathComponent("__init__.py"))
        try Data("""
        class _O: pass
        options = _O()
        class log:
            @staticmethod
            def warn(m): pass
        """.utf8).write(to: pkg.appendingPathComponent("ctx.py"))
        try Data("""
        class Response:
            @staticmethod
            def make(status, body, headers):
                r = Response(); r.status_code = status; r.content = body; return r
        """.utf8).write(to: pkg.appendingPathComponent("http.py"))
        try MapRule.activeFile(rules).write(to: dir.appendingPathComponent("rules.json"))
        try Data(AddonScript.source.utf8).write(to: dir.appendingPathComponent("addon.py"))
        let driver = """
        import asyncio, json, sys
        sys.path.insert(0, sys.argv[1] + "/fake")
        from mitmproxy import ctx
        ctx.options.collie_rules = sys.argv[1] + "/rules.json"
        ctx.options.collie_target = sys.argv[2]
        ctx.options.collie_body_cap = 1 << 20
        ns = {}
        exec(open(sys.argv[1] + "/addon.py").read(), ns)
        addon = ns["addons"][0]
        class H:
            def __init__(s, l): s.l = l
            def items(s, multi=False): return list(s.l)
            def get(s, k, d=None): return next((v for n, v in s.l if n.lower() == k.lower()), d)
        class Q:
            def __init__(s, l): s.l = l
            def get_all(s, k): return [v for n, v in s.l if n == k]
        class O: pass
        r = O(); r.method = sys.argv[3]; r.scheme = sys.argv[4]; r.host = sys.argv[5]; r.pretty_host = r.host
        r.port = int(sys.argv[6]); r.path = sys.argv[7]; r.query = Q([tuple(p.split("=", 1)) for p in r.path.partition("?")[2].split("&") if p])
        r.headers = H([("Authorization", "Bearer t"), ("X-Trace", "1")]); r.raw_content = b'{"a":1}'
        r.timestamp_start = 1.0; r.http_version = "HTTP/1.1"; r.pretty_url = r.scheme + "://" + r.host + r.path
        c = O(); c.tls_established = False
        f = O(); f.request = r; f.client_conn = c; f.id = "f1"; f.metadata = {}; f.response = None; f.killed = False
        def kill(): f.killed = True
        f.kill = kill
        asyncio.run(addon.request(f))
        print("RESULT " + json.dumps({"method": r.method, "scheme": r.scheme, "host": r.host, "port": r.port, "path": r.path,
            "headers": [list(h) for h in r.headers.items()], "body": r.raw_content.decode(), "killed": f.killed,
            "status": f.response.status_code if f.response else None, "rule": f.metadata.get("collie_rule")}))
        """
        try Data(driver.utf8).write(to: dir.appendingPathComponent("driver.py"))
        let proc = Process(), out = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", "-I", dir.appendingPathComponent("driver.py").path, dir.path, target, method, scheme, host, "\(port)", path]
        proc.standardOutput = out; proc.standardError = out
        try proc.run(); proc.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix("RESULT ") }),
              let o = try JSONSerialization.jsonObject(with: Data(line.dropFirst(7).utf8)) as? [String: Any] else {
            Issue.record("addon run failed: \(text)"); return [:]
        }
        return o
    }

    private func rule(_ id: String, _ action: MapRule.Action, target: String? = nil) -> MapRule {
        MapRule(id: id, name: nil, enabled: true, match: .init(host: "api.prod.com"), action: action, target: target)
    }
    private let teapot = MapRule.Action.local(status: 418, headers: [], bodyB64: nil)

    @Test func targetedRuleMatchesOnlyInItsSession() throws {
        let rules = [rule("emu001", teapot, target: "emulator-5554")]
        #expect(try run(rules, target: "emulator-5554")["status"] as? Int == 418)
        let other = try run(rules, target: "sim:ABC")
        #expect(other["status"] is NSNull && other["rule"] is NSNull && other["killed"] as? Bool == false)
    }

    @Test func untargetedRuleMatchesInEverySession() throws {
        for t in ["emulator-5554", "sim:ABC", "host", ""] {
            #expect(try run([rule("any001", teapot)], target: t)["status"] as? Int == 418, "\(t)")
        }
    }

    @Test func remoteRewritesDestinationAndKeepsMethodBodyHeaders() throws {
        let o = try run([rule("rm0001", .remote(scheme: "http", host: "localhost", port: 3000, pathPrefix: "/mock/"))], target: "host")
        #expect(o["scheme"] as? String == "http" && o["host"] as? String == "localhost" && o["port"] as? Int == 3000)
        #expect(o["path"] as? String == "/mock/v1/items?q=1")
        #expect(o["method"] as? String == "POST" && o["body"] as? String == #"{"a":1}"#)
        #expect(o["headers"] as? [[String]] == [["Authorization", "Bearer t"], ["X-Trace", "1"]])
        #expect(o["status"] is NSNull && o["killed"] as? Bool == false && o["rule"] as? String == "rm0001")   // it goes upstream, marked
    }

    @Test func remoteSchemeAloneTakesItsDefaultPort() throws {
        let o = try run([rule("rm0002", .remote(scheme: "http", host: nil, port: nil, pathPrefix: nil))], target: "host")
        #expect(o["scheme"] as? String == "http" && o["port"] as? Int == 80 && o["host"] as? String == "api.prod.com" && o["path"] as? String == "/v1/items?q=1")
    }

    @Test func unknownActionIsInertAndTheNextRuleWins() throws {
        let o = try run([rule("new001", .unknown("rewrite")), rule("loc001", teapot)], target: "host")
        #expect(o["rule"] as? String == "loc001" && o["status"] as? Int == 418 && o["killed"] as? Bool == false)
        let alone = try run([rule("new001", .unknown("rewrite"))], target: "host")
        #expect(alone["killed"] as? Bool == false && alone["status"] is NSNull)   // never a drop by mistake
    }
}
