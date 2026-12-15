import Foundation
import CollieCore
import CollieProtocol

/// The herd editor's state: a form and the file, over one `HerdDoc`. A change in the form rewrites the file; a change in
/// the file is read by the daemon (`herd.check`), one call at a time.
@MainActor public final class HerdEditorModel: ObservableObject {
    @Published public private(set) var doc: HerdDoc
    @Published public private(set) var text: String
    @Published public private(set) var error: String?
    /// The daemon's notes on the file as it last read it; none once the form rewrites it or a check fails.
    @Published public private(set) var warnings: [String] = []
    /// The file has text the daemon has not read, or refused: `doc` is the last good one, the form and "Salvar" wait.
    @Published public private(set) var formLocked = false
    /// `herd.import` is in flight: nothing changes and no second one is sent.
    @Published public private(set) var saving = false
    /// The last "Salvar" was refused only because a herd of this id is saved: "Substituir" can help.
    @Published public private(set) var nameClash = false
    @Published public var selected: String?

    private let cwd: String
    private let call: PanelHostContext.Call
    /// Refused renames by item key: its field still shows the name, so "Salvar" waits for that item's rename.
    private var refused: [String: String] = [:]
    /// Counts the changes, so an answer about an older text is dropped.
    private var revision = 0
    private var checking = false
    private var unchecked = false
    private var checkFailed = false

    public init(doc: HerdDoc? = nil, cwd: String, call: @escaping PanelHostContext.Call) {
        let start = doc ?? HerdDoc(name: tr("Novo rebanho", "New herd"), terminals: [HerdDocTerminal(key: "terminal-1", preset: .claude)])
        self.doc = start; self.text = start.yaml(); self.cwd = cwd; self.call = call
        selected = start.terminals.first?.key
    }

    /// The file has YAML comments, which the next change in the form drops (`doc.yaml()` writes none).
    public var losesComments: Bool { Self.hasComment(text) }

    // MARK: form

    /// Any other field of the form. Nothing changes (and the file is left as typed) when `change` leaves the doc as it is.
    public func edit(_ change: (inout HerdDoc) -> Void) {
        guard !formLocked, !saving else { return }
        var new = doc
        change(&new)
        guard new != doc else { return }
        doc = new
        text = new.yaml()
        revision += 1
        checkFailed = false
        nameClash = false
        warnings = []
        dropRefusedOfGoneItems()
        error = refused.values.first
    }

    /// A new terminal, leashed to the selected Shepherd, else to the only one.
    public func addTerminal() {
        let shepherds = doc.terminals.filter(\.isShepherd).map(\.key)
        let shepherd = shepherds.first { $0 == selected } ?? (shepherds.count == 1 ? shepherds[0] : nil)
        let key = free("terminal", from: 1)
        edit {
            $0.terminals.append(HerdDocTerminal(key: key, preset: .claude))
            if let shepherd { $0.leashes.append([shepherd, key]) }
        }
        if doc.terminals.contains(where: { $0.key == key }) { selected = key }
    }

    public func addPanel(_ pluginId: String) {
        let slug = String(HerdFormat.slug(pluginId).prefix(20))
        let base = slug.isEmpty ? "painel" : slug
        let key = keys.contains(base) ? free(base, from: 2) : base
        edit { $0.panels.append(HerdPanel(key: key, pluginId: pluginId)) }
    }

    public func remove(_ key: String) {
        edit {
            $0.terminals.removeAll { $0.key == key }
            $0.panels.removeAll { $0.key == key }
            $0.leashes.removeAll { $0.contains(key) }
        }
        if let selected, !keys.contains(selected) { self.selected = doc.terminals.first?.key }
    }

    /// The leashes follow. A name in use, or one the daemon would refuse, is refused here: the doc never holds two of a name.
    public func rename(_ key: String, to name: String) {
        guard !formLocked, !saving, keys.contains(key) else { return }
        guard name == key || (Self.isKey(name) && !keys.contains(name)) else {
            let shown = HerdFormat.printable(name)
            let message = keys.contains(name) ? tr("o nome '\(shown)' já está em uso", "the name '\(shown)' is in use")
                : tr("nome inválido '\(shown)': use a-z, 0-9 e -, até 24", "invalid name '\(shown)': use a-z, 0-9 and -, up to 24")
            refused[key] = message
            error = message
            return
        }
        if refused.removeValue(forKey: key) != nil { error = refused.values.first }
        guard name != key else { return }
        let wasSelected = selected == key
        edit {
            for i in $0.terminals.indices where $0.terminals[i].key == key { $0.terminals[i].key = name }
            for i in $0.panels.indices where $0.panels[i].key == key { $0.panels[i].key = name }
            $0.leashes = $0.leashes.map { $0.map { $0 == key ? name : $0 } }
        }
        if wasSelected { selected = name }
    }

    public func setShepherd(_ key: String, _ on: Bool) {
        edit { for i in $0.terminals.indices where $0.terminals[i].key == key { $0.terminals[i].isShepherd = on } }
    }

