import SwiftUI
import AppKit
import CollieCore
import CollieTheme
import CollieClient
import CollieProtocol

/// r5-8: one paddock's `admin.paddock.auto-pin --show` read into what Preferências › Laços shows. Pure: the view only draws.
struct AutoPinStatus: Equatable {
    var pinned: Bool, matches: Bool?, hash12: String?
    /// The HEAD's `factory.land.auto`, one line; nil: the file has none.
    var rule: String?
    /// r5-9: the full hash of what was shown: the pin button sends it as `expect`.
    var hash: String?
    /// r5-9: every other field the hash covers, one line each (tests, mode, base, areas, curator, smoke, area commands).
    var details: [String] = []

    static func from(reply: JSONValue) -> AutoPinStatus? {
        guard case .object(let o) = reply, case .bool(let pinned)? = o["pinned"] else { return nil }
        var s = AutoPinStatus(pinned: pinned, matches: nil, hash12: nil, rule: nil)
        if case .bool(let m)? = o["matches"] { s.matches = m }
        if case .string(let h)? = o["hash12"] { s.hash12 = h }
        if case .string(let h)? = o["hash"] { s.hash = h }
        if case .object(let a)? = o["auto"], case .number(let f)? = a["maxFiles"], case .number(let l)? = a["maxLines"] {
            func strings(_ k: String) -> [String] {
                if case .array(let d)? = a[k] { d.compactMap { if case .string(let x) = $0 { x } else { nil } } } else { [] }
            }
            let deny = strings("denyPaths"), allow = strings("allowPaths")
            // r5-10: where auto counts, before the pin button; none listed: every andar asks
            s.rule = tr("até \(Int(f)) arquivos e \(Int(l)) linhas", "up to \(Int(f)) files and \(Int(l)) lines")
                + (allow.isEmpty ? tr(", sem allowPaths: todo andar pede você", ", no allowPaths: every andar asks you")
                                 : tr(", só em ", ", only in ") + allow.joined(separator: " "))
                + (deny.isEmpty ? "" : tr(", nunca ", ", never ") + deny.joined(separator: " "))
        }
        if case .object(let r)? = o["rule"] { s.details = details(r) }
        return s
    }

    /// `LandPinInput` as `--show` encodes it, readable.
    private static func details(_ r: [String: JSONValue]) -> [String] {
        func text(_ v: JSONValue?) -> String? { if case .string(let x)? = v { x } else { nil } }
        var out: [String] = []
        if case .object(let l)? = r["land"] {
            switch l["tests"] {
            case .string("areas")?: out.append(tr("Testes: as áreas mudadas + smoke", "Tests: the changed areas + smoke"))
            case .object(let c)?: out.append(tr("Testes: o comando \(text(c["command"]) ?? "")", "Tests: the command \(text(c["command"]) ?? "")"))
            default: out.append(tr("Testes: smoke", "Tests: smoke"))
            }
            if case .array(let a)? = l["areas"] {
                out.append(tr("Áreas do pre-check: ", "Pre-check areas: ") + a.compactMap { text($0) }.joined(separator: ", "))
            }
            out.append(tr("Modo: ", "Mode: ") + (text(l["mode"]) ?? "merge"))
            out.append(text(l["base"]) == "protected" ? tr("Base: protegida (exige PR)", "Base: protected (requires a PR)")
                                                     : tr("Base: aberta", "Base: open"))
            out.append(l["curator"] == .bool(true) ? tr("Curador: sim", "Curator: yes") : tr("Curador: não", "Curator: no"))
        }
        out.append(tr("smoke: ", "smoke: ") + (text(r["smoke"]) ?? tr("(nenhum)", "(none)")))
        if case .object(let a)? = r["areas"] {
            for k in a.keys.sorted() { out.append(tr("área \(k): \(text(a[k]) ?? "")", "area \(k): \(text(a[k]) ?? "")")) }
        }
        return out
    }

    /// The row's line: what is pinned, and the warning when the file moved since.
    var line: String {
        guard pinned else {
            return rule.map { tr("Não fixada. O arquivo propõe: \($0)", "Not pinned. The file proposes: \($0)") }
                ?? tr("Sem regra auto no collie-work.json: todo andar pede você.", "No auto rule in collie-work.json: every andar asks you.")
        }
        let id = hash12.map { " (\($0))" } ?? ""
        if matches == true { return tr("Fixada\(id): \(rule ?? "")", "Pinned\(id): \(rule ?? "")") }
        return tr("Atenção: a regra do collie-work.json mudou depois de fixada\(id). Os andares pedem você até fixar de novo.",
                  "Warning: the collie-work.json rule changed after it was pinned\(id). Andares ask you until you pin it again.")
    }
    var warns: Bool { pinned && matches != true }
}

