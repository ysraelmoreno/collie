import Foundation
import CollieCore
import CollieProtocol

/// `HerdDoc` + the project folder to the `Herd` that is applied: `{file}` read (from inside the project only) and the
/// parts of each field joined.
enum HerdResolver {
    static func resolve(_ doc: HerdDoc, id: String, root: URL, home: URL = URL(fileURLWithPath: NSHomeDirectory()),
                        scrub: (String) -> String) throws(ProtocolError) -> Herd {
        // before reading anything: the count bounds how much is read (`validate` below checks the rest)
        guard doc.terminals.count <= HerdFormat.maxTerminals else {
            throw bad(tr("terminais demais (máximo \(HerdFormat.maxTerminals))", "too many terminals (max \(HerdFormat.maxTerminals))"))
        }
        if doc.usesFiles, holds(root, home) {
            throw bad(tr("com {file}, a pasta do projeto não pode ser a sua pasta pessoal nem contê-la",
                         "with {file}, the project folder cannot be your home folder or contain it"))
        }
        func joined(_ parts: [HerdText]) throws(ProtocolError) -> String? {
            var out: String?
            for part in parts {
                let text = switch part {
                case .inline(let s): s
                case .file(let path): scrub(try read(path, root: root))
                }
                out = out.map { $0 + "\n\n" + text } ?? text
                guard (out?.utf8.count ?? 0) <= RulesComposer.limit else {
                    throw bad(tr("regras ou contexto passam de \(RulesComposer.limit / 1024) KiB", "rules or context over \(RulesComposer.limit / 1024) KiB"))
                }
            }
            return out
        }
        var terminals: [HerdTerminal] = []
        for t in doc.terminals {
            terminals.append(HerdTerminal(key: t.key, preset: t.preset, command: t.command, role: t.prompt, isShepherd: t.isShepherd,
                                          frame: t.frame, rules: try joined(t.rules), context: try joined(t.context)))
        }
        let herd = Herd(id: id, name: doc.name, summary: doc.summary, wantsPaddock: doc.wantsPaddock, terminals: terminals,
                        panels: doc.panels, leashes: doc.leashes, folder: doc.folder, context: try joined(doc.context))
        try HerdFormat.validate(herd)
        return herd
    }

    private static func bad(_ m: String) -> ProtocolError {
        ProtocolError(code: .invalidArgs, message: HerdFormat.printable(tr("rebanho: \(m)", "herd: \(m)")))
    }

    /// `root` is `home` or an ancestor of it. By inode, so another spelling of the same folder (case, firmlink) counts.
    static func holds(_ root: URL, _ home: URL) -> Bool {
        var u = URL(fileURLWithPath: SignedAppCheck.realPath(home))
        while true {
            if SignedAppCheck.sameDirectory(u, root) { return true }
            if u.path == "/" { return false }
            u = u.deletingLastPathComponent()
        }
    }

    /// A `.md`/`.txt` file of the project of at most `RulesComposer.limit` bytes of UTF-8.
    private static func read(_ path: String, root: URL) throws(ProtocolError) -> String {
        try read(path, root: root, extensions: ["md", "txt"], limit: RulesComposer.limit, label: "{file}")
    }

    /// A regular file with one link, of UTF-8 text and at most `limit` bytes, whose real path is inside `root`.
    static func read(_ path: String, root: URL, extensions: [String], limit: Int, label: String) throws(ProtocolError) -> String {
        func refuse(_ pt: String, _ en: String) -> ProtocolError {
            bad(tr("\(label) '\(path.prefix(200))': \(pt)", "\(label) '\(path.prefix(200))': \(en)"))
        }
        guard !path.isEmpty, !path.utf8.contains(0) else { throw refuse("caminho inválido", "invalid path") }
        // judged on the real path: a `notes.md` linking to `.env` or outside is what it points to
        func allowed(_ real: String) throws(ProtocolError) {
            guard ProjectRoot.contains(real, root: root) else { throw refuse("fora do projeto", "outside the project") }
            guard extensions.contains(URL(fileURLWithPath: real).pathExtension.lowercased()) else {
                let list = extensions.map { ".\($0)" }.joined(separator: ", ")
                throw refuse("só \(list)", "\(list) only")
            }
        }
        let real = SignedAppCheck.realPath(path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path))
        try allowed(real)
        // O_NONBLOCK: a FIFO must not hang the daemon
        // O_CLOEXEC: the daemon spawns agents, none may inherit the file
        let fd = open(real, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw refuse("não dá para ler", "cannot be read") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { throw refuse("não é um arquivo", "not a file") }
        // a hard link names a file from anywhere (outside the project too) by a path inside it
        guard st.st_nlink == 1 else { throw refuse("tem mais de um link (hard link)", "has more than one link (hard link)") }
        // where the open file really is: a folder swapped for a link after the check above does not get through
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { throw refuse("não dá para ler", "cannot be read") }
        try allowed(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        let data: Data
        do { data = try handle.read(upToCount: limit + 1) ?? Data() } catch { throw refuse("não dá para ler", "cannot be read") }
        guard data.count <= limit else { throw refuse("passa de \(limit / 1024) KiB", "over \(limit / 1024) KiB") }
        guard !data.contains(0), var text = String(validating: data, as: UTF8.self) else { throw refuse("não é texto UTF-8", "not UTF-8 text") }
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
    }
}
