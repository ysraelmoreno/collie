import CryptoKit
import Foundation
import CollieProtocol

/// Position and size relative to the herd's top-left corner.
public struct HerdFrame: Codable, Sendable, Equatable {
    public var x, y, w, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
}

public struct HerdTerminal: Codable, Sendable, Equatable {
    public var key: String
    public var preset: Preset
    public var command: String?     // custom only
    public var role: String?        // initial prompt
    public var isShepherd: Bool
    public var frame: HerdFrame?
    /// Rules.md of this terminal (its own layer; the project's are not part of a herd). Applied as `rules/terminals/<id>.md`.
    public var rules: String?
    /// What this terminal works on.
    public var context: String?
    public init(key: String, preset: Preset, command: String? = nil, role: String? = nil, isShepherd: Bool = false, frame: HerdFrame? = nil,
                rules: String? = nil, context: String? = nil) {
        self.key = key; self.preset = preset; self.command = command; self.role = role; self.isShepherd = isShepherd; self.frame = frame
        self.rules = rules; self.context = context
    }
    // Tolerant decode: unknown fields (cwd, env, ...) are ignored by Codable; optional ones default.
    private enum Legacy: String, CodingKey { case isMaestro }   // an .orqpartitura/.colliepartitura
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key); preset = try c.decode(Preset.self, forKey: .preset)
        command = try c.decodeIfPresent(String.self, forKey: .command); role = try c.decodeIfPresent(String.self, forKey: .role)
        isShepherd = try c.decodeIfPresent(Bool.self, forKey: .isShepherd)
            ?? d.container(keyedBy: Legacy.self).decodeIfPresent(Bool.self, forKey: .isMaestro) ?? false
        frame = try c.decodeIfPresent(HerdFrame.self, forKey: .frame)
        rules = try c.decodeIfPresent(String.self, forKey: .rules)
        context = try c.decodeIfPresent(String.self, forKey: .context)
    }
}

public struct HerdPanel: Codable, Sendable, Equatable {
    public var key: String
    public var pluginId: String
    public var placement: PanelPlacement
    public var state: [String: JSONValue]
    public var frame: HerdFrame?
    public init(key: String, pluginId: String, placement: PanelPlacement = .canvas, state: [String: JSONValue] = [:], frame: HerdFrame? = nil) {
        self.key = key; self.pluginId = pluginId; self.placement = placement; self.state = state; self.frame = frame
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key); pluginId = try c.decode(String.self, forKey: .pluginId)
        placement = try c.decodeIfPresent(PanelPlacement.self, forKey: .placement) ?? .canvas
        state = try c.decodeIfPresent([String: JSONValue].self, forKey: .state) ?? [:]
        frame = try c.decodeIfPresent(HerdFrame.self, forKey: .frame)
    }
}

public struct Herd: Codable, Sendable, Equatable {
    public var format: Int = 1
    public var id: String
    public var name: String
    public var summary: String
    public var wantsPaddock: Bool
    /// With `wantsPaddock`: a folder paddock on this folder (relative to where it is applied) instead of a worktree.
    public var folder: String?
    public var terminals: [HerdTerminal]
    public var panels: [HerdPanel]
    public var leashes: [[String]]
    /// What every terminal of the herd works on.
    public var context: String?
    public var builtIn: Bool = false   // not serialized

    enum CodingKeys: String, CodingKey { case format, id, name, summary, wantsPaddock, folder, terminals, panels, leashes, context }
    private enum Legacy: String, CodingKey { case wantsFloor, cords }   // an .orqpartitura/.colliepartitura