    /// A leash is an unordered pair, with at least one terminal.
    public func toggleLeash(_ a: String, _ b: String) {
        let terminals = Set(doc.terminals.map(\.key))
        guard a != b, keys.contains(a), keys.contains(b), terminals.contains(a) || terminals.contains(b) else { return }
        edit {
            let n = $0.leashes.count
            $0.leashes.removeAll { Set($0) == [a, b] }
            if $0.leashes.count == n { $0.leashes.append([a, b]) }
        }
    }

    private var keys: Set<String> { Set(doc.terminals.map(\.key) + doc.panels.map(\.key)) }

    private func dropRefusedOfGoneItems() {
        let keys = keys
        refused = refused.filter { keys.contains($0.key) }
    }

    private func free(_ base: String, from: Int) -> String {
        let used = keys
        var i = from
        while used.contains("\(base)-\(i)") { i += 1 }
        return "\(base)-\(i)"
    }

    /// The keys `HerdFormat.validate` accepts.
    private static func isKey(_ s: String) -> Bool {
        (1...24).contains(s.utf8.count) && s.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    // MARK: file

    /// Reads the file through the daemon. While a call is in flight the newer text waits, and only the newest goes next.
    /// The same text goes again only after a failed check.
    public func textChanged(_ new: String) async {
        guard !saving, new != text || checkFailed else { return }
        text = new
        revision += 1
        checkFailed = false
        nameClash = false
        unchecked = true
        formLocked = true
        guard !checking else { return }
        checking = true
        defer { checking = false }
        while unchecked {
            unchecked = false
            await check(text, revision)
        }
    }

    private func check(_ sent: String, _ at: Int) async {
        let answer: Result<JSONValue, ProtocolError>
        do throws(ProtocolError) { answer = .success(try await call("herd.check", ["text": .string(sent), "cwd": .string(cwd)])) }
        catch { answer = .failure(error) }
        guard at == revision else { return }
        do {
            guard case .object(let o) = try answer.get(), let read = o["doc"] else {
                throw ProtocolError(code: .internal, message: tr("resposta inválida", "invalid answer"))
            }
            doc = try JSONDecoder().decode(HerdDoc.self, from: JSONEncoder().encode(read))
            if case .array(let w)? = o["warnings"] { warnings = w.compactMap { if case .string(let s) = $0 { s } else { nil } } }
            else { warnings = [] }
            // the form shows the file's names now
            refused = [:]
            error = nil
            formLocked = false
            if let selected, keys.contains(selected) { return }
            selected = doc.terminals.first?.key
        } catch {
            checkFailed = true
            warnings = []
            self.error = (error as? ProtocolError)?.message ?? tr("resposta inválida", "invalid answer")
        }
    }

    /// `herd.import` of the file (`replace`: over a saved one of the same id). The daemon checks it again.
    public func save(replace: Bool) async -> Bool {
        guard !saving, !formLocked, refused.isEmpty else { return false }
        saving = true
        nameClash = false
        defer { saving = false }
        var args: [String: JSONValue] = ["text": .string(text)]
        if replace { args["replace"] = .bool(true) }
        do {
            _ = try await call("herd.import", args)
            error = nil
            return true
        } catch {
            self.error = error.message
            nameClash = Self.isNameClash(error)
            return false
        }
    }

    /// What `herd.import` answers for a saved id (HerdCommands.swift), in either language: the daemon's may not be the app's.
    private static func isNameClash(_ e: ProtocolError) -> Bool {
        e.code == .invalidArgs && (e.message.hasPrefix("já existe um rebanho ")
            || e.message.hasPrefix("a herd named ") && e.message.hasSuffix(" already exists"))
    }

    // MARK: comments

    /// Whether a YAML (or JSON) text has a comment: a `#` at the start of a line or after a blank, outside quoted scalars
    /// and `|`/`>` blocks. Yams is the daemon's alone, and it drops comments anyway.
    private static func hasComment(_ text: String) -> Bool {
        var quote: Character?
        var blockIndent: Int?
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let indent = line.prefix { $0 == " " }.count
            if let b = blockIndent {
                if indent > b || indent == line.count { continue }
                blockIndent = nil
            }
            var previous: Character?          // the last character that is not a blank
            var blank = true                  // the line start, or the character before is a blank
            var escaped = false
            for c in line {
                if let q = quote {
                    if escaped { escaped = false }
                    else if q == "\"", c == "\\" { escaped = true }
                    else if c == q { quote = nil; previous = c }   // `''` closes and opens again
                    blank = false
                    continue
                }
                if c == " " || c == "\t" { blank = true; continue }
                if c == "#", blank { return true }
                if c == "\"" || c == "'", previous.map({ ":-[{,?'".contains($0) }) ?? true { quote = c }
                else if c == "|" || c == ">", blank, previous == ":" || previous == "-" {
                    // the block's lines are indented past its key (past the dash when it has none)
                    var column = indent, rest = line.dropFirst(indent)
                    while rest.hasPrefix("- "), let first = rest.dropFirst(2).first, first != "|", first != ">" {
                        rest = rest.dropFirst(2); column += 2
                    }
                    blockIndent = column
                }
                previous = c
                blank = false
            }
        }
        return false
    }
}
