import CollieCore
import CollieTheme

public extension CollieNoun {
    static let factory = CollieNoun(pt: "fábrica", "fábricas", none: "Nenhuma fábrica ainda",
                                    en: "factory", "factories", none: "No factories yet")
    static let step = CollieNoun(pt: "passo", "passos", none: "Nenhum passo",
                                 en: "step", "steps", none: "No steps")
    static let lane = CollieNoun(pt: "etapa", "etapas", none: "Nenhuma etapa",
                                 en: "lane", "lanes", none: "No lanes")
    static let error = CollieNoun(pt: "erro", "erros", none: "Nenhum erro",
                                  en: "error", "errors", none: "No errors")
    static let warning = CollieNoun(pt: "aviso", "avisos", none: "Nenhum aviso",
                                    en: "warning", "warnings", none: "No warnings")
}

public enum FabSheetCopy {
    public static func shape(steps: Int, lanes: Int) -> String {
        CollieNoun.step.number(steps) + " · " + CollieNoun.lane.number(lanes)
    }

    public static func footer(count: Int, error: String?) -> String {
        if let error { return FabText.shown(error) }
        return count == 0 ? "" : CollieNoun.factory.count(count)
    }

    public static func editorSummary(steps: Int, errors: Int, warnings: Int) -> String {
        [CollieNoun.step.number(steps), CollieNoun.error.number(errors), CollieNoun.warning.number(warnings)].joined(separator: " · ")
    }

    public static func laneDetail(_ lane: FabLane) -> String {
        let team = lane.herd.isEmpty ? tr("sem time", "no team") : FabText.shown(lane.herd, max: 40)
        return team + " · " + tr("\(lane.wip) por vez", "\(lane.wip) at a time")
    }

    public static func laneCaptions(_ doc: FabDoc) -> [String: String] {
        let details = doc.lanes.map { (id: $0.id, text: laneDetail($0)) }
        guard details.count > 1, let first = details.first, details.allSatisfy({ $0.text == first.text }) else {
            return Dictionary(details.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        }
        return [first.id: tr("todas: \(first.text)", "all lanes: \(first.text)")]
    }

    public static func worstCase(_ terminals: Int?) -> (text: String, tier: CollieTier?) {
        guard let n = terminals else { return (tr("sem teto de terminais", "no ceiling on terminals"), .danger) }
        return (tr("\(n) terminais ao mesmo tempo", "\(n) terminals at the same time"), nil)
    }

    public static var noLimitHelp: String {
        tr("Sem teto por item ou por dia: a fábrica gasta até você desligar. Veja os avisos abaixo.",
           "No cap per item or per day: the factory spends until you turn it off. See the warnings below.")
    }
}