    public init(id: String, name: String, summary: String = "", wantsPaddock: Bool = false, terminals: [HerdTerminal],
                panels: [HerdPanel] = [], leashes: [[String]] = [], builtIn: Bool = false, folder: String? = nil,
                context: String? = nil) {
        self.id = id; self.name = name; self.summary = summary; self.wantsPaddock = wantsPaddock; self.folder = folder
        self.terminals = terminals; self.panels = panels; self.leashes = leashes; self.builtIn = builtIn
        self.context = context
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        format = try c.decode(Int.self, forKey: .format); id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        let l = try d.container(keyedBy: Legacy.self)
        wantsPaddock = try c.decodeIfPresent(Bool.self, forKey: .wantsPaddock) ?? l.decodeIfPresent(Bool.self, forKey: .wantsFloor) ?? false
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        context = try c.decodeIfPresent(String.self, forKey: .context)
        terminals = try c.decodeIfPresent([HerdTerminal].self, forKey: .terminals) ?? []
        panels = try c.decodeIfPresent([HerdPanel].self, forKey: .panels) ?? []
        leashes = try c.decodeIfPresent([[String]].self, forKey: .leashes) ?? l.decodeIfPresent([[String]].self, forKey: .cords) ?? []
    }
}

public enum HerdFormat {
    public static let maxBytes = 256 * 1024
    public static let maxTerminals = 20
    public static let maxPanels = 20
    /// Plug-ins allowed in a herd and the state keys each may carry (device etc. are out).
    public static let allowedState: [String: Set<String>] = [
        "browser": ["url", "storage"], "design": ["file", "storage"], "diagram": ["file"], "preview": ["file"],
        "memory": [], "artifacts": [], "designsystems": [], "work": [],
    ]
    /// The state keys a panel of `pluginId` may carry in a herd: a built-in's `allowedState`, an external plug-in's
    /// manifest `stateKeys`; nil: not allowed.
    public static func allowedKeys(_ pluginId: String) -> Set<String>? {
        allowedState[pluginId] ?? PluginRegistry.spec(pluginId).flatMap { $0.source == .builtIn ? nil : Set($0.stateKeys) }
    }

    /// Error messages quote untrusted keys and paths: whatever `clean` refuses is shown as U+FFFD.
    public static func printable(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars { out.append(clean(String(u)) ? u : "\u{FFFD}") }
        return String(out)
    }

    private static func bad(_ m: String) -> ProtocolError {
        ProtocolError(code: .invalidArgs, message: printable(tr("rebanho: \(m)", "herd: \(m)")))
    }

    public static func decode(_ data: Data) throws(ProtocolError) -> Herd {
        guard data.count <= maxBytes else { throw bad(tr("arquivo grande demais (máximo \(maxBytes / 1024) KiB)", "file too large (max \(maxBytes / 1024) KiB)")) }
        let p: Herd
        do { p = try JSONDecoder().decode(Herd.self, from: data) }
        catch { throw bad(tr("JSON inválido ou campos faltando", "invalid JSON or missing fields")) }
        try validate(p)
        return p
    }

    /// SHA-256 (hex) of the canonical encoding: what a preview showed, so the apply can refuse a changed herd.
    public static func digest(_ p: Herd) -> String {
        let d = (try? encode(p)) ?? Data()
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    public static func encode(_ p: Herd) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(p)
    }

