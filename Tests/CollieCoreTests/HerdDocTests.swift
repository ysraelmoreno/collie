import Testing
import Foundation
import CollieCore
import CollieProtocol

private let doc = HerdDoc(
    name: "Checkout",
    terminals: [
        HerdDocTerminal(key: "pastor", preset: .claude, isShepherd: true),
        HerdDocTerminal(key: "backend", preset: .claude, rules: [.file(".collie/rules/a.md")], context: [.inline("l1\nl2")]),
    ],
    leashes: [["pastor", "backend"]])

@Suite struct HerdDocTests {
    @Test func yamlWritesTheSpecShape() throws {
        #expect(doc.yaml() == """
        name: "Checkout"
        terminals:
          pastor:
            agent: claude
            shepherd: true
          backend:
            agent: claude
            rules: {file: ".collie/rules/a.md"}
            context: |-
              l1
              l2
        leashes: [[pastor, backend]]

        """)

        let j = try #require(JSONSerialization.jsonObject(with: Data(doc.json().utf8)) as? [String: Any])
        #expect(Set(j.keys) == ["name", "terminals", "leashes"])
        let t = try #require(j["terminals"] as? [String: [String: Any]])
        #expect(t["pastor"]?["shepherd"] as? Bool == true)
        #expect((t["backend"]?["rules"] as? [String: String]) == ["file": ".collie/rules/a.md"])
        #expect(t["backend"]?["context"] as? String == "l1\nl2")
        #expect(j["leashes"] as? [[String]] == [["pastor", "backend"]])
    }

    @Test func everyFieldIsWrittenAndListsHoldBlocks() throws {
        let full = HerdDoc(
            name: "F", summary: "s", wantsPaddock: true, folder: "app", context: [.file("docs/c.md"), .inline("a\n\nb")],
            terminals: [HerdDocTerminal(key: "no", preset: .custom, command: "make", prompt: "p", frame: HerdFrame(x: 0, y: -1.5, w: 640, h: 400))],
            panels: [HerdPanel(key: "web", pluginId: "browser", state: ["url": .string("https://example.com"), "n": .array([.number(1), .null])])])
        #expect(full.yaml() == """
        name: "F"
        summary: "s"
        paddock: true
        folder: "app"
        context:
          - {file: "docs/c.md"}
          - |-
            a

            b
        terminals:
          "no":
            agent: custom
            command: "make"
            prompt: "p"
            frame: {x: 0, y: -1.5, w: 640, h: 400}
        panels:
          web:
            plugin: "browser"
            placement: canvas
            state: {n: [1, null], url: "https://example.com"}

        """)
        let j = try #require(JSONSerialization.jsonObject(with: Data(full.json().utf8)) as? [String: Any])
        #expect(Set(j.keys) == ["name", "summary", "paddock", "folder", "context", "terminals", "panels"])
    }

    /// Text a `|-` block would change (or a YAML reader would refuse) is written as an escaped JSON literal.
    @Test(arguments: ["ends\n", " indented\nx", "\nx", "a\r\nb", "a\n\tb", "a\n  ", "a\u{2028}b\nc", "del\u{7F}", "q\"\\ é 🐑", "\u{20}\u{301}x\ny", "\u{20}\u{200D}x\ny"])
    func unsafeTextIsQuoted(_ text: String) throws {
        let d = HerdDoc(name: text)
        #expect(!d.yaml().contains("|-"))
        #expect(!d.yaml().unicodeScalars.contains { ["\r", "\t", "\u{2028}", "\u{7F}"].contains($0) })
        let j = try #require(JSONSerialization.jsonObject(with: Data(d.json().utf8)) as? [String: String])
        #expect(j == ["name": text])
    }

    /// Only nil is omitted: an empty string comes back empty, not nil.
    @Test func emptyOptionalStringsAreWritten() {
        let d = HerdDoc(name: "x", folder: "", terminals: [HerdDocTerminal(key: "a", preset: .custom, command: "", prompt: "")])
        #expect(d.yaml() == """
        name: "x"
        folder: ""
        terminals:
          a:
            agent: custom
            command: ""
            prompt: ""

        """)
    }

    @Test func usesFilesLooksAtEveryText() {
        #expect(doc.usesFiles)
        #expect(!HerdDoc(name: "x", context: [.inline("a")]).usesFiles)
        #expect(HerdDoc(name: "x", context: [.file("a.md")]).usesFiles)
        #expect(HerdDoc(name: "x", terminals: [HerdDocTerminal(key: "a", preset: .shell, context: [.file("a.md")])]).usesFiles)
    }
}
