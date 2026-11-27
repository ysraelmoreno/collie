import Foundation

/// i2: the results of the factory's verification scenarios (`factory.verification.scenarios`, `FactoryProfile.Scenario`):
/// `.collie/factory/verification-results.json`, one `Run` per scenario (the latest). A scenario is a project command that
/// exercises an area at runtime and exits 0 when the behavior holds. `collie factory verify` runs them (the daemon, sandboxed)
/// and the CLI writes this file (`FactoryResultsWriter`); `factory doctor` only reads it. Pure and strict like `BaitResults`:
/// an unknown field is an error with its path. `command` is kept literally, so a scenario changed after its run is `stale`.
public enum FactoryVerification {
    public static let resultsPath = ".collie/factory/verification-results.json"
    public static let maxRuns = FactoryProfile.maxScenarios, maxSeconds = 86400
    /// The exit code recorded for a scenario that ran past its timeout (as `timeout(1)`).
    public static let timeoutExit = 124

    public struct Run: Codable, Sendable, Equatable {
        public var area: String, command: String, passed: Bool, exitCode: Int, date: String, seconds: Int
        public init(area: String, command: String, passed: Bool, exitCode: Int, date: String, seconds: Int) {
            self.area = area; self.command = command; self.passed = passed; self.exitCode = exitCode; self.date = date; self.seconds = seconds
        }
    }

    public struct Results: Codable, Sendable, Equatable {
        public var version = 1
        public var runs: [Run]
        public init(runs: [Run] = []) { self.runs = runs }

        /// Sorted keys, pretty, a final newline: the same runs always give the same bytes.
        public func render() -> String {
            let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            return String(decoding: (try? e.encode(self)) ?? Data(), as: UTF8.self) + "\n"
        }
    }

    /// One line with the path; values come from the file: whoever shows them cleans them.
    public struct ParseError: Error, Sendable, Equatable {
        public var message: String
        public init(message: String) { self.message = message }
    }

    public enum State: String, Sendable, Equatable { case passed, failed, stale, never }

    public static func parse(_ data: Data) -> Result<Results, ParseError> {
        typealias F = FactoryBait
        do {
            let root = try F.object(try F.json(data, "verification-results.json"), "", known: ["version", "runs"])
            try F.version(root)
            var out = Results()
            for (i, item) in try F.list(try F.required(root, "runs", ""), "runs", limit: maxRuns).enumerated() {
                let p = "runs[\(i)]"
                let o = try F.object(item, p, known: ["area", "command", "passed", "exitCode", "date", "seconds"])
                guard let ok = try F.required(o, "passed", p) as? NSNumber, F.isBool(ok)
                else { throw F.BaitError.wrongType(path: "\(p).passed", expected: tr("booleano", "a boolean")) }
                let raw = try F.required(o, "command", p), command: String
                do { command = try ProjectWorkConfig.command(raw, key: "\(p).command") } catch { throw ParseError(message: error.message) }
                out.runs.append(Run(area: try F.name(try F.required(o, "area", p), "\(p).area"), command: command, passed: ok.boolValue,
                                    exitCode: try int(try F.required(o, "exitCode", p), "\(p).exitCode", 0...255),
                                    date: try F.text(try F.required(o, "date", p), "\(p).date"),
                                    seconds: try int(try F.required(o, "seconds", p), "\(p).seconds", 0...maxSeconds)))
            }
            return .success(out)
        } catch let e as ParseError { return .failure(e) }
        catch let e as F.BaitError { return .failure(ParseError(message: e.message)) }
        catch { return .failure(ParseError(message: "\(error)")) }
    }

    private static func int(_ v: Any, _ path: String, _ range: ClosedRange<Int>) throws -> Int {
        guard let n = v as? NSNumber, !FactoryBait.isBool(n), let i = Int(exactly: n.doubleValue)
        else { throw FactoryBait.BaitError.wrongType(path: path, expected: tr("número inteiro", "an integer")) }
        guard range.contains(i) else { throw ParseError(message: tr("'\(path)' é \(i); precisa ser inteiro de \(range.lowerBound) a \(range.upperBound)",
                                                                  "'\(path)' is \(i); must be an integer from \(range.lowerBound) to \(range.upperBound)")) }
        return i
    }

    /// `new` replaces the runs of the same area and command and keeps the others (in order, the new ones last). More than
    /// `maxRuns`: refused (nothing is dropped silently; delete the old file to start over).
    public static func merged(_ new: [Run], into old: Results) -> Result<Results, ParseError> {
        var runs = old.runs.filter { r in !new.contains { $0.area == r.area && $0.command == r.command } }
        runs += new
        guard runs.count <= maxRuns else {
            return .failure(ParseError(message: tr("\(resultsPath) ficaria com \(runs.count) execuções; o limite é \(maxRuns) (apague o arquivo e rode de novo)",
                                                   "\(resultsPath) would have \(runs.count) runs; the limit is \(maxRuns) (delete the file and run again)")))
        }
        return .success(Results(runs: runs))
    }

    /// The scenario's latest result: its run (same area and command) passed or failed; only runs of the same area with
    /// another command: `stale` (the scenario changed after it ran); no run of the area: `never`.
    public static func state(of s: FactoryProfile.Scenario, in r: Results?) -> State {
        let runs = r?.runs ?? []
        if let run = runs.last(where: { $0.area == s.area && $0.command == s.command }) { return run.passed ? .passed : .failed }
        return runs.contains { $0.area == s.area } ? .stale : .never
    }
}

/// i2: the CLI's writer of the factory's results files (F6a: in the agent's process, under its own sandbox). Only two fixed
/// paths, `FactoryVerification.resultsPath` and `FactoryBait.resultsPath`; `.collie` and `.collie/factory` are opened from
/// the root by fd without following a link (created when absent); the file is replaced like `BaselineWriter` does.
public enum FactoryResultsWriter {
    public typealias Failure = BaselineWriter.Failure
    public static let allowed = [FactoryVerification.resultsPath, FactoryBait.resultsPath]

    public static func write(_ text: String, root: String, rel: String) throws(Failure) {
        guard root.hasPrefix("/"), allowed.contains(rel) else { throw Failure(message: tr("caminho de resultados inválido: \(rel)", "invalid results path: \(rel)")) }
        let bytes = Array(text.utf8)
        guard bytes.count <= BaselineWriter.maxBytes else { throw Failure(message: tr("\(rel) novo passa de \(BaselineWriter.maxBytes) bytes", "the new \(rel) is over \(BaselineWriter.maxBytes) bytes")) }
        var fd: Int32
        do { fd = try ConfinedDir.openRoot(root) } catch { throw Failure(message: error.message) }
        let parts = rel.split(separator: "/").map(String.init)
        for c in parts.dropLast() {
            var next = openat(fd, c, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0, errno == ENOENT, mkdirat(fd, c, 0o755) == 0 || errno == EEXIST {
                next = openat(fd, c, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            close(fd)
            guard next >= 0 else { throw Failure(message: tr("a pasta de '\(rel)' não é uma pasta comum (link simbólico?)", "the folder of '\(rel)' is not a regular folder (symlink?)")) }
            fd = next
        }
        defer { close(fd) }
        try BaselineWriter.replace(bytes, in: fd, name: parts.last ?? "", rel: rel)
    }
}
