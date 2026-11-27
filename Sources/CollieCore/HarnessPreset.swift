import Foundation

/// i1 (docs/superpowers/specs/wave-i/i1.md): ready-made `harness` sections for `collie-work.json` and the pure insertion
/// of one into the file's text. Configuration only: every rule is one the matcher and `HarnessConfig` already know.
/// Written only by the owner's CLI (`HarnessInitCLI`), never through the daemon or MCP.
public enum HarnessPreset {
    public static let names = ["minimo", "estrito", "semgrep"]

    public enum Refusal: Error, Sendable, Equatable {
        case unknownPreset(String)
        /// The file already has a top-level `harness` (even `{}`): nothing changes.
        case exists
        /// `estrito` charges the `gate`: the file must define it first.
        case needsGate
        case tooLarge(Int)
        /// The current file or the result does not parse, or the result's `harness` is not the preset's.
        case invalid(String)

        public var message: String {
            switch self {
            case .unknownPreset(let n):
                tr("preset desconhecido '\(n)'; existem: \(HarnessPreset.names.joined(separator: ", "))",
                   "unknown preset '\(n)'; available: \(HarnessPreset.names.joined(separator: ", "))")
            case .exists:
                tr("collie-work.json já tem a chave harness; nada mudou (edite à mão ou apague a chave antes)",
                   "collie-work.json already has the harness key; nothing changed (edit it by hand or remove the key first)")
            case .needsGate:
                tr("defina `gate` antes; o preset estrito cobra o portão", "define `gate` first; the strict preset charges the gate")
            case .tooLarge(let n):
                tr("collie-work.json ficaria com \(n) bytes; o limite é \(ProjectWorkConfig.maxBytes)",
                   "collie-work.json would have \(n) bytes; the limit is \(ProjectWorkConfig.maxBytes)")
            case .invalid(let why):
                tr("collie-work.json não gravado: \(why)", "collie-work.json not written: \(why)")
            }
        }
    }

    /// The preset's section as a JSON value; `areas`: whether the file defines `areas` (`estrito`'s `turnEnd` needs it).
    static func section(_ name: String, areas: Bool) -> [String: Any]? {
        let deny: [[String: Any]] = [
            ["match": "git push*", "mode": "block", "message": "push é do dono: o agente não publica; o dono revisa e faz o push"],
            ["match": "*--no-verify*", "mode": "block", "message": "--no-verify pula os hooks de git; rode sem ele"],
            ["match": "rm -rf*", "mode": "block", "message": "rm -rf apaga sem volta; apague o caminho exato, sem -rf"],
        ]
        var guardrails: [String: Any] = ["deny": deny, "protect": [ProjectWorkConfig.fileName, "scripts/ci/**"]]
        var s: [String: Any] = [:]
        switch name {
        case "minimo": break
        case "estrito":
            s["commit"] = ["run": HarnessConfig.gateRun, "mode": "block"]
            if areas { s["turnEnd"] = ["run": HarnessConfig.areasRun, "mode": "ask"] }
            guardrails["requireBefore"] = [["match": "git push*", "check": HarnessConfig.gateRun]]
        case "semgrep": s["commit"] = ["run": "semgrep --error", "mode": "block"]
        default: return nil
        }
        s["guardrails"] = guardrails
        return s
    }

    /// The section's text: 2 spaces, sorted keys, no `version`. `areas` as in `section`.
    public static func json(_ name: String, areas: Bool = true) -> String? {
        guard let s = section(name, areas: areas),
              let d = try? JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    /// `current`: the bytes of `collie-work.json` (nil: there is none). The section goes in by text insertion before the
    /// top object's last `}`, the rest of the file byte for byte; the result is read again and only counts if its
    /// `harness` is the preset's.
    public static func apply(preset name: String, to current: Data?) -> Result<Data, Refusal> {
        guard names.contains(name) else { return .failure(.unknownPreset(name)) }
        var top: [String: Any] = [:]
        if let current {
            guard current.count <= ProjectWorkConfig.maxBytes else { return .failure(.tooLarge(current.count)) }
            guard let any = try? JSONSerialization.jsonObject(with: current) else { return .failure(.invalid(ProjectWorkConfig.ConfigError.notJSON.message)) }
            guard let o = any as? [String: Any] else { return .failure(.invalid(ProjectWorkConfig.ConfigError.notObject.message)) }
            top = o
        }
        if top["harness"] != nil { return .failure(.exists) }
        if name == "estrito", top["gate"] == nil { return .failure(.needsGate) }
        let areas = top["areas"] as? [String: Any]
        guard let s = section(name, areas: !(areas?.isEmpty ?? true)), let text = json(name, areas: !(areas?.isEmpty ?? true)) else {
            return .failure(.unknownPreset(name))
        }
        let out: String
        if let current {
            guard let old = String(data: current, encoding: .utf8),
                  let close = old.lastIndex(of: "}"), let open = old.firstIndex(of: "{"), open < close
            else { return .failure(.invalid(ProjectWorkConfig.ConfigError.notJSON.message)) }
            let nested = text.replacingOccurrences(of: "\n", with: "\n  ")
            let inner = old[old.index(after: open)..<close]
            if inner.allSatisfy(\.isWhitespace) {
                out = String(old[...open]) + "\n  \"harness\": \(nested)\n" + String(old[close...])
            } else if let last = old[..<close].lastIndex(where: { !$0.isWhitespace }) {
                // after the last value, before the whitespace that leads to the `}`
                let at = old.index(after: last)
                out = String(old[..<at]) + ",\n  \"harness\": \(nested)" + String(old[at...])
            } else { return .failure(.invalid(ProjectWorkConfig.ConfigError.notJSON.message)) }
        } else {
            out = "{\n  \"version\": 1,\n  \"harness\": \(text.replacingOccurrences(of: "\n", with: "\n  "))\n}\n"
        }
        let data = Data(out.utf8)
        guard data.count <= ProjectWorkConfig.maxBytes else { return .failure(.tooLarge(data.count)) }
        switch ProjectWorkConfig.parse(data) {
        case .failure(let e): return .failure(.invalid(e.message))
        case .success(let r):
            guard case .success(let want) = HarnessConfig.parse(s, areas: Set(r.config.areas.keys)), r.config.harness == want else {
                return .failure(.invalid(tr("a harness relida não é a do preset", "the harness read back is not the preset's")))
            }
            return .success(data)
        }
    }
}