    private static func isKey(_ s: String, max: Int) -> Bool {
        (1...max).contains(s.utf8.count) && s.utf8.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 }
    }
    /// No control, format (bidi, zero-width), invisible (variation selectors and other default-ignorables, except
    /// emoji's U+FE0F) or line/paragraph separator scalars; `multiline` allows \n and \t.
    private static func clean(_ s: String, multiline: Bool = false) -> Bool {
        s.unicodeScalars.allSatisfy { u in
            if multiline, u == "\n" || u == "\t" { return true }
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return false
            default: return !u.properties.isDefaultIgnorableCodePoint || u == "\u{FE0F}"
            }
        }
    }
    /// A design `file`: a plain name (no path, not hidden, one line, at most 80 characters).
    public static func isPlainFileName(_ s: String) -> Bool {
        (1...80).contains(s.count) && !s.contains("/") && !s.contains("\\") && !s.hasPrefix(".") && clean(s)
    }
    /// Node sizes (canvas pt): a terminal's sets its PTY's cols/rows, so an untrusted file can't ask for a huge one.
    /// Minimums are the app's node minimums (320×200); panels may be as narrow as 200.
    public static let terminalWidth = 320.0...4000, terminalHeight = 200.0...4000, panelSize = 200.0...4000
    /// |x| and |y| at most this.
    public static let maxOffset = 100_000.0
    private static func frameOK(_ f: HerdFrame?, terminal: Bool) -> Bool {
        guard let f else { return true }
        return [f.x, f.y].allSatisfy { $0.isFinite && abs($0) <= maxOffset }
            && (terminal ? terminalWidth : panelSize).contains(f.w) && (terminal ? terminalHeight : panelSize).contains(f.h)
    }
    private static func sizeText(terminal: Bool) -> String {
        terminal ? tr("posição inválida (terminal de 320×200 a 4000×4000, x e y até 100000)", "invalid position (terminal 320×200 to 4000×4000, x and y up to 100000)")
                 : tr("posição inválida (painel de 200×200 a 4000×4000, x e y até 100000)", "invalid position (panel 200×200 to 4000×4000, x and y up to 100000)")
    }

    public static func validate(_ p: Herd) throws(ProtocolError) {
        guard p.format == 1 else { throw bad(tr("formato \(p.format) não suportado", "format \(p.format) not supported")) }
        guard isKey(p.id, max: 64) else { throw bad(tr("id inválido", "invalid id")) }
        guard !p.name.trimmingCharacters(in: .whitespaces).isEmpty, p.name.count <= 80, clean(p.name) else { throw bad(tr("nome inválido", "invalid name")) }
        guard p.summary.count <= 500 else { throw bad(tr("descrição longa demais", "description too long")) }
        guard clean(p.summary) else { throw bad(tr("descrição com caracteres de controle", "description has control characters")) }
        guard p.terminals.count <= maxTerminals else { throw bad(tr("terminais demais (máximo \(maxTerminals))", "too many terminals (max \(maxTerminals))")) }
        guard p.panels.count <= maxPanels else { throw bad(tr("painéis demais (máximo \(maxPanels))", "too many panels (max \(maxPanels))")) }
        if let f = p.folder, !clean(f) { throw bad(tr("pasta com caracteres de controle ou invisíveis", "folder has control or invisible characters")) }
        if let c = p.context {
            guard c.utf8.count <= RulesComposer.limit else { throw bad(tr("contexto longo demais", "context too long")) }
            guard clean(c, multiline: true) else { throw bad(tr("contexto com caracteres de controle", "context has control characters")) }
        }
        var keys = Set<String>()
        var terminalKeys = Set<String>()
        for t in p.terminals {
            guard isKey(t.key, max: 24) else { throw bad(tr("chave inválida '\(t.key)'", "invalid key '\(t.key)'")) }
            guard keys.insert(t.key).inserted else { throw bad(tr("chave repetida '\(t.key)'", "duplicate key '\(t.key)'")) }
            terminalKeys.insert(t.key)
            if t.preset == .custom {
                guard let c = t.command, !c.isEmpty else { throw bad(tr("'\(t.key)': o preset custom precisa de um comando", "'\(t.key)': the custom preset needs a command")) }
                guard c.count <= 1000 else { throw bad(tr("'\(t.key)': comando longo demais", "'\(t.key)': command too long")) }
                guard clean(c) else { throw bad(tr("'\(t.key)': o comando deve ter uma linha só, sem caracteres de controle", "'\(t.key)': the command must be a single line, no control characters")) }
            } else if t.command != nil { throw bad(tr("'\(t.key)': comando só é permitido com o preset custom", "'\(t.key)': a command is only allowed with the custom preset")) }
            if let r = t.role {
                guard r.count <= 4000 else { throw bad(tr("'\(t.key)': papel longo demais", "'\(t.key)': role too long")) }
                guard clean(r, multiline: true) else { throw bad(tr("'\(t.key)': papel com caracteres de controle", "'\(t.key)': role has control characters")) }
            }
            if let r = t.rules {
                guard r.utf8.count <= RulesComposer.limit else { throw bad(tr("'\(t.key)': regras longas demais", "'\(t.key)': rules too long")) }
                guard clean(r, multiline: true) else { throw bad(tr("'\(t.key)': regras com caracteres de controle", "'\(t.key)': rules have control characters")) }
            }
            if let c = t.context {
                guard c.utf8.count <= RulesComposer.limit else { throw bad(tr("'\(t.key)': contexto longo demais", "'\(t.key)': context too long")) }
                guard clean(c, multiline: true) else { throw bad(tr("'\(t.key)': contexto com caracteres de controle", "'\(t.key)': context has control characters")) }
            }
            guard frameOK(t.frame, terminal: true) else { throw bad("'\(t.key)': \(sizeText(terminal: true))") }
        }
        var panelKeys = Set<String>()
        for a in p.panels {
            guard isKey(a.key, max: 24) else { throw bad(tr("chave inválida '\(a.key)'", "invalid key '\(a.key)'")) }
            guard keys.insert(a.key).inserted else { throw bad(tr("chave repetida '\(a.key)'", "duplicate key '\(a.key)'")) }
            panelKeys.insert(a.key)
            guard let allowed = allowedKeys(a.pluginId) else { throw bad(tr("plug-in '\(a.pluginId)' não é permitido", "plug-in '\(a.pluginId)' is not allowed")) }
            for (k, v) in a.state {
                guard allowed.contains(k) else { throw bad(tr("'\(a.key)': chave de estado '\(k)' não é permitida", "'\(a.key)': state key '\(k)' is not allowed")) }
                if k == "storage" {
                    guard case .string(let s) = v, StorageScope(rawValue: s) != nil else { throw bad(tr("'\(a.key)': storage deve ser isolated, workspace ou global", "'\(a.key)': storage must be isolated, workspace or global")) }
                }
                if a.pluginId == "browser", k == "url" {
                    guard case .string(let s) = v, clean(s), let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
                          !(u.host ?? "").isEmpty
                    else { throw bad(tr("'\(a.key)': o endereço deve ser http ou https com um host", "'\(a.key)': the address must be http or https with a host")) }
                }
                if a.pluginId == "design", k == "file" {
                    guard case .string(let s) = v, isPlainFileName(s) else { throw bad(tr("'\(a.key)': file deve ser um nome simples", "'\(a.key)': file must be a plain name")) }
                }
            }
            guard frameOK(a.frame, terminal: false) else { throw bad("'\(a.key)': \(sizeText(terminal: false))") }
        }
        var seen = Set<Set<String>>()
        for c in p.leashes {
            guard c.count == 2, c[0] != c[1] else { throw bad(tr("uma guia precisa de duas chaves diferentes", "a leash needs two different keys")) }
            for k in c where !keys.contains(k) { throw bad(tr("guia com chave desconhecida '\(k)'", "leash with unknown key '\(k)'")) }
            guard terminalKeys.contains(c[0]) || terminalKeys.contains(c[1]) else { throw bad(tr("guia entre dois painéis", "leash between two panels")) }
            guard seen.insert(Set(c)).inserted else { throw bad(tr("guia repetida \(c[0])-\(c[1])", "duplicate leash \(c[0])-\(c[1])")) }
        }
    }

    /// Lowercase, accents stripped, non `[a-z0-9]` runs to `-`, trimmed, at most `max` chars.
    public static func slug(_ s: String, max: Int = 24) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var out = ""
        for u in folded.unicodeScalars {
            let ok = (u.value >= 97 && u.value <= 122) || (u.value >= 48 && u.value <= 57)
            if ok { out.unicodeScalars.append(u) } else if out.last != "-" { out.append("-") }
        }
        let cut = String(out.drop { $0 == "-" }.prefix(max))
        return String(cut.reversed().drop { $0 == "-" }.reversed())
    }

    public static func memberName(apply: String, key: String) -> String {
        let s = slug(apply)
        return "\(s.isEmpty ? tr("rebanho", "herd") : s)-\(key)"
    }
}

