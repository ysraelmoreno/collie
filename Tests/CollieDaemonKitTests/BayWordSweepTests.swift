import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit
@testable import ColliePlugins

/// b4: the rename's script matched the old word inside "mandar" and broke it in a text the user reads. No
/// `bay`/`baia` glued to a letter survives in `Sources/`, `Tests/`, `scripts/`, except the identifiers: camelCase
/// (`newBay`, `BayLegacy`, `bayId`, `baysMaxChecks`: the word starts at a capital or is followed by one) and plurals.
@Suite struct BayWordSweepTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    // ponytail: the broken words in pieces, so this file does not match itself
    static let broken = ["m", "com", "des", "dem"].map { $0 + "bay" } + ["bay" + "ilho"]
    /// Closed list of words glued after `bay` that are no word of the rename: a name the paddock validator must accept.
    private static let allowedWords: Set<String> = ["bay" + "foo"]
    /// A lowercase `bay`/`baia` right after a letter (`\b` in a regex literal is not a letter: `\bbaias`).
    private static let before = try! NSRegularExpression(pattern: #"(?<!\\b)(?<=[A-Za-zÀ-ÿ])(?:bay|baia)"#)
    /// A word starting with `bay`/`baia` and going on in lowercase past its plural.
    private static let after = try! NSRegularExpression(pattern: #"\b[Bb](?:ay|aia)(?!s?(?:[^a-zà-ÿ]|$))[a-zà-ÿ][A-Za-zÀ-ÿ]*"#)

    /// Every text file under `Sources/`, `Tests/`, `scripts/` (no build folders, nothing hidden), by relative path, with its lines.
    private static let swept = files()
    private static let brokenRe = try! NSRegularExpression(pattern: #"\b(?:"# + broken.joined(separator: "|") + #")\b"#, options: .caseInsensitive)
    private static func files() -> [(path: String, lines: [String])] {
        var out: [(String, [String])] = []
        for top in ["Sources", "Tests", "scripts"] {
            guard let e = FileManager.default.enumerator(at: root.appendingPathComponent(top), includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles]) else { continue }
            for case let u as URL in e {
                if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    if u.lastPathComponent == ".build" { e.skipDescendants() }
                    continue
                }
                guard let d = FileManager.default.contents(atPath: u.path), let text = String(data: d, encoding: .utf8) else { continue }
                out.append((String(u.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1)), text.components(separatedBy: "\n")))
            }
        }
        return out
    }
    private static func words(_ re: NSRegularExpression, _ s: String) -> [String] {
        re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }
    /// `path:line: word` for each hit of `find` in the swept files.
    private static func sweep(_ find: (String) -> [String]) -> [String] {
        swept.flatMap { f in f.lines.enumerated().flatMap { i, line in find(line).map { "\(f.path):\(i + 1): \($0)" } } }
    }

    @Test func theRulesBite() {
        #expect(Self.words(Self.before, "Nada para " + Self.broken[0] + " depois") == ["bay"])
        #expect(Self.words(Self.before, "newBay bayId \\bbaias? a baia").isEmpty)
        #expect(Self.words(Self.after, "bays baias bayId baysMaxChecks Baia BayLegacy").isEmpty)
        #expect(Self.words(Self.after, "bay" + "ment Baia" + "do") == ["bay" + "ment", "Baia" + "do"])
    }

    /// c9-1: a bay's branch `collie/bay/<name>` (and its percent-encoded form in GitLab URLs) is an identifier, not a word.
    private static let branch = try! NSRegularExpression(pattern: #"collie(?:/|%2[Ff])bay(?:/|%2[Ff])"#)
    /// The words the sweep flags in one line: `bay`/`baia` glued to a letter, outside the identifiers.
    static func flagged(_ line: String) -> [String] {
        let s = branch.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: " ")
        return words(before, s) + words(after, s).filter { !allowedWords.contains($0) }
    }

    @Test func noBayGluedToALetterOutsideTheIdentifiers() {
        #expect(Self.swept.count > 500, "swept \(Self.swept.count) files")
        let bad = Self.sweep(Self.flagged)
        #expect(bad.isEmpty, "\(bad)")
    }

    @Test func noKnownBrokenPortugueseWord() {
        #expect(Self.words(Self.brokenRe, "x " + Self.broken[0] + " y") == [Self.broken[0]])
        let bad = Self.sweep { Self.words(Self.brokenRe, $0) }
        #expect(bad.isEmpty, "\(bad)")
    }

    @MainActor @Test func nothingToSendTextIsWholeAndThePanelKnowsItsStart() {
        L10n.$override.withValue(.pt) { #expect(CommandRouter.nothingToSend(after: "Dev") == "Nada para mandar depois de @Dev.") }
        L10n.$override.withValue(.en) { #expect(CommandRouter.nothingToSend(after: "Dev") == "Nothing to send after @Dev.") }
        for m in ["Nada para mandar depois de @Dev.", "Nothing to send after @Dev."] {
            #expect(WorkPanelModel.isPortuguese(m), "\(m)")
            #expect(WorkPanelModel.describe(ProtocolError(code: .invalidArgs, message: m), nil) == m)
        }
        #expect(!WorkPanelModel.isPortuguese("Nada para " + Self.broken[0] + " depois de @Dev."))
    }
}
