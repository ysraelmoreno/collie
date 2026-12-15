import CoreGraphics
import Foundation
import CollieCore
import CollieProtocol

public struct HerdListItem: Decodable, Identifiable, Equatable, Sendable {
    public let herdID: String, source: String, name: String, summary: String, wantsPaddock: Bool, terminals: Int, panels: Int
    public var id: String { "\(source)/\(herdID)" }
    public var builtIn: Bool { source == "factory" }

    private enum Keys: String, CodingKey { case id, source, name, summary, wantsPaddock, builtIn, terminals, panels }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        herdID = try c.decode(String.self, forKey: .id)
        source = try c.decodeIfPresent(String.self, forKey: .source)
            ?? (c.decodeIfPresent(Bool.self, forKey: .builtIn) == true ? "factory" : "saved")
        name = try c.decode(String.self, forKey: .name)
        summary = try c.decode(String.self, forKey: .summary)
        wantsPaddock = try c.decode(Bool.self, forKey: .wantsPaddock)
        terminals = try c.decode(Int.self, forKey: .terminals)
        panels = try c.decode(Int.self, forKey: .panels)
    }
}

public struct HerdDraft: Sendable {
    public let doc: HerdDoc
    public let warnings: [String]
}

public struct HerdPreview: Equatable, Sendable {
    public let herd: Herd
    public let imported: Bool
    public var source = "saved"
    public var warnings: [String] = []
    public var doc: HerdDoc?
    public func files(rulesOf key: String) -> [String] { Self.paths(doc?.terminals.first { $0.key == key }?.rules ?? []) }
    public func files(contextOf key: String?) -> [String] {
        guard let key else { return Self.paths(doc?.context ?? []) }
        return Self.paths(doc?.terminals.first { $0.key == key }?.context ?? [])
    }
    private static func paths(_ pieces: [HerdText]) -> [String] { pieces.compactMap { if case .file(let p) = $0 { p } else { nil } } }
    /// New on every fetch: the sheet confirms only once this very preview has been drawn.
    public let token = UUID()
    public var id: String { herd.id }
    public var itemID: String { "\(source)/\(herd.id)" }
    /// What `herd.apply` checks (`expect`): the daemon refuses a herd changed since this preview.
    public var digest: String { HerdFormat.digest(herd) }
    /// `preset: custom` terminals' commands, verbatim, by key.
    public var commands: [(key: String, command: String)] { herd.terminals.compactMap { t in t.command.map { (t.key, $0) } } }
    /// Initial prompts, verbatim, by key.
    public var prompts: [(key: String, role: String)] { herd.terminals.compactMap { t in t.role.map { (t.key, $0) } } }
    public var rules: [(key: String, text: String)] { herd.terminals.compactMap { t in t.rules.map { (t.key, $0) } } }
    public var contexts: [(key: String, text: String)] {
        (herd.context.map { [(tr("todos os terminais", "every terminal"), $0)] } ?? []) + herd.terminals.compactMap { t in t.context.map { (t.key, $0) } }
    }
    public static func == (a: Self, b: Self) -> Bool { a.herd == b.herd && a.imported == b.imported && a.token == b.token }
}

@MainActor public final class HerdsModel: ObservableObject {
    @Published public private(set) var items: [HerdListItem] = []
    @Published public private(set) var listWarnings: [String] = []
    @Published public private(set) var preview: HerdPreview?
    @Published public private(set) var error: String?
    @Published public private(set) var busy = false

    private let call: PanelHostContext.Call
    /// A node's current name (the daemon's `herd.save` takes names).
    private let nodeName: @MainActor (UUID) -> String?
    /// The canvas point of the app's application in flight; `herd.applied` (by the app) consumes it.
    private var anchor: CGPoint?
    private var pending: (text: String, cwd: String)?
    private var listed: String?
    private var selection = 0

    public init(call: @escaping PanelHostContext.Call, nodeName: @escaping @MainActor (UUID) -> String?) {
        self.call = call; self.nodeName = nodeName
    }

    private func send(_ command: String, _ args: [String: JSONValue] = [:]) async -> JSONValue? {
        do { return try await call(command, args) } catch { self.error = error.message; return nil }
    }