extension Herd {
    private static func row(_ i: Int) -> HerdFrame { HerdFrame(x: Double(i) * 680, y: 0, w: 640, h: 400) }
    private static func below(_ i: Int) -> HerdFrame { HerdFrame(x: Double(i) * 680, y: 440, w: 640, h: 400) }

    /// Built-in herds (original texts, pt-BR).
    public static var factory: [Herd] { [
        Herd(
            id: "feature-fullstack", name: tr("Feature fullstack", "Fullstack feature"),
            summary: tr("Pastor, backend, interface e revisor com os painéis Design e Navegador.",
           "Shepherd, backend, interface and reviewer, with the Design and Browser panels."), wantsPaddock: true,
            terminals: [
                HerdTerminal(key: "pastor", preset: .claude, role: tr("Você coordena esta feature. Quebre o trabalho em partes, delegue ao backend e à interface pelas guias, peça revisão ao revisor antes de dar como pronto e mantenha `collie work` atualizado.",
           "You coordinate this feature. Break the work into parts, delegate to the backend and the interface through the leashes, ask the reviewer for a review before calling it done, and keep `collie work` up to date."), isShepherd: true, frame: row(0)),
                HerdTerminal(key: "backend", preset: .claude, role: tr("Você implementa a parte de servidor e dados desta feature, com testes. Responda ao Pastor com o que mudou e o que falta.",
           "You implement the server and data side of this feature, with tests. Tell the Shepherd what changed and what is left."), frame: row(1)),
                HerdTerminal(key: "interface", preset: .claude, role: tr("Você implementa a interface desta feature. Use o painel Design como referência e o Navegador para conferir o resultado. Responda ao Pastor com o que mudou.",
           "You implement the interface of this feature. Use the Design panel as reference and the Browser to check the result. Tell the Shepherd what changed."), frame: row(2)),
                HerdTerminal(key: "revisor", preset: .claude, role: tr("Você revisa o que o Pastor pedir: procure bugs, casos não cobertos e testes faltando. Seja direto; não reescreva o código dos outros.",
           "You review whatever the Shepherd asks: look for bugs, uncovered cases and missing tests. Be direct; do not rewrite other people's code."), frame: row(3)),
            ],
            panels: [
                HerdPanel(key: "design", pluginId: "design", placement: .canvas, state: ["file": .string("Feature")], frame: below(2)),
                HerdPanel(key: "navegador", pluginId: "browser", placement: .canvas, frame: below(3)),
            ],
            leashes: [["pastor", "backend"], ["pastor", "interface"], ["pastor", "revisor"], ["interface", "design"], ["interface", "navegador"]],
            builtIn: true),
        Herd(
            id: "feature-com-design", name: tr("Feature com design", "Feature with design"),
            summary: tr("Pastor, designer, interface e tester: desenha no FigCraft, implementa e confere contra o design.",
           "Shepherd, designer, interface and tester: designs in FigCraft, implements and checks against the design."), wantsPaddock: true,
            terminals: [
                HerdTerminal(key: "pastor", preset: .claude, role: tr("Você conduz esta feature do desenho à entrega. Peça primeiro as telas ao designer; quando ele disser quais estão prontas, passe-as à interface. Antes de dar como pronto, peça ao tester a comparação com o design e só encerre quando as diferenças estiverem resolvidas. O painel Design do rebanho já está aberto: use-o, não abra outro nem pergunte se deve desenhar antes.",
           "You drive this feature from design to delivery. Ask the designer for the screens first; when they say which are ready, hand them to the interface. Before calling it done, ask the tester to compare against the design and only finish once the differences are resolved. The herd's Design panel is already open: use it, do not open another or ask whether to design first."), isShepherd: true, frame: row(0)),
                HerdTerminal(key: "designer", preset: .claude, role: tr("Você desenha as telas no painel Design com `collie design …`, seguindo o design system ativo. Avise o Pastor, pela guia, quais telas estão prontas.",
           "You design the screens in the Design panel with `collie design …`, following the active design system. Tell the Shepherd, through the leash, which screens are ready."), frame: row(1)),
                HerdTerminal(key: "interface", preset: .claude, role: tr("Você implementa a interface a partir do desenho: leia-o com `collie design inspect` e `collie design export`. Confira o resultado no Navegador e responda ao Pastor com o que mudou.",
           "You implement the interface from the design: read it with `collie design inspect` and `collie design export`. Check the result in the Browser and tell the Shepherd what changed."), frame: row(2)),
                HerdTerminal(key: "tester", preset: .claude, role: tr("Você compara `collie design screenshot` com `collie browser screenshot` (e com os dispositivos, se houver) nas larguras que o Pastor indicar. Relate cada diferença ao Pastor, com as duas imagens.",
           "You compare `collie design screenshot` with `collie browser screenshot` (and with the devices, if any) at the widths the Shepherd names. Report each difference to the Shepherd, with both images."), frame: row(3)),
            ],
            panels: [
                HerdPanel(key: "design", pluginId: "design", placement: .canvas, state: ["file": .string("Feature")], frame: below(1)),
                HerdPanel(key: "navegador", pluginId: "browser", placement: .canvas, frame: below(2)),
            ],
            leashes: [["pastor", "designer"], ["pastor", "interface"], ["pastor", "tester"], ["designer", "design"], ["interface", "design"], ["interface", "navegador"], ["tester", "design"], ["tester", "navegador"]],
            builtIn: true),
        Herd(
            id: "investigar-bug", name: tr("Investigar bug", "Investigate bug"),
            summary: tr("Pastor, investigador da causa e quem escreve o teste que falha.",
           "Shepherd, a cause investigator and whoever writes the failing test."), wantsPaddock: false,
            terminals: [
                HerdTerminal(key: "pastor", preset: .claude, role: tr("Você coordena a investigação de um bug. Peça ao investigador a causa com evidência e a quem testa um teste que falhe antes da correção.",
           "You coordinate a bug investigation. Ask the investigator for the cause with evidence, and the tester for a test that fails before the fix."), isShepherd: true, frame: row(0)),
                HerdTerminal(key: "investigador", preset: .claude, role: tr("Você encontra a causa raiz do bug com evidência (logs, reprodução, leitura do código). Não corrija antes de explicar a causa ao Pastor.",
           "You find the bug's root cause with evidence (logs, reproduction, reading the code). Do not fix it before explaining the cause to the Shepherd."), frame: row(1)),
                HerdTerminal(key: "testes", preset: .claude, role: tr("Você escreve o teste que reproduz o bug e falha agora. Mostre a falha ao Pastor.",
           "You write the test that reproduces the bug and fails now. Show the failure to the Shepherd."), frame: row(2)),
            ],
            leashes: [["pastor", "investigador"], ["pastor", "testes"]],
            builtIn: true),
    ] }
}

