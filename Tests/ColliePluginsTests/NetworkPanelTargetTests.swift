import Foundation
import Testing
import CollieCore
import CollieNetwork
import CollieProtocol
@testable import ColliePlugins

// n6: the panel by target (chips, column, host banner, rule owner/target/action). Pure logic, a scripted daemon.

private let term = "6F1C2E8A-0000-4000-8000-000000000001"

private actor Daemon {
    var calls: [(String, [String: JSONValue])] = []
    var answers: [String: JSONValue] = [:]
    func set(_ cmd: String, _ v: JSONValue) { answers[cmd] = v }
    func handle(_ cmd: String, _ a: [String: JSONValue]) -> JSONValue { calls.append((cmd, a)); return answers[cmd] ?? .object([:]) }
    func args(_ cmd: String) -> [String: JSONValue]? { calls.last { $0.0 == cmd }?.1 }
}

@MainActor private func model(_ d: Daemon) -> NetworkPanelModel {
    NetworkPanelModel(call: { c, a throws(ProtocolError) in await d.handle(c, a) })
}

private func flow(_ id: String, target: String, host: String = "api.example.com", serial: Bool = false) -> JSONValue {
    var o: [String: JSONValue] = ["id": .string(id), "method": .string("GET"), "host": .string(host), "path": .string("/v1"),
                                  "state": .object(["done": .object([:])]), "status": .number(200), "target": .string(target)]
    if serial { o["serial"] = .string(target) }
    return .object(o)
}

private func chip(_ id: String, _ kind: String, _ label: String, _ state: String, reason: String? = nil) -> JSONValue {
    var o: [String: JSONValue] = ["id": .string(id), "kind": .string(kind), "label": .string(label), "state": .string(state)]
    if let reason { o["reason"] = .string(reason) }
    return .object(o)
}

private let targets: JSONValue = .array([
    chip("emulator-5554", "emulator", "emulator-5554", "attached"),
    chip("sim:ABC", "simulator", "iPhone 16 (iOS 18)", "available"),
    chip("term:" + term, "terminal", "api", "unavailable", reason: "reinicie o terminal com --net (summon --net)"),
    chip("host", "host", "Este computador", "unavailable", reason: "só o dono, pelo app (admin.network.attach-host)"),
])

@MainActor @Suite(.pt) struct NetworkPanelTargetTests {
    @Test func chipSelectionFiltersFlowsAndTodosShowsAll() async {
        let d = Daemon(), m = model(d)
        await d.set(Commands.networkTargets, targets)
        await m.loadTargets()
        #expect(m.targets.map(\.id) == ["emulator-5554", "sim:ABC", "term:" + term, "host"])
        m.apply(event: "network.flow", payload: flow("e1", target: "emulator-5554", serial: true))
        m.apply(event: "network.flow", payload: flow("s1", target: "sim:ABC"))   // no serial: only an emulator's flow has one
        await m.select(serial: "sim:ABC")
        #expect(m.visible.map(\.id) == ["s1"])
        await m.select(serial: "emulator-5554")
        #expect(m.visible.map(\.id) == ["e1"])
        m.selectAll()
        #expect(m.allTargets && m.visible.map(\.id) == ["e1", "s1"])
        await m.select(serial: "sim:ABC")
        #expect(!m.allTargets && m.visible.map(\.id) == ["s1"])
    }

    @Test func todosLoadsTheDetailFromTheRowsSession() async {
        let d = Daemon(), m = model(d)
        m.serial = "emulator-5554"
        m.apply(event: "network.flow", payload: flow("s1", target: "sim:ABC"))
        m.selectAll()
        await m.select(flow: "s1")
        #expect(await d.args("network.get")?["serial"] == .string("sim:ABC"))
    }

    @Test func targetColumnOnlyWithTwoOrMoreSessions() async {
        let d = Daemon(), m = model(d)
        await d.set(Commands.networkTargets, targets)   // one attached
        await m.loadTargets()
        #expect(!m.showsTargetColumn)
        m.apply(event: "network.flow", payload: flow("e1", target: "emulator-5554", serial: true))
        #expect(!m.showsTargetColumn)   // the same session
        await d.set(Commands.networkTargets, .array([chip("emulator-5554", "emulator", "emulator-5554", "attached"),
                                                     chip("sim:ABC", "simulator", "iPhone 16", "attached")]))
        await m.loadTargets()
        #expect(m.showsTargetColumn)
        #expect(m.targetLabel("sim:ABC") == "iPhone 16" && m.targetLabel("sim:ZZZZZZZZ99") == "sim ZZZZZZZZ")
    }