    private func decode<T: Decodable>(_: T.Type, _ v: JSONValue) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(v))
    }

    public func refresh(cwd: String? = nil) async {
        if let cwd { listed = cwd }
        let folder = listed
        var args: [String: JSONValue] = ["warnings": .bool(true)]
        if let folder { args["cwd"] = .string(folder) }
        guard let v = await send("herd.list", args), folder == listed else { return }
        struct Listed: Decodable { let items: [HerdListItem]; let warnings: [String] }
        do {
            let l = if case .array = v { Listed(items: try decode([HerdListItem].self, v), warnings: []) } else { try decode(Listed.self, v) }
            items = l.items; listWarnings = l.warnings
        } catch { self.error = tr("lista inválida", "invalid list") }
    }

    public func opening(_ id: String?) -> HerdListItem? {
        let own = groups.filter { $0.source != "repo" }.flatMap(\.items)
        return own.first { $0.herdID == id } ?? own.first
    }

    public var groups: [(source: String, items: [HerdListItem])] {
        ["repo", "saved", "factory"].compactMap { source in
            let of = items.filter { $0.source == source }
            return of.isEmpty ? nil : (source, of)
        }
    }

    public func select(_ id: String, source: String = "saved", cwd: String? = nil) async {
        error = nil
        var args: [String: JSONValue] = ["id": .string(id)]
        if let cwd { args["cwd"] = .string(cwd) }
        if source == "repo" { args["source"] = .string(source) }
        selection += 1
        let asked = selection
        let answer = await send("herd.get", args)
        guard asked == selection else { return }
        guard let v = answer else { preview = nil; return }
        do {
            struct Extra: Decodable { let doc: HerdDoc?; let warnings: [String]? }
            var p = HerdPreview(herd: try decode(Herd.self, v), imported: false)
            let extra = try decode(Extra.self, v)
            p.source = source; p.doc = extra.doc; p.warnings = extra.warnings ?? []
            preview = p
        } catch { preview = nil; self.error = tr("rebanho inválido", "invalid herd") }
    }

    /// `herd.apply` on `onPaddock` (the paddock on screen; nil: the pasture); nil on success, else the error (the sheet stays
    /// open and shows it).
    public func apply(id: String, name: String, paddock: Bool?, cwd: String, onPaddock: String?, at anchor: CGPoint) async -> String? {
        // always apply exactly what was previewed: without a matching preview there is nothing to `expect`
        guard let pv = preview, pv.id == id else { let m = tr("prévia do rebanho não carregada; abra o rebanho de novo", "herd preview not loaded; open the herd again"); error = m; return m }
        busy = true; error = nil
        defer { busy = false }
        self.anchor = anchor
        var args: [String: JSONValue] = ["id": .string(id), "name": .string(name), "cwd": .string(cwd), "expect": .string(pv.digest)]
        if let paddock { args["paddock"] = .bool(paddock) }
        if let onPaddock { args["onPaddock"] = .string(onPaddock) }
        if pv.source == "repo" { args["source"] = .string(pv.source) }
        do { _ = try await call("herd.apply", args); return nil }
        catch { self.anchor = nil; self.error = error.message; return error.message }
    }

    /// The click point of the app's last application (once).
    public func takeAnchor() -> CGPoint? { defer { anchor = nil }; return anchor }

    public func draft(name: String, terminals: [UUID], panels: [UUID], frames: [UUID: CGRect]) async -> HerdDraft? {
        busy = true; error = nil
        defer { busy = false }
        let rects = (terminals + panels).compactMap { frames[$0] }
        let x0 = rects.map(\.minX).min() ?? 0, y0 = rects.map(\.minY).min() ?? 0
        var f: [String: JSONValue] = [:]
        for id in terminals + panels {
            guard let n = nodeName(id), let rc = frames[id] else { continue }
            f[n] = .object(["x": .number(rc.minX - x0), "y": .number(rc.minY - y0), "w": .number(rc.width), "h": .number(rc.height)])
        }
        let answer = await send("herd.save", [
            "name": .string(name), "terminals": .array(terminals.compactMap { nodeName($0).map { .string($0) } }),
            "panels": .array(panels.compactMap { nodeName($0).map { .string($0) } }), "frames": .object(f), "draft": .bool(true),
        ])
        return answer.flatMap { draft(of: $0) }
    }

    public func draft(from item: HerdListItem, cwd: String) async -> HerdDraft? {
        busy = true; error = nil
        defer { busy = false }
        guard case .object(let o)? = await send("herd.export", ["id": .string(item.herdID), "format": .string("yaml")]),
              case .string(let text)? = o["text"],
              let v = await send("herd.check", ["text": .string(text), "cwd": .string(cwd)]), let read = draft(of: v) else { return nil }
        guard item.builtIn else { return read }
        var doc = read.doc
        doc.name = tr("\(doc.name) (cópia)", "\(doc.name) (copy)")
        return HerdDraft(doc: doc, warnings: read.warnings)
    }

    private func draft(of answer: JSONValue) -> HerdDraft? {
        struct Answer: Decodable { let doc: HerdDoc; let warnings: [String] }
        do {
            let a = try decode(Answer.self, answer)
            return HerdDraft(doc: a.doc, warnings: a.warnings)
        } catch { self.error = tr("rebanho inválido", "invalid herd"); return nil }
    }

    public func editor(_ draft: HerdDraft?, cwd: String) -> HerdEditorModel {
        HerdEditorModel(doc: draft?.doc, warnings: draft?.warnings ?? [], cwd: cwd, call: call)
    }

    public func importFile(_ url: URL, cwd: String) async -> HerdPreview? {
        error = nil; pending = nil
        let read = await Task.detached { () -> Result<String, ProtocolError> in
            func fail(_ m: String) -> Result<String, ProtocolError> { .failure(ProtocolError(code: .invalidArgs, message: m)) }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return fail(tr("tamanho do arquivo desconhecido", "unknown file size")) }
            guard size <= HerdFormat.maxBytes else { return fail(Self.tooBig) }
            guard let h = try? FileHandle(forReadingFrom: url) else { return fail(tr("não foi possível ler o arquivo", "could not read the file")) }
            defer { try? h.close() }
            guard let d = try? h.read(upToCount: HerdFormat.maxBytes + 1) else { return fail(tr("não foi possível ler o arquivo", "could not read the file")) }
            guard d.count <= HerdFormat.maxBytes else { return fail(Self.tooBig) }
            guard let text = String(data: d, encoding: .utf8) else { return fail(tr("o arquivo não é texto UTF-8", "the file is not UTF-8 text")) }
            return .success(text)
        }.value
        switch read {
        case .success(let text): return await paste(text, cwd: cwd)
        case .failure(let e): error = e.message; return nil
        }
    }

    nonisolated private static var tooBig: String { tr("arquivo grande demais (máximo 256 KiB)", "file too large (max 256 KiB)") }

    /// Nothing is saved until `confirmImport`.
    public func paste(_ text: String, cwd: String) async -> HerdPreview? {
        error = nil; pending = nil
        guard text.utf8.count <= HerdFormat.maxBytes else { error = Self.tooBig; return nil }
        selection += 1
        let asked = selection
        let answer = await send("herd.check", ["text": .string(text), "cwd": .string(cwd)])
        guard asked == selection, let v = answer else { return nil }
        struct Checked: Decodable { let doc: HerdDoc; let herd: Herd; let warnings: [String] }
        do {
            let c = try decode(Checked.self, v)
            var p = HerdPreview(herd: c.herd, imported: true)
            p.warnings = c.warnings
            p.doc = c.doc
            pending = (text, cwd)
            preview = p
            return p
        } catch { self.error = tr("rebanho inválido", "invalid herd"); return nil }
    }

    public func confirmImport(replace: Bool = false) async {
        guard let pending else { return }
        busy = true; error = nil
        defer { busy = false }
        var args: [String: JSONValue] = ["text": .string(pending.text)]
        if replace { args["replace"] = .bool(true) }
        guard case .object(let o)? = await send("herd.import", args), case .string(let id)? = o["id"] else { return }
        self.pending = nil
        await refresh()
        await select(id, cwd: pending.cwd)
    }

    /// Drops the imported preview without saving.
    public func cancelImport() { pending = nil; if preview?.imported == true { preview = nil } }

    public func export(id: String, to url: URL) async {
        let format = url.pathExtension.lowercased() == "json" ? "json" : "yaml"
        guard case .object(let o)? = await send("herd.export", ["id": .string(id), "format": .string(format)]), case .string(let text)? = o["text"] else { return }
        let err = await Task.detached { () -> String? in
            do { try Data(text.utf8).write(to: url, options: .atomic); return nil } catch { return tr("não foi possível gravar: \(error.localizedDescription)", "could not write: \(error.localizedDescription)") }
        }.value
        if let err { error = err }
    }

    public func remove(id: String) async {
        guard await send("herd.remove", ["id": .string(id)]) != nil else { return }
        if preview?.itemID == "saved/\(id)" { preview = nil }
        await refresh()
    }
}