extension Herd {
    /// The herd as "Onde desenhar" has it: the built-in "Feature com design" designs in a Prévia page (opened by the Pastor
    /// with `artifact new --connect`) unless the preference is FigCraft; every other herd as it is.
    public func following(_ pref: DesignFirst) -> Herd {
        guard builtIn, id == "feature-com-design", pref != .figcraft else { return self }
        var h = self
        h.summary = tr("Pastor, designer, interface e tester: desenha numa página na Prévia, implementa e confere contra o design.",
           "Shepherd, designer, interface and tester: designs on a page in the Preview, implements and checks against the design.")
        let roles = [
            "pastor": tr("Você conduz esta feature do desenho à entrega. Primeiro abra a página do design para o designer, a interface e o tester: `collie artifact new prototype feature --connect <designer>,<interface>,<tester>` (os nomes estão em `collie list`). Peça as telas ao designer; quando ele disser quais estão prontas, passe-as à interface. Antes de dar como pronto, peça ao tester a comparação com o design e só encerre quando as diferenças estiverem resolvidas. O design é essa página: não abra o FigCraft nem pergunte se deve desenhar antes.",
           "You drive this feature from design to delivery. First open the design page for the designer, the interface and the tester: `collie artifact new prototype feature --connect <designer>,<interface>,<tester>` (the names are in `collie list`). Ask the designer for the screens; when they say which are ready, hand them to the interface. Before calling it done, ask the tester to compare against the design and only finish once the differences are resolved. The design is that page: do not open FigCraft or ask whether to design first."),
            "designer": tr("Você desenha as telas na página que o Pastor abriu na Prévia (docs/pages/feature/index.html): HTML e CSS com os tokens do design system ativo, fontes offline (`collie font add`) e bibliotecas offline (`collie artifact libs`), sem CDN. Avise o Pastor, pela guia, quais telas estão prontas.",
           "You design the screens on the page the Shepherd opened in the Preview (docs/pages/feature/index.html): HTML and CSS with the active design system's tokens, offline fonts (`collie font add`) and offline libraries (`collie artifact libs`), no CDN. Tell the Shepherd, through the leash, which screens are ready."),
            "interface": tr("Você implementa a interface a partir da página de design (docs/pages/feature/index.html, aberta na Prévia). Confira o resultado no Navegador e responda ao Pastor com o que mudou.",
           "You implement the interface from the design page (docs/pages/feature/index.html, open in the Preview). Check the result in the Browser and tell the Shepherd what changed."),
            "tester": tr("Você compara `collie preview screenshot` da página de design com `collie browser screenshot` (e com os dispositivos, se houver) nas larguras que o Pastor indicar. Relate cada diferença ao Pastor, com as duas imagens.",
           "You compare `collie preview screenshot` of the design page with `collie browser screenshot` (and with the devices, if any) at the widths the Shepherd names. Report each difference to the Shepherd, with both images."),
        ]
        for i in h.terminals.indices { if let r = roles[h.terminals[i].key] { h.terminals[i].role = r } }
        h.panels.removeAll { $0.pluginId == "design" }
        h.leashes.removeAll { $0.contains("design") }
        return h
    }
}

