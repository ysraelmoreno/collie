import Foundation

/// Repositories the Ask planner may name: for each root, the root itself, its direct git children and its git
/// siblings. No recursion, no hidden folders, no disk scan beyond those two levels.
public enum AskRepos {
    /// Full paths, in root order (root, children, siblings), without repeats, capped at `limit`.
    /// A root that does not exist is skipped (its siblings too).
    public static func candidates(roots: [String], limit: Int = 60) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        func add(_ path: String) {
            guard out.count < limit, isRepo(path), seen.insert(path).inserted else { return }
            out.append(path)
        }
        for raw in roots {
            let root = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { continue }
            add(root)
            children(of: root).forEach(add)
            children(of: (root as NSString).deletingLastPathComponent).forEach(add)
        }
        return out
    }

    /// Absolute and `~/` paths written in a request: they are roots too, so "the repos under /x/y/" finds them.
    // ponytail: a path with spaces is not picked up; read quoted segments if that bites.
    public static func paths(in request: String) -> [String] {
        request.split { $0.isWhitespace || "\"'`“”‘’()".contains($0) }.compactMap { word in
            var w = word
            while let last = w.last, ".,;:!?".contains(last) { w.removeLast() }
            return (w.hasPrefix("/") || w.hasPrefix("~/")) && w.count > 1 ? String(w) : nil
        }
    }

    private static func isRepo(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git"))  // dir or worktree file
    }

    private static func children(of dir: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map { (dir as NSString).appendingPathComponent($0) }
    }
}
