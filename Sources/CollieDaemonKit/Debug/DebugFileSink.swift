#if COLLIE_INTERNAL
import Foundation
import Synchronization
import CollieCore
import CollieProtocol

/// Debug Mode's record file (`debug.record start`, issue #27): while it runs, every span, every sampler tick and the
/// counters at each tick are appended as JSON lines. Off unless asked; redacted as each line is written
/// (`DebugRedact`); private (0600 in a 0700 folder); split into segments of a quarter of the cap; stopped by itself at
/// the cap or after its TTL. Lines are buffered and written at each `tick` (1 Hz) or when 64 KB are waiting.
final class DebugFileSink: Sendable {
    struct Status: Sendable {
        var files: [String]
        var bytes: Int
        var maxBytes: Int
        var ttlLeftNs: UInt64
        var stopped: String?
    }

    private struct State {
        var fd: Int32 = -1
        var buffer = Data()
        var bytes = 0, segmentBytes = 0
        var files: [String] = []
        var stopped: String?
        let encoder = JSONEncoder()
    }

    private struct Line<T: Encodable>: Encodable { let t: String; let v: T }

    let maxBytes: Int
    let deadline: UInt64
    private let stem: URL
    private let segmentCap: Int
    private let now: @Sendable () -> UInt64
    private let user: [String]
    private let state = Mutex(State())

    /// `out`: an absolute path the admin gave (it must not exist). `name`: a terminal's file name, in `dir` only
    /// (`validName`). Neither: `record-<time>.jsonl` in `dir`.
    /// `prefix`: `record` for `debug.record start`, `export` for `debug.export` (the same lines, written at once).
    init(dir: URL, out: String?, name: String? = nil, maxBytes: Int, ttl: UInt64, now: @escaping @Sendable () -> UInt64,
         user: [String] = DebugRedact.currentUser, header: [String: String] = [:], prefix: String = "record") throws(ProtocolError) {
        let first: URL
        if let out {
            guard out.hasPrefix("/") else { throw ProtocolError(code: .invalidArgs, message: "'out' must be an absolute path") }
            first = URL(fileURLWithPath: out)
        } else {
            if let name, !Self.validName(name) {
                throw ProtocolError(code: .invalidArgs, message: "'out' from a terminal is a file name in the daemon's debug folder: letters, digits, . _ - (no path, no leading dot), at most 80")
            }
            try Self.privateDir(dir)
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss-SSS"; f.locale = Locale(identifier: "en_US_POSIX")
            first = dir.appendingPathComponent(name ?? "\(prefix)-\(f.string(from: Date())).jsonl")
        }
        self.stem = first.deletingPathExtension()
        self.maxBytes = maxBytes
        self.segmentCap = max(maxBytes / 4, 1_024)
        self.now = now
        self.deadline = now() &+ ttl
        self.user = user
        let fd = Self.open(first.path)
        guard fd >= 0 else { throw ProtocolError(code: .invalidArgs, message: "debug: cannot create \(first.path): \(String(cString: strerror(errno)))") }
        state.withLock { $0.fd = fd; $0.files = [first.path] }
        append("header", header)
    }

    /// A terminal's `out`: one file name, never a path (no `/`, no leading dot, so no `..`), short, plain characters.
    static func validName(_ s: String) -> Bool {
        let ok = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return (1...80).contains(s.count) && s.first != "." && s.allSatisfy(ok.contains)
    }

    /// `dir` made (0700) and checked: a real folder, not a link to one elsewhere.
    static func privateDir(_ dir: URL) throws(ProtocolError) {
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { throw ProtocolError(code: .internal, message: "debug: cannot make \(dir.path): \(error.localizedDescription)") }
        var st = stat()
        guard lstat(dir.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else {
            throw ProtocolError(code: .internal, message: "debug: \(dir.path) is not a folder")
        }
        chmod(dir.path, 0o700)   // an older folder keeps its mode otherwise
    }

    /// O_EXCL: never over a file that exists, never through a link.
    private static func open(_ path: String) -> Int32 { Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600) }

    func write(span: DebugSpan) { append("span", DebugRedact.span(span, user: user)) }

    func write(sample: DebugSample) { append("sample", DebugRedact.sample(sample, user: user)) }

    func write(counters: [String: Int], gauges: [String: Int]) {
        append("counters", ["counters": DebugRedact.counts(counters, user: user), "gauges": DebugRedact.counts(gauges, user: user)])
    }

    /// The 1 Hz beat: writes what is buffered and stops at the TTL. false once stopped.
    func tick() -> Bool {
        state.withLock { s in
            if s.stopped == nil, now() >= deadline { Self.finish(&s, "ttl", segmentCap: segmentCap, stem: stem) }
            else if s.stopped == nil { Self.flush(&s, segmentCap: segmentCap, stem: stem) }
            return s.stopped == nil
        }
    }

    func stop(_ reason: String = "stopped") {
        state.withLock { s in if s.stopped == nil { Self.finish(&s, reason, segmentCap: segmentCap, stem: stem) } }
    }

    func status() -> Status {
        state.withLock { s in
            Status(files: s.files, bytes: s.bytes + s.buffer.count, maxBytes: maxBytes,
                   ttlLeftNs: s.stopped == nil ? deadline &- min(now(), deadline) : 0, stopped: s.stopped)
        }
    }

    private func append<T: Encodable>(_ kind: String, _ value: T) {
        state.withLock { s in
            guard s.stopped == nil, var line = try? s.encoder.encode(Line(t: kind, v: value)) else { return }
            line.append(0x0A)
            guard s.bytes + s.buffer.count + line.count + 64 <= maxBytes else { Self.finish(&s, "cap", segmentCap: segmentCap, stem: stem); return }
            s.buffer.append(line)
            if s.buffer.count >= 64 * 1024 || s.segmentBytes + s.buffer.count >= segmentCap { Self.flush(&s, segmentCap: segmentCap, stem: stem) }
        }
    }

    /// Writes the buffer; a full segment closes and the next (`<stem>.<n>.jsonl`) opens.
    private static func flush(_ s: inout State, segmentCap: Int, stem: URL) {
        guard !s.buffer.isEmpty, s.fd >= 0 else { return }
        let ok = s.buffer.withUnsafeBytes { raw -> Bool in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(s.fd, raw.baseAddress! + off, raw.count - off)
                if n < 0 { if errno == EINTR { continue }; return false }
                off += n
            }
            return true
        }
        s.bytes += s.buffer.count; s.segmentBytes += s.buffer.count; s.buffer.removeAll(keepingCapacity: true)
        guard ok else { close(s.fd); s.fd = -1; s.stopped = "write failed"; return }
        if s.segmentBytes >= segmentCap {
            close(s.fd)
            let next = stem.path + ".\(s.files.count).jsonl"
            s.fd = open(next); s.segmentBytes = 0
            if s.fd >= 0 { s.files.append(next) } else { s.stopped = "write failed" }
        }
    }

    private static func finish(_ s: inout State, _ reason: String, segmentCap: Int, stem: URL) {
        flush(&s, segmentCap: .max, stem: stem)
        if s.fd >= 0, var end = try? s.encoder.encode(Line(t: "stop", v: reason)) {
            end.append(0x0A); s.buffer = end; flush(&s, segmentCap: .max, stem: stem)
            close(s.fd); s.fd = -1
        }
        s.stopped = reason
    }
}
#endif
