import CoreGraphics
import Foundation
import CollieCore
import CollieProtocol

/// One `herd.list` entry.
public struct HerdListItem: Decodable, Identifiable, Equatable, Sendable {
    public let id: String, name: String, summary: String, wantsPaddock: Bool, builtIn: Bool, terminals: Int, panels: Int
}

/// Everything a herd creates, shown before anything is applied or imported. `imported`: from a file (untrusted).
public struct HerdPreview: Equatable, Sendable {
    public let herd: Herd
    public let imported: Bool
    /// New on every fetch: the sheet confirms only once this very preview has been drawn.
    public let token = UUID()
    public var id: String { herd.id }
    /// What `herd.apply` checks (`expect`): the daemon refuses a herd changed since this preview.
    public var digest: String { HerdFormat.digest(herd) }
    /// `preset: custom` terminals' commands, verbatim, by key.
    public var commands: [(key: String, command: String)] { herd.terminals.compactMap { t in t.command.map { (t.key, $0) } } }
    /// Initial prompts, verbatim, by key.
    public var prompts: [(key: String, role: String)] { herd.terminals.compactMap { t in t.role.map { (t.key, $0) } } }
    /// Each terminal's Rules.md (goes into its system prompt), verbatim, by key.
    public var rules: [(key: String, text: String)] { herd.terminals.compactMap { t in t.rules.map { (t.key, $0) } } }
    /// Initial context (goes into the system prompt), verbatim: the herd's for every terminal, then each terminal's by key.
    public var contexts: [(key: String, text: String)] {
        (herd.context.map { [(tr("todos os terminais", "every terminal"), $0)] } ?? []) + herd.terminals.compactMap { t in t.context.map { (t.key, $0) } }
    }
    public static func == (a: Self, b: Self) -> Bool { a.herd == b.herd && a.imported == b.imported && a.token == b.token }
}

/// List, preview, apply, save, import and export of herds for the app (admin `call`).
@MainActor public final class HerdsModel: ObservableObject {
    @Published public private(set) var items: [HerdListItem] = []
    @Published public private(set) var preview: HerdPreview?
    @Published public private(set) var error: String?
    @Published public private(set) var busy = false

    private let call: PanelHostContext.Call
    /// A node's current name (the daemon's `herd.save` takes names).
    private let nodeName: @MainActor (UUID) -> String?
    /// The canvas point of the app's application in flight; `herd.applied` (by the app) consumes it.
    private var anchor: CGPoint?
    /// The checked file waiting for "Importar".
    private var pendingImport: String?
    /// Counts `select`, so an answer about an earlier herd or folder is dropped.
    private var selection = 0

    public init(call: @escaping PanelHostContext.Call, nodeName: @escaping @MainActor (UUID) -> String?) {
        self.call = call; self.nodeName = nodeName
    }

    private func send(_ command: String, _ args: [String: JSONValue] = [:]) async -> JSONValue? {
        do { return try await call(command, args) } catch { self.error = error.message; return nil }
    }

    public func refresh() async {
        guard let v = await send("herd.list") else { return }
        do { items = try JSONDecoder().decode([HerdListItem].self, from: JSONEncoder().encode(v)) }
        catch { self.error = tr("lista inválida", "invalid list") }
    }

    /// `cwd`: the folder a saved herd's `{file}` are read from, the same one `apply` sends.
    public func select(_ id: String, cwd: String? = nil) async {
        error = nil
        var args: [String: JSONValue] = ["id": .string(id)]
        if let cwd { args["cwd"] = .string(cwd) }
        selection += 1
        let asked = selection
        let answer = await send("herd.get", args)
        guard asked == selection else { return }
        guard let v = answer else { preview = nil; return }
        do { preview = HerdPreview(herd: try JSONDecoder().decode(Herd.self, from: JSONEncoder().encode(v)), imported: false) }
        catch { preview = nil; self.error = tr("rebanho inválido", "invalid herd") }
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
        do { _ = try await call("herd.apply", args); return nil }
        catch { self.anchor = nil; self.error = error.message; return error.message }
    }

    /// The click point of the app's last application (once).
    public func takeAnchor() -> CGPoint? { defer { anchor = nil }; return anchor }

