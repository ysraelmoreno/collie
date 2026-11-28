import Foundation
import Testing
import CollieClient
import CollieCore
@testable import CollieApp

/// b3: every visible text about a bay, in pt ("baia", feminine) and en ("bay"), and a sweep of every `tr(` in
/// `Sources/` so the wrong word never comes back.
enum TrScan {
    struct Pair: CustomStringConvertible {
        let file: String, line: Int, pt: String, en: String
        var description: String { "\(file):\(line) tr(\"\(pt)\", \"\(en)\")" }
    }

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    // ponytail: the old name in pieces, so this file never holds it (BaySweepTests' closed list does not name it)
    // b4: lowercase after a lowercase letter is a Portuguese word ("mandar", "comandar"), never the old name
    static let oldName = "(?<![Ss]t)(?:(?<![a-zà-ÿ])and" + "ar|And" + "ar)"

    /// A plain string literal at `i` (`s[i] == "\""`), its interpolations as one space; nil for `"""` or a broken one.
    static func literal(_ s: [Character], _ i: inout Int) -> String? {
        if i + 2 < s.count, s[i + 1] == "\"", s[i + 2] == "\"" { return nil }
        i += 1
        var out = ""
        while i < s.count {
            let c = s[i]
            if c == "\\" {
                guard i + 1 < s.count else { return nil }
                if s[i + 1] == "(" {
                    var depth = 1
                    i += 2
                    while i < s.count, depth > 0 {
                        if s[i] == "\"" { guard literal(s, &i) != nil else { return nil }; continue }
                        if s[i] == "(" { depth += 1 } else if s[i] == ")" { depth -= 1 }
                        i += 1
                    }
                    out.append(" ")
                    continue
                }
                out.append(c); out.append(s[i + 1]); i += 2
                continue
            }
            if c == "\"" { i += 1; return out }
            if c == "\n" { return nil }
            out.append(c); i += 1
        }
        return nil
    }

    private static func skipSpace(_ s: [Character], _ j: inout Int) { while j < s.count, s[j].isWhitespace { j += 1 } }

    /// Every `tr("pt", "en")` whose two arguments are plain literals.
    static func pairs(_ text: String, file: String) -> [Pair] {
        let s = Array(text)
        var out: [Pair] = [], line = 1, i = 0
        while i < s.count {
            if s[i] == "\n" { line += 1 }
            let starts = i + 2 < s.count && s[i] == "t" && s[i + 1] == "r" && s[i + 2] == "("
                && (i == 0 || !(s[i - 1].isLetter || s[i - 1].isNumber || s[i - 1] == "_" || s[i - 1] == "."))
            if starts {
                var j = i + 3
                skipSpace(s, &j)
                if j < s.count, s[j] == "\"", let pt = literal(s, &j) {
                    skipSpace(s, &j)
                    if j < s.count, s[j] == "," {
                        j += 1
                        skipSpace(s, &j)
                        if j < s.count, s[j] == "\"", let en = literal(s, &j) { out.append(Pair(file: file, line: line, pt: pt, en: en)) }
                    }
                }
            }
            i += 1
        }
        return out
    }

    static func sources(_ dir: String = "Sources") -> [Pair] {
        let base = root.appendingPathComponent(dir)
        guard let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        var out: [Pair] = []
        for case let u as URL in e where u.pathExtension == "swift" {
            guard let text = try? String(contentsOf: u, encoding: .utf8) else { continue }
            out += pairs(text, file: String(u.path.dropFirst(root.path.count + 1)))
        }
        return out
    }

