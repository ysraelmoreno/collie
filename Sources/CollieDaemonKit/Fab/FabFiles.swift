import Foundation
import CollieCore
import CollieProtocol

typealias RepoFab = (id: String, doc: FabDoc, text: String, issues: [FabIssue])

enum FabFiles {
    private static let exts = ["yaml", "yml", "json"]
    private static let folder = ".collie/factories"

    private static func bad(_ m: String, _ code: ErrorCode = .invalidArgs) -> ProtocolError { ProtocolError(code: code, message: m) }

    static func list(root: URL, home: URL) async -> (flows: [RepoFab], warnings: [String]) {
        let found = try? await UnixSocketClient.offPool { () -> (flows: [RepoFab], warnings: [String]) in
            var read: [(base: String, doc: FabDoc, text: String)] = [], warnings: [String] = []
            let dir = root.appendingPathComponent(folder)
            guard !HerdResolver.holds(root, home), ProjectRoot.contains(dir.path, root: root) else { return ([], []) }
            func rank(_ name: String) -> Int { exts.firstIndex(of: (name as NSString).pathExtension.lowercased()) ?? 0 }
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { exts.contains(($0 as NSString).pathExtension.lowercased()) }
                .sorted { (rank($0), $0) < (rank($1), $1) }
            if names.count > FabFormat.maxFiles {
                warnings.append(tr("\(folder): só os primeiros \(FabFormat.maxFiles) arquivos", "\(folder): only the first \(FabFormat.maxFiles) files"))
            }
            for name in names.prefix(FabFormat.maxFiles) {
                let base = HerdFormat.slug((name as NSString).deletingPathExtension, max: 64)
                do {
                    let text = try HerdResolver.read(dir.appendingPathComponent(name).path, root: root, extensions: exts,
                                                     limit: FabFormat.maxBytes, label: tr("fluxo do repo", "repo flow"))
                    let doc = try FabYAML.parse(text)
                    read.append((base, doc, text))
                } catch {
                    warnings.append(HerdFormat.printable("\(name): \((error as? ProtocolError)?.message ?? "\(error)")"))
                }
            }
            let named = Set(read.map(\.base))
            var used: Set<String> = [], flows: [RepoFab] = []
            for (base, doc, text) in read {
                var id = base, n = 1
                while used.contains(id) || (n > 1 && named.contains(id)) {
                    n += 1
                    id = "\(base.prefix(64 - "-\(n)".count))-\(n)"
                }
                used.insert(id)
                flows.append((id, doc, text, FabValidator.validate(doc)))
            }
            return (flows, warnings)
        }
        return found ?? ([], [])
    }

    private static func checked(_ id: String, root: URL) throws(ProtocolError) -> URL {
        guard FabFormat.isName(id) else { throw bad(tr("fluxo: id inválido", "flow: invalid id")) }
        let dir = root.appendingPathComponent(folder)
        guard ProjectRoot.contains(dir.path, root: root) else { throw bad(tr("fluxo: pasta fora do projeto", "flow: folder outside the project")) }
        return dir
    }

    static func write(id: String, text: String, root: URL, replace: Bool) async throws(ProtocolError) {
        let dir = try checked(id, root: root)
        guard text.utf8.count <= FabFormat.maxBytes else {
            throw bad(tr("fluxo: arquivo grande demais (máximo \(FabFormat.maxBytes / 1024) KiB)", "flow: file too large (max \(FabFormat.maxBytes / 1024) KiB)"))
        }
        let doc = try FabYAML.parse(text)
        if let first = FabValidator.validate(doc).first(where: { $0.level == .error }) {
            throw bad(HerdFormat.printable(tr("fluxo com erro: \(first.message)", "flow with an error: \(first.message)")))
        }
        let ext = text.drop(while: \.isWhitespace).hasPrefix("{") ? "json" : "yaml"
        try await UnixSocketClient.offPool {
            let fm = FileManager.default
            let taken = exts.filter { fm.fileExists(atPath: dir.appendingPathComponent("\(id).\($0)").path) }
            guard replace || taken.isEmpty else { throw bad(tr("já existe o fluxo \(id)", "a flow named \(id) already exists"), .conflict) }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard ProjectRoot.contains(dir.path, root: root) else { throw bad(tr("fluxo: pasta fora do projeto", "flow: folder outside the project")) }
            for old in taken { try moveAside(dir, id: id, ext: old) }
            let file = dir.appendingPathComponent("\(id).\(ext)")
            try Data(text.utf8).write(to: file, options: .atomic)
            guard Darwin.chmod(file.path, 0o644) == 0 else { throw bad(tr("fluxo: não foi possível gravar", "flow: could not write"), .internal) }
        }
    }

    static func remove(id: String, root: URL) async throws(ProtocolError) {
        let dir = try checked(id, root: root)
        try await UnixSocketClient.offPool {
            var moved = false
            for ext in exts where try moveAside(dir, id: id, ext: ext) { moved = true }
            guard moved else { throw bad(tr("fluxo \(id) não existe", "flow \(id) does not exist"), .notFound) }
        }
    }

    @discardableResult private static func moveAside(_ dir: URL, id: String, ext: String) throws -> Bool {
        let fm = FileManager.default, from = dir.appendingPathComponent("\(id).\(ext)")
        var st = stat()
        guard lstat(from.path, &st) == 0 else { return false }
        let stamp = "\(Int64(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8).lowercased())"
        let to = dir.appendingPathComponent(".removed/\(id)-\(stamp).\(ext)")
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard Darwin.rename(from.path, to.path) == 0 else {
            throw bad(tr("fluxo: não foi possível mover \(from.path)", "flow: could not move \(from.path)"), .internal)
        }
        return true
    }
}
