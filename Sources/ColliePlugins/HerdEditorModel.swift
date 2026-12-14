import Foundation
import CollieCore
import CollieProtocol

/// The herd editor's state: a form and the file, over one `HerdDoc`. A change in the form rewrites the file; a change in
/// the file is read by the daemon (`herd.check`), one call at a time.
@MainActor public final class HerdEditorModel: ObservableObject {
    @Published public private(set) var doc: HerdDoc
    @Published public private(set) var text: String
    @Published public private(set) var error: String?
    /// The daemon's notes on the last file it read.
    @Published public private(set) var warnings: [String] = []
    /// The file has text the daemon has not read, or refused: `doc` is the last good one, the form and "Salvar" wait.
    @Published public private(set) var formLocked = false
    @Published public var selected: String?

    private let cwd: String
    private let call: PanelHostContext.Call
    /// A rename was refused: "Salvar" waits for a name that is free.
    private var nameTaken = false
    /// Counts the changes, so an answer about an older text is dropped.
    private var revision = 0
    private var checking = false
    private var unchecked = false

    public init(doc: HerdDoc? = nil, cwd: String, call: @escaping PanelHostContext.Call) {
        let start = doc ?? HerdDoc(name: tr("Novo rebanho", "New herd"), terminals: [HerdDocTerminal(key: "terminal-1", preset: .claude)])
        self.doc = start; self.text = start.yaml(); self.cwd = cwd; self.call = call
        selected = start.terminals.first?.key
    }

    // MARK: form

    /// Any other field of the form. Nothing changes (and the file is left as typed) when `change` leaves the doc as it is.
    public func edit(_ change: (inout HerdDoc) -> Void) {
        guard !formLocked else { return }
        var new = doc
        change(&new)
        guard new != doc else { return }
        doc = new
        text = new.yaml()
        revision += 1
        nameTaken = false
        error = nil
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

    /// The leashes follow. A name in use (or none) is refused, so the doc never holds two of a name.
    public func rename(_ key: String, to name: String) {
        guard !formLocked, keys.contains(key) else { return }
        guard name != key else {
            nameTaken = false
            error = nil
            return
        }
        guard !name.isEmpty, !keys.contains(name) else {
            nameTaken = true
            error = name.isEmpty ? tr("dê um nome", "give it a name")
                : tr("o nome '\(HerdFormat.printable(name))' já está em uso", "the name '\(HerdFormat.printable(name))' is in use")
            return
        }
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

    private func free(_ base: String, from: Int) -> String {
        let used = keys
        var i = from
        while used.contains("\(base)-\(i)") { i += 1 }
        return "\(base)-\(i)"
    }

    // MARK: file

    /// Reads the file through the daemon. While a call is in flight the newer text waits, and only the newest goes next.
    public func textChanged(_ new: String) async {
        guard new != text else { return }
        text = new
        revision += 1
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
        nameTaken = false
        do {
            guard case .object(let o) = try answer.get(), let read = o["doc"] else {
                throw ProtocolError(code: .internal, message: tr("resposta inválida", "invalid answer"))
            }
            doc = try JSONDecoder().decode(HerdDoc.self, from: JSONEncoder().encode(read))
            if case .array(let w)? = o["warnings"] { warnings = w.compactMap { if case .string(let s) = $0 { s } else { nil } } }
            else { warnings = [] }
            error = nil
            formLocked = false
            if let selected, keys.contains(selected) { return }
            selected = doc.terminals.first?.key
        } catch {
            self.error = (error as? ProtocolError)?.message ?? tr("resposta inválida", "invalid answer")
        }
    }

    /// `herd.import` of the file (`replace`: over a saved one of the same id). The daemon checks it again.
    public func save(replace: Bool) async -> Bool {
        guard !formLocked, !nameTaken else { return false }
        var args: [String: JSONValue] = ["text": .string(text)]
        if replace { args["replace"] = .bool(true) }
        do {
            _ = try await call("herd.import", args)
            error = nil
            return true
        } catch {
            self.error = error.message
            return false
        }
    }
}
