import Testing
import Foundation
import CollieProtocol
import CollieNetwork
import CollieDevice
@testable import CollieDaemonKit

/// A proxy that never emits: these tests only need a session to exist.
private final class QuietProxy: NetworkProxy {
    let port: Int
    let caCert = URL(fileURLWithPath: "/tmp/fake-ca.pem")
    let upstreamCA = UpstreamCA(url: URL(fileURLWithPath: "/tmp/fake-up.pem"), mode: .system, certs: nil, reason: nil)
    let lines: AsyncStream<String>
    private let cont: AsyncStream<String>.Continuation
    init(port: Int) { self.port = port; (lines, cont) = AsyncStream.makeStream(of: String.self) }
    func consumed(_ line: String) {}
    var dropped: Int { 0 }
    var exited: Int32? { nil }
    func restart() async throws(ProtocolError) -> any NetworkProxy { QuietProxy(port: port) }
    func stop() { cont.finish() }
}

private struct OkDevice: NetworkDevice {
    func attach(serial: String, port: Int, caCert: URL) async throws(ProtocolError) -> DeviceNetworkSetup.AttachResult {
        .init(sdk: 37, hash: "c8750f0d", system: "mounted", user: "added", previousProxy: "null", restartSuggested: [])
    }
    func detach(serial: String, port: Int?) async throws(ProtocolError) -> [String] { [] }
    func reconcile(serial: String, activePort: Int?, caCert: URL?) async throws(ProtocolError) -> DeviceNetworkSetup.Reconcile { .none }
}

@Suite struct NetworkTargetTests {
    private let term = UUID(uuidString: "6F9A1C2E-0B7D-4E3A-9C55-1A2B3C4D5E6F")!

    // MARK: NetTarget ids

    @Test func emulatorIdIsItsSerial() {
        #expect(NetTarget.emulator("emulator-5554").id == "emulator-5554")
        #expect(NetTarget(id: "emulator-5554") == .emulator("emulator-5554"))
        #expect(NetTarget(id: "emulator-5554")?.kind == "emulator")
    }

    @Test func simulatorRoundTrips() {
        let t = NetTarget.simulator("A1B2-C3")
        #expect(t.id == "sim:A1B2-C3" && NetTarget(id: t.id) == t && t.kind == "simulator")
    }

    @Test func allSimsRoundTrips() {
        #expect(NetTarget.allSims.id == "sim:*" && NetTarget(id: "sim:*") == .allSims && NetTarget.allSims.kind == "simulator")
    }

    @Test func terminalRoundTrips() {
        let t = NetTarget.terminal(term)
        #expect(t.id == "term:" + term.uuidString && NetTarget(id: t.id) == t && t.kind == "terminal")
        #expect(NetTarget(id: "term:" + term.uuidString.lowercased()) == t)   // the id's case does not matter
    }

    @Test func hostRoundTrips() {
        #expect(NetTarget.host.id == "host" && NetTarget(id: "host") == .host && NetTarget.host.kind == "host")
    }

    @Test func everyKindHasALabel() {
        for t in [NetTarget.emulator("emulator-5554"), .simulator("A1B2C3D4E5"), .allSims, .terminal(term), .host] {
            #expect(!t.label.isEmpty)
        }
        #expect(NetTarget.emulator("emulator-5554").label == "emulator-5554")
    }

    @Test func invalidOrUnknownIdsAreNil() {
        for id in ["", "emulator-", "5554", "sim:", "sim:a:b", "term:", "term:not-a-uuid", "hostx", "Host", "watch:abc", "device:1", "R58N12345"] {
            #expect(NetTarget(id: id) == nil, "\(id)")
        }
    }

    // MARK: Flow.target