    /// `herd.save` of these nodes; frames are sent relative to their top-left corner, roles without blanks.
    /// The daemon's warnings, or nil when it failed (`error`).
    public func save(name: String, summary: String = "", terminals: [UUID], panels: [UUID], frames: [UUID: CGRect],
                     roles: [UUID: String], wantsPaddock: Bool) async -> [String]? {
        busy = true; error = nil
        defer { busy = false }
        let picked = terminals + panels
        let rects = picked.compactMap { frames[$0] }
        let x0 = rects.map(\.minX).min() ?? 0, y0 = rects.map(\.minY).min() ?? 0
        var f: [String: JSONValue] = [:], r: [String: JSONValue] = [:]
        for id in picked {
            guard let n = nodeName(id) else { continue }
            if let rc = frames[id] {
                f[n] = .object(["x": .number(rc.minX - x0), "y": .number(rc.minY - y0), "w": .number(rc.width), "h": .number(rc.height)])
            }
            if let role = roles[id]?.trimmingCharacters(in: .whitespacesAndNewlines), !role.isEmpty { r[n] = .string(role) }
        }
        var args: [String: JSONValue] = [
            "name": .string(name), "terminals": .array(terminals.compactMap { nodeName($0).map { .string($0) } }),
            "panels": .array(panels.compactMap { nodeName($0).map { .string($0) } }), "frames": .object(f), "roles": .object(r),
            "summary": .string(summary),
        ]
        if wantsPaddock { args["wantsPaddock"] = .bool(true) }
        do {
            let v = try await call("herd.save", args)
            await refresh()
            guard case .object(let o) = v, case .array(let w)? = o["warnings"] else { return [] }
            return w.compactMap { if case .string(let s) = $0 { s } else { nil } }
        } catch { self.error = error.message; return nil }
    }

    /// Reads and checks a `.collieherd` locally (size first, nothing sent): its preview, marked imported, or nil (`error`).
    /// Nothing is saved until `confirmImport`.
    public func importFile(_ url: URL) async -> HerdPreview? {
        error = nil; pendingImport = nil
        let read = await Task.detached { () -> Result<Data, ProtocolError> in
            func fail(_ m: String) -> Result<Data, ProtocolError> { .failure(ProtocolError(code: .invalidArgs, message: m)) }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return fail(tr("tamanho do arquivo desconhecido", "unknown file size")) }
            guard size <= HerdFormat.maxBytes else { return fail(tr("arquivo grande demais (máximo 256 KiB)", "file too large (max 256 KiB)")) }
            // at most maxBytes + 1 even if it grew since the check: decode refuses the extra byte
            guard let h = try? FileHandle(forReadingFrom: url) else { return fail(tr("não foi possível ler o arquivo", "could not read the file")) }
            defer { try? h.close() }
            guard let d = try? h.read(upToCount: HerdFormat.maxBytes + 1) else { return fail(tr("não foi possível ler o arquivo", "could not read the file")) }
            return .success(d)
        }.value
        do throws(ProtocolError) {
            let data = try read.get()
            let p = try HerdFormat.decode(data)
            pendingImport = String(decoding: data, as: UTF8.self)
            preview = HerdPreview(herd: p, imported: true)
            return preview
        } catch { self.error = error.message; return nil }
    }

    /// `herd.import` of the file checked by `importFile` (`replace`: over a saved one of the same id); then it is selected.
    public func confirmImport(replace: Bool = false) async {
        guard let text = pendingImport else { return }
        busy = true; error = nil
        defer { busy = false }
        var args: [String: JSONValue] = ["text": .string(text)]
        if replace { args["replace"] = .bool(true) }
        guard case .object(let o)? = await send("herd.import", args), case .string(let id)? = o["id"] else { return }
        pendingImport = nil
        await refresh()
        await select(id)
    }

    /// Drops the imported preview without saving.
    public func cancelImport() { pendingImport = nil; if preview?.imported == true { preview = nil } }

    /// `herd.export` written to `url` (off main), as JSON for a `.json` name, else YAML.
    public func export(id: String, to url: URL) async {
        let format = url.pathExtension.lowercased() == "json" ? "json" : "yaml"
        guard case .object(let o)? = await send("herd.export", ["id": .string(id), "format": .string(format)]), case .string(let text)? = o["text"] else { return }
        let err = await Task.detached { () -> String? in
            do { try Data(text.utf8).write(to: url, options: .atomic); return nil } catch { return tr("não foi possível gravar: \(error.localizedDescription)", "could not write: \(error.localizedDescription)") }
        }.value
        if let err { error = err }
    }

    /// `herd.remove`: set aside in herds/.removed.
    public func remove(id: String) async {
        guard await send("herd.remove", ["id": .string(id)]) != nil else { return }
        if preview?.id == id { preview = nil }
        await refresh()
    }
}
