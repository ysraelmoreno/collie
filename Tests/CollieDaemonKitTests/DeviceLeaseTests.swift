import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures")

/// The fake adb's inputs (as `DeviceCommandTests`), two emulators online; AVD `Pixel_7` runs as `emulator-5554` and
/// the fake emulator logs any launch. The inputs reach the fakes through a wrapper script and `emulatorEnv`, never the
/// process environment the other device suites set in parallel.
private struct Fx {
    let dir = URL(fileURLWithPath: "/tmp/collie-lease-\(UUID().uuidString.prefix(8))")
    var launches: URL { dir.appendingPathComponent("emulator.log") }
    var plan: URL { dir.appendingPathComponent("plan.json") }
    var adb: URL { dir.appendingPathComponent("adb") }
    var emulatorEnv: [String: String] {
        ["COLLIE_FAKE_EMULATOR_AVDS": dir.appendingPathComponent("avds").path, "COLLIE_FAKE_EMULATOR_LOG": launches.path]
    }
    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func put(_ name: String, _ text: String) throws { try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        try put("devices", "List of devices attached\nemulator-5554 device product:sdk model:Pixel_7\nemulator-5556 device product:sdk model:Pixel_8\n")
        try put("logcat", ""); try put("avds", "Pixel_7\n"); try put("avdnames", "emulator-5554 Pixel_7\n")
        try put("emulator.log", ""); try put("adb.log", "")
        try put("plan.json", #"{"steps":[{"action":"key","target":"Tab"}]}"#)
        let env = [("LOG", "adb.log"), ("DEVICES", "devices"), ("LOGCAT", "logcat"), ("AVDNAMES", "avdnames")]
            .map { "export COLLIE_FAKE_ADB_\($0.0)='\(dir.appendingPathComponent($0.1).path)'" }
        try put("adb", (["#!/bin/sh"] + env + [
            "export COLLIE_FAKE_ADB_PNG='\(fixtures.appendingPathComponent("screen.png").path)'",
            "export COLLIE_FAKE_ADB_UI='\(fixtures.appendingPathComponent("ui-dump.xml").path)'",
            "unset COLLIE_FAKE_ADB_TTY",
            "exec '\(fixtures.appendingPathComponent("fake-adb.sh").path)' \"$@\""]).joined(separator: "\n") + "\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

private extension CommandRouter {
    func leaseAdd(_ p: Paddock, _ andares: [Andar]) { ws.paddocks.append(p); ws.andares += andares }
    func leaseRemoveAndar(_ id: UUID) { ws.andares.removeAll { $0.id == id } }
    func leaseSet(_ id: UUID, paddock: UUID?, andar: UUID?, root: String? = nil) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].paddockId = paddock; ws.terminals[i].andarId = andar
        if let root { ws.terminals[i].cwd = root; ws.terminals[i].projectRoot = root }
    }
    func leaseForget(_ id: UUID) { ws.terminals.removeAll { $0.id == id } }   // the record gone, its panel left open
}

private struct Term: Sendable { var id: String; var token: String }

/// A daemon over the fake adb/emulator with paddock `p`, its andares `A` and `B`, and the Shepherds `SA` (andar A),
/// `SB` (andar B) and `SP` (the paddock, no andar), each a running shell.
private final class Rig: @unchecked Sendable {   // its terms are set once, in init
    let d: Daemon, p: Paths, paddock: Paddock, a: Andar, b: Andar
    var sa: Term!, sb: Term!, sp: Term!
    init(_ d: Daemon, _ p: Paths, root: String) async throws {
        self.d = d; self.p = p
        paddock = Paddock(id: UUID(), name: "p", repoRoot: root, path: root, branch: "collie/p", baseBranch: "main")
        a = Andar(name: "A", paddockId: paddock.id, branch: "collie/andar/A", base: "main", path: root, createdAt: Date(timeIntervalSince1970: 0))
        b = Andar(name: "B", paddockId: paddock.id, branch: "collie/andar/B", base: "main", path: root, createdAt: Date(timeIntervalSince1970: 0))
        await d.router.leaseAdd(paddock, [a, b])
        sa = try await term("SA", andar: a.id, root: root); sb = try await term("SB", andar: b.id, root: root)
        sp = try await term("SP", andar: nil, root: root)
    }
    func term(_ name: String, andar: UUID?, root: String) async throws -> Term {
        let r = try await admin("admin.spawn", ["name": .string(name), "preset": .string("shell"), "cwd": .string("/tmp"), "shepherd": .bool(true)])
        guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
        await d.router.leaseSet(UUID(uuidString: id)!, paddock: paddock.id, andar: andar, root: root)
        return Term(id: id, token: try await tokenOf(d, id))
    }
    func admin(_ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
        try await UnixSocketClient.send(Request(id: "x", token: d.adminToken, command: cmd, args: args), to: p.socket, timeoutSeconds: 60)
    }
    func call(_ t: Term, _ cmd: String, _ args: [String: String] = [:]) async throws -> Response {
        try await UnixSocketClient.send(Request(id: "m", terminalId: t.id, token: t.token, command: cmd, args: args.mapValues { .string($0) }),
                                        to: p.socket, timeoutSeconds: 60)
    }
    func open(_ t: Term, _ serial: String) async throws -> Response {
        try await call(t, "panel.open", ["plugin": "device", "serial": serial, "placement": "dock.right"])
    }
}

private func withRig(_ body: (Rig, Fx) async throws -> Void) async throws {
    let fx = try Fx(); defer { fx.cleanup() }
    try await withDaemon(configure: {
        $0.adbPath = fx.adb
        $0.emulatorPath = fixtures.appendingPathComponent("fake-emulator.sh")
        $0.emulatorEnv = fx.emulatorEnv
    }) { d, p in try await body(try await Rig(d, p, root: fx.dir.path), fx) }
}

private func heldMessage(_ r: Response, _ who: String, _ serial: String = "emulator-5554") -> Bool {
    r.error?.code == .unavailable && r.error?.message.contains(" \(who);") == true && r.error?.message.contains(serial) == true
}

@Suite(.serialized) struct DeviceLeaseTests {
    // MARK: the rule, on records

    let pid = UUID(), a = UUID()
    var andares: [Andar] { [Andar(id: a, name: "A", paddockId: pid, branch: "b", base: "main", path: "/x", createdAt: Date(timeIntervalSince1970: 0))] }
    var paddocks: [Paddock] { [Paddock(id: pid, name: "p", repoRoot: "/x", path: "/x", branch: "collie/p", baseBranch: "main")] }
    func panel(_ serial: String, andar: UUID? = nil, paddock: UUID? = nil, inState: UUID? = nil) -> Panel {
        var st: [String: JSONValue] = ["serial": .string(serial)]
        if let andar { st["andarId"] = .string(andar.uuidString) }
        if let inState { st["paddockId"] = .string(inState.uuidString) }
        return Panel(id: UUID(), name: "d", pluginId: "device", placement: .dockRight, paddockId: paddock, state: st)
    }

    @Test func theAndarRecordedHoldsAndAGoneAndarFallsBackToThePaddock() {
        let p = panel("e", andar: a, inState: pid)
        #expect(DeviceLease.holder(of: p, andares: andares, paddocks: paddocks) == .init(context: a, name: "A", isAndar: true))
        #expect(DeviceLease.holder(of: p, andares: [], paddocks: paddocks) == .init(context: pid, name: "p", isAndar: false))
        // an old panel without andarId is its paddock's; a panel of the user's with no paddock holds nothing
        #expect(DeviceLease.holder(of: panel("e", paddock: pid), andares: andares, paddocks: paddocks)?.context == pid)
        #expect(DeviceLease.holder(of: panel("e"), andares: andares, paddocks: paddocks) == nil)
    }

    @Test func anotherContextIsHeldTheSameOneAndOtherSerialsAreGranted() {
        let panels = [panel("e", andar: a, inState: pid)]
        let b = DeviceLease.Holder(context: UUID(), name: "B", isAndar: true), mine = DeviceLease.Holder(context: a, name: "A", isAndar: true)
        func decide(_ s: String, _ r: DeviceLease.Holder?) -> DeviceLease.Decision {
            DeviceLease.decide(serial: s, requester: r, panels: panels, andares: andares, paddocks: paddocks)
        }
        #expect(decide("e", b) == .heldBy(mine))
        #expect(decide("other", b) == .granted)
        #expect(decide("e", mine) == .granted)
        #expect(decide("e", nil) == .heldBy(mine))   // the user is refused by an andar…
        let paddockPanel = [panel("e", paddock: pid)]   // …and not by a paddock
        #expect(DeviceLease.decide(serial: "e", requester: nil, panels: paddockPanel, andares: andares, paddocks: paddocks) == .granted)
        // a plugin that isn't a device holds nothing
        let browser = Panel(id: UUID(), name: "w", pluginId: "browser", placement: .dockRight, state: ["serial": .string("e"), "andarId": .string(a.uuidString)])
        #expect(DeviceLease.decide(serial: "e", requester: b, panels: [browser], andares: andares, paddocks: paddocks) == .granted)
    }

    @Test func theGateLetsOneThroughAtATimeInArrivalOrder() async {
        actor Log { var e: [String] = []; func add(_ s: String) { e.append(s) } }
        let g = DeviceLease(), log = Log()
        await g.acquire()
        let second = Task { await g.acquire(); await log.add("second"); await g.release() }
        await log.add("first done")
        await g.release()
        await second.value
        #expect(await log.e == ["first done", "second"])
        await g.acquire(); await g.release()   // free again
    }

    // MARK: through the daemon

    @Test func anotherAndarIsRefusedWithTheHoldersNameAndPicksAnotherDevice() async throws {
        try await withRig { rig, _ in
            #expect(try await rig.open(rig.sa, "emulator-5554").ok)
            let r = try await rig.open(rig.sb, "emulator-5554")
            #expect(heldMessage(r, "A"), "\(r)")
            #expect(try await rig.open(rig.sb, "emulator-5556").ok)
            #expect(try await rig.open(rig.sa, "emulator-5554").ok)   // the same andar: a second panel on it
        }
    }

    @Test func closingThePanelFreesItAndThePanelHoldsWithoutItsTerminal() async throws {
        try await withRig { rig, _ in
            let r = try await rig.open(rig.sa, "emulator-5554")
            guard case .object(let o)? = r.result, case .string(let name)? = o["name"] else { Issue.record("\(r)"); return }
            await rig.d.router.leaseForget(UUID(uuidString: rig.sa.id)!)   // the terminal gone, its panel still open
            let h1 = try await rig.open(rig.sb, "emulator-5554")
            #expect(heldMessage(h1, "A"), "\(h1)")
            await rig.d.router.leaseRemoveAndar(rig.a.id)                   // the andar gone: the paddock holds it, not nobody
            let h2 = try await rig.open(rig.sb, "emulator-5554")
            #expect(heldMessage(h2, "p"), "\(h2)")
            #expect(try await rig.admin("panel.close", ["name": .string(name)]).ok)
            #expect(try await rig.open(rig.sb, "emulator-5554").ok)
        }
    }

    @Test func thePaddockAndAnAndarRefuseEachOtherBothWays() async throws {
        try await withRig { rig, _ in
            #expect(try await rig.open(rig.sp, "emulator-5554").ok)
            let h3 = try await rig.open(rig.sa, "emulator-5554")
            #expect(heldMessage(h3, "p"), "\(h3)")
            #expect(try await rig.open(rig.sa, "emulator-5556").ok)
            let h4 = try await rig.open(rig.sp, "emulator-5556")
            #expect(heldMessage(h4, "A", "emulator-5556"), "\(h4)")
        }
    }

    @Test func twoSimultaneousOpensOnlyOneIsGranted() async throws {
        try await withRig { rig, _ in
            async let x = rig.open(rig.sa, "emulator-5554")
            async let y = rig.open(rig.sb, "emulator-5554")
            let rs = try await [x, y]
            #expect(rs.filter(\.ok).count == 1, "\(rs)")
            #expect(rs.filter { $0.error?.code == .unavailable }.count == 1, "\(rs)")
        }
    }

    @Test func deviceRunBySerialIsRefusedToOthersAndRunsForTheOwner() async throws {
        try await withRig { rig, fx in
            #expect(try await rig.open(rig.sa, "emulator-5554").ok)
            let user = try await rig.admin("device.run", ["plan": .string(fx.plan.path), "serial": .string("emulator-5554")])
            #expect(heldMessage(user, "A"), "\(user)")
            let other = try await rig.call(rig.sb, "device.run", ["plan": fx.plan.path, "serial": "emulator-5554"])
            #expect(heldMessage(other, "A"), "\(other)")
            let mine = try await rig.call(rig.sa, "device.run", ["plan": fx.plan.path, "serial": "emulator-5554"])
            #expect(mine.ok, "\(mine)")
        }
    }

    @Test func aHelperActionOnAnAvdAnotherAndarHoldsIsRefusedBeforeItBoots() async throws {
        try await withRig { rig, fx in
            #expect(try await rig.open(rig.sa, "emulator-5554").ok)
            let r = try await rig.admin("device.helper", ["action": .string("install"), "serial": .string("avd:Pixel_7")])
            #expect(heldMessage(r, "A"), "\(r)")
            let other = try await rig.call(rig.sb, "device.helper", ["serial": "avd:Pixel_7"])
            #expect(heldMessage(other, "A"), "\(other)")
            #expect(try String(contentsOf: fx.launches, encoding: .utf8).isEmpty)   // nothing booted
            let mine = try await rig.call(rig.sa, "device.helper", ["serial": "avd:Pixel_7"])
            #expect(mine.ok, "\(mine)")
        }
    }

    @Test func listShowsWhoHoldsEachDevice() async throws {
        try await withRig { rig, _ in
            #expect(try await rig.open(rig.sa, "emulator-5554").ok)
            let r = try await rig.call(rig.sb, "device.list")
            guard case .array(let rows)? = r.result else { Issue.record("\(r)"); return }
            let by = Dictionary(rows.compactMap { row -> (String, JSONValue?)? in
                guard case .object(let o) = row, case .string(let s)? = o["serial"] else { return nil }
                return (s, o["heldBy"])
            }, uniquingKeysWith: { a, _ in a })
            #expect(by["emulator-5554"] == .some(.string("A")) && by["emulator-5556"] == .some(nil), "\(rows)")
        }
    }
}
