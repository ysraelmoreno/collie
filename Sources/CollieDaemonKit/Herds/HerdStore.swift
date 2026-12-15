import Foundation
import CollieCore
import CollieProtocol

/// The saved herds (0600, atomic) plus the factory ones (read-only, in memory): `<dir>/<id>.yaml`, the text as authored,
/// or `<dir>/<id>.collieherd` (format 1), one of the two per id. Files are read and written off the cooperative pool;
/// one that does not read is left out of the list.
/// Set aside: moved to `<dir>/.removed/<id>-<epochMs>-<random>.<ext>`, never deleted.
/// ponytail: the folder is read on each call (a few small files); cache it if the library grows.
actor HerdStore {
    let dir: URL
    private static let authored = "yaml", legacy = "collieherd"
    private static let exts = [authored, legacy]

    /// A saved herd as it is on disk: complete, or the authored document with its `{file}` still to read.
    enum Saved: Sendable { case herd(Herd), doc(HerdDoc, text: String) }
    /// One of `.collie/herds`: its document and the text it was read from.
    typealias RepoHerd = (id: String, doc: HerdDoc, text: String)

    init(dir: URL) { self.dir = dir }

    private static func bad(_ m: String, _ code: ErrorCode = .invalidArgs) -> ProtocolError { ProtocolError(code: code, message: m) }
    private static func safe(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 }
    }

    private static func read(_ file: URL) -> Saved? {
        let id = file.deletingPathExtension().lastPathComponent
        guard safe(id), let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= HerdFormat.maxBytes,
              let data = try? Data(contentsOf: file) else { return nil }
        if file.pathExtension == legacy {
            guard let p = try? HerdFormat.decode(data), p.id == id else { return nil }
            return .herd(p)
        }
        guard let text = String(validating: data, as: UTF8.self), let doc = try? HerdYAML.parse(text) else { return nil }
        return .doc(doc, text: text)
    }

    /// The herd without its `{file}` parts: what a list shows and what an import checks. Never delivered.
    static func outline(_ d: HerdDoc, id: String) -> Herd {
        func inline(_ parts: [HerdText]) -> String? {
            let texts = parts.compactMap { if case .inline(let s) = $0 { s } else { nil } }
            return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
        }
        return Herd(id: id, name: d.name, summary: d.summary, wantsPaddock: d.wantsPaddock,
                    terminals: d.terminals.map { t in
                        HerdTerminal(key: t.key, preset: t.preset, command: t.command, role: t.prompt, isShepherd: t.isShepherd,
                                     frame: t.frame, rules: inline(t.rules), context: inline(t.context))
                    }, panels: d.panels, leashes: d.leashes, folder: d.folder, context: inline(d.context))
    }

    static let repoMaxFiles = 50

    /// The herds a project carries in `<root>/.collie/herds`, id from the file name: untrusted files of an untrusted
    /// project, read with the guards of `{file}`. One that does not pass is left out, with a warning.
    static func repo(root: URL, home: URL) async -> (herds: [RepoHerd], warnings: [String]) {
        let found = try? await UnixSocketClient.offPool { () -> (herds: [RepoHerd], warnings: [String]) in
            var read: [(base: String, doc: HerdDoc, text: String)] = [], warnings: [String] = []
            let dir = root.appendingPathComponent(".collie/herds")
            // a root that holds the home folder is no project; a folder linked outside is not listed at all
            guard !HerdResolver.holds(root, home), ProjectRoot.contains(dir.path, root: root) else { return ([], []) }
            let exts = ["yaml", "yml", "json"]
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { exts.contains(($0 as NSString).pathExtension.lowercased()) }
                // the .yaml first: of the files that share an id, it is the one that keeps it
                .sorted { (exts.firstIndex(of: ($0 as NSString).pathExtension.lowercased()) ?? 0, $0) < (exts.firstIndex(of: ($1 as NSString).pathExtension.lowercased()) ?? 0, $1) }
            if names.count > repoMaxFiles {
                warnings.append(tr(".collie/herds: só os primeiros \(repoMaxFiles) arquivos", ".collie/herds: only the first \(repoMaxFiles) files"))
            }
            for name in names.prefix(repoMaxFiles) {
                let base = HerdFormat.slug((name as NSString).deletingPathExtension, max: 64)
                do {
                    let text = try HerdResolver.read(dir.appendingPathComponent(name).path, root: root, extensions: exts,
                                                     limit: HerdFormat.maxBytes, label: tr("rebanho do repo", "repo herd"))
                    let doc = try HerdYAML.parse(text)
                    try HerdFormat.validate(outline(doc, id: base))
                    read.append((base, doc, text))
                } catch {
                    warnings.append(HerdFormat.printable("\(name): \((error as? ProtocolError)?.message ?? "\(error)")"))
                }
            }
            // none is hidden: a repeated id gets -2, -3, never one another file is named after
            let named = Set(read.map(\.base))
            var used: Set<String> = [], herds: [RepoHerd] = []
            for (base, doc, text) in read {
                var id = base, n = 1
                while used.contains(id) || (n > 1 && named.contains(id)) {
                    n += 1
                    id = "\(base.prefix(64 - "-\(n)".count))-\(n)"
                }
                used.insert(id)
                herds.append((id, doc, text))
            }
            return (herds, warnings)
        }
        return found ?? ([], [])
    }

    /// Factory + saved, by name (a saved one with `{file}` as its outline).
    func list() async -> [Herd] {
        let d = dir
        let saved = (try? await UnixSocketClient.offPool { () -> [Herd] in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []
            var found: [String: Herd] = [:]
            for ext in Self.exts {   // the authored one first
                for n in names where n.hasSuffix(".\(ext)") {
                    let id = String(n.dropLast(ext.count + 1))
                    guard found[id] == nil, let s = Self.read(d.appendingPathComponent(n)) else { continue }
                    switch s {
                    case .herd(let p): found[id] = p
                    case .doc(let doc, _):
                        let p = Self.outline(doc, id: id)
                        if (try? HerdFormat.validate(p)) != nil { found[id] = p }
                    }
                }
            }
            return Array(found.values)
        }) ?? []
        let factory = Set(Herd.factory.map(\.id))
        return (Herd.factory + saved.filter { !factory.contains($0.id) })
            .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    func saved(_ id: String) async -> Saved? {
        if let f = Herd.factory.first(where: { $0.id == id }) { return .herd(f) }
        guard Self.safe(id) else { return nil }
        let d = dir
        return try? await UnixSocketClient.offPool {
            Self.exts.lazy.compactMap { Self.read(d.appendingPathComponent("\(id).\($0)")) }.first
        }.flatMap { $0 }
    }

    /// The authoring document of a herd, `{file}` references kept.
    func doc(_ id: String) async -> HerdDoc? {
        switch await saved(id) {
        case .herd(let p): HerdDoc(p)
        case .doc(let d, _): d
        case nil: nil
        }
    }

    /// The herd, when nothing of it has to be read from a project: nil for one with `{file}`.
    func get(_ id: String) async -> Herd? {
        switch await saved(id) {
        case .herd(let p): p
        case .doc(let d, _): d.usesFiles ? nil : try? HerdResolver.resolve(d, id: id, root: URL(fileURLWithPath: "/"), scrub: { $0 })
        case nil: nil
        }
    }

    private static func isFactory(_ id: String) -> Bool { Herd.factory.contains { $0.id == id } }

    func put(_ p: Herd) async throws {
        try HerdFormat.validate(p)
        let data: Data
        do { data = try HerdFormat.encode(p) } catch { throw Self.bad(tr("rebanho: não foi possível codificar", "herd: could not encode"), .internal) }
        try await write(data, id: p.id, ext: Self.legacy)
    }

    /// `text` as authored, byte for byte. The caller has checked what it says.
    func put(id: String, text: String) async throws {
        guard Self.safe(id) else { throw Self.bad(tr("rebanho: id inválido", "herd: invalid id")) }
        guard text.utf8.count <= HerdFormat.maxBytes else {
            throw Self.bad(tr("rebanho: arquivo grande demais (máximo \(HerdFormat.maxBytes / 1024) KiB)", "herd: file too large (max \(HerdFormat.maxBytes / 1024) KiB)"))
        }
        try await write(Data(text.utf8), id: id, ext: Self.authored)
    }

    private func write(_ data: Data, id: String, ext: String) async throws {
        guard !Self.isFactory(id) else { throw Self.bad(tr("rebanho de fábrica não pode ser substituído", "a factory herd cannot be replaced")) }
        let d = dir
        try await UnixSocketClient.offPool {
            try Self.moveAside(d, id: id, ext: ext, keep: true)   // what is replaced is kept, before it is
            try DesignService.writePrivate(data, to: d.appendingPathComponent("\(id).\(ext)"))
            for other in Self.exts where other != ext { try Self.moveAside(d, id: id, ext: other) }
        }
    }

    /// False when there is no such file.
    @discardableResult private static func moveAside(_ dir: URL, id: String, ext: String, keep: Bool = false) throws -> Bool {
        let fm = FileManager.default, from = dir.appendingPathComponent("\(id).\(ext)")
        guard fm.fileExists(atPath: from.path) else { return false }
        let stamp = "\(Int64(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8).lowercased())"   // same ms: no overwrite
        let to = dir.appendingPathComponent(".removed/\(id)-\(stamp).\(ext)")
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if keep {   // a copy: the herd stays where it is until the new one replaces it
            try fm.copyItem(at: from, to: to)
            return true
        }
        guard rename(from.path, to.path) == 0 else { throw bad(tr("rebanho: não foi possível mover \(from.path)", "herd: could not move \(from.path)"), .internal) }
        return true
    }

    func setAside(_ id: String) async throws {
        guard !Self.isFactory(id) else { throw Self.bad(tr("rebanho de fábrica não pode ser removido", "a factory herd cannot be removed")) }
        guard Self.safe(id) else { throw Self.bad(tr("rebanho \(id) não existe", "herd \(id) does not exist"), .notFound) }
        let d = dir
        try await UnixSocketClient.offPool {
            var moved = false
            for ext in Self.exts where try Self.moveAside(d, id: id, ext: ext) { moved = true }
            guard moved else { throw Self.bad(tr("rebanho \(id) não existe", "herd \(id) does not exist"), .notFound) }
        }
    }
}
