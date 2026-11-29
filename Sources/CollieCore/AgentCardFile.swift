import Foundation
import CollieProtocol

/// cd2-1: the CLI side of `collie ui show|update|close|list`. The words become `card.*` (the wire's `ui.*` is the app's
/// admin stream), and `--spec`/`--data` name the agent's own file, read **here** with the agent's permissions: a regular
/// file (no symlink followed, no FIFO, never blocking), at most the limit + 1 byte (the daemon then says
/// `card.too_large`). The daemon never gets a path.
public enum AgentCardFile {
    static let cardWords: Set<String> = ["show", "update", "close", "list", "event"]   // cd2-2: + event

    /// `["ui", "show", …]` → `["card", "show", …]`, only for show/update/close/list/event; anything else as it is.
    public static func cliArgv(_ argv: [String]) -> [String] {
        guard argv.count >= 2, argv[0] == "ui", cardWords.contains(argv[1]) else { return argv }
        return ["card"] + argv.dropFirst()
    }

    /// The flag holding a file for `command` and its byte limit (nil: none).
    public static func fileFlag(_ command: String) -> (key: String, max: Int)? {
        switch command {
        case "card.show": ("spec", AgentCardSpec.maxBytes)
        case "card.update": ("data", AgentCardSpec.maxUpdateBytes)
        default: nil
        }
    }

    /// `path` (relative to `cwd`), or `-` for `stdin`, read up to `max + 1` bytes.
    public static func read(_ path: String, max: Int, cwd: String, stdin: Int32 = STDIN_FILENO) throws(ProtocolError) -> Data {
        if path == "-" { return try readFD(stdin, max: max, name: "stdin") }
        let url = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: cwd.hasSuffix("/") ? cwd : cwd + "/"))
        let name = AgentCardText.clean(path, limit: 120, lines: 1)
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            let why = errno == ELOOP ? tr("é um link simbólico", "is a symbolic link") : String(cString: strerror(errno))
            throw bad(tr("\(name): \(why)", "\(name): \(why)"))
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw bad("\(name): \(String(cString: strerror(errno)))") }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw bad(tr("\(name) não é um arquivo comum", "\(name) is not a regular file")) }
        return try readFD(fd, max: max, name: name)
    }

    static func readFD(_ fd: Int32, max: Int, name: String) throws(ProtocolError) -> Data {
        var data = Data(), buf = [UInt8](repeating: 0, count: 16 << 10)
        while data.count <= max {
            let n = Darwin.read(fd, &buf, Swift.min(buf.count, max + 1 - data.count))
            if n < 0, errno == EINTR { continue }
            guard n >= 0 else { throw bad("\(name): \(String(cString: strerror(errno)))") }
            if n == 0 { break }
            data.append(buf, count: n)
        }
        return data
    }

    static func bad(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }
}