/// r5-9: the calls behind the row, apart from the view so a test drives them: the pin sends the `hash` of the last
/// `--show` as `expect`; any error (a `conflict`: the file moved after it was shown) leaves nothing pinned, then reloads.
enum AutoPinFlow {
    typealias Call = @Sendable ([String: JSONValue]) async throws(ProtocolError) -> JSONValue

    static func show(_ id: UUID, call: Call) async -> AutoPinStatus? {
        guard let r = try? await call(["paddock": .string(id.uuidString), "show": .bool(true)]) else { return nil }
        return AutoPinStatus.from(reply: r)
    }

    /// `extra` empty: pin what `shown` showed; `["clear": true]`: clear. Returns the reloaded status and the error line.
    static func send(_ id: UUID, _ extra: [String: JSONValue], shown: AutoPinStatus?, call: Call) async -> (AutoPinStatus?, String?) {
        var args = extra.merging(["paddock": .string(id.uuidString)]) { a, _ in a }
        var line: String?
        if extra["clear"] == nil {
            if let h = shown?.hash { args["expect"] = .string(h) }
            else { line = tr("Nada mostrado para fixar: recarregado.", "Nothing shown to pin: reloaded.") }
        }
        if line == nil {
            do throws(ProtocolError) { _ = try await call(args) }
            catch {
                line = error.code == .conflict
                    ? tr("A regra mudou depois de mostrada: confira de novo antes de fixar.", "The rule changed after it was shown: check it again before pinning.")
                    : error.message
            }
        }
        return (await show(id, call: call), line)
    }
}

/// Preferências › Laços › "Aterrissagem sozinha": per paddock, pin the HEAD's `factory.land.auto` or clear the pin.
struct AutoPinPreferences: View {
    let client: DaemonClient
    @State private var status: [UUID: AutoPinStatus] = [:]
    @State private var error: String?

    private var paddocks: [Paddock] { client.paddocks.filter { !$0.isFolder } }
    private var connected: Bool { client.state == .connected }
    private var call: AutoPinFlow.Call {
        let c = client
        return { (a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue in try await c.adminCall("admin.paddock.auto-pin", a) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Andares que aterrissam sozinhos", "Andares that land on their own")).font(.collieUI(14, .semibold)).foregroundStyle(Color.collieText)
            Text(tr("A regra factory.land do collie-work.json (com smoke e áreas) só vale depois que você a fixa aqui. Se o arquivo mudar, os andares voltam a pedir você.",
                    "The collie-work.json factory.land rule (with smoke and areas) only counts once you pin it here. If the file changes, andares ask you again."))
                .font(.collieMono(12)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
            ForEach(paddocks) { p in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(verbatim: p.name).font(.collieUI(13)).foregroundStyle(Color.collieText)
                        Spacer(minLength: 12)
                        Button(tr("Fixar regra mostrada", "Pin the rule shown")) { send(p.id, [:]) }
                            .buttonStyle(CollieButtonStyle(.secondary)).controlSize(.small).disabled(!connected || status[p.id]?.hash == nil)
                        if p.autoPin != nil {
                            Button(tr("Limpar", "Clear")) { send(p.id, ["clear": .bool(true)]) }
                                .buttonStyle(CollieButtonStyle(.secondary)).controlSize(.small).disabled(!connected)
                        }
                    }
                    if let s = status[p.id] {
                        Text(s.line).font(.collieMono(12)).foregroundStyle(s.warns ? Color.collieDanger : Color.collieMuted)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(s.details, id: \.self) { d in
                            Text(verbatim: d).font(.collieMono(11)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: 520)
            }
            if let error { Text(error).font(.collieMono(12)).foregroundStyle(Color.collieDanger) }
        }
        .task(id: connected) { await load() }   // opening the screen (and reconnecting)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in Task { await load() } }
    }

    private func load() async {
        guard connected else { return }
        for p in paddocks { status[p.id] = await AutoPinFlow.show(p.id, call: call) }
    }

    private func send(_ id: UUID, _ extra: [String: JSONValue]) {
        let shown = status[id], call = call
        Task {
            let (s, e) = await AutoPinFlow.send(id, extra, shown: shown, call: call)
            status[id] = s
            error = e
        }
    }
}
