import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// b3: the old name of the bay never comes back. Only the legacy reader (b1) and its suites may say it; the commands
/// with the old name are gone (no alias) and answer like any unknown command.
@Suite struct BaySweepTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    // ponytail: the old name in pieces, so this file is not on the list below
    private static let old = "and" + "ar"
    // b4: lowercase after a lowercase letter is a Portuguese word ("mandar", "comandar"), never the old name.
    // c10-4: no `(?<![Ss]t)` guard on the capital: it let `first`/`last` + capital through in test names ("Standard" is
    // already spared, its lowercase follows a "t")
    private static let pattern = try! NSRegularExpression(pattern: "(?<![a-zà-ÿ])and" + "ar|And" + "ar")
    /// Closed list, by full path: the b1 reader, its suites, and the b3 check script (fixed by the spec, it names the rename).
    private static let allowed: Set<String> = [
        "Sources/CollieCore/BayLegacy.swift",
        "Tests/CollieDaemonKitTests/BayLegacyConfigTests.swift",
        "Tests/CollieDaemonKitTests/BayLegacyDecodeTests.swift",
        "Tests/CollieDaemonKitTests/BayLegacyFilesTests.swift",
        "Tests/CollieDaemonKitTests/BayLegacyGitNamesTests.swift",
        "Tests/CollieDaemonKitTests/BayLegacyUpgradeTests.swift",
        "scripts/check-bays-rename.sh",
    ]

    /// Every file and folder under `Sources/`, `Tests/`, `scripts/`, as paths relative to the repository.
    private static func walk() -> [(path: String, isDir: Bool)] {
        var out: [(String, Bool)] = []
        for top in ["Sources", "Tests", "scripts"] {
            guard let e = FileManager.default.enumerator(at: root.appendingPathComponent(top), includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for case let u as URL in e {
                let dir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                out.append((String(u.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1)), dir))
            }
        }
        return out
    }
    private static func hit(_ s: String) -> Bool { pattern.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    @Test func theOldNameIsOnlyInTheLegacyReaderAndItsSuites() throws {
        let files = Self.walk().filter { !$0.isDir }
        #expect(files.count > 500 && files.contains { $0.path == "Sources/CollieCore/BayLegacy.swift" }, "walked \(files.count) files")
        for a in Self.allowed { #expect(FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(a).path), "\(a) is on the list but gone") }
        let bad = files.compactMap { f -> String? in
            guard !Self.allowed.contains(f.path), let d = FileManager.default.contents(atPath: Self.root.appendingPathComponent(f.path).path),
                  let text = String(data: d, encoding: .utf8) else { return nil }
            return Self.hit(text) ? f.path : nil
        }
        #expect(bad.isEmpty, "\(bad)")
    }

    @Test func thePatternSparesPortugueseWordsButNotIdentifiers() {
        #expect(!Self.hit("Nada para m" + Self.old + " depois; com" + Self.old + "; Standard"))
        #expect(Self.hit(Self.old) && Self.hit("make" + "A" + Self.old.dropFirst()) && Self.hit("\"" + Self.old + "Id\""))
    }

    /// c10-4: the three test names the rename missed, a capital after "st"; caught now.
    @Test func thePatternCatchesTheCapitalAfterSt() {
        let cap = "A" + Self.old.dropFirst()
        #expect(Self.hit("fitsOnFirst" + cap + "Visit") && Self.hit("last" + cap + "Dropped") && Self.hit("first" + cap + "Refused"))
        #expect(!Self.hit("Standard; STANDARD; standard"))
    }

    @Test func noFileNorFolderHasTheOldName() {
        let bad = Self.walk().map(\.path).filter { Self.hit(($0 as NSString).lastPathComponent) }
        #expect(bad.isEmpty, "\(bad)")
    }

    @Test func theOldCommandsAreNotInTheRegistry() {
        #expect(!Commands.all.contains { $0.name == Self.old || $0.name.hasPrefix(Self.old + ".") || $0.name.hasPrefix("admin.\(Self.old).") })
        #expect(Commands.all.contains { $0.name == "bay.new" } && Commands.all.contains { $0.name == "admin.bay.new" })
    }

    @Test func theCLIAnswersUnknownCommandAsForAnyOther() {
        func message(_ argv: [String]) -> String? {
            do { _ = try ArgvParser.parse(argv); return nil } catch { return error.message }
        }
        for argv in [[Self.old], [Self.old, "list"], [Self.old, "new", "x"], ["admin", Self.old, "list"]] {
            let m = message(argv)
            #expect(m?.contains(ErrorTag.unknownCommand) == true, "\(argv): \(m ?? "parsed")")
        }
        #expect(message(["nada", "list"])?.contains(ErrorTag.unknownCommand) == true)
        #expect(ArgvParser.help(["bay", "--help"])?.contains("bay new") == true)
    }

    @Test func theRouterAnswersUnknownCommandAsForAnyOther() async throws {
        try await withDaemon { d, p in
            for n in ["\(Self.old).list", "\(Self.old).new", "admin.\(Self.old).list", "admin.\(Self.old).new", Self.old, "nada.list"] {
                let r = try await send(p, Request(id: "a", token: d.adminToken, command: n, args: ["name": "x"]))
                #expect(!r.ok && r.error?.code == .invalidArgs && r.error?.message == "Unknown command '\(n)'", "\(n): \(r)")
            }
            #expect(try await send(p, Request(id: "b", token: d.adminToken, command: "admin.bay.list", args: [:])).error?.message.hasPrefix("Unknown command") != true)
        }
    }
}