    @Test func hostBannerShowsAndGoesWithTheState() async {
        let d = Daemon(), m = model(d)
        await d.set("network.status", .object(["attached": .bool(true), "hosts": .array([.string("api.example.com")]), "flows": .number(3)]))
        await m.loadHost()
        #expect(m.host?.hosts == ["api.example.com"] && m.host?.flows == 3)
        await d.set("network.status", .object(["attached": .bool(false)]))
        await m.loadHost()
        #expect(m.host == nil)
    }

    @Test func hostChipInterceptsThroughTheAdminCommandWithItsAllowlist() async {
        let d = Daemon(), m = model(d)
        await m.select(serial: "host")
        m.hostOnly = "api.example.com,*.example.dev"
        await m.toggle()
        #expect(await d.args("admin.network.attach-host")?["only"] == .string("api.example.com,*.example.dev"))
        #expect(m.attached)
        await m.toggle()
        let detachHost = await d.args("admin.network.detach-host")
        #expect(detachHost != nil && !m.attached)
        let attach = await d.args("network.attach"), detach = await d.args("network.detach")
        #expect(attach == nil && detach == nil)
    }

    @Test func hostAndSimulatorLeadWithTheDestinationHost() {
        #expect(NetworkPanelModel.emphasizesHost("host") && NetworkPanelModel.emphasizesHost("sim:ABC") && NetworkPanelModel.emphasizesHost("sim:*"))
        #expect(!NetworkPanelModel.emphasizesHost("emulator-5554") && !NetworkPanelModel.emphasizesHost("term:" + term))
        #expect(!NetworkPanelModel.emphasizesHost("robot:1"))
    }

