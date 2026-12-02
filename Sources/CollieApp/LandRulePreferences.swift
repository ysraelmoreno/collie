import SwiftUI
import AppKit
import CollieCore
import CollieTheme
import CollieClient
import CollieProtocol

/// bl-3: one paddock's "Aterrissagem validada" row, from the `landRule` the daemon adds to `admin.paddock.auto-pin --show`
/// (the same `BayLandConfig.load` the land reads). Pure: the view draws it and puts `copy` on the pasteboard. The
/// `collie-work.json` is protected on purpose (the rule holds as committed): nothing here writes it nor asks the daemon to.
struct LandRuleHint: Equatable {
    var on: Bool
    var line: String
    /// The minimal rule as JSON, to paste; nil: nothing to copy (the rule is on, or the file could not be read).
    var copy: String?
    /// Where and how to paste it.
    var steps: [String] = []

    /// bl-2's minimal rule inside braces, so what is copied is a JSON object on its own.
    static let rule = "{ \(BayLandBlock.minimalRule) }"

    static func state(reply: JSONValue) -> LandRuleHint? {
        guard case .object(let o) = reply, case .object(let l)? = o["landRule"], case .bool(let on)? = l["on"] else { return nil }
        func text(_ v: JSONValue?) -> String? { if case .string(let x)? = v { x } else { nil } }
        if let e = text(l["error"]) {
            return LandRuleHint(on: false, line: tr("desligada: o collie-work.json não pôde ser lido: \(e)",
                                                    "off: the collie-work.json could not be read: \(e)"))
        }
        if on {
            var land: [String: JSONValue] = [:]
            if case .object(let r)? = o["rule"], case .object(let x)? = r["land"] { land = x }
            let tests = switch land["tests"] {
            case .object(let c)?: tr("o comando \(text(c["command"]) ?? "")", "the command \(text(c["command"]) ?? "")")
            case let t?: text(t) ?? "smoke"
            case nil: "smoke"
            }
            return LandRuleHint(on: true, line: tr("ligada: tests \(tests), mode \(text(land["mode"]) ?? "merge")",
                                                   "on: tests \(tests), mode \(text(land["mode"]) ?? "merge")"))
        }
        let branch = text(l["branch"]) ?? ""
        var steps = [tr("Cole no `collie-work.json` do cercado, no branch `\(branch)`, e faça commit: a regra só vale commitada.",
                        "Paste it into the paddock's `collie-work.json`, on branch `\(branch)`, and commit: the rule only holds committed.")]
        if l["hasFactory"] == .bool(true) {
            steps.append(tr("O arquivo já tem `factory`: acrescente a chave `land` dentro de `factory`, sem substituir o resto.",
                            "The file already has `factory`: add the `land` key inside `factory`, without replacing the rest."))
        }
        steps.append(tr("`tests: \"smoke\"` roda o `smoke` do topo do arquivo: ele precisa existir.",
                        "`tests: \"smoke\"` runs the file's top-level `smoke`: it must exist."))
        return LandRuleHint(on: false, line: tr("desligada: falta `factory.land`", "off: `factory.land` is missing"), copy: rule, steps: steps)
    }

    /// The rows: every paddock but folder ones (no git, no land); the base paddock is one of them.
    static func paddocks(_ all: [Paddock]) -> [Paddock] { all.filter { !$0.isFolder } }

    /// Only ever `--show` (a read): the pin and its clear stay in "Aterrissagem sozinha".
    static func load(_ id: UUID, call: AutoPinFlow.Call) async -> LandRuleHint? {
        guard let r = try? await call(["paddock": .string(id.uuidString), "show": .bool(true)]) else { return nil }
        return state(reply: r)
    }
}

/// Preferências › Laços › "Aterrissagem validada": per paddock, whether `factory.land` is committed, and if not the rule
/// to copy and where to paste it.
struct LandRulePreferences: View {
    let client: DaemonClient
    @State private var hints: [UUID: LandRuleHint] = [:]

    private var connected: Bool { client.state == .connected }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Aterrissagem validada", "Validated landing")).font(.collieUI(14, .semibold)).foregroundStyle(Color.collieText)
            Text(tr("Uma baia só aterrissa com `factory.land` no collie-work.json commitado no cercado. O app não edita esse arquivo: copie a regra e faça o commit você.",
                    "A bay only lands with `factory.land` in the collie-work.json committed in the paddock. The app does not edit that file: copy the rule and commit it yourself."))
                .font(.collieMono(12)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
            ForEach(LandRuleHint.paddocks(client.paddocks)) { p in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: p.name).font(.collieUI(13)).foregroundStyle(Color.collieText)
                    if let h = hints[p.id] {
                        Text(h.line).font(.collieMono(12)).foregroundStyle(h.on ? Color.collieMuted : Color.collieDanger)
                            .fixedSize(horizontal: false, vertical: true)
                        if let copy = h.copy {
                            HStack(alignment: .top) {
                                Text(verbatim: copy).font(.collieMono(11)).foregroundStyle(Color.collieText).textSelection(.enabled)
                                Spacer(minLength: 12)
                                Button(tr("Copiar regra", "Copy rule")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(copy, forType: .string)
                                }
                                .buttonStyle(CollieButtonStyle(.secondary)).controlSize(.small)
                            }
                        }
                        ForEach(h.steps, id: \.self) { s in
                            Text(s).font(.collieMono(11)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: 520)
            }
        }
        .task(id: connected) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in Task { await load() } }
    }

    private func load() async {
        guard connected else { return }
        let c = client
        let call: AutoPinFlow.Call = { (a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue in try await c.adminCall("admin.paddock.auto-pin", a) }
        for p in LandRuleHint.paddocks(client.paddocks) { hints[p.id] = await LandRuleHint.load(p.id, call: call) }
    }
}