    static func has(_ pattern: String, _ s: String, caseless: Bool = false) -> Bool {
        let re = try! NSRegularExpression(pattern: pattern, options: caseless ? [.caseInsensitive] : [])
        return re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    /// The text without `code` and 'key' spans: identifiers and commands there keep their name.
    static func prose(_ s: String) -> String {
        s.replacingOccurrences(of: "`[^`]*`", with: "", options: .regularExpression)
            .replacingOccurrences(of: "'[^']*'", with: "", options: .regularExpression)
    }
    /// Why `p` is wrong: "bay" in the pt prose, "baia" in the en, the old name anywhere.
    static func problems(_ p: Pair) -> [String] {
        var out: [String] = []
        if has(#"(?<![-./_\w])bays?(?![-./_\w])"#, prose(p.pt), caseless: true) { out.append("pt diz bay") }
        if has("baia", p.en, caseless: true) { out.append("en diz baia") }
        if has(oldName, p.pt + " " + p.en) { out.append("nome antigo") }
        return out
    }
    /// pt words that make "baia" masculine.
    static func masculine(_ pt: String) -> Bool {
        let t = prose(pt)
        guard has(#"\bbaias?\b"#, t, caseless: true) else { return false }
        let adj = "(pronto|criado|descartado|aterrissado|bloqueado|selecionado|vivo|ativo|inválido|desfeito|sozinho)s?"
        return has(#"\b(o|os|um|do|dos|no|nos|pelo|pelos|ao|aos|este|esse|neste|nesse|deste|desse|nenhum|outro|novo)\s+baias?\b"#, t, caseless: true)
            || has(#"(?<!\bde )\bbaias?\s+"# + adj + #"\b"#, t, caseless: true)   // "nome de baia inválido": the name is
            || has(#"\bbaias?\b[^.;:]*?\b(está|foi|é|fica|ficam|estão)\s+(sendo\s+)?"# + adj + #"\b"#, t, caseless: true)
            || has(#"\bbaias?\b[^.;:]*?\b(dele|nele)\b"#, t, caseless: true)
    }
}

private let paddock = Paddock(id: UUID(), name: "p", repoRoot: "/r", path: "/r/p", branch: "collie/p", baseBranch: "main")
private func bay(_ name: String = "bug-login", _ state: Bay.State = .ativo) -> Bay {
    Bay(name: name, paddockId: paddock.id, branch: "collie/bay/\(name)", base: "abc", path: "/r/bay-\(name)",
        createdAt: Date(timeIntervalSince1970: 0), state: state)
}
private func both<T>(_ f: () -> T) -> (pt: T, en: T) {
    (L10n.$override.withValue(.pt) { f() }, L10n.$override.withValue(.en) { f() })
}

@Suite struct BayUiTextTests {
    /// The screen's id → its file, the pt and en expected, as written at the call site.
    static let table: [(id: String, file: String, pt: String, en: String)] = [
        ("palette.new", "BayPalette.swift", "Nova baia…", "New bay…"),
        ("palette.go", "BayPalette.swift", #"Ir para a baia \(a.name)"#, #"Go to bay \(a.name)"#),
        ("palette.needs", "BayPalette.swift", #"· baia \(a.name)"#, #"· bay \(a.name)"#),
        ("bar.newAgent", "BayBar.swift", "Novo agente nesta baia", "New agent in this bay"),
        ("bar.discard", "BayBar.swift", "Descartar baia", "Discard bay"),
        ("bar.todosTip", "BayBar.swift", "Cada quadro é o canvas da baia. Para ficar só em um, abra a aba dele.", "Each board is a bay's canvas. To stay in one, open its tab."),
        ("bar.baseTip", "BayBar.swift", "Pastor e laço do cercado. As baias ficam nas outras abas.", "The paddock's Pastor and loop. The bays are in the other tabs."),
        ("sheet.title", "BayActions.swift", "Nova baia", "New bay"),
        ("sheet.column", "BayActions.swift", "Baia", "Bay"),
        ("sheet.create", "BayActions.swift", "Criar baia", "Create bay"),
        ("sheet.noName", "BayActions.swift", "Dê um nome à baia.", "Name the bay."),
        ("sheet.invalid", "BayActions.swift", "Nome de baia inválido.", "Invalid bay name."),
        ("discard.done", "BayActions.swift", #"Baia \(bay.name) descartada. Nada a guardar."#, #"Bay \(bay.name) discarded. Nothing to keep."#),
        ("menu.help", "BayActions.swift", "Menu da baia", "Bay menu"),
        ("shell.new", "Shell.swift", "Nova baia…", "New bay…"),
        ("sidebar.header", "Sidebar.swift", "Baias", "Bays"),
        ("sidebar.new", "Sidebar.swift", "Nova baia…", "New bay…"),
        ("sidebar.empty", "Sidebar.swift", "Nenhuma baia. Uma baia é para outro contexto de trabalho (uma feature, um bug).", "No bay. A bay is for another work context (a feature, a bug)."),
        ("board.empty", "TodosBoards.swift", "Nenhum agente nesta baia. “＋ Novo agente” coloca o agente aqui quando esta baia está selecionada.", "No agent in this bay. “＋ New agent” puts the agent here when this bay is selected."),
        ("prefs.title", "AutoPinPreferences.swift", "Baias que aterrissam sozinhas", "Bays that land on their own"),
        ("prefs.noRule", "AutoPinPreferences.swift", "Sem regra auto no collie-work.json: toda baia pede você.", "No auto rule in collie-work.json: every bay asks you."),
        ("prefs.noAllow", "AutoPinPreferences.swift", ", sem allowPaths: toda baia pede você", ", no allowPaths: every bay asks you"),
    ]

    @Test func everyRowOfTheTableIsInItsScreen() throws {
        for row in Self.table {
            let text = try String(contentsOf: TrScan.root.appendingPathComponent("Sources/CollieApp/\(row.file)"), encoding: .utf8)
            #expect(text.contains("tr(\"\(row.pt)\"") && text.contains("\"\(row.en)\""), "\(row.id): \(row.file)")
            #expect(TrScan.problems(.init(file: row.file, line: 0, pt: row.pt, en: row.en)).isEmpty, "\(row.id)")
            #expect(!TrScan.masculine(row.pt), "\(row.id): \(row.pt)")
        }
    }

    @Test func paletteSaysBaiaAndBay() {
        let a = bay()
        let t = both { BayPalette.commands(bays: [a], paddock: paddock, select: { _ in }, newBay: {}).map(\.title) }
        #expect(t.pt.contains("Ir para a baia bug-login") && t.pt.contains("Nova baia…"), "\(t.pt)")
        #expect(t.en.contains("Go to bay bug-login") && t.en.contains("New bay…"), "\(t.en)")
    }

    @Test func barActionsSayBaiaAndBay() {
        let t = both { BayBar.order.map(\.title) }
        #expect(t.pt.contains("Novo agente nesta baia") && t.pt.contains("Descartar baia"), "\(t.pt)")
        #expect(t.en.contains("New agent in this bay") && t.en.contains("Discard bay"), "\(t.en)")
    }

    @Test func barTipsOfTodosAndBase() {
        let todos = both { BayBar.model(tab: .todos, paddock: paddock)?.tip }, base = both { BayBar.model(tab: .base, paddock: paddock)?.tip }
        #expect(todos.pt == "Cada quadro é o canvas da baia. Para ficar só em um, abra a aba dele.")
        #expect(todos.en == "Each board is a bay's canvas. To stay in one, open its tab.")
        #expect(base.pt == "Pastor e laço do cercado. As baias ficam nas outras abas.")
        #expect(base.en == "The paddock's Pastor and loop. The bays are in the other tabs.")
    }

    @Test func newBaySheetErrors() {
        let empty = both { NewBayForm(name: "").error }, taken = both { NewBayForm(name: "x", taken: ["x"]).error }
        #expect(empty.pt == "Dê um nome à baia." && empty.en == "Name the bay.")
        #expect(taken.pt == "Já existe uma baia \"x\" neste repositório." && taken.en == "This repository already has a bay \"x\".")
    }

    @Test func newBaySheetExplanationFollowsTheLanguage() {
        let t = both { NewBayForm.explanation }
        #expect(t.pt.hasPrefix("Uma baia é uma segunda worktree") && t.en.hasPrefix("A bay is a second worktree"))
    }

    @Test func stateChipsAreFeminineInPortuguese() {
        let t = both { Bay.State.allCases.map(\.label) }
        #expect(t.pt == ["ativa", "pronta", "verificando", "bloqueada", "aguardando PR", "aterrissada", "descartada"])
        #expect(t.en == ["active", "ready", "checking", "blocked", "awaiting PR", "landed", "discarded"])
    }

    @MainActor @Test func discardWarning() {
        let t = both { BayActions.armedNotice }
        #expect(t.pt == "Clique de novo para descartar. Um patch das mudanças fica guardado.")
        #expect(t.en == "Click again to discard. A patch of the changes is kept.")
    }

    @Test func emptyBoardOfABay() {
        let t = both { TodosBoards.emptyBay }
        #expect(t.pt.hasPrefix("Nenhum agente nesta baia.") && t.pt.contains("quando esta baia está selecionada"))
        #expect(t.en.hasPrefix("No agent in this bay."))
    }

    @Test func preferencesAutoPinLine() {
        let t = both { AutoPinStatus(pinned: false, matches: nil, hash12: nil, rule: nil).line }
        #expect(t.pt == "Sem regra auto no collie-work.json: toda baia pede você.")
        #expect(t.en == "No auto rule in collie-work.json: every bay asks you.")
    }

    @Test func needsCardNamesTheBay() {
        let a = bay()
        var term = TerminalRecord(id: UUID(), name: "t", preset: .claude, command: nil, cwd: "/", isShepherd: false, paddockId: paddock.id)
        term.bayId = a.id
        let t = both { BayNeeds.label(of: term, bays: [a]) }
        #expect(t.pt == "· baia bug-login" && t.en == "· bay bug-login")
    }

    @Test func theScannerReadsInterpolationsAndKeepsIdentifiers() {
        let src = #"""
        let a = tr("a baia \(x.name ?? "bay") pronta", "the bay \(x) is ready")
        let b = tr("use `collie bay new` e 'bays.maxChecks'", "use bay new")
        let c = tr("o bay caiu", "the baia fell")
        let d = attr("bay", "x"); let e = x.tr("bay", "baia")
        """#
        let p = TrScan.pairs(src, file: "x")
        #expect(p.map(\.pt) == ["a baia   pronta", "use `collie bay new` e 'bays.maxChecks'", "o bay caiu"], "\(p)")
        #expect(p.map(\.line) == [1, 2, 3])
        #expect(TrScan.problems(p[0]).isEmpty && TrScan.problems(p[1]).isEmpty)
        #expect(TrScan.problems(p[2]) == ["pt diz bay", "en diz baia"])
        #expect(TrScan.masculine("a baia está sendo descartado") && TrScan.masculine("nenhuma baia criado") && TrScan.masculine("o baia"))
        #expect(!TrScan.masculine("a baia está sendo descartada") && !TrScan.masculine("o cercado está pronto") && !TrScan.masculine("Nome de baia inválido."))
    }

    @Test func noTrInSourcesSaysBayInPortugueseNorBaiaInEnglish() {
        let all = TrScan.sources()
        #expect(all.count > 1000, "the scanner found only \(all.count) tr(")
        let bad = all.filter { !TrScan.problems($0).isEmpty }
        #expect(bad.isEmpty, "\(bad.map { "\($0) \(TrScan.problems($0))" }.joined(separator: "\n"))")
    }

    @Test func everyBaiaInSourcesAgreesInTheFeminine() {
        let bad = TrScan.sources().filter { TrScan.masculine($0.pt) }
        #expect(bad.isEmpty, "\(bad.map(\.description).joined(separator: "\n"))")
    }
}
