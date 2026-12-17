import Foundation
import CryptoKit
import CollieCore
import CollieProtocol

struct FolderSource: FabSource {
    static let maxBytes = 256 * 1024
    static let subfolders = ["doing", "done", "failed"]
    static let notes = "notes"

    let folder: URL
    let maxBytes: Int

    init(folder: String, root: URL, maxBytes: Int = FolderSource.maxBytes) throws(ProtocolError) {
        let refusal = ProtocolError(code: .invalidArgs, message: tr("a pasta da fonte precisa ficar dentro do projeto", "the source folder must be inside the project"))
        guard !folder.isEmpty, !folder.contains("\u{0}"), !folder.split(separator: "/").contains("..") else { throw refusal }
        let url = folder.hasPrefix("/") ? URL(fileURLWithPath: folder) : root.appendingPathComponent(folder)
        guard ProjectRoot.contains(url.path, root: root) else { throw refusal }
        let real = URL(fileURLWithPath: SignedAppCheck.realPath(url))
        let base = URL(fileURLWithPath: SignedAppCheck.realPath(root))
        guard real.pathComponents.count > base.pathComponents.count else { throw refusal }
        self.folder = real
        self.maxBytes = maxBytes
    }

    func discover() async throws -> FabDiscovery {
        FabDiscovery(statuses: Self.subfolders, labels: [], fields: [], capabilities: ["claim", "report", "close"])
    }

    func list(query: String) async throws -> [FabItem] {
        var st = stat()
        guard lstat(folder.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            throw ProtocolError(code: .notFound, message: tr("a pasta da fonte não existe", "the source folder does not exist"))
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().compactMap { name in
            guard !name.hasPrefix("."), let ext = name.split(separator: ".").last.map({ $0.lowercased() }), ext == "md" || ext == "json",
                  let data = Self.readRegular(folder.appendingPathComponent(name).path, max: maxBytes),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return Self.item(name: name, text: text, json: ext == "json", data: data)
        }
    }

    func claim(_ item: FabItem) async throws { try move(item.id, to: "doing") }

    func report(_ item: FabItem, _ event: FabStatusEvent) async throws {
        switch event {
        case .started, .inProgress, .needsHuman: try move(item.id, to: "doing")
        case .failed: try move(item.id, to: "failed")
        case .done: try move(item.id, to: "done")
        }
    }

    func report(_ item: FabItem, _ event: FabStatusEvent, word: String?, note: String) async throws {
        let text = FabIntake.clean(note, max: FabLimits.note)
        guard !text.isEmpty else { return }
        try write(item.id, note: text)
    }

    func close(_ item: FabItem, _ result: FabCloseResult) async throws {
        switch result {
        case .done: try move(item.id, to: "done")
        case .failed: try move(item.id, to: "failed")
        case .deferred: try move(item.id, to: "doing")
        }
    }

    private static func item(name: String, text: String, json: Bool, data: Data) -> FabItem {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        var item = FabItem(id: name, title: stem(name), body: text, version: String(digest.prefix(16)))
        if json, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let title = object["title"] as? String, !title.isEmpty { item.title = title }
            if let body = object["body"] as? String { item.body = body }
            item.labels = (object["labels"] as? [Any] ?? []).compactMap { $0 as? String }
            for (k, v) in (object["fields"] as? [String: Any] ?? [:]) { if let s = v as? String { item.fields[k] = s } }
        } else if !json, let heading = text.split(separator: "\n", omittingEmptySubsequences: true).first, heading.hasPrefix("# ") {
            item.title = String(heading.dropFirst(2))
        }
        return item
    }

    private static func stem(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        return String(name[..<dot])
    }

    private static func readRegular(_ path: String, max: Int) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, Int(st.st_size) <= max else { return nil }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while out.count <= max {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            out.append(contentsOf: buffer[0..<n])
        }
        return out.count <= max ? out : nil
    }

    private func move(_ id: String, to target: String) throws(ProtocolError) {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\u{0}") else {
            throw ProtocolError(code: .invalidArgs, message: tr("nome de arquivo inválido", "invalid file name"))
        }
        let places = [folder] + Self.subfolders.map { folder.appendingPathComponent($0) }.filter { Self.isDirectory($0.path) }
        guard let from = places.map({ $0.appendingPathComponent(id) }).first(where: { Self.isRegular($0.path) }) else {
            throw ProtocolError(code: .notFound, message: tr("arquivo não encontrado na pasta da fonte", "file not found in the source folder"))
        }
        let dir = folder.appendingPathComponent(target)
        let to = dir.appendingPathComponent(id)
        if from.path == to.path { return }
        var st = stat()
        if lstat(dir.path, &st) != 0 {
            guard mkdir(dir.path, 0o755) == 0 else { throw ProtocolError(code: .internal, message: tr("não foi possível criar \(target)/", "could not create \(target)/")) }
        } else if (st.st_mode & S_IFMT) != S_IFDIR {
            throw ProtocolError(code: .invalidArgs, message: tr("\(target) não é uma pasta", "\(target) is not a folder"))
        }
        guard rename(from.path, to.path) == 0 else {
            throw ProtocolError(code: .internal, message: tr("não foi possível mover o arquivo", "could not move the file"))
        }
    }

    private func write(_ id: String, note: String) throws(ProtocolError) {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\u{0}") else {
            throw ProtocolError(code: .invalidArgs, message: tr("nome de arquivo inválido", "invalid file name"))
        }
        let dir = folder.appendingPathComponent(Self.notes)
        var st = stat()
        if lstat(dir.path, &st) != 0 {
            guard mkdir(dir.path, 0o755) == 0 else {
                throw ProtocolError(code: .internal, message: tr("não foi possível criar \(Self.notes)/", "could not create \(Self.notes)/"))
            }
        } else if (st.st_mode & S_IFMT) != S_IFDIR {
            throw ProtocolError(code: .invalidArgs, message: tr("\(Self.notes) não é uma pasta", "\(Self.notes) is not a folder"))
        }
        let failed = ProtocolError(code: .internal, message: tr("não foi possível gravar a nota", "could not write the note"))
        let fd = open(dir.appendingPathComponent(id + ".txt").path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { throw failed }
        defer { Darwin.close(fd) }
        let line = Data((note + "\n").utf8)
        let ok = line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) == $0.count }
        guard ok else { throw failed }
    }

    private static func isDirectory(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func isRegular(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }
}