    private func flowJSON(_ extra: String) -> Data {
        Data(#"{"id":"f1",\#(extra)"started":1730000000,"method":"GET","url":"https://example.com/a","httpVersion":"HTTP/1.1","reqHeaders":[],"resHeaders":[],"timing":{"start":1730000000},"state":{"done":{}}}"#.utf8)
    }
    private func decode(_ d: Data) throws -> Flow {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try dec.decode(Flow.self, from: d)
    }

    @Test func oldFlowWithOnlySerialReadsItAsTarget() throws {
        let f = try decode(flowJSON(#""serial":"emulator-5554","#))
        #expect(f.serial == "emulator-5554" && f.target == "emulator-5554" && f.summary.target == "emulator-5554")
    }

    @Test func flowWithUnknownTargetStillDecodesAndLists() throws {
        let fs = try [flowJSON(#""target":"watch:123","#), flowJSON(#""serial":"emulator-5554","#)].map(decode)
        #expect(fs.count == 2 && fs[0].target == "watch:123" && fs[0].serial == nil)
        #expect(fs.compactMap { $0.target.flatMap(NetTarget.init(id:)) } == [.emulator("emulator-5554")])   // the list skips it
    }

    @Test func flowTargetSurvivesEncodeDecode() throws {
        var f = try decode(flowJSON(""))
        f.target = "sim:ABC"
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        #expect(try decode(enc.encode(f)).target == "sim:ABC")
    }

    @Test func flowStoreStampsTargetOnNewFlows() throws {
        var store = FlowStore(serial: "emulator-5554")
        let line = #"{"type":"request","id":"f1","ts":1730000000.1,"method":"GET","url":"https://example.com/","httpVersion":"HTTP/1.1","headers":[]}"#
        let summary = store.apply(try #require(FlowEvent.decode(line: line)))
        #expect(summary?.target == "emulator-5554" && store.flow("f1")?.target == "emulator-5554")
    }

    // MARK: --serial / --target

    @Test func serialAndTargetEqualPass() throws {
        #expect(try CommandRouter.targetArg(serial: "emulator-5554", target: "emulator-5554") == "emulator-5554")
        #expect(try CommandRouter.targetArg(serial: nil, target: "sim:*") == "sim:*")
        #expect(try CommandRouter.targetArg(serial: "emulator-5556", target: nil) == "emulator-5556")
        #expect(try CommandRouter.targetArg(serial: nil, target: nil) == nil)
    }

    @Test func serialAndTargetDifferentAreInvalidArgs() {
        #expect(throws: ProtocolError.self) { try CommandRouter.targetArg(serial: "emulator-5554", target: "emulator-5556") }
        do { _ = try CommandRouter.targetArg(serial: "emulator-5554", target: "host"); Issue.record("accepted") }
        catch { #expect(error.code == .invalidArgs) }
    }

    @Test func unknownTargetIsInvalidArgs() {
        do { _ = try CommandRouter.targetArg(serial: nil, target: "watch:1"); Issue.record("accepted") }
        catch { #expect(error.code == .invalidArgs) }
    }

    // MARK: network.targets

    @Test func targetsListsTheFourKindsAndMarksTheAttached() async throws {
        let s = NetworkService(pollInterval: .seconds(3600),
                               startProxy: { _ throws(ProtocolError) in QuietProxy(port: 40001) },
                               device: { OkDevice() }, onlineEmulators: { ["emulator-5554", "emulator-5556"] },
                               simulators: { [SimDevice(udid: "SIM-1", name: "iPhone 16", state: "booted", runtime: "iOS 26.0")] },
                               emit: { _, _, _ in })
        _ = try await s.attach("emulator-5556")
        guard case .array(let rows) = await s.targets(terminals: [(term, "api")]) else { Issue.record("not an array"); return }
        var by: [String: [String: JSONValue]] = [:]
        for case .object(let o) in rows { if case .string(let id)? = o["id"] { by[id] = o } }
        #expect(Set(by.keys) == ["emulator-5554", "emulator-5556", "sim:SIM-1", "term:" + term.uuidString, "host"])
        #expect(by["emulator-5556"]?["state"] == .string("attached") && by["emulator-5554"]?["state"] == .string("available"))
        #expect(by["sim:SIM-1"]?["kind"] == .string("simulator") && by["sim:SIM-1"]?["state"] == .string("unavailable"))
        #expect(by["term:" + term.uuidString]?["kind"] == .string("terminal") && by["term:" + term.uuidString]?["label"] == .string("api"))
        #expect(by["host"]?["kind"] == .string("host") && by["host"]?["reason"] != nil)
        #expect(await s.attached == ["emulator-5556"])   // listing attached nothing
        await s.stop()
    }

    @Test func statusCarriesTheTarget() async throws {
        let s = NetworkService(pollInterval: .seconds(3600), startProxy: { _ throws(ProtocolError) in QuietProxy(port: 40002) },
                               device: { OkDevice() }, onlineEmulators: { [] }, emit: { _, _, _ in })
        guard case .object(let o) = await s.status("emulator-5554") else { Issue.record("status"); return }
        #expect(o["target"] == .string("emulator-5554") && o["serial"] == .string("emulator-5554") && o["attached"] == .bool(false))
    }
}
