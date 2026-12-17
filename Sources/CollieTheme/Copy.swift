import Foundation
import CollieCore

public struct CollieNoun: Sendable, Equatable {
    public let ptOne: String, ptMany: String, ptNone: String
    public let enOne: String, enMany: String, enNone: String

    public init(pt one: String, _ many: String, none: String, en enOne: String, _ enMany: String, none enNone: String) {
        ptOne = one; ptMany = many; ptNone = none
        self.enOne = enOne; self.enMany = enMany; self.enNone = enNone
    }

    public var none: String { tr(ptNone, enNone) }

    public func word(_ n: Int) -> String { n == 1 ? tr(ptOne, enOne) : tr(ptMany, enMany) }

    public func count(_ n: Int) -> String { n == 0 ? none : "\(n) \(word(n))" }

    public func number(_ n: Int) -> String { "\(n) \(word(n))" }
}

extension CollieNoun {
    public static let agent = CollieNoun(pt: "agente", "agentes", none: "Nenhum agente", en: "agent", "agents", none: "No agents")
    public static let paddock = CollieNoun(pt: "cercado", "cercados", none: "Nenhum cercado",
                                           en: "paddock", "paddocks", none: "No paddocks")
    public static let bay = CollieNoun(pt: "baia", "baias", none: "Nenhuma baia", en: "bay", "bays", none: "No bays")
    public static let herd = CollieNoun(pt: "rebanho", "rebanhos", none: "Nenhum rebanho", en: "herd", "herds", none: "No herds")
    public static let terminal = CollieNoun(pt: "terminal", "terminais", none: "Nenhum terminal",
                                            en: "terminal", "terminals", none: "No terminals")
    public static let panel = CollieNoun(pt: "painel", "painéis", none: "Nenhum painel", en: "panel", "panels", none: "No panels")
    public static let file = CollieNoun(pt: "arquivo", "arquivos", none: "Nenhum arquivo", en: "file", "files", none: "No files")
    public static let page = CollieNoun(pt: "página", "páginas", none: "Nenhuma página", en: "page", "pages", none: "No pages")
    public static let loop = CollieNoun(pt: "laço", "laços", none: "Nenhum laço", en: "loop", "loops", none: "No loops")
    public static let task = CollieNoun(pt: "tarefa", "tarefas", none: "Nenhuma tarefa", en: "task", "tasks", none: "No tasks")
    public static let memory = CollieNoun(pt: "memória", "memórias", none: "Nenhuma memória",
                                          en: "memory", "memories", none: "No memories")
    public static let request = CollieNoun(pt: "pedido", "pedidos", none: "Nenhum pedido",
                                           en: "request", "requests", none: "No requests")
    public static let comment = CollieNoun(pt: "comentário", "comentários", none: "Nenhum comentário",
                                           en: "comment", "comments", none: "No comments")

    public static var shared: [CollieNoun] {
        [agent, paddock, bay, herd, terminal, panel, file, page, loop, task, memory, request, comment]
    }
}

public enum CollieCopy {
    public static func subtitle(_ subtitle: String?, under title: String) -> String? {
        guard let subtitle else { return nil }
        let shown = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shown.isEmpty, shown.compare(heading, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame else { return nil }
        return subtitle
    }
}
