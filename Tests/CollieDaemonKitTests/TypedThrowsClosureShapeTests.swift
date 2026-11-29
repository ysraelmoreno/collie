import Foundation
import Testing

/// c8-2: no `.swift` file in Sources/ or Tests/ writes a typed-throws closure literal as the right operand of `??` or as a
/// ternary branch (Swift 6.3.3's SILGen crashed on `NetworkService.init` and on `FactoryBaitRunTests`' `Rig.run`).
/// The fix is a typed `let` before the call, then `x ?? local`. Skipped: this file and NetworkServiceInitShapeTests (c8-1),
/// whose strings and comments hold the bad shape.
@Suite struct TypedThrowsClosureShapeTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static let skipped: Set<String> = [URL(fileURLWithPath: #filePath).lastPathComponent, "NetworkServiceInitShapeTests.swift"]

    static let files: [URL] = ["Sources", "Tests"].flatMap { dir -> [URL] in
        let base = root.appendingPathComponent(dir)
        let all = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return all.filter { $0.pathExtension == "swift" && !skipped.contains($0.lastPathComponent) }
    }

    /// `?? {` then `throws(` before any brace: the closure literal's own header.
    static let coalescing = #"\?\?\s*\{[^{}]*?throws\("#
    /// `cond ? {` (a spaced `?`: not `??`, an optional type `T?` nor a chain `a?.`) then `throws(` before any brace.
    /// ponytail: the `: {` else branch is not matched: it reads exactly like a labeled argument (`call: { a throws(E) in`).
    static let ternary = #"[^?\s]\s+\?\s*\{[^{}]*?throws\("#

    static func hits(_ pattern: String, in source: String) -> [Int] {
        let re = try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        let ns = source as NSString
        return re.matches(in: source, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(to: $0.range.location).filter { $0 == "\n" }.count + 1
        }
    }

    static func repoHits(_ pattern: String) -> [String] {
        files.flatMap { f -> [String] in
            let s = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
            return hits(pattern, in: s).map { "\(f.path.replacingOccurrences(of: root.path + "/", with: "")):\($0)" }
        }
    }

    @Test func sweepsTheWholeRepo() {
        #expect(Self.files.count > 200, "only \(Self.files.count) files under \(Self.root.path)")
        #expect(Self.files.contains { $0.path.hasSuffix("Tests/CollieDaemonKitTests/FactoryBaitRunTests.swift") })
        #expect(Self.files.contains { $0.path.hasSuffix("Sources/CollieDaemonKit/Network/NetworkService.swift") })
    }

    @Test func noTypedThrowsClosureAfterNilCoalescing() {
        let found = Self.repoHits(Self.coalescing)
        #expect(found.isEmpty, "typed-throws closure literal right of ??: \(found)")
    }

    @Test func noTypedThrowsClosureInTernary() {
        let found = Self.repoHits(Self.ternary)
        #expect(found.isEmpty, "typed-throws closure literal in a ternary: \(found)")
    }

    @Test func catchesTheOldShapes() {
        let rigRun = """
            try await FactoryBaitRun.run(id: id, root: root, collieRoot: collie, timeout: timeout, now: Clock().now, git: git,
                                         gate: gate ?? { (c, d, _) async throws(ProtocolError) in
                seen.dirs.append(d); seen.commands.append(c)
                return ok(breaks && bad ? 1 : 0)
            })
            """
        let networkInit = """
            self.init(root: root,
                startProxy: proxy ?? { target throws(ProtocolError) in
                    guard let u = mitmdump() else { throw MitmTool.missing }
                    return try await MitmProcess.start(tool: MitmTool(url: u))
                })
            """
        let ternary = """
            let start = injected != nil ? { t throws(ProtocolError) in try await go(t) } : fallback
            """
        #expect(Self.hits(Self.coalescing, in: rigRun) == [2])
        #expect(Self.hits(Self.coalescing, in: networkInit) == [2])
        #expect(Self.hits(Self.ternary, in: ternary) == [1])
    }

    @Test func passesTheGoodShape() {
        let good = """
            let fake: FactoryBaitRun.Gate = { (c, d, _) async throws(ProtocolError) in
                seen.dirs.append(d); seen.commands.append(c)
                return ok(breaks && bad ? 1 : 0)
            }
            let startMitm: @Sendable (String) async throws(ProtocolError) -> any NetworkProxy = { try await Self.startMitmdump(target: $0) }
            let v = views[id] ?? { let n = make(); views[id] = n; return n }()
            let s: String? = name.isEmpty ? nil : name
            _ = HerdsModel(call: { cmd, args throws(ProtocolError) in try await client.adminCall(cmd, args) })
            return try await FactoryBaitRun.run(id: id, gate: gate ?? fake)
            """
        #expect(Self.hits(Self.coalescing, in: good).isEmpty)
        #expect(Self.hits(Self.ternary, in: good).isEmpty)
    }
}
