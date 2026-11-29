import Foundation
import Testing
import CollieProtocol
@testable import CollieDaemonKit

/// c8-1: the daemon's `NetworkService.init` keeps its typed-throws closures out of `??`/`?:` (Swift 6.3.3's SILGen crashed
/// on one there), and the extracted mitmdump start behaves as before.
@Suite struct NetworkServiceInitShapeTests {
    static let source: String = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return (try? String(contentsOf: root.appendingPathComponent("Sources/CollieDaemonKit/Network/NetworkService.swift"), encoding: .utf8)) ?? ""
    }()

    private static func matches(_ pattern: String) throws -> [String] {
        let re = try NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        let ns = source as NSString
        return re.matches(in: source, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    @Test func noTypedThrowsClosureAfterNilCoalescing() throws {
        #expect(!Self.source.isEmpty)
        // `?? {` up to its `in`: a typed-throws closure literal as the right operand of `??`
        let hits = try Self.matches(#"\?\?\s*\{[^{}]*?throws\(ProtocolError\)"#)
        #expect(hits.isEmpty)
    }

    @Test func noTypedThrowsClosureInTernary() throws {
        // `cond ? { ... throws(ProtocolError) ... }`: `?` not part of `??` nor of an optional type/chain
        let hits = try Self.matches(#"[^?\w)\]>]\s\?\s*\{[^{}]*?throws\(ProtocolError\)"#)
        #expect(hits.isEmpty)
    }

    @Test func daemonInitNamesItsLocalsAndStaticFuncs() {
        let s = Self.source
        #expect(s.contains("let startMitm: @Sendable (String) async throws(ProtocolError) -> any NetworkProxy"))
        #expect(s.contains("startProxy: proxy ?? startMitm,"))
        #expect(s.contains("startHostProxy: proxy ?? startHostMitm,"))
        #expect(s.contains("static func startMitmdump(target: String"))
        #expect(s.contains("static func startHostMitmdump(allow: String"))
    }

    private static func service(proxy: (@Sendable (String) async throws(ProtocolError) -> any NetworkProxy)?,
                                mitmdump: @escaping @Sendable () -> URL?) -> (NetworkService, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("c81-\(UUID().uuidString)")
        let devices = DeviceService(root: dir, runDir: dir, adb: { nil }, wmDensity: nil, emit: { _, _, _ in })
        return (NetworkService(root: dir, runDir: dir, devices: devices, mitmdump: mitmdump, proxy: proxy, emit: { _, _, _ in }), dir)
    }

    @Test func injectedProxyWinsAndNeverLooksUpMitmdump() async throws {
        let fake = ShapeFakeProxy()
        let proxy: @Sendable (String) async throws(ProtocolError) -> any NetworkProxy = { _ throws(ProtocolError) in fake }
        let (svc, _) = Self.service(proxy: proxy, mitmdump: {
            Issue.record("mitmdump looked up with an injected proxy"); return nil
        })
        let p = try await svc.startProxy("emulator-5554")
        #expect(p as? ShapeFakeProxy === fake)
        let host = try #require(svc.startHostProxy)
        let h = try await host("api.x.com")
        #expect(h as? ShapeFakeProxy === fake)
    }

    @Test func noProxyAndNoMitmdumpFailsWithMitmToolMissing() async {
        let (svc, _) = Self.service(proxy: nil, mitmdump: { nil })
        do { _ = try await svc.startProxy("emulator-5554"); Issue.record("started without mitmdump") } catch {
            #expect(error.message == MitmTool.missing.message)
            #expect(error.code == MitmTool.missing.code)
        }
        guard let host = svc.startHostProxy else { Issue.record("no host proxy in the daemon init"); return }
        do { _ = try await host("x"); Issue.record("host started without mitmdump") } catch {
            #expect(error.message == MitmTool.missing.message)
        }
    }

    @Test func targetReachesRulesActiveFor() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("c81-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let active = dir.appendingPathComponent("run/active.json")
        let rules = RuleStore(file: dir.appendingPathComponent("all.json"), active: active)
        let term = "term:" + UUID().uuidString
        // a mitmdump that is not there: /bin/sh exits at once, after the per-target rules were asked for
        _ = try? await NetworkService.startMitmdump(target: term, mitmdump: { dir.appendingPathComponent("no-mitmdump") },
                                                    confdir: dir.appendingPathComponent("conf"), runDir: dir.appendingPathComponent("run"),
                                                    rules: rules, upstreamCA: { .none })
        #expect(FileManager.default.fileExists(atPath: RuleStore.activeURL(active, term).path))
    }
}

private final class ShapeFakeProxy: NetworkProxy, @unchecked Sendable {
    let port = 1, caCert = URL(fileURLWithPath: "/tmp/c81-ca.pem")
    let upstreamCA = UpstreamCA(url: URL(fileURLWithPath: "/tmp/c81-up.pem"), mode: .system, certs: nil, reason: nil)
    let lines = AsyncStream<String> { $0.finish() }
    func consumed(_ line: String) {}
    var dropped: Int { 0 }
    var exited: Int32? { nil }
    func restart() async throws(ProtocolError) -> any NetworkProxy { self }
    func stop() {}
}