extension HerdFrame {
    /// Within what `HerdFormat.validate` accepts (a saved canvas never fails on a node's size or place).
    public func clamped(terminal: Bool) -> HerdFrame {
        func c(_ v: Double, _ r: ClosedRange<Double>) -> Double { v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : r.lowerBound }
        let m = HerdFormat.maxOffset
        return HerdFrame(x: c(x, -m...m), y: c(y, -m...m),
                              w: c(w, terminal ? HerdFormat.terminalWidth : HerdFormat.panelSize),
                              h: c(h, terminal ? HerdFormat.terminalHeight : HerdFormat.panelSize))
    }
}

extension Herd {
    /// Items without a frame get 640×400 cells under the framed ones (from x 0), so every created node has a place:
    /// Shepherds on top, then the rest in document order, rows of up to 4.
    public var withGridFrames: Herd {
        var p = self
        let framed = (terminals.compactMap(\.frame) + panels.compactMap(\.frame))
        var y = framed.map { $0.y + $0.h }.max().map { $0 + 40 } ?? 0
        var i = 0
        func newRow() { if i > 0 { i = 0; y += 440 } }
        func next() -> HerdFrame { if i == 4 { newRow() }; defer { i += 1 }; return HerdFrame(x: Double(i) * 680, y: y, w: 640, h: 400) }
        for k in p.terminals.indices where p.terminals[k].frame == nil && p.terminals[k].isShepherd { p.terminals[k].frame = next() }
        newRow()
        for k in p.terminals.indices where p.terminals[k].frame == nil { p.terminals[k].frame = next() }
        for k in p.panels.indices where p.panels[k].frame == nil { p.panels[k].frame = next() }
        return p
    }
}