    @Test func ruleShowsTargetOwnerActionAndApproval() async {
        let d = Daemon(), m = model(d)
        await d.set(Commands.networkTargets, targets)
        await d.set("network.rule-list", .array([
            .object(["id": "r1", "enabled": true, "action": "local", "status": 200, "bodySize": 10, "delayMs": 0, "match": .object([:]), "empty": true]),
            .object(["id": "r2", "enabled": true, "action": "remote", "delayMs": 0, "match": .object(["host": "api.example.com"]), "empty": false,
                     "target": "sim:ABC", "owner": .string(term)]),
            .object(["id": "r3", "enabled": true, "action": "drop", "delayMs": 0, "match": .object([:]), "empty": true,
                     "target": .string("term:" + term), "owner": .string(term)]),
            .object(["id": "r4", "enabled": false, "action": "local", "delayMs": 0, "match": .object([:]), "empty": true,
                     "target": "emulator-5554", "owner": .string(term)]),
        ]))
        await m.loadTargets(); await m.loadRules()
        #expect(m.rules.map { m.ruleMeta($0) } == [
            "alvo: qualquer alvo · dono: você (app) · resposta local · criada por você",
            "alvo: iPhone 16 (iOS 18) · dono: api · mapa remoto · aprovada por você (cartão)",
            "alvo: api · dono: api · queda · sem cartão (só o terminal dele)",
            "alvo: emulator-5554 · dono: api · resposta local · aguarda seu cartão",
        ])
    }

    @Test func mapFormScopesToTheFlowsTargetAndSendsMapRemote() throws {
        func detail(_ target: String) throws -> FlowDetail {
            let v: JSONValue = .object(["id": "f", "target": .string(target), "started": 1_790_000_000, "method": "GET",
                                        "url": "https://api.example.com/v1", "httpVersion": "HTTP/1.1", "reqHeaders": [], "resHeaders": [],
                                        "status": 200, "timing": .object(["start": 1_790_000_000]), "state": .object(["done": .object([:])])])
            return try #require(NetworkPanelModel.decode(FlowDetail.self, v))
        }
        #expect(MapForm(try detail("emulator-5554")).target == nil)   // an emulator's rule stays untargeted, as before
        var form = MapForm(try detail("sim:ABC"))
        #expect(form.target == "sim:ABC")
        #expect(form.args(serial: "sim:ABC")["target"] == "sim:ABC")
        form.remote = "https://localhost:3000"
        let a = form.args(serial: "sim:ABC")
        #expect(a["remote"] == "https://localhost:3000" && a["target"] == "sim:ABC" && a["host"] == "api.example.com")
        #expect(a["from"] == nil && a["status"] == nil && a["header"] == nil && a["body"] == nil && a["drop"] == nil)
    }

    @Test func unavailableChipsShowTheStep() async {
        let d = Daemon(), m = model(d)
        await d.set(Commands.networkTargets, targets)
        await m.loadTargets()
        #expect(m.targets[2].step == "Reinicie o terminal com --net (summon --net).")
        #expect(m.targets[3].step == "só o dono, pelo app (admin.network.attach-host)")   // no step known: the daemon's reason
        #expect(m.targets[0].step == nil && m.targets[1].step == nil)
        let sims = NetworkPanelModel.describe(ProtocolError(code: .invalidArgs, message: "2 booted simulators share the Mac's proxy; shut the others down or pass --all-sims (target sim:*)"))
        #expect(sims.hasPrefix("Feche o segundo simulador"))
        let ca = NetworkPanelModel.describe(ProtocolError(code: .unavailable, message: "Collie's CA was not trusted (the macOS prompt was refused). security add-trusted-cert -k login.keychain"))
        #expect(ca.hasPrefix("Aceite o pedido do macOS"))
    }

    @Test func stringsComeInPortugueseAndEnglish() async {
        let c = TargetChip(id: "sim:ABC", kind: "simulator", label: "iPhone", state: "attached")
        #expect(c.stateText == "capturando" && c.kindText == "simulador")
        let en = L10n.$override.withValue(.en) { (c.stateText, c.kindText, NetworkPanelModel.step("restart with --net"), TargetChip(id: "host", kind: "host", label: "h", state: "available").stateText) }
        #expect(en.0 == "capturing" && en.1 == "simulator" && en.2 == "Restart the terminal with --net (summon --net)." && en.3 == "available")
    }

    @Test func unknownTargetStateOrActionNeverBreaksThePanel() async {
        let d = Daemon(), m = model(d)
        await d.set(Commands.networkTargets, .array([chip("robot:1", "robot", "R2", "warp"), .object(["kind": "emulator"]), .string("junk"),
                                                     .object(["id": "sim:ABC"])]))
        await m.loadTargets()
        #expect(m.targets.map(\.id) == ["robot:1", "sim:ABC"])
        #expect(m.targets[0].stateText == "estado desconhecido" && m.targets[0].kindText == "alvo desconhecido" && m.targets[0].step == nil)
        #expect(m.targets[1].label == "sim:ABC" && m.targets[1].stateText == "estado desconhecido")
        await d.set("network.rule-list", .array([
            .object(["id": "r1", "enabled": false, "action": "teleport", "delayMs": 0, "match": .object([:]), "empty": true, "target": "robot:1"]),
            .object(["id": 7]),   // a newer build's shape: skipped, the others stay
        ]))
        await m.loadRules()
        #expect(m.rules.map(\.id) == ["r1"] && m.rules[0].actionText == "ação desconhecida" && m.error == nil)
        #expect(m.ruleMeta(m.rules[0]).hasPrefix("alvo: R2 ·"))   // the chip's label, even for an unknown kind
        m.apply(event: "network.flow", payload: flow("x", target: "robot:1"))   // kept, filed under its target
        await m.select(serial: "robot:1")
        #expect(m.visible.map(\.id) == ["x"])
        await d.set(Commands.networkTargets, .string("nope"))   // a failed read keeps the last list
        await m.loadTargets()
        #expect(m.targets.count == 2)
    }

    @Test func refreshKeepsANonEmulatorChipSelected() async {
        let d = Daemon(), m = model(d)
        await d.set("device.list", .array([.object(["serial": "emulator-5554", "state": "device", "platform": "android"])]))
        await m.select(serial: "sim:ABC")
        await m.refresh()
        #expect(m.serial == "sim:ABC" && m.emulators == ["emulator-5554"])
        await m.select(serial: "emulator-9999")   // an emulator gone offline still falls back to the first online one
        await m.refresh()
        #expect(m.serial == "emulator-5554")
    }
}
