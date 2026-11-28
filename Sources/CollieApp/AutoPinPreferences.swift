import SwiftUI
import CollieCore
import CollieTheme
import CollieClient
import CollieProtocol

/// r5-8: one paddock's `admin.paddock.auto-pin --show` read into what Preferências › Laços shows. Pure: the view only draws.
struct AutoPinStatus: Equatable {
    var pinned: Bool, matches: Bool?, hash12: String?
    /// The HEAD's `factory.land.auto`, one line; nil: the file has none.
    var rule: String?

    static func from(reply: JSONValue) -> AutoPinStatus? {
        guard case .object(let o) = reply, case .bool(let pinned)? = o["pinned"] else { return nil }
        var s = AutoPinStatus(pinned: pinned, matches: nil, hash12: nil, rule: nil)
        if case .bool(let m)? = o["matches"] { s.matches = m }
        if case .string(let h)? = o["hash12"] { s.hash12 = h }
        if case .object(let a)? = o["auto"], case .number(let f)? = a["maxFiles"], case .number(let l)? = a["maxLines"] {
            var deny: [String] = []
            if case .array(let d)? = a["denyPaths"] { deny = d.compactMap { if case .string(let x) = $0 { x } else { nil } } }
            s.rule = tr("até \(Int(f)) arquivos e \(Int(l)) linhas", "up to \(Int(f)) files and \(Int(l)) lines")
                + (deny.isEmpty ? "" : tr(", nunca ", ", never ") + deny.joined(separator: " "))
        }
        return s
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

/// Preferências › Laços › "Aterrissagem sozinha": per paddock, pin the HEAD's `factory.land.auto` or clear the pin.
struct AutoPinPreferences: View {
    let client: DaemonClient
    @State private var status: [UUID: AutoPinStatus] = [:]
    @State private var error: String?

    private var paddocks: [Paddock] { client.paddocks.filter { !$0.isFolder } }
    private var connected: Bool { client.state == .connected }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Andares que aterrissam sozinhos", "Andares that land on their own")).font(.collieUI(14, .semibold)).foregroundStyle(Color.collieText)
            Text(tr("A regra factory.land.auto do collie-work.json só vale depois que você a fixa aqui. Se o arquivo mudar, os andares voltam a pedir você.",
                    "The collie-work.json factory.land.auto rule only counts once you pin it here. If the file changes, andares ask you again."))
                .font(.collieMono(12)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
            ForEach(paddocks) { p in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(verbatim: p.name).font(.collieUI(13)).foregroundStyle(Color.collieText)
                        Spacer(minLength: 12)
                        Button(tr("Fixar regra atual", "Pin current rule")) { send(p.id, [:]) }
                            .buttonStyle(CollieButtonStyle(.secondary)).controlSize(.small).disabled(!connected)
                        if p.autoPin != nil {
                            Button(tr("Limpar", "Clear")) { send(p.id, ["clear": .bool(true)]) }
                                .buttonStyle(CollieButtonStyle(.secondary)).controlSize(.small).disabled(!connected)
                        }
                    }
                    if let s = status[p.id] {
                        Text(s.line).font(.collieMono(12)).foregroundStyle(s.warns ? Color.collieDanger : Color.collieMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 520)
            }
            if let error { Text(error).font(.collieMono(12)).foregroundStyle(Color.collieDanger) }
        }
        .task(id: connected) { await load() }
    }

    private func load() async {
        guard connected else { return }
        for p in paddocks {
            if let r = try? await client.adminCall("admin.paddock.auto-pin", ["paddock": .string(p.id.uuidString), "show": .bool(true)]) {
                status[p.id] = AutoPinStatus.from(reply: r)
            }
        }
    }

    private func send(_ id: UUID, _ extra: [String: JSONValue]) {
        Task {
            do throws(ProtocolError) {
                _ = try await client.adminCall("admin.paddock.auto-pin", extra.merging(["paddock": .string(id.uuidString)]) { a, _ in a })
                error = nil
            } catch { self.error = error.message }
            await load()
        }
    }
}
