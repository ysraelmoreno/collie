import Foundation

public indirect enum TokenJSON: Equatable, Sendable {
    case string(String), number(Double), bool(Bool), array([TokenJSON]), object([String: TokenJSON])

    public func text(indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent), inner = String(repeating: "  ", count: indent + 1)
        switch self {
        case .string(let s): return Self.quote(s)
        case .number(let n): return Self.format(n)
        case .bool(let b): return b ? "true" : "false"
        case .array(let a):
            guard !a.isEmpty else { return "[]" }
            return "[\n" + a.map { inner + $0.text(indent: indent + 1) }.joined(separator: ",\n") + "\n" + pad + "]"
        case .object(let o):
            guard !o.isEmpty else { return "{}" }
            let rows = o.sorted { $0.key < $1.key }.map { inner + Self.quote($0.key) + ": " + $0.value.text(indent: indent + 1) }
            return "{\n" + rows.joined(separator: ",\n") + "\n" + pad + "}"
        }
    }

    static func format(_ n: Double) -> String {
        n.rounded() == n && abs(n) < 1e15 ? String(Int(n)) : "\(n)"
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04X", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}

public enum CollieTokens {
    public static let systemName = "collie-app"
    public static let collection = "CollieApp"
    public static let modes = ["Light", "Dark"]

    public struct Variable: Equatable, Sendable {
        public let name: String
        public let type: String
        public let light: TokenJSON
        public let dark: TokenJSON
    }

    public static func variables(light: Palette = .light, dark: Palette = .dark) -> [Variable] {
        func color(_ name: String, _ key: KeyPath<Palette, RGB>) -> Variable {
            Variable(name: name, type: "color", light: .string(light[keyPath: key].hexString), dark: .string(dark[keyPath: key].hexString))
        }
        func number(_ name: String, _ v: Double) -> Variable {
            Variable(name: name, type: "number", light: .number(v), dark: .number(v))
        }
        var out = CollieRole.palette.map { color("color/\($0.name)", $0.key) }
        out += CollieTier.allCases.map { color("tier/\($0.rawValue)", $0.paletteKey) }
        out += CollieSpace.all.map { number("space/\($0.name)", Double($0.value)) }
        out += CollieRadius.all.map { number("radius/\($0.name)", Double($0.value)) }
        out += CollieStroke.all.map { number("stroke/\($0.name)", Double($0.value)) }
        out += CollieOpacity.all.map { number("opacity/\($0.name)", $0.value) }
        out += CollieTextStyle.allCases.map { number("type/\($0.rawValue)", Double($0.size)) }
        out += CollieDensity.allCases.map { number("control/\($0.rawValue)", Double($0.controlHeight)) }
        for e in CollieElevation.allCases {
            out += [number("elevation/\(e.rawValue)/blur", Double(e.radius)), number("elevation/\(e.rawValue)/y", Double(e.y)),
                    number("elevation/\(e.rawValue)/opacity", e.opacity)]
        }
        return out
    }

    public static var document: TokenJSON {
        let vars = variables().map { v in
            TokenJSON.object(["name": .string(v.name), "type": .string(v.type), "values": .object(["Light": v.light, "Dark": v.dark])])
        }
        let styles = CollieTextStyle.allCases.map { s in
            TokenJSON.object(["name": .string(s.rawValue), "size": .number(Double(s.size)), "weight": .string(s.weightName),
                              "family": .string(s.family == .mono ? CollieFont.monoFamily : CollieFont.uiFamily),
                              "tracking": .number(Double(s.kerning))])
        }
        let icons = CollieIcon.allCases.map { i in
            TokenJSON.object(["action": .string(i.rawValue), "symbol": .string(i.symbol), "keepsText": .bool(i.keepsText)])
        }
        return .object([
            "name": .string(systemName), "collection": .string(collection), "modes": .array(modes.map(TokenJSON.string)),
            "source": .string("Sources/CollieTheme (CollieTokens.document)"), "docs": .string("docs/design-system.md"),
            "variables": .array(vars), "textStyles": .array(styles), "icons": .array(icons),
        ])
    }

    public static var batch: TokenJSON {
        var steps: [TokenJSON] = [.object(["command": .string("variable.createCollection"),
                                           "params": .object(["name": .string(collection), "modes": .array(modes.map(TokenJSON.string))])])]
        for v in variables() {
            steps.append(.object(["command": .string("variable.create"), "params": .object([
                "collection": .object(["$step": .number(0)]), "name": .string(v.name), "type": .string(v.type),
                "values": .object(["Light": v.light, "Dark": v.dark]),
            ])]))
        }
        return .array(steps)
    }

    public static var documentText: String { document.text() + "\n" }
    public static var batchText: String { batch.text() + "\n" }
}
