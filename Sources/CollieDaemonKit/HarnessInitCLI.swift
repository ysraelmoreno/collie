import Foundation
import CollieCore
import CollieProtocol

/// i1: `collie harness init [--preset <nome>] [--print]`, the owner's CLI alone. It never reaches the daemon or MCP (no
/// agent command changes the harness: the agent is who obeys it) and refuses inside a Collie terminal before reading
/// anything. Injectable like `RatchetCLI`.
public enum HarnessInitCLI {
    public typealias Failure = BaselineWriter.Failure

    public static func run(args: [String: JSONValue], cwd: String, env: [String: String],
                           read: (URL) throws(Failure) -> Data? = { root throws(Failure) in try readFile(root) },
                           write: (Data, URL) throws(Failure) -> Void = { d, root throws(Failure) in try writeFile(d, root: root) },
                           out: (String) -> Void, err: (String) -> Void) -> Int32 {
        if env["COLLIE_TERMINAL_ID"] != nil || env["COLLIE_TOKEN"] != nil {
            err(tr("harness init é do dono: rode fora de um terminal do Collie", "harness init is the owner's: run it outside a Collie terminal"))
            return 1
        }
        let preset: String
        if case .string(let p)? = args["preset"] { preset = p } else { preset = "minimo" }
        let printOnly = args["print"] == .bool(true)
        guard let root = projectRoot(cwd) else {
            err(tr("nenhum collie-work.json nem .git nesta pasta ou acima; rode na raiz do projeto",
                   "no collie-work.json or .git in this folder or above; run it at the project's root")); return 1
        }
        let current: Data?
        do { current = try read(root) } catch { err(error.message); return 1 }
        let data: Data
        switch HarnessPreset.apply(preset: preset, to: current) {
        case .failure(let r): err(r.message); return 1
        case .success(let d): data = d
        }
        if printOnly { out(String(decoding: data, as: UTF8.self)); return 0 }
        do { try write(data, root) } catch { err(error.message); return 1 }
        var lines = [tr("harness '\(preset)' gravada em \(root.appendingPathComponent(ProjectWorkConfig.fileName).path).",
                        "harness '\(preset)' written to \(root.appendingPathComponent(ProjectWorkConfig.fileName).path)."),
                     tr("Ela vale depois do commit: commite collie-work.json e rode `harness adopt` no app para fixar a linha de base (a hb1 ignora um HEAD mais frouxo).",
                        "It applies after the commit: commit collie-work.json and run `harness adopt` in the app to pin the baseline (hb1 ignores a looser HEAD).")]
        if preset == "semgrep", !FileManager.default.fileExists(atPath: root.appendingPathComponent(".semgrep.yml").path) {
            lines.append(tr("aviso: não há .semgrep.yml na raiz; o commit vai falhar até as regras existirem",
                            "warning: there is no .semgrep.yml at the root; commits will fail until the rules exist"))
        }
        out(lines.joined(separator: "\n"))
        return 0
    }

    /// `cwd` (resolved) or its nearest ancestor holding `collie-work.json` or `.git`; nil: none.
    static func projectRoot(_ cwd: String) -> URL? {
        var u = URL(fileURLWithPath: SignedAppCheck.realPath(URL(fileURLWithPath: cwd))), st = stat()
        while true {
            for name in [ProjectWorkConfig.fileName, ".git"] where lstat(u.appendingPathComponent(name).path, &st) == 0 { return u }
            let up = u.deletingLastPathComponent()
            if up.path == u.path { return nil }
            u = up
        }
    }

    /// `WorkConfigFile`'s rules: regular, never through a link, at most 16 KB; nil: absent.
    public static func readFile(_ root: URL) throws(Failure) -> Data? {
        switch WorkConfigFile.read(root: root) {
        case .absent: return nil
        case .loaded(let d): return d
        case .refused(let why): throw Failure(message: why)
        }
    }

    /// Temporary file in the root folder (`O_EXCL|O_NOFOLLOW`), the old file's mode or 0644, `fsync`, `renameat`; a link or a
    /// non-regular file as destination is refused (as `BaselineWriter`, whose confinement forbids `collie-work.json`).
    public static func writeFile(_ data: Data, root: URL) throws(Failure) {
        let name = ProjectWorkConfig.fileName
        let dir = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else { throw Failure(message: tr("não consegui abrir \(root.path)", "could not open \(root.path)")) }
        defer { close(dir) }
        func regularOrAbsent() throws(Failure) -> mode_t? {
            var st = stat()
            guard fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
            guard st.st_mode & S_IFMT == S_IFREG else { throw Failure(message: tr("\(name) não é um arquivo regular (link simbólico?)", "\(name) is not a regular file (symlink?)")) }
            return st.st_mode & 0o777
        }
        let mode = try regularOrAbsent() ?? 0o644
        let tmp = ".\(name).\(UUID().uuidString).tmp"
        let fd = openat(dir, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure(message: tr("não consegui gravar o temporário de \(name)", "could not write the temporary file for \(name)")) }
        let bytes = [UInt8](data)
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBytes { Foundation.write(fd, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR { continue }; break }
            off += n
        }
        let synced = off == bytes.count && fchmod(fd, mode) == 0 && fsync(fd) == 0
        close(fd)
        guard synced else { unlinkat(dir, tmp, 0); throw Failure(message: tr("não consegui gravar o temporário de \(name)", "could not write the temporary file for \(name)")) }
        do { _ = try regularOrAbsent() } catch { unlinkat(dir, tmp, 0); throw error }   // a link put there meanwhile is refused
        guard renameat(dir, tmp, dir, name) == 0 else {
            unlinkat(dir, tmp, 0); throw Failure(message: tr("rename de \(name) falhou", "\(name) rename failed"))
        }
        fsync(dir)
    }
}
